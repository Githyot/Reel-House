import SwiftUI
import UIKit

/// The novel reader on the iPhone, with the same rules as the manga reader: only the text shows; two Liquid Glass
/// pills stay fixed (back at the top left, the percentage at the top right); a double tap shows the controls at the
/// bottom (previous / next chapter, letter size, page colour). The chapter's band opens the text.
struct NovelReaderScreen: View {
    @AppStorage("novelSize") private var size = 19.0
    @AppStorage("novelPaper") private var paper = "app"
    @AppStorage("novelFont") private var fontName = "serif"
    @AppStorage("novelLine") private var line = 1.45
    @AppStorage("novelMargin") private var margin = 4.0
    @AppStorage("novelBold") private var bold = false
    @State private var controls = false
    @State private var permille = 0
    @State private var lastSent = -1
    @State private var position = ScrollPosition(edge: .top)
    @State private var restoredFor = ""
    @State private var contentHeight: CGFloat = 0
    @State private var viewHeight: CGFloat = 0
    // the chapter translated into another language (Qt's novel_translate), the original a tap away
    @State private var trId = 0
    @State private var trKey = ""
    @State private var showOriginal: Set<Int> = []
    @State private var nextTrId = 200000
    @State private var quizClosed: Set<Int> = []
    @State private var editing = false
    @State private var draft = ""
    @State private var marks: [JSON] = []
    @State private var selecting: SelectedPara?
    @State private var cardText: [String]?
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

    private func askTranslation() {
        let key = r["title"].str + "|\(paras.count)|" + (paras.first?["text"].str.prefix(40).description ?? "") + "|" + trTarget
        guard !trTarget.isEmpty, !paras.isEmpty, trKey != key else { if trTarget.isEmpty { trId = 0; trKey = "" }; return }
        trKey = key
        nextTrId += 1
        trId = nextTrId
        showOriginal = []
        core.cmd(["cmd": "translate_texts", "kind": "novel", "id": trId, "source": "auto", "target": trTarget,
                  "texts": paras.map { $0["image"].isNull ? $0["text"].str : "" }])
    }

