import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Upscaling of manga pages on the iPhone with Core ML (HP 2026-12-03: "use the GPU"). The network is Real-ESRGAN
/// "anime video v3" at 2x (apple/Models/RealESRGANAnime2x.mlpackage, made by apple/tools/convert_upscaler.py),
/// the same one the desktop and Android run through ncnn. Core ML runs it on the Neural Engine and the graphics chip;
/// when that fails it runs on the processor.
///
/// The Rust core keeps everything around it (which pages, the cache on the disk, one page at a time, the reader's
/// state `manga.pagetools.upscaled`): this file only registers the function the core calls for one page
/// (`rh_set_page_upscaler`, src/mangaup.rs).
final class PageUpscaler: @unchecked Sendable {
    static let shared = PageUpscaler()

    /// The model takes tiles of 256 x 256 pixels; each tile reads 10 pixels around the part it keeps.
    private static let tile = 256, pad = 10, scale = 2
    /// The biggest result: a long webtoon strip is held whole in memory before it is written.
    private static let maxOutPixels = 48_000_000

    private let lock = NSLock()
    private var model: MLModel?
    private var units: MLComputeUnits = .all

    /// Hands the core the function it calls for each page. Before rh_new, so the core knows from the start.
    static func register() {
        rh_set_page_upscaler { input, output, _, _, _, err, errLen in
            guard let input, let output else { return 2 }
            do {
                try PageUpscaler.shared.upscale(from: String(cString: input), to: String(cString: output))
                return 0
            } catch {
                let msg = "\(error)"
                NSLog("[upscale] %@", msg)
                if let err, errLen > 0 {
                    _ = msg.withCString { strncpy(err, $0, Int(errLen) - 1) }
                    err[Int(errLen) - 1] = 0
                }
                return 1
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    // MARK: the model

    private func loadModel() throws -> MLModel {
        if let model { return model }
        let name = "RealESRGANAnime2x"
        var url = Bundle.main.url(forResource: name, withExtension: "mlmodelc", subdirectory: "Bundled")
            ?? Bundle.main.url(forResource: name, withExtension: "mlmodelc")
        if url == nil, let pkg = Bundle.main.url(forResource: name, withExtension: "mlpackage", subdirectory: "Bundled")
            ?? Bundle.main.url(forResource: name, withExtension: "mlpackage") {
            url = try MLModel.compileModel(at: pkg)
        }
        guard let url else { throw Failure("The upscaling model is not in the app.") }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        let m = try MLModel(contentsOf: url, configuration: cfg)
        model = m
        return m
    }

    // MARK: one page

    func upscale(from input: String, to output: String) throws {
        lock.lock(); defer { lock.unlock() }
        let t0 = Date()
        // read from the bytes: the core's copy of the page has no picture extension (".src")
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: input)),
              let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw Failure("The page could not be read.") }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { throw Failure("Empty page.") }
        guard w * h * Self.scale * Self.scale <= Self.maxOutPixels else { throw Failure("The page is too large to upscale on this device.") }

        // the page as RGBA bytes on white (transparent parts become paper)
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        try rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: info)
            else { throw Failure("The page could not be drawn.") }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        let ow = w * Self.scale, oh = h * Self.scale
        var out = [UInt8](repeating: 255, count: ow * oh * 4)
        do {
            try runTiles(rgba, w, h, &out, ow)
        } catch let error where units != .cpuOnly {
            // the Neural Engine / graphics chip failed: the processor from now on
            NSLog("%@", "[upscale] Core ML (compute units \(units.rawValue)) failed: \(error); using the processor")
            units = .cpuOnly
            model = nil
            try runTiles(rgba, w, h, &out, ow)
        }

        let provider = CGDataProvider(data: Data(out) as CFData)!
        guard let img = CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure("The result could not be made.") }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw Failure("The result could not be written.") }
        NSLog("%@", "[upscale] \(w)x\(h) -> \(ow)x\(oh) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (Core ML, compute units \(units.rawValue))")
    }

    /// Where a tile's window starts on one axis: around the kept part, inside the page when the page is big enough.
    private static func window(_ start: Int, _ size: Int) -> Int {
        max(0, min(start - pad, size - tile))
    }

    private func runTiles(_ rgba: [UInt8], _ w: Int, _ h: Int, _ out: inout [UInt8], _ ow: Int) throws {
        let model = try loadModel()
        let T = Self.tile, keep = Self.tile - 2 * Self.pad, s = Self.scale
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: T), NSNumber(value: T)], dataType: .float32)
        for y0 in stride(from: 0, to: h, by: keep) {
            let y1 = min(y0 + keep, h), wy = Self.window(y0, h)
            for x0 in stride(from: 0, to: w, by: keep) {
                let x1 = min(x0 + keep, w), wx = Self.window(x0, w)
                // the window, edge pixels repeated where the page is smaller than a tile
                input.withUnsafeMutableBufferPointer(ofType: Float.self) { p, strides in
                    let cs = strides[1], ys = strides[2], xs = strides[3]
                    for yy in 0..<T {
                        let sy = min(wy + yy, h - 1)
                        for xx in 0..<T {
                            let sx = min(wx + xx, w - 1)
                            let i = (sy * w + sx) * 4
                            let o = yy * ys + xx * xs
                            p[o] = Float(rgba[i]) / 255
                            p[o + cs] = Float(rgba[i + 1]) / 255
                            p[o + 2 * cs] = Float(rgba[i + 2]) / 255
                        }
                    }
                }
                let res = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]))
                guard let arr = res.featureValue(for: "output")?.multiArrayValue else { throw Failure("The model gave no picture.") }
                let ox = (x0 - wx) * s, oy = (y0 - wy) * s, cw = (x1 - x0) * s, ch = (y1 - y0) * s
                func copy<F: BinaryFloatingPoint & MLShapedArrayScalar>(_: F.Type) {
                    let strides = arr.strides.map { $0.intValue }
                    arr.withUnsafeBufferPointer(ofType: F.self) { p in
                        let cs = strides[1], ys = strides[2], xs = strides[3]
                        for yy in 0..<ch {
                            var d = ((y0 * s + yy) * ow + x0 * s) * 4
                            for xx in 0..<cw {
                                let o = (oy + yy) * ys + (ox + xx) * xs
                                out[d] = Self.byte(Float(p[o]))
                                out[d + 1] = Self.byte(Float(p[o + cs]))
                                out[d + 2] = Self.byte(Float(p[o + 2 * cs]))
                                d += 4
                            }
                        }
                    }
                }
                switch arr.dataType {
                case .float16: copy(Float16.self)
                case .float32: copy(Float.self)
                default: copy(Double.self)
                }
            }
        }
    }

    @inline(__always) private static func byte(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, (v * 255).rounded())))
    }
}
