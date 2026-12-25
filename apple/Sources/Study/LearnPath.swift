import SwiftUI

/// Learn (Study mode) in the Duolingo style of the Qt app (LearnPage / LearnSide): stat pills on top (course, streak,
/// gems, hearts), the Path and Characters tabs, the daily goal ring, the chest, the quests, the unit banners with
/// the winding path of round 3D lessons (done, current with "Start" and Arara beside it, locked with a padlock),
/// the legendary crown, the weekly league and the achievements. Practice, Mistakes and the Pomodoro sit at the
/// bottom, under the thumb. Everything comes from the core's `learn` state (src/controller_learn.rs).
struct LearnScreen: View {
    private var core: Core { Core.shared }
    private var ln: JSON { core.learn }
    @State private var tab = "path"
    @State private var sheet: LearnSheet?
    @State private var lesson: LessonPick?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    pills
                    if !ln["kana"].isNull {
                        Picker("", selection: $tab) {
                            Text(T("Path")).tag("path")
                            Text(T("Characters")).tag("chars")
                        }
                        .pickerStyle(.segmented)
                    }
                    if ln["loading"].bool {
                        AraraSays(mood: "think", text: T("Loading the course…"))
                    } else if ln["course"].str.isEmpty {
                        AraraSays(mood: "wave", text: T("What do you want to learn?"))
                        courseMenu(big: true)
                    } else if tab == "chars" {
                        KanaCharts(k: ln["kana"]) { id in lesson = LessonPick(id: id, title: T("Characters"), words: []) }
                    } else {
                        path
                    }
                    if let err = ln["error"].text { Text(T(err)).font(.footnote).foregroundStyle(.secondary) }
                }
                .pageMargins()
                .padding(.bottom, 24)
            }
            .navigationTitle(T("Learn"))
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { open() }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .sheet(item: $sheet) { s in
                Group {
                    switch s {
                    case .streak: StreakSheet()
                    case .shop: ShopSheet()
                    case .hearts: HeartsSheet()
                    case .goal: GoalSheet()
                    case .pomodoro: PomodoroSheet()
                    }
                }
                .glassSheet([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $lesson) { l in LessonStartSheet(pick: l).glassSheet([.height(320), .medium]) }
        }
        .onAppear {
            Core.watchLearn = true
            open()
        }
        .onDisappear { Core.watchLearn = !core.learn["session"].isNull }
    }

    private func open() {
        core.cmd(["cmd": "learn_open", "tz": TimeZone.current.secondsFromGMT() / 60]) { _ in Core.shared.refresh(["learn"]) }
    }

    // MARK: top

    private var pills: some View {
        HStack(spacing: 8) {
            courseMenu(big: false)
            Spacer(minLength: 0)
            pill("flame.fill", "\(ln["streak"].int)", ln["streak_today"].bool ? .orange : .secondary, T("Streak")) { sheet = .streak }
            pill("diamond.fill", "\(ln["gems"].int)", .cyan, T("Gems")) { sheet = .shop }
            pill("heart.fill", ln["unlimited"].bool ? "∞" : "\(ln["hearts"].int)", .red, T("Hearts")) { sheet = .hearts }
        }
    }

    private func pill(_ icon: String, _ value: String, _ color: Color, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).foregroundStyle(color)
                Text(value).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.primary).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(minWidth: Grid.touch, minHeight: Grid.touch)
            .background(Color(.secondarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + " " + value)
    }

    private func courseMenu(big: Bool) -> some View {
        Menu {
            Picker(T("Course"), selection: Binding(get: { ln["course"].str }, set: { core.cmd(["cmd": "learn_set_course", "lang": $0]) })) {
                if ln["course"].str.isEmpty { Text(T("Choose")).tag("") }
                ForEach(ln["courses"].arr, id: \.self) { c in Text(c["name"].str).tag(c["lang"].str) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(flagEmoji(courseFlag(ln["course2"].str))).font(.title3)
                if big || ln["course"].str.isEmpty {
                    Text(ln["course_name"].text ?? T("Choose a course")).font(.subheadline.weight(.semibold))
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Grid.touch)
            .background(Color(.secondarySystemFill), in: Capsule())
        }
        .accessibilityLabel(T("Course"))
    }

    private func courseFlag(_ lang: String) -> String {
        ["ja": "jp", "en": "us", "ko": "kr", "zh": "cn", "es": "es", "fr": "fr", "de": "de", "it": "it", "pt": "br", "ru": "ru"][lang] ?? lang
    }

    // MARK: the path tab

    @ViewBuilder private var path: some View {
        AraraSays(mood: ln["chest_ready"].bool && !ln["chest_opened"].bool ? "cheer"
                    : (ln["hearts"].int == 0 && !ln["unlimited"].bool ? "tired" : "wave"),
                  moment: "learn_cheer")
        HStack(spacing: Grid.gutter) {
            GoalRing(xp: ln["today_xp"].int, goal: max(1, ln["goal"].int)) { sheet = .goal }
            if ln["chest_ready"].bool && !ln["chest_opened"].bool {
                Button { core.cmd(["cmd": "learn_chest"]) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "gift.fill").font(.system(size: 34)).foregroundStyle(.orange).symbolEffect(.bounce, options: .repeating)
                        Text(T("Open today's chest")).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
            } else {
                card {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(ln["xp_total"].int) XP", systemImage: "bolt.fill").font(.headline).foregroundStyle(.yellow)
                        Text("\(ln["lessons_done"].int)/\(ln["lessons_total"].int) " + T("lessons")).font(.caption).foregroundStyle(.secondary)
                        Text("\(ln["words"].int) " + T("words learned")).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
                }
            }
        }
        QuestsCard(quests: ln["quests"].arr)
        ForEach(ln["units"].arr, id: \.self) { u in
            UnitPath(u: u) { l in
                lesson = LessonPick(id: l["id"].str, title: u["title"].str + " · " + T("Lesson") + " \(l["n"].int)",
                                    words: l["words"].arr.map(\.str))
            }
        }
        LeagueCard(weeks: ln["weeks"].arr.map(\.int), rank: ln["week_rank"].int)
        AchievementsCard(list: ln["achievements"].arr)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(14).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: bottom (thumb zone)

    private var bottomBar: some View {
        HStack(spacing: Grid.gutter) {
            if ln["can_practice"].bool {
                Button { core.cmd(["cmd": "learn_practice", "mode": "weak"]) } label: {
                    Label(T("Practice"), systemImage: "dumbbell.fill").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .modifier(ProminentGlass())
                if ln["mistakes"].int > 0 {
                    Button { core.cmd(["cmd": "learn_practice", "mode": "mistakes"]) } label: {
                        Label(T("Mistakes") + " \(ln["mistakes"].int)", systemImage: "arrow.uturn.backward.circle.fill")
                            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .tint(.orange)
                    .modifier(ProminentGlass())
                }
            }
            Button { sheet = .pomodoro } label: {
                Image(systemName: "timer").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
            }
            .modifier(PlainGlass())
            .accessibilityLabel("Pomodoro")
        }
        .pageMargins()
        .padding(.vertical, 8)
    }
}

enum LearnSheet: String, Identifiable {
    case streak, shop, hearts, goal, pomodoro
    var id: String { rawValue }
}

struct LessonPick: Identifiable {
    let id: String
    let title: String
    let words: [String]
}

// MARK: - path parts

/// The daily goal as a ring; a tap changes the goal.
private struct GoalRing: View {
    let xp: Int
    let goal: Int
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.yellow.opacity(0.2), lineWidth: 10)
                    Circle().trim(from: 0, to: min(1, CGFloat(xp) / CGFloat(goal)))
                        .stroke(Color.yellow, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: xp >= goal ? "checkmark" : "bolt.fill").font(.title3.weight(.bold)).foregroundStyle(.yellow)
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("Daily goal")).font(.caption).foregroundStyle(.secondary)
                    Text("\(xp)/\(goal) XP").font(.headline.monospacedDigit())
                    Text(T("Change")).font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }
}

/// Today's quests (the titles of the Qt LearnSide).
private struct QuestsCard: View {
    let quests: [JSON]
    var body: some View {
        if !quests.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label(T("Daily quests"), systemImage: "target").font(.headline)
                ForEach(Array(quests.enumerated()), id: \.offset) { _, q in
                    let target = max(1, q["target"].int)
                    HStack(spacing: 12) {
                        Image(systemName: q["done"].bool ? "checkmark.seal.fill" : icon(q["kind"].str))
                            .font(.title3).foregroundStyle(q["done"].bool ? .green : .orange).frame(width: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title(q)).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            ProgressView(value: Double(min(q["progress"].int, target)), total: Double(target)).tint(q["done"].bool ? .green : .orange)
                        }
                        HStack(spacing: 2) {
                            Image(systemName: "diamond.fill").foregroundStyle(.cyan)
                            Text("\(q["reward"].int)").monospacedDigit()
                        }
                        .font(.caption.weight(.bold))
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func icon(_ k: String) -> String {
        ["xp": "bolt.fill", "lessons": "book.fill", "perfect": "star.fill", "listen": "ear.fill", "combo": "flame.fill",
         "goal": "flag.checkered", "practice": "dumbbell.fill"][k] ?? "target"
    }

    private func title(_ q: JSON) -> String {
        let n = "\(q["target"].int)"
        switch q["kind"].str {
        case "xp": return T("Earn %1 XP").replacingOccurrences(of: "%1", with: n)
        case "lessons": return T("Complete %1 lessons").replacingOccurrences(of: "%1", with: n)
        case "perfect": return q["target"].int <= 1 ? T("Finish a lesson with no mistakes") : T("Finish %1 lessons with no mistakes").replacingOccurrences(of: "%1", with: n)
        case "listen": return T("Complete %1 listening challenges").replacingOccurrences(of: "%1", with: n)
        case "combo": return T("Get %1 right in a row").replacingOccurrences(of: "%1", with: n)
        case "goal": return T("Reach your daily goal")
        case "practice": return T("Complete a practice")
        default: return q["kind"].str
        }
    }
}

/// A unit: its coloured banner, then the lessons as round 3D buttons on a winding path.
private struct UnitPath: View {
    let u: JSON
    let pick: (JSON) -> Void
    private var core: Core { Core.shared }
    private static let colors: [Color] = [.green, .blue, .purple, .pink, .orange, .teal, .indigo, .red]
    private static let offsets: [CGFloat] = [0, 44, 70, 44, 0, -44, -70, -44]

    var body: some View {
        let color = Self.colors[u["index"].int % Self.colors.count]
        let lessons = u["lessons"].arr
        let locked = lessons.allSatisfy { $0["state"].str == "locked" }
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("Unit") + " \(u["index"].int + 1)").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.85))
                    Text(u["title"].str).font(.headline).foregroundStyle(.white).lineLimit(2)
                    if let sub = u["subtitle"].text, sub != u["title"].str {
                        Text(sub).font(.caption).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                VStack(spacing: 2) {
                    Image(systemName: u["level"].int == 2 ? "crown.fill" : u["level"].int == 1 ? "checkmark.seal.fill" : "book.closed.fill")
                        .font(.title2).foregroundStyle(.white)
                    Text("\(u["done"].int)/\(u["total"].int)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background((locked ? Color.gray : color).gradient, in: RoundedRectangle(cornerRadius: 20))
            ForEach(Array(lessons.enumerated()), id: \.offset) { i, l in
                let st = l["state"].str
                HStack(spacing: 10) {
                    if st == "current" && Self.offsets[i % 8] > 0 { Arara(mood: "happy", size: 56) }
                    LessonNode(state: st, n: l["n"].int, color: color) { pick(l) }
                        // already know this part? jump ahead, as a level test (Qt: learn_start_from)
                        .contextMenu {
                            if st == "locked" {
                                Button { core.cmd(["cmd": "learn_start_from", "lesson": l["id"].str]) { _ in Core.shared.refresh(["learn"]) } } label: {
                                    Label(T("Start from here"), systemImage: "forward.fill")
                                }
                            }
                        }
                    if st == "current" && Self.offsets[i % 8] <= 0 { Arara(mood: "happy", size: 56) }
                }
                .offset(x: Self.offsets[i % 8])
            }
            if u["done"].int == u["total"].int {
                Button {
                    if !u["legendary"].bool { core.cmd(["cmd": "learn_start", "lesson": "legendary-\(u["id"].int)"]) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "crown.fill")
                        Text(u["legendary"].bool ? T("Legendary") : T("Become legendary")).font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 48)
                    .background(LinearGradient(colors: [.purple, .orange], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(u["legendary"].bool)
            }
        }
    }
}

/// One lesson: a round button with a darker lip under it (pressed, it sinks); the current one is bigger, with a
/// "Start" bubble above it.
private struct LessonNode: View {
    let state: String
    let n: Int
    let color: Color
    let action: () -> Void
    @State private var bob = false

    var body: some View {
        let size: CGFloat = state == "current" ? 76 : 64
        let fill: Color = state == "locked" ? Color(.systemGray4) : state == "done" ? .yellow : color
        VStack(spacing: 6) {
            if state == "current" {
                Text(T("Start")).font(.caption.weight(.heavy)).foregroundStyle(color)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(.systemGray4), lineWidth: 2))
                    .offset(y: bob ? -3 : 3)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: bob)
                    .onAppear { bob = true }
            }
            Button(action: action) {
                ZStack {
                    Image(systemName: state == "done" ? "checkmark" : state == "locked" ? "lock.fill" : "star.fill")
                        .font(.system(size: size * 0.36, weight: .heavy))
                        .foregroundStyle(state == "locked" ? Color(.systemGray) : .white)
                }
                .frame(width: size, height: size)
            }
            .buttonStyle(NodeStyle(fill: fill, size: size))
            .disabled(state == "locked")
            .accessibilityLabel(T("Lesson") + " \(n)")
        }
    }
}

private struct NodeStyle: ButtonStyle {
    let fill: Color
    let size: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .background(Circle().fill(fill))
            .offset(y: down ? 6 : 0)
            .background(Circle().fill(fill.mix(with: .black, by: 0.3)).offset(y: 6))
            .padding(.bottom, 6)
            .animation(.easeOut(duration: 0.08), value: down)
    }
}

