import SwiftUI
import UIKit

/// The novel reader on the iPhone, with the same rules as the manga reader: only the text shows; two Liquid Glass
/// pills stay fixed (back at the top left, the percentage at the top right); a double tap shows the controls at the
/// bottom (previous / next chapter, letter size, page colour). The chapter's band opens the text.
struct NovelReaderScreen: View {
    // the look of the text lives in the core's settings (Qt's text_* keys), so the backup and the computer share it
    private var size: Double { core.g["novel_size"].int == 0 ? 19 : Double(core.g["novel_size"].int) }
    private var paper: String {
        let b = core.g["text_bg"].str
        return ["white", "sepia", "gray", "dark", "black"].contains(b) ? b : "app"
    }
    private var fontName: String { core.g["text_font"].str }
    private var line: Double { core.g["text_line"].int == 0 ? 1.7 : Double(core.g["text_line"].int) / 100 }
    private var bold: Bool { core.g["text_bold"].bool }
    private var paraGap: Double { core.g["text_para_gap"].isNull ? 14 : Double(core.g["text_para_gap"].int) }
    private var indent: Double { Double(core.g["text_indent"].int) }
    private var letter: Double { Double(core.g["text_letter"].int) / 20 }
    private var justify: Bool { core.g["text_align"].str == "justify" }
    private var headScale: Double { core.g["text_head_size"].int == 0 ? 1.35 : Double(core.g["text_head_size"].int) / 100 }
    private var headCenter: Bool { core.g["text_head_center"].bool }
    private var nightLight: Double { min(0.6, Double(core.g["red_light"].int) / 100 * 0.6) }
    @AppStorage("novelMargin") private var margin = 4.0
    @State private var looking = false
    @State private var controls = false
    /// What the pill shows, in whole percent: the screen is drawn again only when it changes (HP 2026-12-16: the
    /// per-mille changed on every frame of a scroll and the whole chapter was laid out again each time)
    @State private var percent = 0
    /// Scroll numbers that must not redraw the screen (a reference, not state)
    @State private var geo = ReaderGeo()
    /// The paragraph held: its actions (copy, select, highlight, card)
    @State private var held: Int?
    @State private var position = ScrollPosition(edge: .top)
    @State private var restoredFor = ""
    // the chapter translated into another language (Qt's novel_translate), the original a tap away
    @State private var trId = 0
    @State private var trKey = ""
    @State private var showOriginal: Set<Int> = []
    @State private var nextTrId = 200000
    /// When the chapter's translation was asked (the status says how long it has been going)
    @State private var trStart: Date?
    @State private var quizClosed: Set<Int> = []
    @State private var editing = false
    @State private var draft = ""
    @State private var marks: [JSON] = []
    @State private var selecting: SelectedPara?
    @State private var cardText: [String]?
    /// Chapters read before, kept above in the same scroll (HP 2026-12-16: at the end of a chapter the next one
    /// follows under a band with its number). Plain lines, drawn lazily, no gestures: they cost little.
    @State private var carry: [CarryLine] = []
    @State private var pendingCarry: [CarryLine] = []
    @State private var nextAsked = ""
    @State private var streamRoot = ""
    private var continuing: Bool { !nextAsked.isEmpty && r["chapterId"].str != nextAsked }
    private var above: [CarryLine] { continuing ? pendingCarry : carry }
    private var core: Core { Core.shared }
    private var r: JSON { core.manga["novels"]["reader"] }
    private var paras: [JSON] { r["paras"].arr }
    private var trTarget: String {
        let t = core.g["novel_translate"].str
        return t == "app" ? core.uiLang : t
    }
    private var studyOn: Bool { core.g["study_in_player"].bool }
    private var trTexts: [String]? { trId > 0 ? PageText.translations(trId) : nil }
    private var trError: String { trId > 0 ? core.manga["pagetools"]["translations"][String(trId)]["error"].str : "" }

