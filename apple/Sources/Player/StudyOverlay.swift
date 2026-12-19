import SwiftUI

// Study while watching (src/studyplay.rs), over the video of the player, as the computer app's StudyQuiz.qml:
// - the question shown on the paused video (`player.studyQuiz`): choose the meaning (translate / word), put the heard
//   words in order (build), type what was heard (type), or one of the user's flashcards (card);
// - the notice before a part without subtitles (`player.studyNotice`) and Arara's cue over the video
//   (`player.studyCue`: shh while study mode hides a part the user already knows, a peek at a mixed word), so the
//   missing subtitles read as study and not as a bug (HP, 2026-10-16);
// - the word card of a subtitle word that is in a deck (`player.flash`);
// - the words Arara swapped into the subtitles this episode (`player.studySwaps`), which can become flashcards.
// The player is always dark.

private let good = Color(red: 0.345, green: 0.8, blue: 0.008)
private let bad = Color(red: 1, green: 0.294, blue: 0.294)

/// The picture of Arara in one mood (the drawings of qt/mascot, kept as vectors in the asset catalog).
struct Arara: View {
    var mood: String
    var size: CGFloat
    private static let moods: Set<String> = ["idle", "happy", "sad", "think", "shh", "peek", "pull", "push", "cheer", "surprised", "tired", "wave", "sleep", "fly"]
    var body: some View {
        Image("arara-" + (Arara.moods.contains(mood) ? mood : "idle"))
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel("Arara")
    }
}

/// The question on the paused video.
struct StudyQuizCard: View {
    let quiz: JSON
    @State private var picked = -1
    @State private var built: [Int] = []
    @State private var typed = ""
    @State private var revealed = false
    @State private var useBank = false
    @FocusState private var typing: Bool
    private var core: Core { Core.shared }