    private var background: Color {
        switch paper {
        case "sepia": return Color(red: 0.984, green: 0.941, blue: 0.851)
        case "black": return .black
        case "night": return Color(red: 0.11, green: 0.12, blue: 0.15)
        case "green": return Color(red: 0.85, green: 0.93, blue: 0.85)
        case "gray": return Color(red: 0.28, green: 0.29, blue: 0.31)
        default: return Color(.systemBackground)
        }
    }
    private var ink: Color {
        switch paper {
        case "sepia": return Color(red: 0.26, green: 0.2, blue: 0.13)
        case "black": return Color(white: 0.82)
        case "night": return Color(red: 0.93, green: 0.78, blue: 0.55)
        case "green": return Color(red: 0.12, green: 0.24, blue: 0.12)
        case "gray": return Color(white: 0.9)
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
        .preferredColorScheme(["black", "night", "gray"].contains(paper) ? .dark : (["sepia", "green"].contains(paper) ? .light : nil))
        .onAppear { askTranslation() }
        .task { await loadMarks() }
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
        .onChange(of: trTarget) { _, _ in askTranslation() }
    }

    private var design: Font.Design {
        switch fontName {
        case "sans": return .default
        case "rounded": return .rounded
        case "mono": return .monospaced
        default: return .serif
        }
    }

    private var text: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: size * 0.75) {
                band
                if trId > 0 && trTexts == nil {
                    if trError.isEmpty {
                        HStack(spacing: 8) { ProgressView(); Text(T("Translating the chapter…")).font(.footnote) }
                    } else {
                        Text(trError).font(.footnote).foregroundStyle(.red)
                    }
                }
                ForEach(Array(paras.enumerated()), id: \.offset) { i, p in
                    Group {
                    if let img = p["image"].url {
                        RemoteImage(url: img, contentMode: .fit, placeholder: .clear)
                            .aspectRatio(0.7, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                    } else if p["heading"].bool {
                        Text(p["text"].str)
                            .font(.system(size: size * 1.3, weight: .bold, design: design))
                            .padding(.top, size * 0.5)
                    } else {
                        let tr = trTexts.flatMap { i < $0.count && !$0[i].isEmpty ? $0[i] : nil }
                        let shown = tr != nil && !showOriginal.contains(i) ? tr! : p["text"].str
                        let mark = marks.first { $0["chapterId"].str == r["chapterId"].str && $0["place"].int == i }
                        Text(shown)
                            .font(.system(size: size, weight: bold ? .semibold : .regular, design: design))
                            .lineSpacing(size * max(0, line - 1))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(tr != nil && showOriginal.contains(i) ? 0.75 : 1)
                            // a highlighted passage (HP 2026-12-06) keeps its colour
                            .background(mark != nil ? Color.yellow.opacity(0.32) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            .onTapGesture { if tr != nil { if showOriginal.contains(i) { showOriginal.remove(i) } else { showOriginal.insert(i) } } }
                            // hold a paragraph: copy, select part of it, highlight, make a card
                            .contextMenu {
                                Button { UIPasteboard.general.string = shown } label: { Label(T("Copy"), systemImage: "doc.on.doc") }
                                Button { selecting = SelectedPara(index: i, text: p["text"].str, translation: tr) } label: { Label(T("Select text…"), systemImage: "selection.pin.in.out") }
                                if let mark {
                                    Button(role: .destructive) { unmark(mark) } label: { Label(T("Remove the highlight"), systemImage: "highlighter") }
                                } else {
                                    Button { highlight(i, p["text"].str) } label: { Label(T("Highlight"), systemImage: "highlighter") }
                                }
                                Button { cardText = [p["text"].str, tr ?? ""] } label: { Label(T("Make a card"), systemImage: "rectangle.stack.badge.plus") }
                            }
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
            .scrollTargetLayout()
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
        // a highlight opened from Library ⋯ > Highlights: straight to its paragraph
        if AutoRead.place >= 0 {
            let i = AutoRead.place
            AutoRead.place = -1
            position.scrollTo(id: i, anchor: .top)
            return
        }
        let pm = r["resume"].int
        guard pm > 0 else { return }
        position.scrollTo(y: CGFloat(pm) / 1000 * (contentHeight - viewHeight))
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
        permille = pm
        guard restoredFor == r["chapterId"].str, abs(pm - lastSent) >= 10 || (pm >= 995 && lastSent < 995) else { return }
        lastSent = pm
        core.cmd(["cmd": "novel_progress", "permille": pm])
        if pm >= 995 { core.cmd(["cmd": "novel_finished"]) }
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
                Picker(T("Translate the chapter into"), selection: Binding(get: { core.g["novel_translate"].str }, set: { core.set("general.novel_translate", $0) })) {
                    Text(T("Off")).tag("")
                    ForEach(PageText.targets, id: \.0) { code, name in Text(T(name)).tag(code) }
                }
            } label: {
                Image(systemName: "translate").font(.system(size: 17, weight: .semibold))
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .foregroundStyle(trTarget.isEmpty ? ink : Color.accentColor)
            .glassCircle()
            .accessibilityLabel(T("Translate the chapter"))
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
                        Label(T("Green"), systemImage: "leaf").tag("green")
                        Label(T("Gray"), systemImage: "cloud").tag("gray")
                        Label(T("Night"), systemImage: "moon.stars").tag("night")
                        Label(T("Black"), systemImage: "moon.fill").tag("black")
                    }
                    Picker(T("Font"), selection: $fontName) {
                        Text(T("Serif")).tag("serif")
                        Text(T("Sans serif")).tag("sans")
                        Text(T("Rounded")).tag("rounded")
                        Text(T("Monospaced")).tag("mono")
                    }
                    Picker(T("Line spacing"), selection: $line) {
                        Text(T("Tight")).tag(1.2)
                        Text(T("Normal")).tag(1.45)
                        Text(T("Wide")).tag(1.8)
                        Text(T("Very wide")).tag(2.2)
                    }
                    Picker(T("Margins"), selection: $margin) {
                        Text(T("Narrow")).tag(0.0)
                        Text(T("Normal")).tag(4.0)
                        Text(T("Wide")).tag(20.0)
                    }
                    Toggle(T("Bold"), isOn: $bold)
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
