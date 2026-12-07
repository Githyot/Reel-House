import ImageIO
import Network
import SwiftUI
import UIKit

/// Posters and wallpapers: fetched once (memory + disk cache), decoded and shrunk to the size they are shown at, off
/// the main thread, so long lists scroll without stutter. With the IP protection on, the requests go through the
/// core's local gateway (SOCKS5 on 127.0.0.1), as the Qt app's do.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()
    private let memory = NSCache<NSString, UIImage>()
    private var session: URLSession
    private let direct = ImageLoader.makeSession(port: 0)
    private var port = 0
    private let lock = NSLock()

    private init() {
        memory.totalCostLimit = 160 * 1024 * 1024
        session = ImageLoader.makeSession(port: 0)
    }

    private static func makeSession(port: Int) -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 400 * 1024 * 1024)
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.timeoutIntervalForRequest = 30
        cfg.httpMaximumConnectionsPerHost = 6
        // the SOCKS keys of connectionProxyDictionary are macOS ones; iOS takes the gateway as a proxy configuration
        if port > 0, let p = NWEndpoint.Port(rawValue: UInt16(port)) {
            cfg.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: p))]
        }
        return URLSession(configuration: cfg)
    }

    func setProxyPort(_ p: Int) {
        lock.lock(); defer { lock.unlock() }
        if p == port { return }
        port = p
        session = ImageLoader.makeSession(port: p)
    }

    func cached(_ url: URL, px: Int, byWidth: Bool = false) -> UIImage? {
        memory.object(forKey: "\(byWidth ? "w" : "")\(px)|\(url.absoluteString)" as NSString)
    }

    /// The picture at `url`, shrunk so its longer side is at most `px` pixels.
    /// With `byWidth` the width is at most `px` instead (long manga strips keep their sharpness).
    func load(_ url: URL, px: Int, byWidth: Bool = false) async -> UIImage? {
        let key = "\(byWidth ? "w" : "")\(px)|\(url.absoluteString)" as NSString
        if let hit = memory.object(forKey: key) { return hit }
        var data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url)
        } else {
            // the app's own servers (the extension host's covers on 127.0.0.1) never go through IP protection's
            // gateway: it does not carry them, and the covers of the Images mode stayed grey
            let local = ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
            lock.lock(); let s = local ? direct : session; lock.unlock()
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
            req.setValue("image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8", forHTTPHeaderField: "Accept")
            // picture hosts that refuse pictures shown outside their own site (MangaDex's covers)
            if let h = url.host, h.hasSuffix("mangadex.org") || h.hasSuffix("mangadex.network") {
                req.setValue("https://mangadex.org/", forHTTPHeaderField: "Referer")
            }
            if let (d, r) = try? await s.data(for: req), (r as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true {
                data = d
            }
        }
        var img = data.flatMap { ImageLoader.decode($0, px: px, byWidth: byWidth) }
        if img == nil, !url.isFileURL {
            // the core's own HTTPS (with the headers the sites want), as the Qt app falls back to
            data = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    var len = 0
                    guard let p = url.absoluteString.withCString({ rh_fetch_picture($0, &len) }) else { cont.resume(returning: nil); return }
                    let d = Data(bytes: p, count: len)
                    rh_free_pixels(p, len)
                    cont.resume(returning: d)
                }
            }
            img = data.flatMap { ImageLoader.decode($0, px: px, byWidth: byWidth) }
        }
        guard let img else { return nil }
        memory.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    /// For "Check the connection": one cover fetched the three ways the app can (the proxy session, straight, the
    /// core), with what each answered.
    func diagnose(_ url: URL?) async -> String {
        guard let url else { return "cover check: no cover in the library" }
        var out = ["cover check: \(url.absoluteString)"]
        lock.lock(); let viaProxy = session; let p = port; lock.unlock()
        for (name, s) in [("app session (gateway port \(p))", viaProxy), ("straight", direct)] {
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("image/*", forHTTPHeaderField: "Accept")
            req.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (d, r) = try await s.data(for: req)
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                out.append("  \(name): HTTP \(code), \(d.count) bytes, picture: \(ImageLoader.decode(d, px: 64) != nil)")
            } catch {
                out.append("  \(name): FAILED \(error.localizedDescription)")
            }
        }
        let core: Int = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                var len = 0
                guard let ptr = url.absoluteString.withCString({ rh_fetch_picture($0, &len) }) else { cont.resume(returning: -1); return }
                rh_free_pixels(ptr, len)
                cont.resume(returning: len)
            }
        }
        out.append(core >= 0 ? "  core: \(core) bytes" : "  core: FAILED")
        return out.joined(separator: "\n")
    }

    static func decode(_ data: Data, px: Int, byWidth: Bool = false) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, opts) else { return UIImage(data: data) }
        var px = px
        if byWidth, let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0 {
            px = Int(min(max(w, h), CGFloat(px) * max(w, h) / w))
        }
        let thumb = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, px),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumb) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
}

/// A picture from the web that fills its frame (cropped), with a soft placeholder while it loads.
struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var placeholder: Color = Color(.secondarySystemFill)
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            let px = Int(max(geo.size.width, geo.size.height) * scale)
            ZStack {
                placeholder
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .task(id: "\(url?.absoluteString ?? "")|\(px)") {
                guard let url, px > 0 else { image = nil; return }
                if let hit = ImageLoader.shared.cached(url, px: px) { image = hit; return }
                let img = await ImageLoader.shared.load(url, px: px)
                withAnimation(.easeOut(duration: 0.2)) { image = img }
            }
        }
    }
}
