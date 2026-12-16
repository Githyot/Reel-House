import SwiftUI
import UIKit

/// The manga reader on the iPhone (HP 2026-12-03): only the pages show. Two Liquid Glass pills stay fixed: back at
/// the top left and the page number at the top right. A double tap shows the controls (previous / next chapter,
/// reading mode, the page slider) at the bottom, in the thumb zone. The first page carries a band with the chapter.
/// Pinch zooms. The long strip (webtoon) is the phone's default; pages right-to-left / left-to-right page sideways.
struct MangaReaderScreen: View {
    @AppStorage("mangaMode") private var mode = "webtoon"
    @State private var autoSpeed = 0.0
    // the colour around the pages, the space between pages of the strip and two pages side by side are the core's
    // settings (Qt's reader_bg, reader_gap, reader_spread): the backup and the computer keep them
    private var bgName: String { core.g["reader_bg"].text ?? "dark" }
    private var gap: Double { Double(core.g["reader_gap"].int) }
    /// Two pages side by side is for the phone lying down (HP 2026-12-16): standing up it stays one page at a time.
    @Environment(\.verticalSizeClass) private var vClass
    private var spread: Bool { core.g["reader_spread"].bool && mode != "webtoon" && vClass == .compact }
    /// How a page fits the screen (Qt's reader_fit): the whole page, the width (scroll down it) or the height.
    private var fit: String { core.g["reader_fit"].text ?? "screen" }
    private var bgUI: UIColor {
        switch bgName {
        case "white": return .white
        case "paper": return UIColor(red: 0.945, green: 0.933, blue: 0.91, alpha: 1)
        case "sepia": return UIColor(red: 0.965, green: 0.918, blue: 0.824, alpha: 1)
        case "gray": return UIColor(white: 0.2, alpha: 1)
        default: return .black
        }
    }
    private var bgColor: Color { Color(uiColor: bgUI) }
    /// Sharper pages with AI (Real-ESRGAN on Core ML, PageUpscaler): each page is done once and kept by the core.
    @AppStorage("mangaUpscale") private var upscale = false
    @State private var page = 0
    @State private var controls = false
    @State private var jump: Int?
    @State private var lastSent = -1
    // the text of the pages (PageText.swift): pages asked of the OCR, translation requests by page, a tapped bubble
    @State private var asked = Set<String>()
    @State private var trIds: [String: Int] = [:]
    @State private var nextId = Int.random(in: 100_000...900_000)
    @State private var sheet: BubbleSheet?
    @State private var showOriginal = false
    @State private var cheer = false
    // the chapters read before, kept above in the long strip (HP 2026-12-16: the next chapter follows at the end,
    // after a band with its number); `carry` are their pages, `breaks` the bands by place in the strip
    @State private var carry: [URL] = []
    @State private var breaks: [Int: String] = [:]
    @State private var nextAsked = ""
    /// page by page: the chapter came from the end of the one before, so it opens on a transition page
    @State private var lead: String?
    /// the strip as it will be once the next chapter comes (asked at the last page)
    @State private var pendingCarry: [URL] = []
    private var core: Core { Core.shared }
    private var r: JSON { core.manga["reader"] }
    private var source: [URL] { r["pages"].arr.compactMap { $0.url } }
    /// The pages shown: with upscaling on, the upscaled file of each page that is ready, else the page itself.
    private var pages: [URL] {
        guard upscale else { return source }
        let done = core.manga["pagetools"]["upscaled"]
        return source.map { u in done[u.absoluteString]["path"].text.map { URL(fileURLWithPath: $0) } ?? u }
    }

    private var trOn: Bool { !core.g["reader_translate"].str.isEmpty }
    private var ocrOn: Bool { core.g["reader_ocr"].bool || trOn }

    /// The translations to write over each page (none while the original is asked for, or translation is off), with
    /// the reader's own corrections on top (the bubble editor, Qt's page database: `manga.pagedb`).
    private var bubbles: [[Bubble]] {
        guard !showOriginal else { return source.map { _ in [] } }
        let fixes = core.manga["pagedb"]["pages"].arr
        return source.enumerated().map { pi, u in
            var out: [Bubble] = []
            let own = fixes.first(where: { $0["page"].int == pi + 1 })?["bubbles"].arr ?? []
            if trOn, let id = trIds[u.absoluteString], let texts = PageText.translations(id) {
                out = PageText.blocks(u).enumerated().compactMap { i, b in
                    guard i < texts.count, !texts[i].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                    if own.contains(where: { $0["ocr"].int == i && !$0["ocr"].isNull }) { return nil }
                    var t = b; t.text = texts[i]; return t
                }
            }
            for f in own where !f["deleted"].bool {
                let text = PageText.plain(f["html"].str)
                guard !text.isEmpty else { continue }
                out.append(Bubble(x: f["x"].num, y: f["y"].num, w: f["w"].num, h: f["h"].num, text: text))
            }
            return out
        }
    }

