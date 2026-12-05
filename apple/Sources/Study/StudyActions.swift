import SwiftUI

/// The card's actions in the review (the Qt review's More menu): play the sound again, edit the note, mark, flag,
/// bury, suspend and delete.
struct ReviewMoreMenu: View {
    let card: JSON
    @Binding var editing: Bool
    @State private var confirmDelete = false
    private var core: Core { Core.shared }

    var body: some View {
        Menu {
            Button { replay() } label: { Label(T("Play the sound again"), systemImage: "speaker.wave.2") }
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
