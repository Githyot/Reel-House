import SwiftUI

/// One lesson, over everything: the challenge, Check at the bottom (thumb zone), then the verdict and Continue.
struct LessonScreen: View {
    private var core: Core { Core.shared }
    private var s: JSON { core.learn["session"] }
    private var ch: JSON { s["challenge"] }
    private var kind: String { ch["kind"].str }
    private var status: String { s["status"].str }
    private var answered: Bool { status == "right" || status == "wrong" }

    @State private var key = ""
    @State private var picked = -1
    @State private var chosen: [Int] = []
    @State private var typed = ""
    @State private var leftSel = -1
    @State private var rightSel = -1
    @State private var matchedL: [Int] = []
    @State private var matchedR: [Int] = []
    @State private var missed: [String] = []
    @State private var askQuit = false
    @State private var strokes: [[CGPoint]] = []

    private var chKey: String { "\(s["started"].int):\(s["pos"].int):\(kind):\(ch["prompt"].str)\(ch["audio"].str)" }
    private var choice: Bool { ["select", "assist", "fill", "kana_romaji", "romaji_kana", "kana_listen"].contains(kind) }
    private var useBank: Bool { kind == "arrange" || (kind == "listen" && !ch["bank"].arr.isEmpty) }

    var body: some View {
        VStack(spacing: 0) {
            top
            if status == "done" { result }
            else if status == "no_hearts" { noHearts }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        prompt
                        challenge
                    }
                    .pageMargins()
                    .padding(.vertical, 16)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { bottom }
        .onChange(of: chKey) { _, _ in reset() }
        .onAppear { reset() }
        .confirmationDialog(T("Quit the lesson?"), isPresented: $askQuit, titleVisibility: .visible) {
            Button(T("Quit"), role: .destructive) { core.cmd(["cmd": "learn_quit"]) }
            Button(T("Keep learning"), role: .cancel) {}
        }
    }

    private func reset() {
        guard chKey != key else { return }
        key = chKey
        picked = -1; chosen = []; typed = ""; strokes = []; leftSel = -1; rightSel = -1; matchedL = []; matchedR = []; missed = []
        if !ch["audio"].str.isEmpty && (["listen", "assist", "kana_listen"].contains(kind) || ch["new_word"].bool) { play(false) }
    }

    private func play(_ slow: Bool) { core.cmd(["cmd": "learn_play", "url": ch["audio"].str, "slow": slow]) }

    // MARK: parts

