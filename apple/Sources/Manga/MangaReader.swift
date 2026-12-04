import SwiftUI
import UIKit

/// The manga reader on the iPhone (HP 2026-12-03): only the pages show. Two Liquid Glass pills stay fixed: back at
/// the top left and the page number at the top right. A double tap shows the controls (previous / next chapter,
/// reading mode, the page slider) at the bottom, in the thumb zone. The first page carries a band with the chapter.
/// Pinch zooms. The long strip (webtoon) is the phone's default; pages right-to-left / left-to-right page sideways.
struct MangaReaderScreen: View {
    @AppStorage("mangaMode") private var mode = "webtoon"
    /// Sharper pages with AI (Real-ESRGAN on Core ML, PageUpscaler): each page is done once and kept by the core.
    @AppStorage("mangaUpscale") private var upscale = false
    @State private var page = 0
    @State private var controls = false
    @State private var jump: Int?
    @State private var lastSent = -1
    private var core: Core { Core.shared }
    private var r: JSON { core.manga["reader"] }
    private var source: [URL] { r["pages"].arr.compactMap { $0.url } }
    /// The pages shown: with upscaling on, the upscaled file of each page that is ready, else the page itself.
    private var pages: [URL] {
        guard upscale else { return source }
        let done = core.manga["pagetools"]["upscaled"]
        return source.map { u in done[u.absoluteString]["path"].text.map { URL(fileURLWithPath: $0) } ?? u }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if pages.isEmpty {
                VStack(spacing: 12) {
                    if let e = r["error"].text {
                        Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                        Text(e).foregroundStyle(.white).multilineTextAlignment(.center)
                    } else {
                        ProgressView().tint(.white).controlSize(.large)
                        Text(T("Loading…")).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .pageMargins()
            } else if mode == "webtoon" {
                WebtoonView(pages: pages, band: band, start: r["resume"].int, jump: $jump,
                            onPage: { p in pageChanged(p) }, onDoubleTap: { toggleControls() })
                    .ignoresSafeArea()
            } else {
                PagedReader(pages: pages, band: band, rtl: mode == "rtl", page: $page, onDoubleTap: { toggleControls() })
                    .ignoresSafeArea()
                    .onChange(of: page) { _, p in pageChanged(p) }
                    .onAppear { page = min(r["resume"].int, max(0, pages.count - 1)) }
            }
        }
        .overlay(alignment: .top) { pills }
        .overlay(alignment: .bottom) { if controls { bottomControls.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .statusBarHidden(!controls)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onChange(of: upscale) { _, on in if on { askUpscale(page) } }
        .onChange(of: source) { _, _ in if upscale { askUpscale(page) } }
    }

    /// Asks the core for the page on screen and the next three (the core skips pages done or asked already).
    private func askUpscale(_ p: Int) {
        guard upscale, !source.isEmpty else { return }
        let from = max(0, min(p, source.count - 1))
        for i in from..<min(from + 4, source.count) {
            core.cmd(["cmd": "upscale_page", "url": source[i].absoluteString])
        }
    }

    private var band: String {
        let ch = r["chapter"]
        let label = ch["label"].text ?? (T("Chapter") + " " + ch["number"].str)
        return T("Current") + ": " + label + (ch["title"].text.map { "  ·  " + $0 } ?? "") + "\n1 / \(pages.count)"
    }

    private func toggleControls() { withAnimation(.spring(duration: 0.3)) { controls.toggle() } }

    private func pageChanged(_ p: Int) {
        page = p
        askUpscale(p)
        guard p != lastSent else { return }
        lastSent = p
        core.cmd(["cmd": "manga_page", "page": p])
        if p == pages.count - 1 { core.cmd(["cmd": "manga_finished"]) }
    }

    private var pills: some View {
        HStack {
            Button { core.cmd(["cmd": "manga_close_reader"]) } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .foregroundStyle(.white)
            .glassCircle()
            .accessibilityLabel(T("Back"))
            Spacer()
            Text("\(min(page + 1, max(1, pages.count))) / \(pages.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: Grid.touch)
                .glassCapsule()
        }
        .pageMargins()
        .padding(.top, 4)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            if pages.count > 1 {
                Slider(value: Binding(get: { Double(page) }, set: { v in
                    let p = Int(v.rounded()); page = p; jump = p
                }), in: 0...Double(pages.count - 1), step: 1)
                .tint(.white)
            }
            HStack(spacing: Grid.gutter) {
                RoundButton(systemImage: "backward.end.fill", label: T("Previous chapter")) { core.cmd(["cmd": "manga_next", "delta": -1]) }
                    .disabled(!r["hasPrev"].bool)
                Spacer()
                Menu {
                    Picker(T("Reading"), selection: $mode) {
                        Label(T("Long strip"), systemImage: "arrow.up.and.down").tag("webtoon")
                        Label(T("Right to left"), systemImage: "arrow.left").tag("rtl")
                        Label(T("Left to right"), systemImage: "arrow.right").tag("ltr")
                    }
                } label: {
                    Label(T("Reading"), systemImage: "book.pages").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).frame(minHeight: Grid.touch)
                }
                .glassCapsule()
                RoundButton(systemImage: upscale ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack",
                            label: upscale ? T("Upscaling on") : T("Upscale the pages")) { upscale.toggle() }
                    .foregroundStyle(upscale ? Color.yellow : Color.white)
                Spacer()
                RoundButton(systemImage: "forward.end.fill", label: T("Next chapter")) { core.cmd(["cmd": "manga_next", "delta": 1]) }
                    .disabled(!r["hasNext"].bool)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .glassRect(28)
        .pageMargins()
        .padding(.bottom, 8)
    }
}

// MARK: the long strip

/// The pages one under the other, edge to edge, in a zooming scroll view (pinch 1×–4×). Pages load as they come
/// near the screen; until then they keep a tall placeholder.
struct WebtoonView: UIViewRepresentable {
    let pages: [URL]
    let band: String
    let start: Int
    @Binding var jump: Int?
    let onPage: (Int) -> Void
    let onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = SizedScrollView()
        sv.onResize = { [weak c = context.coordinator] in c?.layout() }
        sv.backgroundColor = .black
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 4
        sv.bouncesZoom = true
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.delegate = context.coordinator
        let dbl = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap))
        dbl.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dbl)
        context.coordinator.attach(sv)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(pages: pages, band: band)
        if let j = jump {
            context.coordinator.scroll(to: j)
            DispatchQueue.main.async { jump = nil }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: WebtoonView
        weak var sv: UIScrollView?
        let content = UIView()
        let bandLabel = UILabel()
        var views: [UIImageView] = []
        var ratios: [CGFloat] = []
        var urls: [URL] = []
        var loading = Set<Int>()
        var current = -1
        var started = false

        init(_ p: WebtoonView) { parent = p }

        func attach(_ sv: UIScrollView) {
            self.sv = sv
            sv.addSubview(content)
            bandLabel.numberOfLines = 0
            bandLabel.textAlignment = .center
            bandLabel.textColor = .white
            bandLabel.font = .preferredFont(forTextStyle: .headline)
            bandLabel.backgroundColor = UIColor(white: 0.12, alpha: 1)
            bandLabel.layer.cornerRadius = 16
            bandLabel.clipsToBounds = true
            content.addSubview(bandLabel)
        }

        func update(pages: [URL], band: String) {
            bandLabel.text = band
            guard pages != urls else { layout(); return }
            let up = { (u: URL) in u.isFileURL && u.path.contains("/upscaled/") }
            if pages.count == urls.count, pages.indices.allSatisfy({ pages[$0] == urls[$0] || up(pages[$0]) || up(urls[$0]) }) {
                // same chapter, some pages now point at their upscaled file (or back): reload those, keep the place
                for i in pages.indices where pages[i] != urls[i] {
                    urls[i] = pages[i]
                    loading.remove(i)
                    load(i, again: true)
                }
                return
            }
            urls = pages
            views.forEach { $0.removeFromSuperview() }
            views = pages.map { _ in
                let v = UIImageView()
                v.contentMode = .scaleAspectFit
                v.backgroundColor = UIColor(white: 0.1, alpha: 1)
                v.clipsToBounds = true
                content.addSubview(v)
                return v
            }
            ratios = Array(repeating: 1.45, count: pages.count)
            loading.removeAll()
            started = false
            layout()
        }

        func layout() {
            guard let sv else { return }
            // the strip's own width is the screen's; the zoom scales it (UIScrollView's transform on `content`)
            let w = sv.bounds.width
            guard w > 0 else { return }
            let top = sv.window?.safeAreaInsets.top ?? 59
            // below the pills (back and page number), inside the margins
            bandLabel.frame = CGRect(x: Grid.margin, y: top + Grid.touch + 16, width: w - 2 * Grid.margin, height: 72)
            var y = top + Grid.touch + 16 + 72 + 24
            for (i, v) in views.enumerated() {
                let h = (w * ratios[i]).rounded()
                v.frame = CGRect(x: 0, y: y, width: w, height: h)
                y += h
            }
            let z = sv.zoomScale
            content.bounds = CGRect(x: 0, y: 0, width: w, height: y)
            content.center = CGPoint(x: w * z / 2, y: y * z / 2)
            sv.contentSize = CGSize(width: w * z, height: y * z)
            if !started && !views.isEmpty && sv.bounds.height > 0 {
                started = true
                if parent.start > 0 { scroll(to: parent.start) }
            }
            loadVisible()
        }

        func scroll(to page: Int) {
            guard let sv, page >= 0, page < views.count else { return }
            sv.setContentOffset(CGPoint(x: 0, y: min(views[page].frame.minY * sv.zoomScale, max(0, sv.contentSize.height - sv.bounds.height))), animated: false)
            loadVisible()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { loadVisible() }

        @objc func doubleTap() { parent.onDoubleTap() }

        private func loadVisible() {
            guard let sv else { return }
            let z = sv.zoomScale
            let top = sv.contentOffset.y / z, bottom = (sv.contentOffset.y + sv.bounds.height) / z
            let mid = (top + bottom) / 2
            var cur = 0
            for (i, v) in views.enumerated() {
                let f = v.frame
                if f.minY <= mid { cur = i }
                // load what is on screen and two screens ahead / one behind
                if f.maxY > top - sv.bounds.height && f.minY < bottom + 2 * sv.bounds.height { load(i) }
            }
            if cur != current, !views.isEmpty {
                current = cur
                parent.onPage(cur)
            }
        }

        private func load(_ i: Int, again: Bool = false) {
            guard !loading.contains(i), again || views[i].image == nil else { return }
            loading.insert(i)
            let url = urls[i]
            let px = Int((sv?.bounds.width ?? 393) * UIScreen.main.scale * 1.5)
            Task { @MainActor in
                let img = await ImageLoader.shared.load(url, px: px, byWidth: true)
                guard i < views.count, urls.indices.contains(i), urls[i] == url else { return }
                loading.remove(i)
                if let img, img.size.width > 0 {
                    views[i].image = img
                    views[i].backgroundColor = .black
                    let r = img.size.height / img.size.width
                    if abs(r - ratios[i]) > 0.01 {
                        // keep the page under the eye still while a page above it gets its real height
                        let anchor = current >= 0 && current < views.count ? views[current].frame.minY : 0
                        let before = sv?.contentOffset.y ?? 0
                        ratios[i] = r
                        layout()
                        if i < current, let sv {
                            let delta = (views[current].frame.minY - anchor) * sv.zoomScale
                            sv.contentOffset.y = before + delta
                        }
                    }
                }
            }
        }
    }
}

// MARK: pages one at a time

struct PagedReader: View {
    let pages: [URL]
    let band: String
    let rtl: Bool
    @Binding var page: Int
    let onDoubleTap: () -> Void

    var body: some View {
        TabView(selection: $page) {
            ForEach(Array(pages.enumerated()), id: \.offset) { i, u in
                ZoomablePage(url: u, band: i == 0 ? band : nil, onDoubleTap: onDoubleTap)
                    .tag(i)
                    .ignoresSafeArea()
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .background(.black)
    }
}

/// One page that pinches to zoom (1×–4×).
struct ZoomablePage: UIViewRepresentable {
    let url: URL
    let band: String?
    let onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDoubleTap) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = SizedScrollView()
        sv.onResize = { [weak c = context.coordinator] in c?.layout() }
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 4
        sv.backgroundColor = .black
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        sv.delegate = context.coordinator
        sv.semanticContentAttribute = .forceLeftToRight
        let iv = context.coordinator.image
        iv.contentMode = .scaleAspectFit
        sv.addSubview(iv)
        let label = context.coordinator.band
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .headline)
        label.backgroundColor = UIColor(white: 0, alpha: 0.6)
        label.layer.cornerRadius = 16
        label.clipsToBounds = true
        sv.addSubview(label)
        let dbl = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap))
        dbl.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dbl)
        context.coordinator.sv = sv
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        let c = context.coordinator
        c.band.text = band
        c.band.isHidden = band == nil
        c.layout()
        guard c.url != url else { return }
        c.url = url
        Task { @MainActor in
            let img = await ImageLoader.shared.load(url, px: Int(UIScreen.main.bounds.height * UIScreen.main.scale * 2))
            if c.url == url { c.image.image = img; c.layout() }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let image = UIImageView()
        let band = UILabel()
        weak var sv: UIScrollView?
        var url: URL?
        let onDoubleTap: () -> Void
        init(_ d: @escaping () -> Void) { onDoubleTap = d }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }
        @objc func doubleTap() { onDoubleTap() }
        func layout() {
            guard let sv else { return }
            if sv.zoomScale == 1 { image.frame = sv.bounds }
            let top = sv.window?.safeAreaInsets.top ?? 59
            band.frame = CGRect(x: Grid.margin, y: top + Grid.touch + 16, width: max(0, sv.bounds.width - 2 * Grid.margin), height: 72)
        }
    }
}

/// A scroll view that tells when its size changed (not on every scroll, which also lays it out).
final class SizedScrollView: UIScrollView {
    var onResize: (() -> Void)?
    private var last: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != last { last = bounds.size; onResize?() }
    }
}