/// Before a lesson: what it teaches and Start.
private struct LessonStartSheet: View {
    let pick: LessonPick
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        VStack(spacing: 16) {
            Text(pick.title).font(.headline).multilineTextAlignment(.center).padding(.top, 20)
            if !pick.words.isEmpty {
                FlowRow(items: Array(pick.words.prefix(12).enumerated()).map { ($0.offset, $0.element) }) { _ in }
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            PrimaryButton(title: T("Start") + "  +10 XP", systemImage: "play.fill") {
                core.cmd(["cmd": "learn_start", "lesson": pick.id])
                dismiss()
            }
        }
        .pageMargins()
        .padding(.bottom, 12)
    }
}

/// The weekly league: your own last 8 weeks (Qt LearnSide).
private struct LeagueCard: View {
    let weeks: [Int]
    let rank: Int
    var body: some View {
        if !weeks.isEmpty {
            let top = max(1, weeks.max() ?? 1)
            VStack(alignment: .leading, spacing: 10) {
                Label(T("Weekly league"), systemImage: "trophy.fill").font(.headline).foregroundStyle(.primary)
                Text(T("Your league: your own last 8 weeks. This week is number %1.").replacingOccurrences(of: "%1", with: "\(rank)"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { i, w in
                        let last = i == weeks.count - 1
                        VStack(spacing: 4) {
                            Text("\(w)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                            RoundedRectangle(cornerRadius: 6).fill(last ? Color.yellow : Color.accentColor.opacity(0.5))
                                .frame(height: max(6, 90 * CGFloat(w) / CGFloat(top)))
                            Text(last ? T("This week") : i == weeks.count - 2 ? T("Last week") : "-\(weeks.count - 1 - i)")
                                .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

private struct AchievementsCard: View {
    let list: [JSON]
    var body: some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label(T("Achievements"), systemImage: "medal.fill").font(.headline)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
                    ForEach(list, id: \.self) { a in
                        VStack(spacing: 4) {
                            Image(systemName: a["earned"].bool ? "medal.fill" : "medal")
                                .font(.title).foregroundStyle(a["earned"].bool ? .yellow : .secondary)
                            Text(T(a["name"].str)).font(.caption2.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
                            ProgressView(value: Double(a["have"].int), total: Double(max(1, a["target"].int))).tint(.yellow)
                        }
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

// MARK: - characters tab

/// Hiragana and katakana: one chart for the Learn lessons and the writing practice (HP 2026-12-25), split in
/// sections (basic, dakuten, combinations, small characters) and rows, each character coloured by the stronger of
/// what the lessons and the writing cards know, an orange ring when its writing review is due. A tap opens the
/// drawing screen on that character's row (its sound plays there). Under it: Review today, the look-alikes and the
/// kanji of the user's decks (WritingExtras).
private struct KanaCharts: View {
    let k: JSON
    let start: (String) -> Void
    @State private var script = "h"
    @State private var session: WritingSession?
    private var core: Core { Core.shared }

    private func write(_ set: String) {
        Writing.start(set) { items in if !items.isEmpty { session = WritingSession(items: items) } }
    }
    /// the row from the tapped character on, then the ones before it
    private func rowSet(_ row: [JSON], from c: JSON) -> String {
        let chars = row.filter { !$0.isNull }.map { $0["c"].str }
        guard let i = chars.firstIndex(of: c["c"].str) else { return "chars:" + c["c"].str }
        return "chars:" + (chars[i...] + chars[..<i]).joined()
    }
    /// the lessons' sections, then the small characters of the writing practice
    private func sections() -> [JSON] {
        var secs = (script == "h" ? k["hira"] : k["kata"]).arr
        let small = script == "h" ? k["writing"]["small_h"] : k["writing"]["small_k"]
        if !small.isNull { secs.append(JSON(any: ["id": "small", "cols": 5, "rows": small["rows"].any])) }
        return secs
    }
    private func sectionName(_ id: String) -> String {
        switch id {
        case "gojuon": return T("Basic")
        case "dakuten": return T("Dakuten and handakuten")
        case "yoon": return T("Combinations")
        default: return T("Small characters")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("", selection: $script) {
                Text(T("Hiragana")).tag("h")
                Text(T("Katakana")).tag("k")
            }
            .pickerStyle(.segmented)
            let lessons = (script == "h" ? k["lessons_h"] : k["lessons_k"]).arr
            let next = lessons.first { $0["state"].str == "current" } ?? lessons.first { $0["state"].str == "todo" }
            HStack {
                Text("\((script == "h" ? k["learned_h"] : k["learned_k"]).int)/\(k["total"].int) " + T("learned"))
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if let next {
                    Button(T("Learn the characters")) { start(next["id"].str) }.buttonStyle(.borderedProminent)
                }
            }
            let w = k["writing"]
            // the review of the day first: it is what Arara kept for today
            if !w["due"].arr.isEmpty {
                WritingExtras(w: w, part: .review, start: write)
            }
            ForEach(Array(sections().enumerated()), id: \.offset) { _, sec in
                let cols = max(1, sec["cols"].int)
                VStack(alignment: .leading, spacing: 6) {
                    Text(sectionName(sec["id"].str)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(sec["rows"].arr.enumerated()), id: \.offset) { _, row in
                        // every row has the section's columns, so every cell is the same size and the grid is aligned
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
                            ForEach(0..<cols, id: \.self) { i in
                                let c = i < row.arr.count ? row.arr[i] : JSON.null
                                if c.isNull { Color.clear.frame(height: 56) } else {
                                    Button { write(rowSet(row.arr, from: c)) } label: {
                                        VStack(spacing: 0) {
                                            Text(c["c"].str).font(.title3.weight(.semibold))
                                            Text(c["r"].str.replacingOccurrences(of: "small ", with: "")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
                                        .background(strength(c), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(c["due"].bool ? Color.orange : .clear, lineWidth: 2))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(c["c"].str + " " + c["r"].str)
                                }
                            }
                        }
                    }
                }
            }
            WritingExtras(w: w, part: .rest, start: write)
        }
        .fullScreenCover(item: $session, onDismiss: { core.refresh(["learn"]) }) { s in
            WritingDrawScreen(items: s.items)
        }
    }

    private func strength(_ c: JSON) -> Color {
        guard c["seen"].bool else { return Color(.secondarySystemFill) }
        return Color.yellow.opacity(0.15 + 0.6 * min(1, max(0, c["s"].num)))
    }
}

// MARK: - sheets

private struct StreakSheet: View {
    private var core: Core { Core.shared }
    var body: some View {
        let ln = core.learn
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        Image(systemName: "flame.fill").font(.system(size: 44)).foregroundStyle(ln["streak_today"].bool ? .orange : .secondary)
                        VStack(alignment: .leading) {
                            Text("\(ln["streak"].int) " + T("day streak")).font(.title2.weight(.bold))
                            Text(T("Longest") + ": \(ln["longest"].int)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    let days = ["M", "T", "W", "T", "F", "S", "S"]
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                        ForEach(Array(days.enumerated()), id: \.offset) { _, d in Text(d).font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                        ForEach(Array(ln["calendar"].arr.enumerated()), id: \.offset) { _, c in
                            Text("\(c["day"].int)")
                                .font(.caption.weight(c["today"].bool ? .heavy : .regular).monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .foregroundStyle(c["future"].bool ? Color.secondary : c["xp"].int > 0 ? Color.white : Color.primary)
                                .background(Circle().fill(c["frozen"].bool ? Color.cyan : c["xp"].int > 0 ? Color.orange : Color.clear))
                                .overlay(Circle().strokeBorder(c["today"].bool ? Color.orange : .clear, lineWidth: 2))
                        }
                    }
                } footer: { Text(T("Orange: you studied. Blue: a freeze kept your streak.")) }
                Section {
                    HStack {
                        Label(T("Streak freezes"), systemImage: "snowflake").foregroundStyle(.cyan)
                        Spacer()
                        Text("\(ln["freezes"].int)/\(ln["max_freezes"].int)").monospacedDigit()
                    }
                    Button {
                        core.cmd(["cmd": "learn_buy", "item": "freeze"])
                    } label: {
                        Label(T("Buy a freeze") + " · \(ln["price_freeze"].int) 💎", systemImage: "cart")
                    }
                    .disabled(ln["freezes"].int >= ln["max_freezes"].int || ln["gems"].int < ln["price_freeze"].int)
                }
            }
            .navigationTitle(T("Streak"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct ShopSheet: View {
    private var core: Core { Core.shared }
    var body: some View {
        let ln = core.learn, r = ln["gem_rules"]
        NavigationStack {
            List {
                Section {
                    Label("\(ln["gems"].int) " + T("gems"), systemImage: "diamond.fill").font(.title3.weight(.bold)).foregroundStyle(.cyan)
                }
                Section(T("Shop")) {
                    item("heart.fill", .red, T("Refill hearts"), ln["price_refill"].int, "refill",
                         disabled: ln["unlimited"].bool || ln["hearts"].int >= ln["max_hearts"].int)
                    item("snowflake", .cyan, T("Streak freeze"), ln["price_freeze"].int, "freeze",
                         disabled: ln["freezes"].int >= ln["max_freezes"].int)
                    item("bolt.fill", .yellow, T("Double XP") + " · \(r["boost_minutes"].int) min", ln["price_boost"].int, "boost",
                         disabled: ln["boost_left"].int > 0)
                    if ln["boost_left"].int > 0 {
                        Text(T("Double XP for %1 more minutes").replacingOccurrences(of: "%1", with: "\(max(1, ln["boost_left"].int / 60))"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section(T("How to earn gems")) {
                    rule(T("Finish a lesson"), r["lesson"].int)
                    rule(T("A lesson with no mistakes"), r["perfect"].int)
                    rule(T("A daily quest"), r["quest_max"].int)
                    rule(T("An achievement"), r["achievement"].int)
                    rule(T("Today's chest"), r["chest_max"].int)
                }
            }
            .navigationTitle(T("Shop"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func item(_ icon: String, _ c: Color, _ title: String, _ price: Int, _ key: String, disabled: Bool) -> some View {
        Button { core.cmd(["cmd": "learn_buy", "item": key]) } label: {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(c)
                Spacer()
                Text("\(price) 💎").font(.subheadline.weight(.bold)).foregroundStyle(.primary)
            }
            .frame(minHeight: Grid.touch)
        }
        .disabled(disabled || core.learn["gems"].int < price)
    }

    private func rule(_ t: String, _ g: Int) -> some View {
        HStack { Text(t); Spacer(); Text("+\(g) 💎").foregroundStyle(.secondary) }
    }
}

private struct HeartsSheet: View {
    private var core: Core { Core.shared }
    var body: some View {
        let ln = core.learn
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 6) {
                        ForEach(0..<max(1, ln["max_hearts"].int), id: \.self) { i in
                            Image(systemName: i < ln["hearts"].int || ln["unlimited"].bool ? "heart.fill" : "heart")
                                .foregroundStyle(.red).font(.title2)
                        }
                    }
                    if !ln["unlimited"].bool && ln["hearts"].int < ln["max_hearts"].int && ln["next_heart"].int > 0 {
                        Text(T("Next heart in %1 min").replacingOccurrences(of: "%1", with: "\(max(1, ln["next_heart"].int / 60))"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button { core.cmd(["cmd": "learn_buy", "item": "refill"]) } label: {
                        Label(T("Refill hearts") + " · \(ln["price_refill"].int) 💎", systemImage: "heart.circle.fill")
                    }
                    .disabled(ln["unlimited"].bool || ln["gems"].int < ln["price_refill"].int || ln["hearts"].int >= ln["max_hearts"].int)
                    Button { core.cmd(["cmd": "learn_practice", "mode": "hearts"]) } label: {
                        Label(T("Practise to earn a heart"), systemImage: "dumbbell.fill")
                    }
                    .disabled(!ln["can_practice"].bool)
                    Toggle(T("Unlimited hearts"), isOn: Binding(get: { ln["unlimited"].bool },
                                                                 set: { core.set("general.learn_unlimited_hearts", $0) }))
                }
            }
            .navigationTitle(T("Hearts"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct GoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        let ln = core.learn
        NavigationStack {
            List {
                Section {
                    AraraSays(mood: "happy", text: T("How much do you want to study each day?"))
                }
                Section {
                    ForEach(ln["goals"].arr.map(\.int), id: \.self) { g in
                        Button {
                            core.cmd(["cmd": "learn_set_goal", "xp": g])
                            dismiss()
                        } label: {
                            HStack {
                                Text(name(g)).foregroundStyle(.primary)
                                Spacer()
                                Text("\(g) XP").foregroundStyle(.secondary)
                                if ln["goal"].int == g { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                            .frame(minHeight: Grid.touch)
                        }
                    }
                }
            }
            .navigationTitle(T("Daily goal"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func name(_ g: Int) -> String {
        g <= 10 ? T("Casual") : g <= 20 ? T("Regular") : g <= 30 ? T("Serious") : T("Intense")
    }
}

/// The Pomodoro of Study mode (core `pomodoro` state, `pomo` command).
private struct PomodoroSheet: View {
    @State private var p: JSON = .null
    @State private var now = Date()
    private var core: Core { Core.shared }
    private var tz: Int { TimeZone.current.secondsFromGMT() / 60 }

    var body: some View {
        let left = p["running"].bool ? max(0, p["endsAt"].num / 1000 - now.timeIntervalSince1970) : p["left"].num
        let length = max(1, p["length"].num)
        NavigationStack {
            VStack(spacing: 24) {
                Text(phaseName(p["phase"].str)).font(.title3.weight(.semibold))
                ZStack {
                    Circle().stroke(Color.red.opacity(0.15), lineWidth: 16)
                    Circle().trim(from: 0, to: CGFloat(left / length))
                        .stroke(phaseColor, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(String(format: "%02d:%02d", Int(left) / 60, Int(left) % 60))
                        .font(.system(size: 48, weight: .bold).monospacedDigit())
                }
                .frame(width: 220, height: 220)
                Text(T("Today") + ": \(p["todayPomos"].int) 🍅  ·  " + T("Round") + " \(p["done"].int % max(1, p["rounds"].int) + 1)/\(p["rounds"].int)")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: Grid.gutter) {
                    Button { send("reset") } label: { Image(systemName: "arrow.counterclockwise").frame(width: 48, height: 48) }
                        .modifier(PlainGlass()).accessibilityLabel(T("Reset"))
                    Button { send("toggle") } label: {
                        Label(p["running"].bool ? T("Pause") : T("Start"), systemImage: p["running"].bool ? "pause.fill" : "play.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .tint(phaseColor)
                    .modifier(ProminentGlass())
                    Button { send("skip") } label: { Image(systemName: "forward.end.fill").frame(width: 48, height: 48) }
                        .modifier(PlainGlass()).accessibilityLabel(T("Skip"))
                }
            }
            .pageMargins()
            .padding(.vertical, 16)
            .navigationTitle("Pomodoro")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            while !Task.isCancelled {
                p = await core.state("pomodoro")
                now = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var phaseColor: Color { p["phase"].str == "focus" || p["phase"].str.isEmpty ? .red : .green }

    private func phaseName(_ s: String) -> String {
        switch s {
        case "short": return T("Short break")
        case "long": return T("Long break")
        default: return T("Focus")
        }
    }

    private func send(_ op: String) {
        core.cmd(["cmd": "pomo", "op": op, "tz": tz])
    }
}
