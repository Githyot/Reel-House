import SwiftUI

/// The novel reader on the iPhone, with the same rules as the manga reader: only the text shows; two Liquid Glass
/// pills stay fixed (back at the top left, the percentage at the top right); a double tap shows the controls at the
/// bottom (previous / next chapter, letter size, page colour). The chapter's band opens the text.
struct NovelReaderScreen: View {
    @AppStorage("novelSize") private var size = 19.0
    @AppStorage("novelPaper") private var paper = "app"
    @State private var controls = false
    @State private var permille = 0
    @State private var lastSent = -1
    @State private var position = ScrollPosition(edge: .top)
    @State private var restoredFor = ""
    @State private var contentHeight: CGFloat = 0
    @State private var viewHeight: CGFloat = 0
    private var core: Core { Core.shared }
    private var r: JSON { core.manga["novels"]["reader"] }
    private var paras: [JSON] { r["paras"].arr }

    private var background: Color {
        switch paper {
        case "sepia": return Color(red: 0.984, green: 0.941, blue: 0.851)
        case "black": return .black
        default: return Color(.systemBackground)
        }
    }
    private var ink: Color {
        switch paper {
        case "sepia": return Color(red: 0.26, green: 0.2, blue: 0.13)
        case "black": return Color(white: 0.82)
        default: return .primary
        }
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            if paras.isEmpty {
                VStack(spacing: 12) {
                    if let e = r["error"].text {
                        Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.yellow)
                        Text(e).foregroundStyle(ink).multilineTextAlignment(.center)
                    } else {
                        ProgressView().controlSize(.large)
                        Text(T("Loading…")).foregroundStyle(ink.opacity(0.8))
                    }
                }
                .pageMargins()
            } else {
                text
            }
        }
        .overlay(alignment: .top) { pills }
        .overlay(alignment: .bottom) { if controls { bottomControls.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .statusBarHidden(!controls)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(paper == "black" ? .dark : (paper == "sepia" ? .light : nil))
    }

    private var text: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: size * 0.75) {
                band
                ForEach(Array(paras.enumerated()), id: \.offset) { _, p in
                    if let img = p["image"].url {
                        RemoteImage(url: img, contentMode: .fit, placeholder: .clear)
                            .aspectRatio(0.7, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                    } else if p["heading"].bool {
                        Text(p["text"].str)
                            .font(.system(size: size * 1.3, weight: .bold, design: .serif))
                            .padding(.top, size * 0.5)
                    } else {
                        Text(p["text"].str)
                            .font(.system(size: size, design: .serif))
                            .lineSpacing(size * 0.45)
                    }
                }
                .foregroundStyle(ink)
                endButtons
            }
            .textSelection(.enabled)
            .padding(.horizontal, Grid.margin + 4)
            .padding(.top, Grid.safeTop + Grid.touch + 16)
            .padding(.bottom, Grid.safeBottom + 96)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($position)
        .ignoresSafeArea()
        .onScrollGeometryChange(for: [CGFloat].self) { g in
            [g.contentOffset.y, g.contentSize.height, g.containerSize.height]
        } action: { _, v in
            contentHeight = v[1]; viewHeight = v[2]
            let span = max(1, v[1] - v[2])
            let pm = Int(min(1000, max(0, v[0] / span * 1000)))
            progressChanged(pm)
            restoreIfNeeded()
        }
        .onTapGesture(count: 2) { toggleControls() }
        .id(r["chapterId"].str)
    }

    private var band: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(T("Current") + ": " + chapterLabel)
                .font(.subheadline.weight(.semibold))
            if let t = r["title"].text { Text(t).font(.footnote).foregroundStyle(ink.opacity(0.7)) }
        }
        .foregroundStyle(ink)
        .padding(.vertical, 12).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.bottom, 8)
    }

    private var chapterLabel: String {
        let n = r["chapter"].str
        let t = r["chapterTitle"].text
        if n.isEmpty { return t ?? T("Chapter") }
        return T("Chapter") + " " + n + (t.map { " · " + $0 } ?? "")
    }

    private var endButtons: some View {
        HStack(spacing: Grid.gutter) {
            if r["hasNext"].bool {
                PrimaryButton(title: T("Next chapter"), systemImage: "forward.end.fill") {
                    core.cmd(["cmd": "novel_next", "delta": 1])
                }
            }
        }
        .padding(.top, 24)
    }

    /// The core keeps where the chapter was left as per-mille of its height; the scroll goes back there once the
    /// text has its height.
    private func restoreIfNeeded() {
        let id = r["chapterId"].str
        guard restoredFor != id, contentHeight > viewHeight, !paras.isEmpty else { return }
        restoredFor = id
        let pm = r["resume"].int
        guard pm > 0 else { return }
        position.scrollTo(y: CGFloat(pm) / 1000 * (contentHeight - viewHeight))
    }

    private func toggleControls() { withAnimation(.spring(duration: 0.3)) { controls.toggle() } }

    private func progressChanged(_ pm: Int) {
        permille = pm
        guard restoredFor == r["chapterId"].str, abs(pm - lastSent) >= 10 || (pm >= 995 && lastSent < 995) else { return }
        lastSent = pm
        core.cmd(["cmd": "novel_progress", "permille": pm])
        if pm >= 995 { core.cmd(["cmd": "novel_finished"]) }
    }

    private var pills: some View {
        HStack {
            Button { core.cmd(["cmd": "novel_close_reader"]) } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .foregroundStyle(ink)
            .glassCircle()
            .accessibilityLabel(T("Back"))
            Spacer()
            Text("\(permille / 10)%")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(ink)
                .padding(.horizontal, 16)
                .frame(minHeight: Grid.touch)
                .glassCapsule()
        }
        .pageMargins()
        .padding(.top, 4)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "textformat.size.smaller")
                Slider(value: $size, in: 14...30, step: 1)
                Image(systemName: "textformat.size.larger")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(T("Text size"))
            HStack(spacing: Grid.gutter) {
                RoundButton(systemImage: "backward.end.fill", label: T("Previous chapter")) { core.cmd(["cmd": "novel_next", "delta": -1]) }
                    .disabled(!r["hasPrev"].bool)
                Spacer()
                Menu {
                    Picker(T("Page"), selection: $paper) {
                        Label(T("Like the app"), systemImage: "circle.lefthalf.filled").tag("app")
                        Label(T("Sepia"), systemImage: "book").tag("sepia")
                        Label(T("Black"), systemImage: "moon.fill").tag("black")
                    }
                } label: {
                    Label(T("Page"), systemImage: "paintpalette").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).frame(minHeight: Grid.touch)
                }
                .glassCapsule()
                Spacer()
                RoundButton(systemImage: "forward.end.fill", label: T("Next chapter")) { core.cmd(["cmd": "novel_next", "delta": 1]) }
                    .disabled(!r["hasNext"].bool)
            }
        }
        .foregroundStyle(ink)
        .padding(16)
        .glassRect(28)
        .pageMargins()
        .padding(.bottom, 8)
    }
}
