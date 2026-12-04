import SwiftUI
import UIKit

// The text of the manga pages, as the computer app's reader (MangaReaderPage.qml, corebridge.cpp readPage):
// - each page near the screen is read (OCR) by the core: the app hands it the picture (shrunk, a long strip cut into
//   slices that overlap a little) with `page_text`, the core asks the reading service of Preferences and keeps the
//   speech bubbles it found (`manga.pagetools.text[url].blocks`, x/y/w/h as parts of the page);
// - with "Translate into" set, the bubbles of every page read go to the translator (`translate_texts`) and the
//   translation is written over each bubble;
// - a tap on a bubble opens its text and its translation (copy, select).

/// A speech bubble found on a page: where it is (parts of the page, 0…1) and what to write in it.
struct Bubble: Equatable {
    var x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
    var text: String

    func contains(_ p: CGPoint) -> Bool {
        let m: CGFloat = 0.01
        return p.x >= x - m && p.x <= x + w + m && p.y >= y - m && p.y <= y + h + m
    }
}

/// The translations written over the bubbles of one page. It sits over the picture (in its coordinates) and zooms
/// with it; it takes no touches.
final class BubbleLayer: UIView {
    var bubbles: [Bubble] = [] {
        didSet { if bubbles != oldValue { rebuild() } }
    }
    private var labels: [UILabel] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        labels.forEach { $0.removeFromSuperview() }
        labels = bubbles.map { b in
            let l = UILabel()
            l.text = b.text
            l.numberOfLines = 0
            l.textAlignment = .center
            l.textColor = .black
            l.backgroundColor = UIColor.white.withAlphaComponent(0.95)
            l.layer.cornerRadius = 8
            l.clipsToBounds = true
            l.lineBreakMode = .byWordWrapping
            addSubview(l)
            return l
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (l, b) in zip(labels, bubbles) {
            let r = CGRect(x: b.x * bounds.width, y: b.y * bounds.height, width: b.w * bounds.width, height: b.h * bounds.height)
                .insetBy(dx: -4, dy: -4)
            l.frame = r
            // the text fills the bubble: the size from the room each letter has, within readable limits
            let chars = CGFloat(max(1, b.text.count))
            let size = max(8, min(20, (r.width * r.height / chars).squareRoot() * 0.82))
            l.font = .systemFont(ofSize: size, weight: .semibold)
        }
    }
}

enum PageText {
    /// Reads the page at `url` (the core's OCR): the picture, shrunk to 2200 px on its longer side as the computer
    /// app does, goes to the core in JPEG pieces.
    @MainActor static func read(_ url: URL) {
        Task {
            let img = await ImageLoader.shared.load(url, px: 2200)
            let tiles: [[String: Any]] = await Task.detached(priority: .utility) { img.map(pieces) ?? [] }.value
            // an empty list tells the core the page could not be read
            Core.shared.cmd(["cmd": "page_text", "url": url.absoluteString, "tiles": tiles])
        }
    }

    /// The picture as the reading service takes it: whole, or a long strip (webtoon) cut into slices that overlap a
    /// little, because its text would be too small to read if shrunk (corebridge.cpp `pieces`).
    nonisolated static func pieces(_ img: UIImage) -> [[String: Any]] {
        guard let cg = img.cgImage else { return [] }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return [] }
        func put(_ part: CGImage, _ y0: Double, _ y1: Double) -> [String: Any]? {
            guard let d = UIImage(cgImage: part).jpegData(compressionQuality: 0.82) else { return nil }
            return ["b64": d.base64EncodedString(), "w": part.width, "h": part.height, "y0": y0, "y1": y1]
        }
        if Double(h) <= Double(w) * 2.4 { return [put(cg, 0, 1)].compactMap { $0 } }
        var slice = max(Int(Double(w) * 1.6), 900)
        slice = max(slice, (h + 13) / 14)
        let overlap = slice / 12
        var out: [[String: Any]] = []
        var y = 0
        while y < h {
            let end = min(y + slice, h)
            if let part = cg.cropping(to: CGRect(x: 0, y: y, width: w, height: end - y)),
               let t = put(part, Double(y) / Double(h), Double(end) / Double(h)) { out.append(t) }
            if end >= h { break }
            y = end - overlap
        }
        return out
    }

    /// The bubbles the core found on the page (empty while it is read, or when it failed).
    @MainActor static func blocks(_ url: URL) -> [Bubble] {
        Core.shared.manga["pagetools"]["text"][url.absoluteString]["blocks"].arr.map {
            Bubble(x: $0["x"].num, y: $0["y"].num, w: $0["w"].num, h: $0["h"].num, text: $0["text"].str)
        }
    }

    /// The translations of a request (nil while it runs).
    @MainActor static func translations(_ id: Int) -> [String]? {
        let r = Core.shared.manga["pagetools"]["translations"][String(id)]
        return r["texts"].isNull ? nil : r["texts"].arr.map { $0.str }
    }

    @MainActor static func targetLang() -> String {
        let t = Core.shared.g["reader_translate"].str
        return t == "app" ? Core.shared.uiLang : t
    }

    static let targets: [(String, String)] = [
        ("app", "System language"), ("en", "English"), ("pt", "Português"), ("es", "Español"), ("fr", "Français"),
        ("de", "Deutsch"), ("it", "Italiano"), ("ru", "Русский"), ("ja", "日本語"), ("ko", "한국어"), ("zh", "中文"),
    ]
}

/// A tapped bubble: its text, its translation, copy.
struct BubbleSheet: Identifiable {
    let id: Int
    let text: String
}

struct BubbleSheetView: View {
    let sheet: BubbleSheet
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        let tr = PageText.translations(sheet.id)
        let err = core.manga["pagetools"]["translations"][String(sheet.id)]["error"].text
        NavigationStack {
            List {
                Section(T("Original")) {
                    Text(sheet.text).font(.title3).textSelection(.enabled)
                }
                Section(T("Translation")) {
                    if let tr {
                        Text(tr.joined(separator: "\n")).textSelection(.enabled)
                    } else if let err {
                        Text(T(err)).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) { ProgressView(); Text(T("Translating…")).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle(T("Speech bubble"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Close")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { UIPasteboard.general.string = sheet.text + (tr.map { "\n\n" + $0.joined(separator: "\n") } ?? "") } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel(T("Copy"))
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
