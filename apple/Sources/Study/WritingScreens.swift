import SwiftUI

/// Study > Writing on the iPhone, like the Qt app's WritingPage: the choice of what to practise (the hiragana and
/// katakana charts by row, coloured by what is known; the look-alikes; the kanji of the user's decks; what is due
/// today), then the square where each stroke is drawn and checked by the core as the finger lifts (state "writing";
/// write_session / write_check / write_suggest / write_grade; src/strokes.rs, src/writing.rs). A new character goes
/// through Copy, With hints and From memory in the same session; only From memory counts for the review (the decks
/// Escrita::*). The tools and the grades sit at the bottom, under the thumb.
struct WritingScreen: View {
    private var core: Core { Core.shared }
    @State private var ws: JSON = .null
    @State private var script = "h"
    @State private var session: WritingSession?
    @State private var note = ""

    private func load() async { ws = await core.state("writing") }
    private func start(_ set: String) {
        core.cmd(["cmd": "write_session", "set": set]) { r in
            if r["ok"].bool, !r["data"]["items"].arr.isEmpty {
                session = WritingSession(items: r["data"]["items"].arr)
            } else {
                note = T(r["error"].str)
            }
        }
    }

    var body: some View {
        List {
            Section {
                let due = ws["due"].arr.count
                AraraSays(mood: due > 0 ? "wave" : "happy",
                          text: note.isEmpty ? (due > 0 ? T("Arara kept %1 characters for you to write today.").replacingOccurrences(of: "%1", with: "\(due)")
                                                        : T("Writing helps you remember the shape. Pick a row to start.")) : note)
                if due > 0 {
                    Button { start("due") } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(T("Review today")).font(.headline)
                                Text(ws["due"].arr.map(\.str).joined(separator: " ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(T("Write") + " (\(due))").bold()
                        }
                        .frame(minHeight: Grid.touch)
                    }
                }
            }
            Section {
                Picker("", selection: $script) {
                    Text(T("Hiragana")).tag("h")
                    Text(T("Katakana")).tag("k")
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            ForEach(Array((script == "h" ? ws["hiragana"] : ws["katakana"]).arr.enumerated()), id: \.offset) { si, sec in
                Section(T(sec["name"].str)) {
                    ForEach(Array(sec["rows"].arr.enumerated()), id: \.offset) { ri, row in
                        Button { start("row:\(script):\(si):\(ri)") } label: {
                            HStack(spacing: Grid.gutter) {
                                ForEach(Array(row.arr.enumerated()), id: \.offset) { _, cell in
                                    WritingCell(cell: cell)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(T("Practise this row"))
                    }
                }
            }
            Section(T("Look-alikes")) {
                ForEach(Array(ws["similar"].arr.enumerated()), id: \.offset) { i, g in
                    Button { start("group:\(i)") } label: {
                        Text(g["chars"].arr.map(\.str).joined(separator: "  ")).font(.title3).frame(minHeight: Grid.touch)
                    }
                }
            }
            Section {
                if ws["kanji"].arr.isEmpty {
                    Text(T("The kanji of your Study cards show up here.")).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Grid.gutter), count: 6), spacing: Grid.gutter) {
                        ForEach(Array(ws["kanji"].arr.enumerated()), id: \.offset) { _, k in
                            Button { start("chars:" + k["c"].str) } label: { WritingCell(cell: k, showReading: false) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    if ws["kanjiNext"].int > 0 {
                        Button { start("kanji") } label: {
                            Text(T("Practise %1 kanji").replacingOccurrences(of: "%1", with: "\(ws["kanjiNext"].int)")).bold().frame(minHeight: Grid.touch)
                        }
                    }
                }
            } header: {
                Text(T("My decks"))
            } footer: {
                Text(T("%1 new kanji a day (Preferences > Study), apart from the daily goal.").replacingOccurrences(of: "%1", with: "\(ws["newPerDay"].isNull ? 5 : ws["newPerDay"].int)")
                     + "\n" + T("Stroke data: KanjiVG by Ulrich Apel, CC BY-SA 3.0"))
            }
        }
        .navigationTitle(T("Writing"))
        .task { await load() }
        .refreshable { await load() }
        .fullScreenCover(item: $session, onDismiss: { Task { await load() } }) { s in
            WritingDrawScreen(items: s.items)
        }
    }
}

struct WritingSession: Identifiable {
    let id = UUID()
    let items: [JSON]
}

/// One cell of a chart: the character and its reading, coloured by how well it is known; an orange ring when due.
private struct WritingCell: View {
    let cell: JSON
    var showReading = true
    var body: some View {
        let s = cell["s"].num
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(cell.isNull ? Color.clear : (s > 0 ? Color.accentColor.opacity(0.18 + 0.72 * min(1, s)) : Color(.tertiarySystemFill)))
            if !cell.isNull {
                VStack(spacing: 0) {
                    Text(cell["c"].str).font(.system(size: 22))
                    if showReading { Text(cell["r"].str).font(.caption2).foregroundStyle(s > 0.5 ? Color.white : Color.secondary).lineLimit(1).minimumScaleFactor(0.6) }
                }
                .foregroundStyle(s > 0.5 ? Color.white : Color.primary)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(cell["due"].bool ? Color.orange : .clear, lineWidth: 2))
        .frame(maxWidth: 56)
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The drawing screen: the prompt at the top, the square in the middle, the tools and the grades at the bottom.
struct WritingDrawScreen: View {
    let items: [JSON]
    private var core: Core { Core.shared }
    @Environment(\.dismiss) private var dismiss
    @State private var idx = 0
    @State private var lvl = 0
    @State private var raw: [[CGPoint]] = []
    @State private var fitted: [[CGPoint]] = []
    @State private var errors: [Int] = []
    @State private var sameErr = 0
    @State private var hints = 0
    @State private var revealed = false
    @State private var finished = false
    @State private var suggest = 0
    @State private var msg = ""
    @State private var bad = false
    @State private var showStart = false
    @State private var wrong: [CGPoint] = []
    @State private var anim: StrokeAnim?

    private var it: JSON { idx < items.count ? items[idx] : .null }
    private var levels: [String] { it["review"].bool ? ["memory"] : ["copy", "hint", "memory"] }
    private var level: String { levels[min(lvl, levels.count - 1)] }
    private var model: [[CGPoint]] { it["strokes"].arr.map { WritingDrawScreen.points($0) } }

    static func points(_ j: JSON) -> [CGPoint] {
        let v = j.arr.map(\.num)
        return stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
    }
    static func flat(_ pts: [CGPoint]) -> [Double] { pts.flatMap { [Double($0.x), Double($0.y)] } }

    private func reset() {
        raw = []; fitted = []; sameErr = 0; hints = 0; revealed = false; finished = false; suggest = 0
        msg = ""; bad = false; wrong = []; anim = nil
        showStart = level == "hint"
        errors = Array(repeating: 0, count: it["count"].int)
        play()
    }
    private func play() {
        let a = it["audio"].str
        if !a.isEmpty { core.cmd(["cmd": "learn_play", "url": a, "slow": false]) }
    }
    private func next() {
        if lvl < levels.count - 1 { lvl += 1; reset(); return }
        if idx + 1 < items.count { idx += 1; lvl = 0; reset(); return }
        dismiss()
    }
    private func stroke(_ pts: [CGPoint]) {
        guard !finished else { return }
        let c = it["c"].str
        let all = (raw + [pts]).map { WritingDrawScreen.flat($0) }
        core.cmd(["cmd": "write_check", "c": c, "strokes": all, "level": level]) { r in
            let d = r["data"]
            guard r["ok"].bool, it["c"].str == c else { return }
            if d["ok"].bool {
                raw.append(pts); fitted.append(WritingDrawScreen.points(d["fit"])); sameErr = 0; msg = ""; bad = false
                showStart = level == "hint"
                if d["done"].bool { finish() }
                return
            }
            let i = d["index"].int
            if i < errors.count { errors[i] += 1 }
            sameErr += 1
            wrong = pts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { wrong = [] }
            bad = true
            if sameErr >= 3 { msg = T("Watch how this stroke goes"); anim = StrokeAnim(from: i, to: i + 1, only: true); return }
            switch d["reason"].str {
            case "backwards": msg = T("Start from the other end")
            case "later": msg = T("That stroke comes later")
            case "similar": msg = T("That looks like %1").replacingOccurrences(of: "%1", with: d["similar"].str)
            default: msg = T("Try again, following the line")
            }
        }
    }
    private func finish() {
        finished = true
        bad = false
        anim = StrokeAnim(from: 0, to: model.count, only: false)
        if level == "memory" {
            core.cmd(["cmd": "write_suggest", "errors": errors, "hints": hints, "revealed": revealed]) { r in
                suggest = r["data"]["ease"].int
                msg = suggest >= 4 ? T("Perfect!") : suggest == 3 ? T("Good, one stroke missed") : suggest == 2 ? T("Almost there") : T("Let's see it again soon")
            }
        } else {
            msg = level == "copy" ? T("Now with only hints") : T("Now from memory")
        }
    }
    private func grade(_ e: Int) {
        core.cmd(["cmd": "write_grade", "c": it["c"].str, "ease": e, "errors": errors])
        next()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Grid.unit) {
                VStack(spacing: 2) {
                    Text(level == "memory" && !finished ? it["reading"].str : it["c"].str + "  " + it["reading"].str)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    if !it["meaning"].str.isEmpty {
                        Text(it["meaning"].str).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(.top, Grid.unit)
                StrokePad(model: model, level: level, fitted: fitted, showStart: showStart, wrong: wrong, anim: $anim,
                          locked: finished, onStroke: stroke)
                    .padding(.horizontal, Grid.margin)
                Text(msg)
                    .font(.body.weight(bad ? .semibold : .regular))
                    .foregroundStyle(bad ? Color.red : Color.primary)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 22)
                    .padding(.horizontal, Grid.margin)
                if finished, !it["example"].str.isEmpty {
                    Text(it["example"].str).font(.title3).multilineTextAlignment(.center).padding(.horizontal, Grid.margin)
                }
                Spacer(minLength: 0)
            }
            // the frequent actions at the bottom, under the thumb
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Grid.unit) {
                    if !finished {
                        HStack(spacing: Grid.gutter) {
                            tool(T("Show the order"), "play.circle") { if level == "memory" { revealed = true }; anim = StrokeAnim(from: 0, to: model.count, only: false) }
                            tool(T("Hint"), "lightbulb") {
                                hints += 1
                                if level == "copy" { anim = StrokeAnim(from: fitted.count, to: fitted.count + 1, only: true) } else { showStart = true }
                            }
                            tool(T("Undo"), "arrow.uturn.backward") { if !raw.isEmpty { raw.removeLast(); fitted.removeLast(); msg = "" } }
                                .disabled(fitted.isEmpty)
                            tool(T("Clear"), "eraser") { raw = []; fitted = []; msg = "" }
                                .disabled(fitted.isEmpty)
                        }
                    } else if level != "memory" {
                        HStack(spacing: Grid.gutter) {
                            Button { anim = StrokeAnim(from: 0, to: model.count, only: false) } label: {
                                Label(T("Watch again"), systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: Grid.touch)
                            }
                            .buttonStyle(.bordered)
                            Button { next() } label: { Text(T("Continue")).bold().frame(maxWidth: .infinity, minHeight: Grid.touch) }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: Grid.gutter), GridItem(.flexible())], spacing: Grid.gutter) {
                            ForEach([1, 2, 3, 4], id: \.self) { e in
                                let t = ["", "Again", "Hard", "Good", "Easy"][e]
                                if suggest == e {
                                    Button { grade(e) } label: { Text(T(t)).bold().frame(maxWidth: .infinity, minHeight: Grid.touch) }
                                        .buttonStyle(.borderedProminent)
                                } else {
                                    Button { grade(e) } label: { Text(T(t)).frame(maxWidth: .infinity, minHeight: Grid.touch) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Grid.margin)
                .padding(.vertical, Grid.unit)
                .background(.bar)
            }
            .navigationTitle("\(idx + 1) / \(items.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(T("Close"))
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("\(idx + 1) / \(items.count)").font(.headline)
                        Text(level == "copy" ? T("Copy over the grey character") : level == "hint" ? T("With hints: only where each stroke starts") : T("From memory"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !it["audio"].str.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { play() } label: { Image(systemName: "speaker.wave.2.fill") }.accessibilityLabel(T("Listen"))
                    }
                }
            }
            .onAppear { reset() }
        }
    }

    private func tool(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: Grid.touch)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
    }
}

/// The animation of the order: strokes `from` to `to`, one after the other.
struct StrokeAnim: Equatable {
    var from: Int
    var to: Int
    var only: Bool
    var start = Date()
    var perStroke: Double { only ? 0.9 : 0.65 }
}

/// The square: guide lines in a cross, the grey character (Copy) with numbers and arrows, where the next stroke starts
/// (hints), the strokes that fit (ink), the one being drawn, a refused one in red, and the animation of the order.
/// Only the first finger draws; everything is in KanjiVG's 109 box.
struct StrokePad: View {
    let model: [[CGPoint]]
    let level: String
    let fitted: [[CGPoint]]
    let showStart: Bool
    let wrong: [CGPoint]
    @Binding var anim: StrokeAnim?
    let locked: Bool
    let onStroke: ([CGPoint]) -> Void
    @State private var current: [CGPoint] = []

    private static func part(_ s: [CGPoint], _ f: Double) -> [CGPoint] {
        if f >= 1 || s.count < 2 { return s }
        var total = 0.0
        for i in 1..<s.count { total += hypot(s[i].x - s[i - 1].x, s[i].y - s[i - 1].y) }
        let want = total * f
        var out = [s[0]]
        var acc = 0.0
        for i in 1..<s.count {
            let d = hypot(s[i].x - s[i - 1].x, s[i].y - s[i - 1].y)
            if acc + d >= want {
                let t = d > 0 ? (want - acc) / d : 0
                out.append(CGPoint(x: s[i - 1].x + (s[i].x - s[i - 1].x) * t, y: s[i - 1].y + (s[i].y - s[i - 1].y) * t))
                return out
            }
            acc += d
            out.append(s[i])
        }
        return out
    }
    private static func path(_ s: [CGPoint], _ k: CGFloat) -> Path {
        var p = Path()
        guard let f = s.first else { return p }
        p.move(to: CGPoint(x: f.x * k, y: f.y * k))
        if s.count == 1 { p.addLine(to: CGPoint(x: f.x * k + 0.1, y: f.y * k + 0.1)) }
        for q in s.dropFirst() { p.addLine(to: CGPoint(x: q.x * k, y: q.y * k)) }
        return p
    }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            let k = side / 109
            let pen = max(4, 4.2 * k)
            let style = StrokeStyle(lineWidth: pen, lineCap: .round, lineJoin: .round)
            TimelineView(.animation(paused: anim == nil)) { tl in
                Canvas { ctx, size in
                    // the cross
                    var cross = Path()
                    cross.move(to: CGPoint(x: size.width / 2, y: 8)); cross.addLine(to: CGPoint(x: size.width / 2, y: size.height - 8))
                    cross.move(to: CGPoint(x: 8, y: size.height / 2)); cross.addLine(to: CGPoint(x: size.width - 8, y: size.height / 2))
                    ctx.stroke(cross, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
                    if level == "copy" {
                        for s in model { ctx.stroke(StrokePad.path(s, k), with: .color(.secondary.opacity(0.3)), style: style) }
                        for i in model.indices where i >= fitted.count {
                            let s = model[i]
                            guard s.count >= 3 else { continue }
                            let a = min(s.count - 2, max(0, s.count / 6))
                            let p0 = s[a], p1 = s[a + 1]
                            let ang = atan2(p1.y - p0.y, p1.x - p0.x)
                            // the arrow, a third of the way
                            var tri = Path()
                            tri.move(to: CGPoint(x: pen * 0.9, y: 0)); tri.addLine(to: CGPoint(x: -pen * 0.5, y: -pen * 0.7)); tri.addLine(to: CGPoint(x: -pen * 0.5, y: pen * 0.7)); tri.closeSubpath()
                            let t = CGAffineTransform(translationX: p1.x * k, y: p1.y * k).rotated(by: ang)
                            ctx.fill(tri.applying(t), with: .color(.accentColor))
                            // the number beside the start
                            let nx = s[0].x * k - cos(ang) * pen * 1.6 - sin(ang) * pen * 1.1
                            let ny = s[0].y * k - sin(ang) * pen * 1.6 + cos(ang) * pen * 1.1
                            ctx.draw(Text("\(i + 1)").font(.system(size: max(11, 4.6 * k), weight: .bold)).foregroundColor(i == fitted.count ? Color.accentColor : Color.secondary),
                                     at: CGPoint(x: nx, y: ny))
                        }
                    }
                    if showStart, fitted.count < model.count, let s = model[fitted.count].first {
                        let c = CGPoint(x: s.x * k, y: s.y * k)
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - pen * 0.9, y: c.y - pen * 0.9, width: pen * 1.8, height: pen * 1.8)), with: .color(.accentColor))
                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - pen * 1.8, y: c.y - pen * 1.8, width: pen * 3.6, height: pen * 3.6)), with: .color(.accentColor), lineWidth: 2)
                    }
                    for s in fitted { ctx.stroke(StrokePad.path(s, k), with: .color(.primary), style: style) }
                    if wrong.count > 1 { ctx.stroke(StrokePad.path(wrong, k), with: .color(.red), style: style) }
                    if current.count > 1 { ctx.stroke(StrokePad.path(current, k), with: .color(.accentColor), style: style) }
                    if let a = anim {
                        let pos = Double(a.from) + tl.date.timeIntervalSince(a.start) / a.perStroke
                        for i in stride(from: a.from, to: min(a.to, model.count), by: 1) where Double(i) < pos {
                            ctx.stroke(StrokePad.path(StrokePad.part(model[i], min(1, pos - Double(i))), k), with: .color(.accentColor), style: style)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(.separator), lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    guard !locked else { return }
                    if anim != nil { anim = nil }
                    let p = CGPoint(x: min(109, max(0, g.location.x / k)), y: min(109, max(0, g.location.y / k)))
                    if let l = current.last, hypot(p.x - l.x, p.y - l.y) < 0.5 { return }
                    current.append(p)
                }
                .onEnded { _ in
                    let pts = current
                    current = []
                    if pts.count >= 2 { onStroke(pts) }
                })
            .frame(width: side, height: side)
            .onChange(of: anim?.start) { _, _ in
                // the animation ends by itself
                guard let a = anim else { return }
                let total = Double(a.to - a.from) * a.perStroke + 0.2
                DispatchQueue.main.asyncAfter(deadline: .now() + total) { if anim?.start == a.start { anim = nil } }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(T("Writing"))
    }
}