    private var challenge: String { quiz["challenge"].str }
    private var result: JSON { quiz["result"] }
    private var answered: Bool { !result.isNull }
    private var bank: [String] { quiz["bank"].arr.map { $0.str } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text(question).font(.title3.weight(.bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            if !quiz["text"].str.isEmpty && challenge != "card" { line }
            switch challenge {
            case "translate", "word": options
            case "build": wordBank
            case "type": if useBank { wordBank } else { typeField }
            case "card": flashcard
            default: EmptyView()
            }
            if answered { sheet } else { buttons }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(white: 0.11).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .overlay(alignment: .topLeading) {
            if quiz["mascot"].bool {
                Arara(mood: answered ? (result["correct"].bool ? "happy" : "sad") : "pull", size: 64)
                    .offset(x: -20, y: -46)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: quiz["id"].num) { _, _ in reset() }
        .onAppear { reset() }
        .accessibilityIdentifier("study-quiz")
    }

    private func reset() {
        picked = -1; built = []; typed = ""; revealed = false; useBank = false
        typing = challenge == "type"
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: challenge == "type" || challenge == "build" ? "ear" : (challenge == "card" ? "rectangle.on.rectangle" : "character.bubble"))
            Text(kindTitle.uppercased()).font(.caption.weight(.bold))
            Spacer(minLength: 8)
            if challenge != "card" && quiz["kind"].str != "credits" {
                Button { core.cmd(["cmd": "study_quiz_replay", "id": quiz["id"].int]) { _ in Core.shared.refresh(["player"]) } } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 15, weight: .semibold)).frame(width: Grid.touch, height: Grid.touch)
                }
                .disabled(quiz["replaying"].bool)
                .accessibilityLabel(T("Hear the line again"))
            }
        }
        .foregroundStyle(Color.accentColor)
    }

    private var kindTitle: String {
        switch quiz["kind"].str {
        case "listen": return T("Listening practice")
        case "credits":
            let steps = quiz["steps"].int
            return T("Arara's quiz") + (steps > 1 ? "  ·  \(quiz["step"].int)/\(steps)" : "")
        default: return T("Study while watching")
        }
    }

    private var question: String {
        switch challenge {
        case "translate": return T("What does this line mean?")
        case "word": return quiz["kind"].str == "credits" ? T("I swapped a word in this line. What is its right translation?") : T("What does this word mean?")
        case "build": return T("Put the words of the line you heard in order")
        case "type": return T("Type what you heard")
        case "card": return T("Do you remember this card?")
        default: return ""
        }
    }

    /// The line, the asked word in the accent colour.
    private var line: some View {
        let t = quiz["text"].str, w = quiz["word"].str
        var a = AttributedString(t)
        if challenge == "word", !w.isEmpty, let r = a.range(of: w) {
            a[r].foregroundColor = .accentColor
            a[r].font = .title3.weight(.bold)
        }
        return Text(a).font(.title3).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
    }

    private var options: some View {
        VStack(spacing: 8) {
            ForEach(Array(quiz["options"].arr.enumerated()), id: \.offset) { i, o in
                let isRight = answered && quiz["answerIdx"].int == i
                let wrongPick = answered && picked == i && !isRight
                let tint: Color = isRight ? good : (wrongPick ? bad : (picked == i ? .accentColor : .white.opacity(0.25)))
                Button { if !answered { picked = i } } label: {
                    Text(o.str).font(.body).foregroundStyle(.white).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: Grid.touch, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(isRight || wrongPick || picked == i ? 0.22 : 0)))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var wordBank: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowRow(items: built.enumerated().map { ($0.offset, bank.indices.contains($0.element) ? bank[$0.element] : "") }) { k in
                if !answered, built.indices.contains(k) { built.remove(at: k) }
            }
            .frame(maxWidth: .infinity, minHeight: Grid.touch, alignment: .leading)
            Divider().overlay(.white.opacity(0.25))
            FlowRow(items: bank.enumerated().map { ($0.offset, $0.element) }, dimmed: Set(built)) { i in
                if !answered, !built.contains(i) { built.append(i) }
            }
            if challenge == "type" && !answered { bankToggle }
        }
    }

    private var typeField: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(T("Type what you heard"), text: $typed)
                .font(.title3).foregroundStyle(.white)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($typing)
                .padding(.horizontal, 12).frame(minHeight: Grid.touch)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(typing ? Color.accentColor : .white.opacity(0.25), lineWidth: typing ? 2 : 1))
                .disabled(answered)
                .submitLabel(.done)
                .onSubmit(check)
            if !answered { bankToggle }
        }
    }

    private var bankToggle: some View {
        Button(useBank ? T("Use the keyboard") : T("Use the word bank")) { useBank.toggle(); built = [] }
            .font(.footnote.weight(.semibold)).frame(minHeight: Grid.touch)
    }

    private var flashcard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let d = quiz["cardDeck"].text { Text(d).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
            Text(quiz["cardFront"].str).font(.title2).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            if revealed || answered {
                Divider().overlay(.white.opacity(0.25))
                Text(quiz["cardBack"].str).font(.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                if let t = quiz["translation"].text { Text(t).font(.footnote).italic().foregroundStyle(.white.opacity(0.7)) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
    }

    private var canCheck: Bool {
        if answered { return false }
        switch challenge {
        case "translate", "word": return picked >= 0
        case "build": return !built.isEmpty
        case "type": return useBank ? !built.isEmpty : !typed.trimmingCharacters(in: .whitespaces).isEmpty
        default: return false
        }
    }

    private func builtText() -> String {
        built.compactMap { bank.indices.contains($0) ? bank[$0] : nil }.joined(separator: quiz["joiner"].str)
    }

    private func check() {
        guard canCheck else { return }
        let a: String
        switch challenge {
        case "translate", "word": a = String(picked)
        case "build": a = builtText()
        default: a = useBank ? builtText() : typed
        }
        answer(a)
    }

    private func answer(_ a: String) {
        typing = false
        core.cmd(["cmd": "study_quiz_answer", "id": quiz["id"].int, "answer": a]) { _ in Core.shared.refresh(["player"]) }
    }

    private func next() {
        typing = false
        core.cmd(["cmd": "study_quiz_skip", "id": quiz["id"].int]) { _ in Core.shared.refresh(["player"]) }
    }

    private var buttons: some View {
        HStack(spacing: Grid.gutter) {
            Button(T("Skip"), action: next).buttonStyle(.bordered).tint(.white).frame(minHeight: Grid.touch)
            Spacer(minLength: 0)
            if challenge == "card" {
                if revealed {
                    Button { answer("wrong") } label: { Label(T("I forgot"), systemImage: "xmark") }.buttonStyle(.bordered).tint(.white)
                    Button { answer("right") } label: { Label(T("I knew it"), systemImage: "checkmark") }.buttonStyle(.borderedProminent)
                } else {
                    Button(T("Show answer")) { revealed = true }.buttonStyle(.borderedProminent)
                }
            } else {
                Button(T("Check"), action: check).buttonStyle(.borderedProminent).disabled(!canCheck)
            }
        }
        .controlSize(.large)
    }

    /// Green when right, red when wrong; the parts missing from the answer underlined in red.
    private var sheet: some View {
        let ok = result["correct"].bool
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: ok ? "checkmark" : "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Circle().fill(ok ? good : bad))
                Text(ok ? T("Nicely done!") : T("Correct answer:")).font(.headline)
                    .foregroundStyle(ok ? Color(red: 0.65, green: 0.94, blue: 0.42) : Color(red: 1, green: 0.7, blue: 0.7))
            }
            if !result["expected"].str.isEmpty && challenge != "card" {
                Text(expected).font(.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            let ln = quiz["line"].str
            if !ln.isEmpty && ln != result["expected"].str && challenge != "translate" {
                Text(ln).font(.subheadline).foregroundStyle(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            }
            if let t = quiz["translation"].text, challenge != "translate" && challenge != "card" {
                Text(t).font(.subheadline).italic().foregroundStyle(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(T("Continue"), action: next).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill((ok ? good : bad).opacity(0.2)))
        .overlay(alignment: .top) { Rectangle().fill(ok ? good : bad).frame(height: 2).padding(.horizontal, 12) }
    }

    private var expected: AttributedString {
        let d = result["diff"].arr
        if d.isEmpty { return AttributedString(result["expected"].str) }
        var out = AttributedString()
        for p in d {
            var s = AttributedString(p["t"].str)
            if !p["ok"].bool {
                s.foregroundColor = Color(red: 1, green: 0.54, blue: 0.54)
                s.underlineStyle = .single
            }
            out += s
        }
        return out
    }
}

/// The notice before a part without subtitles, at the top of the video.
struct StudyNotice: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "captions.bubble").foregroundStyle(Color.accentColor)
            Text(T(text)).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
        }
        .padding(.horizontal, 16).frame(minHeight: 40)
        .glassCapsule()
        .accessibilityIdentifier("study-notice")
    }
}

/// Arara over the video for a moment: shh while a part the user already knows plays without subtitles, a peek at a
/// word it mixed into the subtitle. Shown for the cue's time each time the cue number changes.
struct AraraCue: View {
    let cue: JSON
    @State private var shownN = 0
    @State private var visible = false
    var body: some View {
        Group {
            if visible {
                HStack(spacing: 8) {
                    Arara(mood: cue["cue"].str, size: 72)
                    if cue["cue"].str == "shh" {
                        Text(T("Studying: subtitles hidden for what you already know"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassCapsule()
                            .frame(maxWidth: 220, alignment: .leading)
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .accessibilityIdentifier("arara-cue")
            }
        }
        .allowsHitTesting(false)
        .onChange(of: cue["n"].int, initial: true) { _, n in
            guard n > 0, n != shownN else { return }
            shownN = n
            withAnimation(.spring(duration: 0.4)) { visible = true }
            let ms = max(1200, cue["ms"].int)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(ms))
                if shownN == n { withAnimation(.easeOut(duration: 0.3)) { visible = false } }
            }
        }
    }
}

/// A word of the subtitle that is in a Study deck: a small card for a few seconds.
struct FlashWord: View {
    let f: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(f["term"].str).font(.title2.weight(.bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            if let r = f["reading"].text { Text(r).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            if let m = f["meaning"].text { Text(m).font(.subheadline).foregroundStyle(.white).lineLimit(3) }
        }
        .padding(14)
        .frame(width: 220, alignment: .leading)
        .glassRect(18)
        .allowsHitTesting(false)
        .accessibilityIdentifier("flash-word")
    }
}

/// The words Arara swapped into the subtitles this episode, which can become flashcards.
struct StudySwapsSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(core.playerSlow["studySwaps"].arr.enumerated()), id: \.offset) { _, w in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(w["word"].str).font(.headline)
                            if let r = w["reading"].text { Text(r).font(.subheadline).foregroundStyle(.secondary) }
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            Text(w["original"].str)
                            if let b = w["base"].text { Text("(\(b))").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        if let p = w["plain"].text { Text(p).font(.footnote).italic().foregroundStyle(.secondary) }
                    }
                    .frame(minHeight: Grid.touch, alignment: .leading)
                }
            }
            .navigationTitle(T("Words Arara swapped"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Close")) { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    core.cmd(["cmd": "study_swaps_cards"]); dismiss()
                } label: {
                    Label(T("Make flashcards"), systemImage: "rectangle.stack.badge.plus").frame(maxWidth: .infinity, minHeight: Grid.touch)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .pageMargins().padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// The study marks under the seek bar: a dot for a question about a line, a band for a part without subtitles.
struct StudyMarks: View {
    let marks: [JSON]
    let dur: Double
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                let band = m["kind"].str == "listen"
                let x = CGFloat(m["t"].num / dur) * w
                if band {
                    Capsule().fill(Color.accentColor.opacity(0.5))
                        .frame(width: max(4, CGFloat((m["end"].num - m["t"].num) / dur) * w), height: 8)
                        .position(x: x + max(4, CGFloat((m["end"].num - m["t"].num) / dur) * w) / 2, y: h / 2)
                        .opacity(m["done"].bool ? 0.45 : 1)
                } else {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                        .position(x: x, y: h / 2)
                        .opacity(m["done"].bool ? 0.45 : 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Karaoke of the song subtitles: on or off, the version to use, search again.
struct KaraokeMenu: View {
    private var core: Core { Core.shared }
    var body: some View {
        let k = core.playerSlow["karaoke"]
        Menu {
            Toggle(T("Karaoke"), isOn: Binding(get: { k["on"].bool }, set: { on in
                core.cmd(["cmd": "karaoke_on", "on": on]) { _ in Core.shared.refresh(["player"]) }
            }))
            if k["on"].bool {
                Section(T("Version")) {
                    Button { core.cmd(["cmd": "karaoke_choose", "index": -1]) } label: {
                        if k["forced"].isNull { Label(T("Automatic (best match)"), systemImage: "checkmark") } else { Text(T("Automatic (best match)")) }
                    }
                    ForEach(Array(k["variants"].arr.enumerated()), id: \.offset) { i, v in
                        Button { core.cmd(["cmd": "karaoke_choose", "index": i]) } label: {
                            if !k["forced"].isNull && k["forced"].int == i { Label(v.str, systemImage: "checkmark") } else { Text(v.str) }
                        }
                    }
                }
                Toggle(T("At the top of the screen"), isOn: Binding(get: { k["top"].bool }, set: { core.set("general.karaoke_top", $0) }))
                // the karaoke studio (Qt): this song's own delay, then the look of every karaoke
                if !k["songKey"].str.isEmpty {
                    Section(T("This song") + String(format: ": %+.1f s", k["songDelay"].num)) {
                        Button(T("Earlier") + " (−0.1 s)") { core.cmd(["cmd": "karaoke_set_song_delay", "key": k["songKey"].str, "value": k["songDelay"].num - 0.1]) }
                        Button(T("Later") + " (+0.1 s)") { core.cmd(["cmd": "karaoke_set_song_delay", "key": k["songKey"].str, "value": k["songDelay"].num + 0.1]) }
                        Button(T("Reset")) { core.cmd(["cmd": "karaoke_set_song_delay", "key": k["songKey"].str, "value": 0]) }
                    }
                }
                Menu {
                    Section(T("Every song") + String(format: ": %+.1f s", k["delay"].num)) {
                        Button(T("Earlier") + " (−0.1 s)") { core.set("general.karaoke_delay", k["delay"].num - 0.1) }
                        Button(T("Later") + " (+0.1 s)") { core.set("general.karaoke_delay", k["delay"].num + 0.1) }
                    }
                    Picker(T("Size"), selection: Binding(get: { k["size"].int == 0 ? 100 : k["size"].int }, set: { core.set("general.karaoke_size", $0) })) {
                        ForEach([70, 85, 100, 120, 150], id: \.self) { v in Text("\(v)%").tag(v) }
                    }
                    Picker(T("Colour of the sung words"), selection: Binding(get: { k["color"].str }, set: { core.set("general.karaoke_color", $0) })) {
                        Text(T("Like the song")).tag("")
                        Text(T("Yellow")).tag("#ffd400"); Text(T("Cyan")).tag("#00d8ff")
                        Text(T("Pink")).tag("#ff5fa2"); Text(T("Green")).tag("#58cc02"); Text(T("White")).tag("#ffffff")
                    }
                    Picker(T("Outline"), selection: Binding(get: { k["outline"].int }, set: { core.set("general.karaoke_outline", $0) })) {
                        Text(T("Like the song")).tag(-1); Text(T("None")).tag(0); Text(T("Thin")).tag(2); Text(T("Thick")).tag(4)
                    }
                } label: { Label(T("Karaoke studio"), systemImage: "slider.horizontal.3") }
                Button(T("Search karaoke again")) { core.cmd(["cmd": "karaoke_retry"]) }
            }
            if let st = k["status"].text { Section { Text(T(st)); if let d = k["detail"].text { Text(d) } } }
        } label: {
            Label(T("Karaoke"), systemImage: "music.mic")
        }
    }
}