    /// The chapter's translation as [done, total] paragraphs, while it goes on.
    private var trProgress: (Int, Int)? {
        let pg = core.manga["pagetools"]["trProgress"][String(trId)].arr
        return pg.count == 2 ? (pg[0].int, pg[1].int) : nil
    }
    private var trBusy: Bool { trId > 0 && trTexts == nil && trError.isEmpty }
    private var trChat: Bool { core.manga["pagetools"]["chat"]["text"].bool || core.settings["chatTranslate"]["text"].bool }
    private var trPercent: Int {
        if trTexts != nil { return 100 }
        guard let pg = trProgress, pg.1 > 0 else { return 0 }
        return min(99, pg.0 * 100 / pg.1)
    }
    /// One line for the translate menu: how far the translation is, through which translator, and since when
    /// (HP 2026-12-25: tapping the button must say the percentage and whether it is moving or stuck).
    private var trStatus: String {
        let via = core.manga["pagetools"]["trNames"]["text"].str
        let viaPart = via.isEmpty ? "" : " · " + T(via)
        if trTarget.isEmpty { return T("Translation is off.") }
        if !trError.isEmpty { return T("Translation failed") + ": " + T(trError) }
        if let t = trTexts {
            let same = zip(t, paras).filter { !$0.0.isEmpty && $0.0 == $0.1["text"].str }.count
            let note = same > 0 && same == t.filter({ !$0.isEmpty }).count ? " · " + T("the translator gave back the original text") : ""
            return T("Translated") + ": 100%" + viaPart + note
        }
        guard trId > 0 else { return T("Not started yet.") }
        let mins = trStart.map { Int(Date().timeIntervalSince($0) / 60) } ?? 0
        let since = " · " + T("%1 min").replacingOccurrences(of: "%1", with: String(mins))
        if trChat { return T("Waiting for Claude in the chat…") + since }
        let (d, total) = trProgress ?? (0, paras.count)
        return T("Translating") + ": \(trPercent)% (\(d)/\(total))" + viaPart + since
    }

    /// Asks the chapter again (after an error, or "now" past Claude in the chat).
    private func retryTranslation(now: Bool) {
        guard !trTarget.isEmpty, !paras.isEmpty else { return }
        nextTrId += 1
        trId = nextTrId
        trStart = Date()
        core.cmd(["cmd": "translate_texts", "kind": "novel", "use": now ? "now:readers_text" : "readers_text", "id": trId, "source": "auto", "target": trTarget,
                  "texts": paras.map { $0["image"].isNull ? $0["text"].str : "" }])
    }

    private func askTranslation() {
        let key = r["title"].str + "|\(paras.count)|" + (paras.first?["text"].str.prefix(40).description ?? "") + "|" + trTarget
        guard !trTarget.isEmpty, !paras.isEmpty, trKey != key else { if trTarget.isEmpty { trId = 0; trKey = "" }; return }
        trKey = key
        nextTrId += 1
        trId = nextTrId
        trStart = Date()
        showOriginal = []
        core.cmd(["cmd": "translate_texts", "kind": "novel", "id": trId, "source": "auto", "target": trTarget,
                  "texts": paras.map { $0["image"].isNull ? $0["text"].str : "" }])
    }