    private var top: some View {
        HStack(spacing: 12) {
            Button { if status == "done" { core.cmd(["cmd": "learn_continue"]) } else { askQuit = true } } label: {
                Image(systemName: "xmark").font(.headline).frame(width: Grid.touch, height: Grid.touch)
            }
            .accessibilityLabel(T("Close"))
            ProgressView(value: s["progress"].num, total: 1).tint(.green)
            Label(core.learn["unlimited"].bool ? "∞" : "\(s["hearts"].int)", systemImage: "heart.fill")
                .foregroundStyle(.red).font(.subheadline.weight(.bold).monospacedDigit())
        }
        .pageMargins()
        .padding(.vertical, 4)
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            if ch["new_word"].bool { Label(kind.hasPrefix("kana") ? T("New character") : T("New word"), systemImage: "sparkles").font(.caption.weight(.bold)).foregroundStyle(.purple) }
            if let help = ch["help"].text { Text(T(help)).font(.headline) }
            // centred on the sound buttons, so a single character lines up with them
            HStack(alignment: .center, spacing: 12) {
                if !ch["audio"].str.isEmpty {
                    Button { play(false) } label: { Image(systemName: "speaker.wave.2.fill").frame(width: Grid.touch, height: Grid.touch) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                        .accessibilityLabel(T("Listen"))
                    Button { play(true) } label: { Image(systemName: "tortoise.fill").frame(width: Grid.touch, height: Grid.touch) }
                        .buttonStyle(.bordered).buttonBorderShape(.circle)
                        .accessibilityLabel(T("Slowly"))
                }
                if kind != "listen" && kind != "kana_listen" && kind != "kana_trace" {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ch["prompt"].str).font(kind.hasPrefix("kana") ? .system(size: 40, weight: .semibold) : .title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        if let r = ch["reading"].text { Text(r).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var challenge: some View {
        if kind == "match" { match }
        else if choice { options }
        else if useBank { bank }
        else if kind == "listen" {
            TextField(T("Type what you hear"), text: $typed, axis: .vertical)
                .textFieldStyle(.roundedBorder).disabled(answered)
        } else if kind == "kana_trace" {
            // the real stroke check of the writing practice (copy level), so the lesson and Learn > Characters agree;
            // a character without stroke data keeps the free tracing
            LessonTrace(glyph: ch["prompt"].str, strokes: $strokes).disabled(answered)
        }
    }

    private var options: some View {
        let opts = ch["options"].arr.map(\.str)
        let reads = ch["option_readings"].arr.map(\.str)
        return VStack(spacing: 10) {
            ForEach(opts.indices, id: \.self) { i in
                Button { if !answered { picked = i } } label: {
                    VStack(spacing: 2) {
                        Text(opts[i]).font(.body.weight(.semibold))
                        if i < reads.count, !reads[i].isEmpty { Text(reads[i]).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(picked == i ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(picked == i ? Color.accentColor : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var bank: some View {
        let words = ch["bank"].arr.map(\.str)
        return VStack(alignment: .leading, spacing: 16) {
            // the answer being built: tap a word to give it back
            FlowRow(items: chosen.enumerated().map { ($0.offset, words[$0.element]) }) { pos in
                if !answered { chosen.remove(at: pos) }
            }
            .frame(minHeight: 56, alignment: .topLeading)
            .overlay(alignment: .bottom) { Divider() }
            FlowRow(items: words.indices.map { ($0, words[$0]) }, dimmed: Set(chosen)) { i in
                if !answered && !chosen.contains(i) { chosen.append(i) }
            }
        }
    }

    private var match: some View {
        let pairs = ch["pairs"].arr.map { ($0.arr.first?.str ?? "", $0.arr.last?.str ?? "") }
        let right = ch["options"].arr.map(\.str)
        return HStack(alignment: .top, spacing: Grid.gutter) {
            VStack(spacing: 10) {
                ForEach(pairs.indices, id: \.self) { i in
                    tile(pairs[i].0, on: leftSel == i, done: matchedL.contains(i)) { leftSel = i; tryPair(pairs, right) }
                }
            }
            VStack(spacing: 10) {
                ForEach(right.indices, id: \.self) { j in
                    tile(right[j], on: rightSel == j, done: matchedR.contains(j)) { rightSel = j; tryPair(pairs, right) }
                }
            }
        }
    }

    private func tile(_ t: String, on: Bool, done: Bool, tap: @escaping () -> Void) -> some View {
        Button(action: { if !done && !answered { tap() } }) {
            Text(t).font(.body.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 50).padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 14).fill(done ? Color.green.opacity(0.15) : on ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground)))
                .opacity(done ? 0.5 : 1)
        }
        .buttonStyle(.plain)
    }

    private func tryPair(_ pairs: [(String, String)], _ right: [String]) {
        guard leftSel >= 0, rightSel >= 0 else { return }
        if pairs[leftSel].1 == right[rightSel] {
            matchedL.append(leftSel); matchedR.append(rightSel)
            if matchedL.count == pairs.count { core.cmd(["cmd": "learn_answer", "answer": "", "missed": missed]) }
        } else if !missed.contains(pairs[leftSel].0) {
            missed.append(pairs[leftSel].0)
        }
        leftSel = -1; rightSel = -1
    }

    private var answerText: String {
        let opts = ch["options"].arr.map(\.str), words = ch["bank"].arr.map(\.str)
        if choice { return picked >= 0 && picked < opts.count ? opts[picked] : "" }
        if useBank { return chosen.map { words[$0] }.joined(separator: " ") }
        if kind == "listen" { return typed }
        if kind == "kana_trace" { return strokes.isEmpty ? "" : "ok" }
        return ""
    }

    @ViewBuilder private var bottom: some View {
        VStack(alignment: .leading, spacing: 10) {
            if answered {
                let v = s["verdict"]
                HStack(spacing: 10) {
                    Arara(mood: v["correct"].bool ? "happy" : "sad", size: 48)
                    Label(v["correct"].bool ? T("Correct!") : T("Not quite"), systemImage: v["correct"].bool ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.headline).foregroundStyle(v["correct"].bool ? .green : .red)
                }
                if !v["correct"].bool, let a = v["shown"].text ?? ch["answer"].text {
                    Text(T("Answer") + ": " + a).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                if let note = v["note"].text { Text(T(note)).font(.footnote).foregroundStyle(.secondary) }
            }
            if status == "done" || status == "no_hearts" || answered {
                PrimaryButton(title: T("Continue"), systemImage: "arrow.right") { core.cmd(["cmd": "learn_continue"]) }
            } else if kind != "match" {
                HStack(spacing: Grid.gutter) {
                    Button(T("Skip")) { core.cmd(["cmd": "learn_answer", "answer": ""]) }
                        .buttonStyle(.bordered).frame(minHeight: 50)
                    PrimaryButton(title: T("Check"), systemImage: "checkmark") { core.cmd(["cmd": "learn_answer", "answer": answerText]) }
                        .disabled(answerText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .pageMargins()
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var result: some View {
        let r = s["result"]
        return VStack(spacing: 16) {
            AraraEmpty(mood: "cheer", title: T("Lesson complete!"), moment: s["mistakes"].int == 0 ? "lesson_perfect" : "lesson_finish")
            HStack(spacing: 24) {
                Label("\(r["xp"].int) XP", systemImage: "bolt.fill").foregroundStyle(.yellow)
                Label("\(r["accuracy"].int)%", systemImage: "target").foregroundStyle(.green)
                if r["gems"].int > 0 { Label("\(r["gems"].int)", systemImage: "diamond.fill").foregroundStyle(.cyan) }
            }
            .font(.headline)
            ForEach(r["messages"].arr.map(\.str), id: \.self) { m in Text(T(m)).font(.subheadline).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .pageMargins()
        .frame(maxHeight: .infinity)
    }

    private var noHearts: some View {
        VStack(spacing: 16) {
            AraraEmpty(mood: "tired", title: T("Out of hearts"))
            let ln = core.learn
            Button { core.cmd(["cmd": "learn_buy", "item": "refill"]) } label: {
                Label(T("Refill") + " · \(ln["price_refill"].int)", systemImage: "diamond.fill").frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .disabled(ln["gems"].int < ln["price_refill"].int)
            Button { core.cmd(["cmd": "learn_practice", "mode": "hearts"]) } label: {
                Label(T("Practise to earn hearts"), systemImage: "dumbbell").frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.bordered)
        }
        .pageMargins()
        .frame(maxHeight: .infinity)
    }
}

/// Words laid out in rows that wrap (the word bank of a lesson).
struct FlowRow: View {
    let items: [(Int, String)]
    var dimmed: Set<Int> = []
    let tap: (Int) -> Void

    var body: some View {
        WrapLayout(spacing: Grid.gutter) {
            ForEach(items, id: \.0) { item in
                Button { tap(item.0) } label: {
                    Text(item.1).font(.body.weight(.medium))
                        .padding(.horizontal, 14).frame(minHeight: Grid.touch)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                        .opacity(dimmed.contains(item.0) ? 0.25 : 1)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > w { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}

/// Tracing in a lesson: the grey character with numbered strokes (StrokePad at the Copy level), each stroke checked
/// by the core (write_check); `strokes` gets a mark once every stroke fits, so the lesson's answer is "ok".
private struct LessonTrace: View {
    let glyph: String
    @Binding var strokes: [[CGPoint]]
    @State private var model: [[CGPoint]] = []
    @State private var loaded = false
    @State private var raw: [[CGPoint]] = []
    @State private var fitted: [[CGPoint]] = []
    @State private var wrong: [CGPoint] = []
    @State private var anim: StrokeAnim?
    @State private var misses = 0
    var body: some View {
        Group {
            if loaded && model.isEmpty {
                TracePad(glyph: glyph, strokes: $strokes)
            } else {
                VStack(spacing: Grid.unit) {
                    StrokePad(model: model, level: "copy", fitted: fitted, showStart: false, wrong: wrong, anim: $anim,
                              locked: !strokes.isEmpty, onStroke: stroke)
                    HStack {
                        Text(T("Trace each stroke in order")).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button { raw = []; fitted = []; strokes = [] } label: { Image(systemName: "arrow.counterclockwise").frame(width: Grid.touch, height: Grid.touch) }
                            .accessibilityLabel(T("Clear"))
                    }
                }
            }
        }
        .task(id: glyph) {
            raw = []; fitted = []; model = []; loaded = false
            Writing.start("chars:" + glyph) { items in
                // only a single character is checked stroke by stroke
                if items.count == 1, glyph.count == 1 { model = items[0]["strokes"].arr.map { WritingDrawScreen.points($0) } }
                loaded = true
            }
        }
    }
    private func stroke(_ pts: [CGPoint]) {
        let all = (raw + [pts]).map { WritingDrawScreen.flat($0) }
        Core.shared.cmd(["cmd": "write_check", "c": glyph, "strokes": all, "level": "copy"]) { r in
            let d = r["data"]
            guard r["ok"].bool else { return }
            if d["ok"].bool {
                raw.append(pts); fitted.append(WritingDrawScreen.points(d["fit"])); misses = 0
                if d["done"].bool { strokes = [[.zero]]; anim = StrokeAnim(from: 0, to: model.count, only: false) }
            } else {
                wrong = pts
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { wrong = [] }
                misses += 1
                if misses >= 3 { let i = d["index"].int; anim = StrokeAnim(from: i, to: i + 1, only: true) }
            }
        }
    }
}

/// Tracing a kana: the character drawn faintly, the finger's strokes over it (characters without stroke data).
private struct TracePad: View {
    let glyph: String
    @Binding var strokes: [[CGPoint]]
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground))
            Text(glyph).font(.system(size: 200)).foregroundStyle(.tertiary)
            Canvas { ctx, _ in
                for st in strokes where st.count > 1 {
                    var p = Path(); p.addLines(st)
                    ctx.stroke(p, with: .color(.accentColor), style: StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            if g.translation == .zero || strokes.isEmpty { strokes.append([g.location]) } else { strokes[strokes.count - 1].append(g.location) }
        }.onEnded { _ in strokes.append([]) })
        .overlay(alignment: .topTrailing) {
            Button { strokes = [] } label: { Image(systemName: "arrow.counterclockwise").frame(width: Grid.touch, height: Grid.touch) }
                .accessibilityLabel(T("Clear"))
        }
    }
}
