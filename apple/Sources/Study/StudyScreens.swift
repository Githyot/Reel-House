import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The Study mode on the iPhone: the decks with what is due today, and the review (card, show the answer, how well
/// it was known) with the frequent buttons at the bottom, under the thumb. Anki-style collection in the core
/// (`study` state; study_open / study_show / study_answer / study_undo / study_close).
struct StudyDecksScreen: View {
    private var core: Core { Core.shared }
    @State private var newDeck = ""
    @State private var askName = false
    @State private var importing = false
    @State private var statsDeck: JSON?
    @State private var browseDeck: JSON?
    @State private var renaming: JSON?
    @State private var newName = ""
    @State private var adding = false

    var body: some View {
        NavigationStack {
            let decks = core.study["decks"].arr
            List {
                Section {
                    AraraSays(mood: decks.contains(where: { $0["new"].int + $0["learn"].int + $0["review"].int > 0 }) ? "wave" : "happy",
                              moment: "study_hello")
                }
                // writing practice: hiragana, katakana and kanji drawn stroke by stroke (WritingScreens.swift)
                Section {
                    NavigationLink { WritingScreen() } label: { Label(T("Writing"), systemImage: "pencil.and.scribble") }
                }
                let g = core.study["game"]
                if !g.isNull {
                    Section {
                        HStack(spacing: 16) {
                            Label("\(g["streak"].int)", systemImage: "flame.fill").foregroundStyle(.orange)
                            Label("\(g["xpToday"].int)/\(max(1, g["goal"].int)) XP", systemImage: "bolt.fill").foregroundStyle(.yellow)
                            Spacer()
                        }
                        .font(.headline)
                        ProgressView(value: min(1, Double(g["xpToday"].int) / Double(max(1, g["goal"].int))))
                            .tint(.yellow)
                        NavigationLink { StudyTimeScreen() } label: { Label(T("Study time"), systemImage: "clock") }
                    }
                }
                Section {
                    ForEach(decks, id: \.self) { d in
                        Button { core.cmd(["cmd": "study_open", "id": d["id"].int]) } label: { DeckRow(d: d) }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button(role: .destructive) { core.cmd(["cmd": "study_delete_deck", "id": d["id"].int]) } label: {
                                    Label(T("Delete"), systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button { statsDeck = d } label: { Label(T("Statistics"), systemImage: "chart.bar") }.tint(.indigo)
                                Button { browseDeck = d } label: { Label(T("Browse"), systemImage: "list.bullet.rectangle") }.tint(.teal)
                            }
                            .contextMenu {
                                Button { statsDeck = d } label: { Label(T("Statistics"), systemImage: "chart.bar") }
                                Button { browseDeck = d } label: { Label(T("Browse"), systemImage: "list.bullet.rectangle") }
                                Button { newName = d["name"].str; renaming = d } label: { Label(T("Rename"), systemImage: "pencil") }
                                // Jlab mode: Japanese sentences as word tiles, furigana only on kanji you do not know yet
                                let jl = core.study["jlab"]["decks"].arr.map(\.int).contains(d["id"].int)
                                Button { core.cmd(["cmd": "jlab_deck", "id": d["id"].int, "on": !jl]) } label: {
                                    Label(jl ? T("Turn Jlab mode off") : T("Jlab mode (Japanese sentences)"), systemImage: "character.ja")
                                }
                                Button(role: .destructive) { core.cmd(["cmd": "study_delete_deck", "id": d["id"].int]) } label: {
                                    Label(T("Delete"), systemImage: "trash")
                                }
                            }
                    }
                    if decks.isEmpty {
                        AraraEmpty(mood: "think", title: T("No decks yet"))
                    }
                }
            }
            .navigationTitle(T("Decks"))
            .navigationDestination(item: $statsDeck) { d in StudyStatsScreen(deck: d) }
            .navigationDestination(item: $browseDeck) { d in CardBrowserScreen(deck: d) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { AnkiWebScreen() } label: { Image(systemName: "arrow.triangle.2.circlepath.icloud") }
                        .accessibilityLabel("AnkiWeb")
                }
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { StudyTrashScreen() } label: { Image(systemName: "trash") }
                        .accessibilityLabel(T("Trash"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { adding = true } label: { Label(T("Add a card"), systemImage: "rectangle.stack.badge.plus") }
                        Button { askName = true } label: { Label(T("New deck"), systemImage: "plus") }
                        Button { importing = true } label: { Label(T("Import an Anki deck"), systemImage: "square.and.arrow.down") }
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel(T("New deck"))
                }
            }
            .alert(T("New deck"), isPresented: $askName) {
                TextField(T("Name"), text: $newDeck)
                Button(T("Create")) {
                    let n = newDeck.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { core.cmd(["cmd": "study_create_deck", "name": n]) }
                    newDeck = ""
                }
                Button(T("Cancel"), role: .cancel) { newDeck = "" }
            }
            .refreshable { core.refresh(["study"]) }
            .sheet(isPresented: $adding) { AddNoteSheet(deck: nil) }
            .alert(T("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField(T("Name"), text: $newName)
                Button(T("Save")) {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    if let d = renaming, !n.isEmpty { core.cmd(["cmd": "study_rename_deck", "id": d["id"].int, "name": n]) }
                    renaming = nil
                }
                Button(T("Cancel"), role: .cancel) { renaming = nil }
            }
            // an Anki deck (.apkg / .colpkg) from Files: copied next to the data, then read by the core
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "apkg") ?? .data,
                                                                         UTType(filenameExtension: "colpkg") ?? .data],
                          allowsMultipleSelection: false) { r in
                guard case .success(let urls) = r, let u = urls.first else { return }
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                let dir = Core.dataDir.appendingPathComponent("imports", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dst = dir.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: u, to: dst)) != nil { core.cmd(["cmd": "study_import", "path": dst.path]) }
            }
        }
    }
}