    /// The page colours of the computer app's text reader (text_bg): app, white, sepia, gray, dark, black.
    private var background: Color {
        switch paper {
        case "white": return .white
        case "sepia": return Color(red: 0.965, green: 0.918, blue: 0.824)
        case "black": return .black
        case "dark": return Color(red: 0.11, green: 0.12, blue: 0.15)
        case "gray": return Color(red: 0.28, green: 0.29, blue: 0.31)
        default: return Color(.systemBackground)
        }
    }
    private var ink: Color {
        if let c = Color(hex: core.g["text_fg"].str) { return c }
        switch paper {
        case "white": return Color(white: 0.13)
        case "sepia": return Color(red: 0.31, green: 0.235, blue: 0.165)
        case "black": return Color(white: 0.82)
        case "dark": return Color(red: 0.93, green: 0.78, blue: 0.55)
        case "gray": return Color(white: 0.9)
        default: return .primary
        }
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            if paras.isEmpty && above.isEmpty {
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
        // the pills sit under the status bar / Dynamic Island, measured from the window (HP 2026-12-16: they were over
        // the clock); the status bar stays hidden in the readers
        .overlay(alignment: .top) {
            pills.padding(.top, ReaderTop.inset).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) { if controls { bottomControls.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // the night light (Qt's red_light): warm orange over the text, taps go through
        .overlay { Color(red: 1, green: 0.416, blue: 0).opacity(nightLight).ignoresSafeArea().allowsHitTesting(false) }
        .preferredColorScheme(["black", "dark", "gray"].contains(paper) ? .dark : (["sepia", "white"].contains(paper) ? .light : nil))
        .sheet(isPresented: $looking) { TextLookSheet().glassSheet([.medium, .large]) }
        .onAppear { askTranslation() }
        .task { await loadMarks() }
        .confirmationDialog(T("Paragraph"), isPresented: Binding(get: { held != nil }, set: { if !$0 { held = nil } }), titleVisibility: .hidden) {
            if let i = held, paras.indices.contains(i) {
                let p = paras[i]
                let tr = trTexts.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                let shown = tr != nil && !showOriginal.contains(i) ? tr! : p["text"].str
                let mark = marks.first { $0["chapterId"].str == r["chapterId"].str && $0["place"].int == i }
                Button(T("Copy")) { UIPasteboard.general.string = shown }
                Button(T("Select text…")) { selecting = SelectedPara(index: i, text: p["text"].str, translation: tr) }
                if let mark {
                    Button(T("Remove the highlight"), role: .destructive) { unmark(mark) }
                } else {
                    Button(T("Highlight")) { highlight(i, p["text"].str) }
                }
                Button(T("Make a card")) { cardText = [p["text"].str, tr ?? ""] }
            }
        }
        .sheet(item: $selecting) { sel in
            SelectTextSheet(para: sel) { part in highlight(sel.index, part) } card: { part in
                selecting = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { cardText = [part, ""] }
            }
            .glassSheet([.medium, .large])
        }
        .sheet(isPresented: Binding(get: { cardText != nil }, set: { if !$0 { cardText = nil } })) {
            AddNoteSheet(deck: nil, prefill: cardText ?? [])
        }
        // editing the chapter's text (Qt: Edit chapter); saved over the original, which can come back
        .sheet(isPresented: $editing) {
            NavigationStack {
                TextEditor(text: $draft)
                    .font(.body)
                    .padding(.horizontal, Grid.margin)
                    .navigationTitle(T("Edit this chapter"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(T("Save")) { core.cmd(["cmd": "novel_save_edit", "text": draft]); editing = false }
                        }
                    }
            }
        }
        .onChange(of: r["title"].str + "|\(paras.count)") { _, _ in askTranslation() }
        .onChange(of: r["chapterId"].str) { old, new in
            showOriginal = []; quizClosed = []
            geo.lastSent = 0
            if !nextAsked.isEmpty, nextAsked == old {
                // the chapter that follows came under the one read: the place stays, nothing to bring back
                carry = pendingCarry
                restoredFor = new
            } else {
                carry = []; pendingCarry = []
            }
            nextAsked = ""
        }
        .onChange(of: trTarget) { _, _ in askTranslation() }
    }

    private var design: Font.Design {
        switch fontName {
        case "Inter", "Cantarell", "Roboto": return .default
        case "JetBrains Mono": return .monospaced
        default: return .serif
        }
    }

    private var text: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: paraGap) {
                // the chapters read before, then a band with this chapter's number
                ForEach(above) { c in carryView(c) }
                band
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { y in
                        geo.carryTop = above.isEmpty ? 0 : max(0, y + geo.offset)
                    }
                if trId > 0 && trTexts == nil {
                    if trError.isEmpty {
                        HStack(spacing: 8) { ProgressView(); Text(core.settings["chatTranslate"]["text"].bool ? T("Waiting for Claude in the chat…") : T("Translating the chapter…")).font(.footnote) }
                    } else {
                        Text(trError).font(.footnote).foregroundStyle(.red)
                    }
                }
                // worked out once per drawing, not once per paragraph
                let chapterId = r["chapterId"].str
                let markAt = Dictionary(marks.filter { $0["chapterId"].str == chapterId }.map { ($0["place"].int, $0) }, uniquingKeysWith: { a, _ in a })
                let (sz, ln, bd, lt, ind, ds) = (size, line, bold, letter, indent, design)
                let trs = trTexts
                ForEach(Array(paras.enumerated()), id: \.offset) { i, p in
                    Group {
                    if let img = p["image"].url {
                        RemoteImage(url: img, contentMode: .fit, placeholder: .clear)
                            .aspectRatio(0.7, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                    } else if p["heading"].bool {
                        Text(p["text"].str)
                            .font(.system(size: size * headScale, weight: .bold, design: design))
                            .multilineTextAlignment(headCenter ? .center : .leading)
                            .frame(maxWidth: .infinity, alignment: headCenter ? .center : .leading)
                            .padding(.top, size * 0.5)
                    } else {
                        let tr = trs.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                        let shown = tr != nil && !showOriginal.contains(i) ? tr! : p["text"].str
                        Text(shown)
                            .font(.system(size: sz, weight: bd ? .semibold : .regular, design: ds))
                            .tracking(lt)
                            .lineSpacing(sz * max(0, ln - 1.2))
                            .padding(.leading, ind / 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(tr != nil && showOriginal.contains(i) ? 0.75 : 1)
                            // a highlighted passage (HP 2026-12-06) keeps its colour
                            .background(markAt[i] != nil ? Color.yellow.opacity(0.32) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            // gestures that never hold the scroll (a context menu's lift of a long paragraph made the
                            // scroll stop and jump back): a tap shows the original of a translated paragraph, a hold
                            // opens its actions
                            .simultaneousGesture(TapGesture().onEnded {
                                if tr != nil { if showOriginal.contains(i) { showOriginal.remove(i) } else { showOriginal.insert(i) } }
                            })
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 8).onEnded { _ in
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                held = i
                            })
                    }
                    }
                    .id(i)
                    // study while reading (Preferences > Study): a quiz card after a sentence made only of known words
                    if studyOn && core.g["study_quiz_cards"].bool, !quizClosed.contains(i),
                       let q = r["study"]["quiz"].arr.first(where: { $0["para"].int == i }) {
                        ReaderQuizCard(text: q["text"].str, lang: r["study"]["lang"].str, ink: ink) { quizClosed.insert(i) }
                    }
                }
                .foregroundStyle(ink)
                endButtons
            }
            .padding(.horizontal, Grid.margin + margin)
            .padding(.top, Grid.safeTop + Grid.touch + 16)
            .padding(.bottom, Grid.safeBottom + 96)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($position)
        .ignoresSafeArea()
        .onScrollGeometryChange(for: [CGFloat].self) { g in
            [g.contentOffset.y, g.contentSize.height, g.containerSize.height]
        } action: { _, v in
            geo.contentHeight = v[1]; geo.viewHeight = v[2]; geo.offset = v[0]
            // the progress of this chapter only: the chapters kept above don't count
            let top = above.isEmpty ? 0 : geo.carryTop
            let span = max(1, v[1] - v[2] - top)
            let pm = Int(min(1000, max(0, (v[0] - top) / span * 1000)))
            progressChanged(pm)
            restoreIfNeeded(proxy)
        }
        .onTapGesture(count: 2) { toggleControls() }
        }
        // a new scroll for another chapter, the same one while the chapters run on
        .id(above.isEmpty ? r["chapterId"].str : streamRoot)
    }

    @ViewBuilder private func carryView(_ c: CarryLine) -> some View {
        switch c.kind {
        case .band:
            bandView(c.text, c.sub)
        case .heading:
            Text(c.text)
                .font(.system(size: size * headScale, weight: .bold, design: design))
                .multilineTextAlignment(headCenter ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: headCenter ? .center : .leading)
                .padding(.top, size * 0.5)
                .foregroundStyle(ink)
        case .image:
            RemoteImage(url: URL(string: c.text), contentMode: .fit, placeholder: .clear)
                .aspectRatio(0.7, contentMode: .fit)
                .frame(maxWidth: .infinity)
        case .para:
            Text(c.text)
                .font(.system(size: size, weight: bold ? .semibold : .regular, design: design))
                .tracking(letter)
                .lineSpacing(size * max(0, line - 1.2))
                .padding(.leading, indent / 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(ink)
        }
    }

    /// At the end of a chapter the next one is asked; what was read stays above it, as it was shown.
    private func continueToNext() {
        let id = r["chapterId"].str
        guard r["hasNext"].bool, nextAsked != id, !paras.isEmpty else { return }
        var kept = carry
        // the band of the chapter read (the first one's band was the screen's own)
        kept.append(CarryLine(kind: .band, text: chapterLabel, sub: r["title"].text))
        let trs = trTexts
        for (i, p) in paras.enumerated() {
            if let img = p["image"].url { kept.append(CarryLine(kind: .image, text: img.absoluteString)) }
            else if p["heading"].bool { kept.append(CarryLine(kind: .heading, text: p["text"].str)) }
            else {
                let tr = trs.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                kept.append(CarryLine(kind: .para, text: tr != nil && !showOriginal.contains(i) ? tr! : p["text"].str))
            }
        }
        if carry.isEmpty { streamRoot = id }
        pendingCarry = kept
        nextAsked = id
        core.cmd(["cmd": "novel_next", "delta": 1])
    }

    private var band: some View { bandView(T("Current") + ": " + chapterLabel, r["title"].text) }

    /// The band that opens a chapter: the same for the one being read and for those kept above it, so keeping one
    /// above moves nothing.
    private func bandView(_ head: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(head)
                .font(.subheadline.weight(.semibold))
            if let t = sub { Text(t).font(.footnote).foregroundStyle(ink.opacity(0.7)) }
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
                    continueToNext()
                }
            }
        }
        .padding(.top, 24)
    }

    /// The core keeps where the chapter was left as per-mille of its height; the scroll goes back there once the
    /// text has its height.
    private func restoreIfNeeded(_ proxy: ScrollViewProxy) {
        let id = r["chapterId"].str
        guard restoredFor != id, geo.contentHeight > geo.viewHeight, !paras.isEmpty else { return }
        restoredFor = id
        // a highlight opened from Library ⋯ > Highlights: straight to its paragraph
        if AutoRead.place >= 0 {
            let i = AutoRead.place
            AutoRead.place = -1
            proxy.scrollTo(i, anchor: .top)
            return
        }
        let pm = r["resume"].int
        guard pm > 0 else { return }
        position.scrollTo(y: CGFloat(pm) / 1000 * (geo.contentHeight - geo.viewHeight))
    }

    private func loadMarks() async { marks = await core.state("marks").arr }

    private func highlight(_ i: Int, _ text: String) {
        let view = core.manga["novels"]["view"]["series"]
        let label = r["chapterTitle"].text ?? (T("Chapter") + " " + r["chapter"].str)
        core.cmd(["cmd": "marks_add", "kind": "novel",
                  "series": ["id": r["seriesId"].str, "title": r["title"].str, "cover": view["id"].str == r["seriesId"].str ? view["cover"].str : ""],
                  "chapterId": r["chapterId"].str, "chapterLabel": label, "place": i, "text": text]) { _ in Task { await loadMarks() } }
    }

    private func unmark(_ m: JSON) {
        core.cmd(["cmd": "marks_remove", "id": m["id"].str]) { _ in Task { await loadMarks() } }
    }

    private func toggleControls() { withAnimation(.spring(duration: 0.3)) { controls.toggle() } }

    private func progressChanged(_ pm: Int) {
        if pm / 10 != percent { percent = pm / 10 }
        guard restoredFor == r["chapterId"].str, abs(pm - geo.lastSent) >= 10 || (pm >= 995 && geo.lastSent < 995) else { return }
        geo.lastSent = pm
        core.cmd(["cmd": "novel_progress", "permille": pm])
        if pm >= 995 {
            core.cmd(["cmd": "novel_finished"])
            continueToNext()
        }
    }

    private var pills: some View {
        HStack {
            Button { core.cmd(["cmd": "novel_close_reader"]) { _ in Core.shared.refresh(["manga"]) } } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .foregroundStyle(ink)
            .glassCircle()
            .accessibilityLabel(T("Back"))
            Spacer()
            // translate the chapter, always in sight (HP 2026-12-06: "não consigo ver")
            Menu {
                // how the translation is going: percentage, translator, minutes, and what to do when it is stuck
                if !trTarget.isEmpty {
                    Section(trStatus) {
                        if trBusy && trChat {
                            Button { retryTranslation(now: true) } label: { Label(T("Translate now"), systemImage: "bolt") }
                        }
                        if !trError.isEmpty || trBusy {
                            Button { retryTranslation(now: false) } label: { Label(T("Try again"), systemImage: "arrow.clockwise") }
                        }
                    }
                }
                Picker(T("Translate the chapter into"), selection: Binding(get: { core.g["novel_translate"].str }, set: { core.set("general.novel_translate", $0) })) {
                    Text(T("Off")).tag("")
                    ForEach(PageText.targets, id: \.0) { code, name in Text(T(name)).tag(code) }
                }
            } label: {
                // while it translates, the percentage stays in sight under the icon
                VStack(spacing: 0) {
                    Image(systemName: trError.isEmpty ? "translate" : "exclamationmark.triangle").font(.system(size: trBusy ? 14 : 17, weight: .semibold))
                    if trBusy {
                        Text(trChat ? "…" : "\(trPercent)%").font(.system(size: 10, weight: .semibold).monospacedDigit())
                    }
                }
                .frame(width: Grid.touch, height: Grid.touch)
            }
            .accessibilityIdentifier("novel-translate")
            .foregroundStyle(trTarget.isEmpty ? ink : Color.accentColor)
            .glassCircle()
            .accessibilityLabel(T("Translate the chapter"))
            Text("\(percent)%")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(ink)
                .padding(.horizontal, 16)
                .frame(minHeight: Grid.touch)
                .glassCapsule()
        }
        .pageMargins()
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "textformat.size.smaller")
                Slider(value: Binding(get: { size }, set: { core.set("general.novel_size", Int($0)) }), in: 14...30, step: 1)
                Image(systemName: "textformat.size.larger")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(T("Text size"))
            HStack(spacing: Grid.gutter) {
                RoundButton(systemImage: "backward.end.fill", label: T("Previous chapter")) { core.cmd(["cmd": "novel_next", "delta": -1]) }
                    .disabled(!r["hasPrev"].bool)
                Spacer()
                Menu {
                    Button { looking = true } label: { Label(T("Text look…"), systemImage: "textformat") }
                    Picker(T("Margins"), selection: $margin) {
                        Text(T("Narrow")).tag(0.0)
                        Text(T("Normal")).tag(4.0)
                        Text(T("Wide")).tag(20.0)
                    }
                    Section {
                        Button { draft = r["markup"].str; editing = true } label: { Label(T("Edit this chapter"), systemImage: "pencil") }
                        if r["edited"].bool {
                            Button { core.cmd(["cmd": "novel_reset_edit"]) } label: { Label(T("Back to the original text"), systemImage: "arrow.uturn.backward") }
                        }
                    }
                    Picker(T("Translate the chapter into"), selection: Binding(get: { core.g["novel_translate"].str }, set: { core.set("general.novel_translate", $0) })) {
                        Text(T("Off")).tag("")
                        ForEach(PageText.targets, id: \.0) { code, name in Text(T(name)).tag(code) }
                    }
                } label: {
                    Label(T("Page"), systemImage: "paintpalette").font(.subheadline.weight(.semibold))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 14).frame(height: Grid.touch)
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

/// "Every word here is one you know. Do you understand it?" (Qt's ReaderQuizCard): the answer goes to the
/// knowledge the study features use; the meaning can be shown first.
private struct ReaderQuizCard: View {
    let text: String
    let lang: String
    let ink: Color
    let close: () -> Void
    @State private var trId = 0
    @State private var answered = false
    private var core: Core { Core.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Arara(mood: answered ? "happy" : "think", size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("Quiz")).font(.subheadline.weight(.bold))
                    Text(T("Every word here is one you know. Do you understand it?")).font(.footnote).opacity(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark").frame(width: Grid.touch, height: Grid.touch) }
                    .accessibilityLabel(T("Close"))
            }
            Text(text).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if trId > 0 {
                let t = core.manga["pagetools"]["translations"][String(trId)]
                Text(t["texts"].arr.first?.str ?? (t["error"].text ?? T("Translating…"))).font(.footnote).opacity(0.8)
            }
            if answered {
                Text(T("Saved to your knowledge.")).font(.footnote).opacity(0.7)
            } else {
                HStack(spacing: Grid.gutter) {
                    if trId == 0 {
                        Button(T("Show the meaning")) {
                            trId = Int.random(in: 300000...900000)
                            core.cmd(["cmd": "translate_texts", "kind": "novel", "id": trId, "source": "auto", "target": core.uiLang, "texts": [text]])
                        }
                        .frame(minHeight: Grid.touch)
                    }
                    Button(T("I understood")) { answer(true) }.buttonStyle(.borderedProminent).frame(minHeight: Grid.touch)
                    Button(T("Not yet")) { answer(false) }.frame(minHeight: Grid.touch)
                }
                .font(.footnote.weight(.semibold))
            }
        }
        .foregroundStyle(ink)
        .padding(14)
        .background(ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
        .buttonStyle(.borderless)
    }

    private func answer(_ ok: Bool) {
        core.cmd(["cmd": "reader_study_answer", "text": text, "lang": lang, "correct": ok])
        answered = true
        Task { try? await Task.sleep(for: .seconds(2.5)); close() }
    }
}

struct SelectedPara: Identifiable {
    let index: Int
    let text: String
    let translation: String?
    var id: Int { index }
}

/// Part of a paragraph chosen with Apple's own selection (handles, Copy, Look Up, Share), then highlighted or made
/// into a card (HP 2026-12-06: select, copy and paste, mark the interesting parts).
struct SelectTextSheet: View {
    let para: SelectedPara
    let highlight: (String) -> Void
    let card: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                SelectableText(text: para.text, picked: $picked)
                if let t = para.translation, !t.isEmpty {
                    Text(t).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).pageMargins()
                }
            }
            .navigationTitle(T("Select text…"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Close")) { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button { UIPasteboard.general.string = picked.isEmpty ? para.text : picked } label: { Label(T("Copy"), systemImage: "doc.on.doc") }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { highlight(picked.isEmpty ? para.text : picked); dismiss() } label: { Label(T("Highlight the selection"), systemImage: "highlighter") }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { card(picked.isEmpty ? para.text : picked) } label: { Label(T("Make a card"), systemImage: "rectangle.stack.badge.plus") }
                }
            }
        }
    }
}

