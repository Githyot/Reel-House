import SwiftUI

/// The card's actions in the review (the Qt review's More menu): play the sound again, edit the note, mark, flag,
/// bury, suspend and delete.
struct ReviewMoreMenu: View {
    let card: JSON
    @Binding var editing: Bool
    @State private var confirmDelete = false
    @AppStorage("studyShowReading") private var showReading = true
    private var core: Core { Core.shared }

    var body: some View {
        Menu {
            Button { replay() } label: { Label(T("Play the sound again"), systemImage: "speaker.wave.2") }
            Button { showReading.toggle() } label: {
                Label(showReading ? T("Hide the reading") : T("Show the reading"), systemImage: "character.bubble")
            }
            Button { editing = true } label: { Label(T("Edit"), systemImage: "pencil") }
            Button { act("mark") } label: {
                Label(card["marked"].bool ? T("Unmark") : T("Mark"), systemImage: card["marked"].bool ? "star.slash" : "star")
            }
            Menu {
                ForEach([(0, T("No flag"), Color.secondary), (1, T("Red"), .red), (2, T("Orange"), .orange), (3, T("Green"), .green),
                         (4, T("Blue"), .blue), (5, T("Pink"), .pink), (6, T("Turquoise"), .teal), (7, T("Purple"), .purple)], id: \.0) { n, name, _ in
                    Button { act("flag", n) } label: {
                        if card["flag"].int == n { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: { Label(T("Flag"), systemImage: "flag") }
            Button { act("bury") } label: { Label(T("Bury"), systemImage: "moon.zzz") }
            Button { act("suspend") } label: { Label(T("Suspend"), systemImage: "pause.circle") }
            Button { act("reset") } label: { Label(T("Forget (start over)"), systemImage: "arrow.counterclockwise") }
            Button(role: .destructive) { confirmDelete = true } label: { Label(T("Delete the note"), systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(T("More"))
        .confirmationDialog(T("Delete the note?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(T("Delete"), role: .destructive) { core.cmd(["cmd": "study_delete_note", "nid": card["nid"].int]) }
        } message: { Text(T("It goes to the trash for 30 days.")) }
    }

    private func act(_ what: String, _ arg: Int = 0) {
        core.cmd(["cmd": "study_card", "what": what, "arg": arg])
    }

    private func replay() {
        let s = core.study["session"]
        let names = (s["showAnswer"].bool ? card["aSounds"] : card["qSounds"]).arr.map(\.str)
        if !names.isEmpty { core.cmd(["cmd": "study_play_sounds", "names": names, "manual": true]) }
    }
}

/// The fields of a note, to edit (review) or to fill (a new card).
struct FieldsEditor: View {
    let title: String
    let names: [String]
    let initial: [String]
    let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    Section(n) {
                        TextField(n, text: Binding(get: { i < values.count ? values[i] : "" },
                                                   set: { v in if i < values.count { values[i] = v } }), axis: .vertical)
                            .lineLimit(1...8)
                    }
                }
                if names.contains(where: { $0.lowercased().contains("text") }) {
                    Text(T("A cloze: write {{c1::word}} where the blank goes.")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Save")) { save(values); dismiss() }
                        .disabled(values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
        }
        .onAppear { values = names.indices.map { $0 < initial.count ? initial[$0] : "" } }
    }
}

/// A new card by hand: the deck, the note type, then its fields.
struct AddNoteSheet: View {
    let deck: JSON?
    /// the first fields filled in already (a card made from a highlighted passage)
    var prefill: [String] = []
    @Environment(\.dismiss) private var dismiss
    @State private var did = 0
    @State private var mid = 0
    @State private var values: [String] = []
    private var core: Core { Core.shared }

    var body: some View {
        let models = core.study["models"].arr
        let model = models.first { $0["id"].int == mid } ?? models.first ?? .null
        let names = model["fields"].arr.map(\.str)
        NavigationStack {
            Form {
                Section {
                    Picker(T("Deck"), selection: $did) {
                        ForEach(core.study["decks"].arr, id: \.self) { d in Text(d["name"].str).tag(d["id"].int) }
                    }
                    Picker(T("Note type"), selection: $mid) {
                        ForEach(models, id: \.self) { m in Text(m["name"].str).tag(m["id"].int) }
                    }
                }
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    Section(n) {
                        TextField(n, text: Binding(get: { i < values.count ? values[i] : "" },
                                                   set: { v in
                                                       while values.count <= i { values.append("") }
                                                       values[i] = v
                                                   }), axis: .vertical)
                            .lineLimit(1...8)
                    }
                }
                if model["cloze"].bool {
                    Text(T("A cloze: write {{c1::word}} where the blank goes.")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(T("Add a card"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Add")) {
                        let f = names.indices.map { $0 < values.count ? values[$0] : "" }
                        core.cmd(["cmd": "study_add_note", "did": did, "mid": model["id"].int, "fields": f]) { _ in Core.shared.refresh(["study"]) }
                        values = []
                    }
                    .disabled(values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
        }
        .onAppear {
            did = deck?["id"].int ?? core.study["decks"].arr.first?["id"].int ?? 0
            mid = models.first?["id"].int ?? 0
            if values.isEmpty && !prefill.isEmpty { values = prefill }
        }
    }
}

/// Deleted decks and notes stay 30 days here and can come back.
struct StudyTrashScreen: View {
    @State private var confirm = false
    private var core: Core { Core.shared }
    var body: some View {
        let trash = core.study["trash"].arr
        List {
            if trash.isEmpty {
                AraraEmpty(mood: "happy", title: T("The trash is empty"))
            }
            ForEach(Array(trash.enumerated()), id: \.offset) { i, t in
                VStack(alignment: .leading, spacing: 2) {
                    Text(t["label"].str).font(.body.weight(.medium)).lineLimit(2)
                    Text([T(t["kind"].str), t["deck"].str].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: Grid.touch, alignment: .leading)
                .swipeActions(edge: .leading) {
                    Button { core.cmd(["cmd": "study_trash_restore", "i": i]) } label: { Label(T("Restore"), systemImage: "arrow.uturn.backward") }.tint(.green)
                }
                .swipeActions {
                    Button(role: .destructive) { core.cmd(["cmd": "study_trash_forget", "i": i]) } label: { Label(T("Delete forever"), systemImage: "trash") }
                }
                .contextMenu {
                    Button { core.cmd(["cmd": "study_trash_restore", "i": i]) } label: { Label(T("Restore"), systemImage: "arrow.uturn.backward") }
                    Button(role: .destructive) { core.cmd(["cmd": "study_trash_forget", "i": i]) } label: { Label(T("Delete forever"), systemImage: "trash") }
                }
            }
        }
        .navigationTitle(T("Trash"))
        .toolbar {
            if !trash.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(T("Empty"), role: .destructive) { confirm = true }
                }
            }
        }
        .confirmationDialog(T("Empty the trash?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(T("Empty"), role: .destructive) { core.cmd(["cmd": "study_trash_empty"]) }
        }
    }
}

/// A card of a deck in Jlab mode (Qt's JlabCard): the sentence as word tiles with furigana where the kanji is
/// still new; tap a word to look it up; after the answer, the translation and the words looked up.
struct JlabCardView: View {
    let jlab: JSON
    let shown: Bool
    @State private var settings = false
    private var core: Core { Core.shared }
    private var reading: Bool { jlab["phase"].int >= 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // the step (listen first, then read) and the quick level of reading help, as in Qt
                HStack(spacing: 8) {
                    Text(reading ? "📖 " + T("Reading") : "🎧 " + T("Listening"))
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12).frame(minHeight: 28)
                        .background(reading ? Color.accentColor.opacity(0.3) : Color(.secondarySystemFill), in: Capsule())
                    Spacer()
                    Button { settings = true } label: { Image(systemName: "gearshape").frame(width: Grid.touch, height: Grid.touch) }
                        .accessibilityLabel(T("Jlab settings…"))
                }
                Picker(T("Reading help"), selection: Binding(get: { jlab["level"].int }, set: { v in
                    core.cmd(["cmd": "jlab_set", "key": reading ? "read" : "listen", "value": v])
                })) {
                    Text("romaji").tag(0); Text("かな").tag(1); Text("漢+か").tag(2); Text("ふり").tag(3)
                }
                .pickerStyle(.segmented)
                if jlab["showText"].isNull || jlab["showText"].bool {
                    WrapLayout(spacing: 4) {
                        ForEach(Array(jlab["tokens"].arr.enumerated()), id: \.offset) { _, t in tile(t) }
                    }
                } else {
                    Label(T("Listen, then show the answer"), systemImage: "ear").font(.title3).foregroundStyle(.secondary)
                }
                if !jlab["readOk"].isNull && !jlab["readOk"].bool && jlab["level"].int != 3 && (jlab["showText"].isNull || jlab["showText"].bool) {
                    Text(T("No reading for this sentence: look a word up to get one.")).font(.footnote).foregroundStyle(.orange)
                }
                if !shown && jlab["gapOn"].bool, let h = jlab["hint"].text, !h.isEmpty {
                    Text(T("Hint") + ": " + h).font(.subheadline).foregroundStyle(.secondary)
                }
                if let b = jlab["busy"].text, !b.isEmpty {
                    HStack(spacing: 8) { ProgressView(); Text(T("Looking up…") + " " + b).font(.footnote) }
                }
                if shown, let tr = jlab["translation"].text, !tr.isEmpty {
                    Text(tr).font(.title3).fixedSize(horizontal: false, vertical: true)
                }
                if shown {
                    let looks = jlab["looks"].arr
                    if !looks.isEmpty {
                        Text(T("Dictionary")).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(Array(looks.enumerated()), id: \.offset) { _, l in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 0) {
                                    if let r = l["ruby"].text, !r.isEmpty { Text(r).font(.caption2).foregroundStyle(.secondary) }
                                    Text(l["shown"].text ?? l["word"].str).font(.headline)
                                }
                                Text(l["meaning"].str).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                                Button { core.cmd(["cmd": "jlab_unlook", "nid": jlab["nid"].int, "word": l["word"].str]) } label: {
                                    Image(systemName: "xmark").frame(width: Grid.touch, height: Grid.touch)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(T("Remove"))
                            }
                        }
                    } else {
                        Text(T("Tap a word to look it up.")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(Grid.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $settings) { JlabSettingsSheet() }
    }

    @ViewBuilder private func tile(_ t: JSON) -> some View {
        let gap = t["gap"].bool && !shown
        let punct = t["punct"].bool
        let tip = !t["tip"].str.isEmpty
        let busy = jlab["busy"].str == t["w"].str && !t["w"].str.isEmpty
        Button { if !punct && !t["w"].str.isEmpty { core.cmd(["cmd": "jlab_lookup", "nid": jlab["nid"].int, "word": t["w"].str]) } } label: {
            VStack(spacing: 0) {
                Text(gap ? " " : t["r"].str).font(.caption2).foregroundStyle(.secondary).frame(minHeight: 14)
                Text(gap ? "＿＿" : t["t"].str)
                    .font(.system(size: 26))
                    .foregroundStyle(gap ? Color.accentColor : (tip ? Color.accentColor : Color.primary))
                    .underline(tip && !gap)
            }
            .padding(.horizontal, punct ? 0 : 4)
            .frame(minHeight: Grid.touch)
            .background(t["gap"].bool && shown ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: gap || busy ? 2 : 0))
        }
        .buttonStyle(.plain)
        .disabled(punct)
    }
}

/// Jlab settings (Qt's JlabSettings): reading help for each kind of card and the dictionary, which kana count as
/// known, how many kanji are known (no furigana on them), and after how many days a sentence retires.
struct JlabSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    private let levels = [(0, "Romaji"), (1, "Kana"), (2, "Kana + known kanji"), (3, "Kanji + furigana")]

    var body: some View {
        let j = core.study["jlab"]
        NavigationStack {
            Form {
                Section {
                    Picker(T("Reading help on listening cards"), selection: bind("listen", j["listen"].int)) { ForEach(levels, id: \.0) { Text(T($0.1)).tag($0.0) } }
                    Toggle(T("Show the sentence on listening cards"), isOn: Binding(get: { j["listenText"].isNull || j["listenText"].bool },
                                                                                     set: { core.cmd(["cmd": "jlab_set", "key": "listen_text", "value": $0]) { _ in Core.shared.refresh(["study"]) } }))
                    Picker(T("Reading help on reading cards"), selection: bind("read", j["read"].isNull ? 3 : j["read"].int)) { ForEach(levels, id: \.0) { Text(T($0.1)).tag($0.0) } }
                    Picker(T("Reading help in the dictionary"), selection: bind("dict", j["dict"].isNull ? 1 : j["dict"].int)) { ForEach(levels, id: \.0) { Text(T($0.1)).tag($0.0) } }
                }
                Section {
                    Picker(T("Kana you know"), selection: Binding(get: { j["kana"].text ?? "none" }, set: { v in
                        core.cmd(["cmd": "jlab_set", "key": "kana", "value": v]) { _ in Core.shared.refresh(["study"]) }
                    })) {
                        Text(T("None")).tag("none"); Text(T("Hiragana")).tag("hiragana"); Text(T("Hiragana and katakana")).tag("all"); Text(T("The ones learned in Learn")).tag("learned")
                    }
                    Stepper(T("Kanji you know") + ": \(j["kanji"].int)", value: Binding(get: { j["kanji"].int }, set: { v in
                        core.cmd(["cmd": "jlab_set", "key": "kanji", "value": v]) { _ in Core.shared.refresh(["study"]) }
                    }), in: 0...max(10, j["kanjiMax"].int), step: 50)
                    Stepper(T("A sentence retires after") + " \(j["retireDays"].int) " + T("days"), value: Binding(get: { max(1, j["retireDays"].int) }, set: { v in
                        core.cmd(["cmd": "jlab_set", "key": "retire_days", "value": v]) { _ in Core.shared.refresh(["study"]) }
                    }), in: 1...365)
                } footer: {
                    Text(T("Counted from JLPT N5 up to N1, fewer strokes first. Known kanji show without furigana."))
                }
            }
            .navigationTitle(T("Jlab mode"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(T("Done")) { dismiss() } } }
        }
    }

    private func bind(_ key: String, _ cur: Int) -> Binding<Int> {
        Binding(get: { cur }, set: { v in core.cmd(["cmd": "jlab_set", "key": key, "value": v]) { _ in Core.shared.refresh(["study"]) } })
    }
}