private struct DeckRow: View {
    let d: JSON
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d["short"].text ?? d["name"].str).font(.body.weight(.medium)).lineLimit(2)
                Text("\(d["total"].int) " + T("cards")).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(d["depth"].int) * 16)
            Spacer(minLength: 8)
            Count(n: d["new"].int, color: .blue)
            Count(n: d["learn"].int, color: .red)
            Count(n: d["review"].int, color: .green)
        }
        .frame(minHeight: Grid.touch)
        .contentShape(Rectangle())
    }
}

private struct Count: View {
    let n: Int
    let color: Color
    var body: some View {
        Text("\(n)").font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(n > 0 ? color : .secondary)
            .frame(minWidth: 28)
    }
}

/// The review, over everything while a deck is open.
struct StudyReviewScreen: View {
    private var core: Core { Core.shared }
    private var s: JSON { core.study["session"] }
    private var card: JSON { s["card"] }
    @State private var lastSounds = ""
    @State private var editing = false
    @AppStorage("studyShowReading") private var showReading = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if card.isNull {
                    VStack(spacing: 12) {
                        AraraEmpty(mood: "cheer", title: T("Congratulations!"), moment: "buddy_done")
                        let g = core.study["game"]
                        if g["answered"].int > 0 {
                            HStack(spacing: 16) {
                                Label("+\(g["xp"].int) XP", systemImage: "bolt.fill").foregroundStyle(.yellow)
                                Label("\(g["bestCombo"].int)", systemImage: "flame.fill").foregroundStyle(.orange)
                                Label("\(g["accuracy"].int)%", systemImage: "target").foregroundStyle(.green)
                            }
                            .font(.headline.monospacedDigit())
                        }
                        if s["buried"].int > 0 {
                            Button(T("Unbury")) { core.cmd(["cmd": "study_unbury"]) }
                        }
                    }
                    .pageMargins()
                    .frame(maxHeight: .infinity)
                } else {
                    if !card["jlab"].isNull {
                        JlabCardView(jlab: card["jlab"], shown: s["showAnswer"].bool)
                    } else {
                        CardView(html: s["showAnswer"].bool ? card["a"].str : card["q"].str)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // how the Japanese of the front is said: hiragana, katakana and romaji (HP 2026-12-25)
                        if showReading && !card["say"].arr.isEmpty {
                            ReadingStrip(items: card["say"].arr)
                                .pageMargins()
                                .padding(.bottom, Grid.unit)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { if !card.isNull { answerBar } }
            .navigationTitle(s["name"].str)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { core.cmd(["cmd": "study_close"]) } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(T("Close"))
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 10) {
                        Text("\(s["new"].int)").foregroundStyle(.blue)
                        Text("\(s["learn"].int)").foregroundStyle(.red)
                        Text("\(s["review"].int)").foregroundStyle(.green)
                        // the combo of right answers in a row (XP grows with it, as in Qt)
                        let combo = core.study["game"]["combo"].int
                        if combo >= 2 {
                            Label("\(combo)", systemImage: "flame.fill").labelStyle(.titleAndIcon).foregroundStyle(.orange)
                        }
                    }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 4) {
                        Button { core.cmd(["cmd": "study_undo"]) } label: { Image(systemName: "arrow.uturn.backward") }
                            .disabled(!s["canUndo"].bool)
                            .accessibilityLabel(T("Undo"))
                        if !card.isNull { ReviewMoreMenu(card: card, editing: $editing) }
                    }
                }
            }
            .sheet(isPresented: $editing) {
                FieldsEditor(title: T("Edit"), names: fieldNames, initial: card["fields"].arr.map(\.str)) { v in
                    core.cmd(["cmd": "study_edit_note", "nid": card["nid"].int, "fields": v])
                }
            }
            .onChange(of: soundKey) { _, _ in playSounds() }
            .onAppear { playSounds() }
        }
    }

    private var fieldNames: [String] {
        let mid = card["mid"].int
        let model: JSON? = core.study["models"].arr.first { $0["id"].int == mid }
        if let names = model?["fields"].arr, !names.isEmpty { return names.map(\.str) }
        let n = card["fields"].arr.count
        return (0..<n).map { i in T("Field") + " " + String(i + 1) }
    }

    private var soundKey: String { "\(card["id"].int)-\(s["showAnswer"].bool)" }

    /// the card's sounds play by themselves when its side shows (Anki autoplay)
    private func playSounds() {
        guard soundKey != lastSounds, !card.isNull else { return }
        lastSounds = soundKey
        let names = (s["showAnswer"].bool ? card["aSounds"] : card["qSounds"]).arr.map(\.str)
        if !names.isEmpty { core.cmd(["cmd": "study_play_sounds", "names": names]) }
    }

    private var answerBar: some View {
        Group {
            if s["showAnswer"].bool {
                HStack(spacing: Grid.gutter) {
                    ease(1, T("Again"), .red)
                    ease(2, T("Hard"), .orange)
                    ease(3, T("Good"), .green)
                    ease(4, T("Easy"), .blue)
                }
            } else {
                PrimaryButton(title: T("Show answer"), systemImage: "eye") { core.cmd(["cmd": "study_show"]) }
            }
        }
        .pageMargins()
        .padding(.vertical, 8)
    }

    private func ease(_ n: Int, _ label: String, _ color: Color) -> some View {
        Button { core.cmd(["cmd": "study_answer", "ease": n]) } label: {
            Text(label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .tint(color)
        .modifier(ProminentGlass())
    }
}

/// The reading strip under the card: each Japanese word of the front with its hiragana, katakana and romaji, so the
/// pronunciation is there without leaving the review. A lone kanji with no reading on the card shows the readings of
/// the app's kanji table, marked 訓 (kun) and 音 (on).
struct ReadingStrip: View {
    let items: [JSON]

    var body: some View {
        VStack(alignment: .leading, spacing: Grid.unit) {
            Label(T("How to say it"), systemImage: "character.bubble")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(Array(items.enumerated()), id: \.offset) { _, x in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(x["w"].str)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(x["hira"].str)
                        .font(.title3)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(x["kata"].str)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 4)
                    Text(x["roma"].str)
                        .font(.body.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    let kind = x["kind"].str
                    if kind == "kun" || kind == "on" {
                        Text(kind == "kun" ? "訓" : "音")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: Grid.cardRadius, style: .continuous))
        .accessibilityIdentifier("study-reading-strip")
    }
}

/// The card's HTML (Anki templates, pictures from the collection's media folder), in a web view that follows the
/// app's light or dark look.
struct CardView: UIViewRepresentable {
    let html: String
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear
        w.accessibilityIdentifier = "study-card-web"
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        let key = html + (scheme == .dark ? "d" : "l")
        guard context.coordinator.last != key else { return }
        context.coordinator.last = key
        let ink = scheme == .dark ? "#f2f2f7" : "#1c1c1e"
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{background:transparent;color:\(ink);font:-apple-system-body;font-size:22px;text-align:center;
        margin:0;padding:24px 16px;word-wrap:break-word}img{max-width:100%;height:auto}hr{border:0;border-top:1px solid #8884;margin:20px 0}</style>
        </head><body class="card">\(html)</body></html>
        """
        // written next to the data so the card's pictures (file paths in the media folder) can be read. A file has
        // no HTTP header to name its text's encoding: without the <meta charset> above WebKit read it as
        // Windows-1252 ("romântico" came out "romÃ¢ntico", 恋 as "æ…‹"; HP 2026-12-24)
        let data = URL(fileURLWithPath: ProcessInfo.processInfo.environment["REELHOUSE_DATA"] ?? NSTemporaryDirectory())
        let file = data.appendingPathComponent("study-card.html")
        if (try? page.write(to: file, atomically: true, encoding: .utf8)) != nil {
            w.loadFileURL(file, allowingReadAccessTo: data)
        } else {
            w.load(Data(page.utf8), mimeType: "text/html", characterEncodingName: "utf-8", baseURL: data)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var last = "" }
}