/// A read-only UITextView: SwiftUI's Text copies only whole texts; this one selects any part.
struct SelectableText: UIViewRepresentable {
    let text: String
    @Binding var picked: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.font = .preferredFont(forTextStyle: .title3)
        v.adjustsFontForContentSizeCategory = true
        v.backgroundColor = .clear
        v.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        v.delegate = context.coordinator
        v.text = text
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) { if v.text != text { v.text = text } }
    func makeCoordinator() -> Coordinator { Coordinator(picked: $picked) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var picked: Binding<String>
        init(picked: Binding<String>) { self.picked = picked }
        func textViewDidChangeSelection(_ v: UITextView) {
            let r = v.selectedRange
            picked.wrappedValue = r.length > 0 ? (v.text as NSString).substring(with: r) : ""
        }
    }
}

/// The look of the text (Qt's "Themes & Settings" of the Text reader), saved in the core's settings so the backup
/// and the computer keep it: page colour, font, size, spacing, alignment, indent, titles and the night light.
struct TextLookSheet: View {
    private var core: Core { Core.shared }
    private func int(_ k: String, _ d: Int) -> Int { core.g[k].isNull ? d : core.g[k].int }
    private func slider(_ title: String, _ key: String, _ d: Int, _ range: ClosedRange<Double>, _ step: Double, _ unit: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title); Spacer(); Text("\(int(key, d))\(unit)").foregroundStyle(.secondary).monospacedDigit() }
            Slider(value: Binding(get: { Double(int(key, d)) }, set: { core.set("general." + key, Int($0.rounded())) }), in: range, step: step)
        }
        .frame(minHeight: Grid.touch)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section(T("Page")) {
                    Picker(T("Page colour"), selection: Binding(get: { core.g["text_bg"].str.isEmpty ? "app" : core.g["text_bg"].str }, set: {
                        core.set("general.text_bg", $0); core.set("general.text_theme", "")
                    })) {
                        Text(T("Like the app")).tag("app"); Text(T("White")).tag("white"); Text(T("Sepia")).tag("sepia")
                        Text(T("Gray")).tag("gray"); Text(T("Dark")).tag("dark"); Text(T("Black")).tag("black")
                    }
                    Picker(T("Text colour"), selection: Binding(get: { core.g["text_fg"].str }, set: { core.set("general.text_fg", $0) })) {
                        Text(T("Automatic")).tag(""); Text(T("Black")).tag("#1c1c1c"); Text(T("Brown")).tag("#3b2f1e")
                        Text(T("Gray")).tag("#8a8a8a"); Text(T("Light gray")).tag("#d8d8dc"); Text(T("White")).tag("#ffffff")
                    }
                    slider(T("Night light"), "red_light", 0, 0...100, 1, "%")
                }
                Section(T("Letters")) {
                    Picker(T("Font"), selection: Binding(get: { core.g["text_font"].str }, set: { core.set("general.text_font", $0) })) {
                        Text(T("Serif")).tag(""); Text("Literata").tag("Literata"); Text("Inter").tag("Inter"); Text("JetBrains Mono").tag("JetBrains Mono")
                    }
                    slider(T("Text size"), "novel_size", 19, 12...32, 1)
                    Toggle(T("Bold"), isOn: Binding(get: { core.g["text_bold"].bool }, set: { core.set("general.text_bold", $0) }))
                    Toggle(T("Justify"), isOn: Binding(get: { core.g["text_align"].str == "justify" }, set: { core.set("general.text_align", $0 ? "justify" : "start") }))
                }
                Section(T("Spacing")) {
                    slider(T("Line spacing"), "text_line", 170, 120...250, 5, "%")
                    slider(T("Character spacing"), "text_letter", 0, 0...50, 1)
                    slider(T("Space between paragraphs"), "text_para_gap", 14, 0...48, 1, " pt")
                    slider(T("Indent"), "text_indent", 0, 0...120, 2, " pt")
                }
                Section(T("Titles")) {
                    slider(T("Title size"), "text_head_size", 135, 100...220, 5, "%")
                    Toggle(T("Centre the titles"), isOn: Binding(get: { core.g["text_head_center"].bool }, set: { core.set("general.text_head_center", $0) }))
                }
                Section {
                    Button(T("Back to the default look")) {
                        let defaults: [(String, Any)] = [("text_font", ""), ("text_bold", false), ("text_align", "start"), ("text_line", 170), ("text_letter", 0),
                                       ("text_para_gap", 14), ("text_indent", 0), ("text_head_size", 135), ("text_head_center", false),
                                       ("text_bg", "app"), ("text_fg", ""), ("red_light", 0)]
                        for (k, v) in defaults { core.set("general." + k, v) }
                    }
                }
            }
            .navigationTitle(T("Text look"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Numbers of the reader's scroll kept outside SwiftUI's state, so changing them does not draw the screen again.
final class ReaderGeo {
    var contentHeight: CGFloat = 0
    var viewHeight: CGFloat = 0
    var lastSent = -1
    var offset: CGFloat = 0
    /// where this chapter starts when chapters read before are kept above it
    var carryTop: CGFloat = 0
}

/// A line of a chapter kept above the one being read.
struct CarryLine: Identifiable {
    enum Kind { case band, heading, para, image }
    let id = UUID()
    let kind: Kind
    let text: String
    var sub: String? = nil
}