    /// The long strip: the chapters kept above, then this one.
    /// The chapters above this one. Between the moment the next chapter arrives and the change below, the pending
    /// strip already counts, so the strip never shows the new pages alone (which would lose the place).
    private var above: [URL] {
        !nextAsked.isEmpty && r["chapter"]["id"].str != nextAsked ? pendingCarry : carry
    }
    private var strip: [URL] { above + pages }
    private var stripBubbles: [[Bubble]] { above.map { _ in [] } + bubbles }
    private var stripBreaks: [Int: String] {
        var b = breaks
        if !nextAsked.isEmpty && r["chapter"]["id"].str != nextAsked { b[pendingCarry.count] = chapterName }
        return b
    }
    /// "Chapter 12 · Title", for the band between chapters
    private var chapterName: String {
        let ch = r["chapter"]
        let label = ch["label"].text ?? (T("Chapter") + " " + ch["number"].str)
        return label + (ch["title"].text.map { "\n" + $0 } ?? "")
    }

    var body: some View {
        ZStack {
            bgColor.ignoresSafeArea()
            if pages.isEmpty && !(mode == "webtoon" && !above.isEmpty) {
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
            } else if spread {
                SpreadReader(pages: pages, rtl: mode == "rtl", page: $page, bubbles: bubbles,
                             onDoubleTap: { toggleControls() }, onTap: { i, pt in tapped(i, pt) })
                    .ignoresSafeArea()
                    .onChange(of: page) { _, p in pageChanged(p) }
                    .onAppear { page = min(r["resume"].int, max(0, pages.count - 1)) }
            } else if mode == "webtoon" {
                WebtoonView(pages: strip, band: band, start: r["resume"].int, jump: $jump, bubbles: stripBubbles, breaks: stripBreaks,
                            onPage: { p in let n = above.count; if p >= n { pageChanged(p - n) } }, onDoubleTap: { toggleControls() }, onTap: { i, pt in tapped(i, pt) },
                            gap: gap, bg: bgUI, autoScroll: autoSpeed)
                    .ignoresSafeArea()
            } else {
                PagedReader(pages: pages, band: band, rtl: mode == "rtl", page: $page, bubbles: bubbles, fit: fit,
                            lead: lead, tail: r["hasNext"].bool ? T("Chapter finished!") + "\n" + chapterName : nil,
                            onDoubleTap: { toggleControls() }, onTap: { i, pt in tapped(i, pt) })
                    .ignoresSafeArea()
                    .onChange(of: page) { _, p in pageChanged(p) }
                    .onAppear { page = lead != nil ? -1 : min(r["resume"].int, max(0, pages.count - 1)) }
            }
        }
        // the pills sit under the status bar / Dynamic Island, measured from the window (HP 2026-12-16: they were over
        // the clock); the status bar stays hidden in the readers
        .overlay(alignment: .top) {
            pills.padding(.top, ReaderTop.inset).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottomTrailing) {
            // the page by page modes can't run on into the next chapter: at the last page the next one is one tap away
            if (cheer || atPagedEnd) && !controls {
                VStack(alignment: .trailing, spacing: 8) {
                    if cheer { AraraSays(mood: "cheer", moment: "chapter_done", size: 64) }
                    // "Chapter finished!": straight to the next one (Qt's end card)
                    if r["hasNext"].bool {
                        Button { core.cmd(["cmd": "manga_next", "delta": 1]) } label: {
                            Label(T("Next chapter"), systemImage: "forward.end.fill").font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).frame(minHeight: Grid.touch)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                    .padding(12)
                    .glassRect(24)
                    .frame(maxWidth: 320)
                    .pageMargins()
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) { if controls { bottomControls.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onChange(of: upscale) { _, on in if on { askUpscale(page) } }
        // a chapter that follows the one read in the strip: the pages read stay above it, a band between
        // (pictures far from the screen are let go by the strip itself, so the kept chapters cost little memory)
        .onChange(of: r["chapter"]["id"].str) { old, _ in
            lastSent = -1
            if mode == "webtoon", !nextAsked.isEmpty, nextAsked == old {
                breaks[pendingCarry.count] = chapterName
                carry = pendingCarry
            } else {
                carry = []; breaks = [:]; pendingCarry = []
            }
            let continued = !nextAsked.isEmpty && nextAsked == old
            nextAsked = ""
            lead = continued && mode != "webtoon" && !spread ? chapterName : nil
            if lead != nil {
                page = -1
                return
            }
            // another chapter always opens on its first page (HP 2026-12-16: it opened on the last one, the page of
            // the chapter left), or where it was left when it was read before
            page = min(r["resume"].int, max(0, pages.count - 1))
        }
        .onChange(of: source) { _, _ in
            if upscale { askUpscale(page) }
            asked = []; trIds = [:]
            wantText(page)
        }
        .onChange(of: core.manga["pagetools"]["text"]) { _, _ in translateRead() }
        .onChange(of: core.g["reader_translate"].str) { _, _ in trIds = [:]; wantText(page); translateRead() }
        .onChange(of: core.g["reader_ocr"].bool) { _, _ in wantText(page) }
        .onAppear { wantText(page) }
        .sheet(item: $sheet) { s in BubbleSheetView(sheet: s).glassSheet([.medium, .large]) }
    }

    /// Asks the core to read the page on screen, the one before and the next two (once each).
    private func wantText(_ p: Int) {
        guard ocrOn, !source.isEmpty else { return }
        let from = max(0, min(p, source.count - 1))
        for i in max(0, from - 1)..<min(from + 3, source.count) {
            let u = source[i]
            guard !asked.contains(u.absoluteString) else { continue }
            asked.insert(u.absoluteString)
            PageText.read(u)
        }
    }

    /// Every page read whose bubbles were not sent to the translator yet goes now.
    private func translateRead() {
        guard trOn else { return }
        let target = PageText.targetLang()
        for u in source where trIds[u.absoluteString] == nil {
            let b = PageText.blocks(u)
            guard !b.isEmpty else { continue }
            let id = nextId; nextId += 1
            trIds[u.absoluteString] = id
            core.cmd(["cmd": "translate_texts", "kind": "manga", "id": id, "texts": b.map { $0.text }, "target": target])
        }
    }

    /// A tap on a page: the bubble under the finger opens with its text and translation.
    private func tapped(_ i: Int, _ pt: CGPoint) {
        let bubble = source.indices.contains(i) ? PageText.blocks(source[i]).first(where: { $0.contains(pt) }) : nil
        // tap zones (Qt's reader_taps): a page side turns the page when no bubble is there
        if bubble == nil, mode != "webtoon", core.g["reader_taps"].isNull || core.g["reader_taps"].bool, pt.x < 0.3 || pt.x > 0.7 {
            let forward = (pt.x > 0.7) != (mode == "rtl")
            let to = max(0, min(pages.count - 1, page + (forward ? 1 : -1)))
            withAnimation(.easeOut(duration: 0.25)) { page = to }
            return
        }
        guard let b = bubble else { return }
        let id = nextId; nextId += 1
        let target = PageText.targetLang()
        core.cmd(["cmd": "translate_texts", "kind": "manga", "use": "bubbles", "id": id, "texts": [b.text],
                  "target": target.isEmpty ? core.uiLang : target])
        let blockIndex = PageText.blocks(source[i]).firstIndex(where: { $0.contains(pt) }) ?? -1
        let fixes = core.manga["pagedb"]["pages"].arr.first(where: { $0["page"].int == i + 1 })?["bubbles"].arr ?? []
        let fix = fixes.firstIndex { $0["ocr"].int == blockIndex && !$0["ocr"].isNull }
        sheet = BubbleSheet(id: id, text: b.text, page: i, ocr: blockIndex, rect: CGRect(x: b.x, y: b.y, width: b.w, height: b.h),
                            url: source[i], fix: fix, fixText: fix.map { PageText.plain(fixes[$0]["html"].str) } ?? "",
                            source: r["series"]["title"].str + " · " + (r["chapter"]["label"].text ?? ""))
    }

    /// Asks the core for the page on screen and the next three (the core skips pages done or asked already).
    private func askUpscale(_ p: Int) {
        guard upscale, !source.isEmpty else { return }
        let from = max(0, min(p, source.count - 1))
        for i in from..<min(from + 4, source.count) {
            core.cmd(["cmd": "upscale_page", "url": source[i].absoluteString])
        }
    }

    private var atPagedEnd: Bool {
        spread && !pages.isEmpty && page >= pages.count - 1 && r["hasNext"].bool
    }

    private var band: String {
        let ch = r["chapter"]
        let label = ch["label"].text ?? (T("Chapter") + " " + ch["number"].str)
        return T("Current") + ": " + label + (ch["title"].text.map { "  ·  " + $0 } ?? "") + "\n1 / \(pages.count)"
    }

    private func toggleControls() { withAnimation(.spring(duration: 0.3)) { controls.toggle() } }

    private func pageChanged(_ p: Int) {
        page = p
        // the transition pages of the page by page modes (Tachimanga-style): the one after the last page opens the
        // next chapter, which starts on its own transition page, so the swipe goes on with nothing in between
        if p < 0 { return }
        if p >= pages.count {
            let cid = r["chapter"]["id"].str
            if r["hasNext"].bool, nextAsked != cid {
                nextAsked = cid
                core.cmd(["cmd": "manga_next", "delta": 1])
            }
            return
        }
        askUpscale(p)
        wantText(p)
        guard p != lastSent else { return }
        lastSent = p
        core.cmd(["cmd": "manga_page", "page": p])
        if p == pages.count - 1 {
            core.cmd(["cmd": "manga_finished"])
            // the long strip goes on into the next chapter: it is asked now, its pages come under a band
            let cid = r["chapter"]["id"].str
            if mode == "webtoon", r["hasNext"].bool, nextAsked != cid {
                nextAsked = cid
                pendingCarry = carry + pages
                core.cmd(["cmd": "manga_next", "delta": 1])
            }
            // Arara cheers at the end of a chapter (with its study cues on, as in the computer app)
            if core.g["study_mascot_cues"].bool {
                withAnimation(.spring(duration: 0.4)) { cheer = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(5))
                    withAnimation { cheer = false }
                }
            }
        }
    }

    private var pills: some View {
        HStack {
            Button { core.cmd(["cmd": "manga_close_reader"]) { _ in Core.shared.refresh(["manga"]) } } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .foregroundStyle(.white)
            .glassCircle()
            .accessibilityLabel(T("Back"))
            Spacer()
            // translate the bubbles, always in sight (HP 2026-12-06: it only showed after a double tap)
            translateMenu
            Text("\(max(1, min(page + 1, pages.count))) / \(pages.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: Grid.touch)
                .glassCapsule()
        }
        .pageMargins()
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            if pages.count > 1 {
                Slider(value: Binding(get: { Double(page) }, set: { v in
                    let p = Int(v.rounded()); page = p; jump = p + (mode == "webtoon" ? above.count : 0)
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
                    Picker(T("Background"), selection: Binding(get: { bgName }, set: { core.set("general.reader_bg", $0) })) {
                        Text(T("Black")).tag("dark"); Text(T("Gray")).tag("gray"); Text(T("Sepia")).tag("sepia")
                        Text(T("Paper")).tag("paper"); Text(T("White")).tag("white")
                    }
                    if mode != "webtoon" {
                        Toggle(T("Two pages with the phone lying down"), isOn: Binding(get: { core.g["reader_spread"].bool }, set: { core.set("general.reader_spread", $0) }))
                        Picker(T("Fit the page"), selection: Binding(get: { fit }, set: { core.set("general.reader_fit", $0) })) {
                            Text(T("Whole page")).tag("screen"); Text(T("Width")).tag("width"); Text(T("Height")).tag("height")
                        }
                    }
                    if mode == "webtoon" {
                        Picker(T("Space between pages"), selection: Binding(get: { Int(gap) }, set: { core.set("general.reader_gap", $0) })) {
                            Text(T("None")).tag(0); Text(T("Small")).tag(8); Text(T("Large")).tag(24)
                        }
                        Picker(T("Scroll by itself"), selection: $autoSpeed) {
                            Text(T("Off")).tag(0.0); Text(T("Slow")).tag(40.0); Text(T("Medium")).tag(90.0); Text(T("Fast")).tag(160.0)
                        }
                    }
                } label: {
                    // one line, never wrapped letter by letter when the row is full (HP 2026-12-16)
                    Label(T("Reading"), systemImage: "book.pages").font(.subheadline.weight(.semibold))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 14).frame(height: Grid.touch)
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

extension MangaReaderScreen {
    /// Translate the speech bubbles: into which language (or off), show the original for a moment, read the text.
    fileprivate var translateMenu: some View {
        Menu {
            Picker(T("Translate into"), selection: Binding(get: { core.g["reader_translate"].str }, set: { core.set("general.reader_translate", $0) })) {
                Text(T("Off")).tag("")
                ForEach(PageText.targets, id: \.0) { t in Text(t.0 == "app" ? T(t.1) : t.1).tag(t.0) }
            }
            if trOn {
                Toggle(T("Show the original"), isOn: $showOriginal)
            }
            Toggle(T("Read the text as the pages appear"), isOn: Binding(get: { core.g["reader_ocr"].bool }, set: { core.set("general.reader_ocr", $0) }))
            // the text read on this page was wrong: forget it and read the page again (Qt: forget_page_text)
            if source.indices.contains(page) {
                Button {
                    let u = source[page]
                    core.cmd(["cmd": "forget_page_text", "url": u.absoluteString])
                    asked.remove(u.absoluteString); trIds[u.absoluteString] = nil
                    wantText(page)
                } label: { Label(T("Read this page again"), systemImage: "arrow.clockwise") }
            }
        } label: {
            Image(systemName: trOn ? "character.bubble.fill" : "character.bubble")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: Grid.touch, height: Grid.touch)
        }
        .foregroundStyle(trOn ? Color.yellow : Color.white)
        .glassCircle()
        .accessibilityLabel(T("Translate the speech bubbles"))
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
    var bubbles: [[Bubble]] = []
    /// bands between chapters: the place in the strip where a chapter starts, and its name
    var breaks: [Int: String] = [:]
    let onPage: (Int) -> Void
    let onDoubleTap: () -> Void
    var onTap: (Int, CGPoint) -> Void = { _, _ in }
    /// space between pages, the colour behind them, and the automatic scroll speed (points per second, 0 = off)
    var gap: CGFloat = 0
    var bg: UIColor = .black
    var autoScroll: Double = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleUIView(_ sv: UIScrollView, coordinator: Coordinator) { coordinator.setAuto(0) }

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
        let one = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        one.require(toFail: dbl)
        sv.addGestureRecognizer(one)
        context.coordinator.attach(sv)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        let gapChanged = context.coordinator.parent.gap != gap
        context.coordinator.parent = self
        sv.backgroundColor = bg
        context.coordinator.setAuto(autoScroll)
        if gapChanged { context.coordinator.layout() }
        context.coordinator.update(pages: pages, band: band, breaks: breaks)
        context.coordinator.setBubbles(bubbles)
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
        var layers: [BubbleLayer] = []
        var ratios: [CGFloat] = []
        var urls: [URL] = []
        var loading = Set<Int>()
        var current = -1
        var started = false
        private var link: CADisplayLink?
        private var speed: Double = 0
        private var last: CFTimeInterval = 0

        init(_ p: WebtoonView) { parent = p }

        /// Automatic scroll for the long strip: moves down by itself; a finger on the strip pauses it.
        func setAuto(_ s: Double) {
            guard s != speed else { return }
            speed = s
            link?.invalidate(); link = nil
            if s > 0 {
                last = 0
                let l = CADisplayLink(target: self, selector: #selector(step(_:)))
                l.add(to: .main, forMode: .common)
                link = l
            }
        }

        @objc func step(_ l: CADisplayLink) {
            guard let sv, !sv.isTracking, !sv.isDecelerating else { last = l.timestamp; return }
            let dt = last == 0 ? 0 : l.timestamp - last
            last = l.timestamp
            let maxY = max(0, sv.contentSize.height - sv.bounds.height)
            if sv.contentOffset.y < maxY {
                sv.contentOffset.y = min(maxY, sv.contentOffset.y + CGFloat(speed * dt))
            }
        }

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

        var breakLabels: [Int: UILabel] = [:]

        func update(pages: [URL], band: String, breaks: [Int: String] = [:]) {
            if breaks.isEmpty { bandLabel.text = band }
            // the bands between chapters
            for (k, l) in breakLabels where breaks[k] == nil { l.removeFromSuperview(); breakLabels[k] = nil }
            for (k, t) in breaks {
                let l = breakLabels[k] ?? {
                    let l = UILabel()
                    l.numberOfLines = 2
                    l.textAlignment = .center
                    l.textColor = .white
                    l.font = .preferredFont(forTextStyle: .headline)
                    l.backgroundColor = UIColor(white: 0.12, alpha: 1)
                    l.layer.cornerRadius = 16
                    l.clipsToBounds = true
                    content.addSubview(l)
                    breakLabels[k] = l
                    return l
                }()
                l.text = t
            }
            guard pages != urls else { layout(); return }
            // the next chapter came under the one read: add its pages, keep the place
            if !urls.isEmpty, pages.count > urls.count, Array(pages.prefix(urls.count)) == urls {
                for u in pages.dropFirst(urls.count) {
                    let v = UIImageView()
                    v.contentMode = .scaleAspectFit
                    v.backgroundColor = UIColor(white: 0.1, alpha: 1)
                    v.clipsToBounds = true
                    content.addSubview(v)
                    views.append(v)
                    let l = BubbleLayer(frame: v.bounds)
                    l.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    v.addSubview(l)
                    layers.append(l)
                    ratios.append(1.45)
                    urls.append(u)
                }
                layout()
                return
            }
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
            // the translations over each page, in the page's own coordinates (they zoom with it)
            layers = views.map { v in
                let l = BubbleLayer(frame: v.bounds)
                l.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                v.addSubview(l)
                return l
            }
            ratios = Array(repeating: 1.45, count: pages.count)
            loading.removeAll()
            started = false
            // another chapter starts at its top, not where the last one was left
            sv?.setContentOffset(.zero, animated: false)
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
                if let l = breakLabels[i] {
                    y += 24
                    l.frame = CGRect(x: Grid.margin, y: y, width: w - 2 * Grid.margin, height: 72)
                    y += 72 + 24
                }
                let h = (w * ratios[i]).rounded()
                v.frame = CGRect(x: 0, y: y, width: w, height: h)
                y += h + (i < views.count - 1 ? parent.gap : 0)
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

        func setBubbles(_ b: [[Bubble]]) {
            for (i, l) in layers.enumerated() { l.bubbles = i < b.count ? b[i] : [] }
        }

        @objc func singleTap(_ g: UITapGestureRecognizer) {
            let p = g.location(in: content)
            guard let i = views.firstIndex(where: { $0.frame.contains(p) }) else { return }
            let f = views[i].frame
            parent.onTap(i, CGPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height))
        }

        private func loadVisible() {
            guard let sv else { return }
            let z = sv.zoomScale
            let top = sv.contentOffset.y / z, bottom = (sv.contentOffset.y + sv.bounds.height) / z
            let mid = (top + bottom) / 2
            var cur = 0
            for (i, v) in views.enumerated() {
                let f = v.frame
                if f.minY <= mid { cur = i }
                // load what is on screen and two screens ahead / one behind; pages far away let their picture go
                // (the strip can hold several chapters), their height stays
                if f.maxY > top - sv.bounds.height && f.minY < bottom + 2 * sv.bounds.height { load(i) }
                else if v.image != nil, (f.maxY < top - 8 * sv.bounds.height || f.minY > bottom + 8 * sv.bounds.height) { v.image = nil }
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

// MARK: two pages side by side

/// Two pages side by side like an open book (Qt's reader_spread): the cover stays alone, then pages go in pairs.
/// Right to left puts the first page of a pair on the right.
struct SpreadReader: View {
    let pages: [URL]
    let rtl: Bool
    @Binding var page: Int
    var bubbles: [[Bubble]] = []
    let onDoubleTap: () -> Void
    var onTap: (Int, CGPoint) -> Void = { _, _ in }

    private var groups: [[Int]] {
        guard !pages.isEmpty else { return [] }
        var g: [[Int]] = [[0]]
        var i = 1
        while i < pages.count {
            g.append(i + 1 < pages.count ? [i, i + 1] : [i])
            i += 2
        }
        return g
    }

    var body: some View {
        let gs = groups
        TabView(selection: Binding(get: { gs.firstIndex(where: { $0.contains(page) }) ?? 0 },
                                   set: { k in page = gs.indices.contains(k) ? (gs[k].last ?? 0) : 0 })) {
            ForEach(gs.indices, id: \.self) { k in
                HStack(spacing: 0) {
                    ForEach(gs[k], id: \.self) { i in
                        ZoomablePage(url: pages[i], band: nil, bubbles: i < bubbles.count ? bubbles[i] : [],
                                     onDoubleTap: onDoubleTap, onTap: { pt in onTap(i, pt) })
                    }
                }
                .tag(k)
                .ignoresSafeArea()
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .background(.black)
    }
}

// MARK: pages one at a time

struct PagedReader: View {
    let pages: [URL]
    let band: String
    let rtl: Bool
    @Binding var page: Int
    var bubbles: [[Bubble]] = []
    var fit = "screen"
    /// transition pages: before the first page (the chapter came from the one before) and after the last
    var lead: String? = nil
    var tail: String? = nil
    let onDoubleTap: () -> Void
    var onTap: (Int, CGPoint) -> Void = { _, _ in }

    var body: some View {
        TabView(selection: $page) {
            if let lead { transition(lead, ahead: false).tag(-1) }
            ForEach(Array(pages.enumerated()), id: \.offset) { i, u in
                ZoomablePage(url: u, band: i == 0 ? band : nil, bubbles: i < bubbles.count ? bubbles[i] : [], fit: fit,
                             onDoubleTap: onDoubleTap, onTap: { pt in onTap(i, pt) })
                    .tag(i)
                    .ignoresSafeArea()
            }
            if let tail { transition(tail, ahead: true).tag(pages.count) }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .background(.black)
    }

    /// A page between two chapters: only the chapter's number and name, and where to swipe.
    private func transition(_ text: String, ahead: Bool) -> some View {
        VStack(spacing: 16) {
            Text(text)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
            if ahead {
                Label(T("Next chapter"), systemImage: rtl ? "arrow.left" : "arrow.right")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onDoubleTap() }
        .ignoresSafeArea()
    }
}

/// One page that pinches to zoom (1×–4×).
struct ZoomablePage: UIViewRepresentable {
    let url: URL
    let band: String?
    var bubbles: [Bubble] = []
    var fit = "screen"
    let onDoubleTap: () -> Void
    var onTap: (CGPoint) -> Void = { _ in }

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
        iv.addSubview(context.coordinator.layer)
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
        let one = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap(_:)))
        one.require(toFail: dbl)
        sv.addGestureRecognizer(one)
        context.coordinator.sv = sv
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        let c = context.coordinator
        c.band.text = band
        c.band.isHidden = band == nil
        c.onTap = onTap
        c.layer.bubbles = bubbles
        if c.fit != fit { c.fit = fit; sv.zoomScale = 1 }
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
        let layer = BubbleLayer(frame: .zero)
        var onTap: (CGPoint) -> Void = { _ in }
        weak var sv: UIScrollView?
        var url: URL?
        var fit = "screen"
        let onDoubleTap: () -> Void
        init(_ d: @escaping () -> Void) { onDoubleTap = d }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }
        @objc func doubleTap() { onDoubleTap() }
        /// Where the picture is drawn inside the image view (fitted, centred).
        private var fitted: CGRect {
            let b = image.bounds
            guard let s = image.image?.size, s.width > 0, s.height > 0, b.width > 0, b.height > 0 else { return .zero }
            let k = min(b.width / s.width, b.height / s.height)
            let w = s.width * k, h = s.height * k
            return CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
        }
        @objc func singleTap(_ g: UITapGestureRecognizer) {
            let f = fitted
            guard f.width > 0 else { return }
            let p = g.location(in: image)
            guard f.contains(p) else { return }
            onTap(CGPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height))
        }
        func layout() {
            guard let sv else { return }
            if sv.zoomScale == 1 {
                // the page fills the width (scroll down it) or the height (scroll across), else it fits whole
                let b = sv.bounds
                var f = CGRect(origin: .zero, size: b.size)
                if let s = image.image?.size, s.width > 0, s.height > 0, b.width > 0, b.height > 0 {
                    if fit == "width" { f.size.height = max(b.height, (b.width * s.height / s.width).rounded()) }
                    if fit == "height" { f.size.width = max(b.width, (b.height * s.width / s.height).rounded()) }
                }
                if image.frame.size != f.size {
                    image.frame = f
                    sv.contentSize = f.size
                    sv.contentOffset = .zero
                }
            }
            layer.frame = fitted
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

/// Where the readers' top pills go: below the status bar and the Dynamic Island of the window (none lying down).
enum ReaderTop {
    @MainActor static var inset: CGFloat {
        let w = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return max(w?.safeAreaInsets.top ?? Grid.safeTop, 12) + 4
    }
}
