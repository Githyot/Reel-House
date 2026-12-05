import Charts
import SwiftUI

/// Study time (same as Qt's StudyTime page): totals, streak, a chart by day / week / month / year with
/// earlier periods, the split by activity, and a CSV export to share.
struct StudyTimeScreen: View {
    @State private var st: JSON = .null
    @State private var period = "week"
    @State private var offset = 0
    @State private var csv: URL?
    private var core: Core { Core.shared }
    private var tz: Int { TimeZone.current.secondsFromGMT() / 60 }

    var body: some View {
        List {
            if st.isNull {
                HStack(spacing: 8) { ProgressView(); Text(T("Loading…")).foregroundStyle(.secondary) }
            } else {
                Section {
                    LabeledContent(T("Today"), value: dur(st["today"].int))
                    LabeledContent(T("This week"), value: dur(st["week"].int))
                    LabeledContent(T("This month"), value: dur(st["month"].int))
                    LabeledContent(T("This year"), value: dur(st["year"].int))
                    LabeledContent(T("Streak"), value: "\(st["streak"].int) · " + T("longest") + " \(st["longest"].int)")
                    LabeledContent(T("Pomodoros today"), value: "\(st["todayPomos"].int)")
                }
                let v = st["view"]
                Section {
                    Picker(T("Period"), selection: $period) {
                        Text(T("Day")).tag("day"); Text(T("Week")).tag("week")
                        Text(T("Month")).tag("month"); Text(T("Year")).tag("year")
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Button { offset -= 1 } label: { Image(systemName: "chevron.left").frame(width: Grid.touch, height: Grid.touch) }
                            .accessibilityLabel(T("Earlier"))
                        Spacer()
                        Text(v["start"].str == v["end"].str ? v["start"].str : v["start"].str + " – " + v["end"].str)
                            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer()
                        Button { offset += 1 } label: { Image(systemName: "chevron.right").frame(width: Grid.touch, height: Grid.touch) }
                            .disabled(offset >= 0)
                            .accessibilityLabel(T("Later"))
                    }
                    .buttonStyle(.borderless)
                    Chart(Array(v["bars"].arr.enumerated()), id: \.offset) { i, b in
                        BarMark(x: .value("", label(b, i)), y: .value(T("Minutes"), b["secs"].num / 60))
                            .foregroundStyle(b["current"].bool ? Color.accentColor : Color.accentColor.opacity(0.5))
                    }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.caption2) } }
                    .frame(height: 180)
                    LabeledContent(T("Total"), value: dur(v["total"].int))
                    LabeledContent(T("Average per day"), value: dur(v["avg"].int))
                    LabeledContent(T("Days studied"), value: "\(v["studied"].int)")
                    if !v["change"].isNull {
                        LabeledContent(T("Compared with before"), value: "\(v["change"].int > 0 ? "+" : "")\(v["change"].int)%")
                    }
                }
                Section(T("By activity")) {
                    ForEach(v["split"].arr.filter { $0["secs"].int > 0 }, id: \.self) { a in
                        LabeledContent(activity(a["id"].str), value: dur(a["secs"].int))
                    }
                }
                Section {
                    if let csv {
                        ShareLink(item: csv) { Label(T("Share the CSV file"), systemImage: "square.and.arrow.up") }
                            .frame(minHeight: Grid.touch)
                    } else {
                        Button {
                            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("reelhouse-study-time.csv")
                            core.cmd(["cmd": "studytime_export", "path": path]) { _ in csv = URL(fileURLWithPath: path) }
                        } label: { Label(T("Export as CSV"), systemImage: "tablecells") }
                            .frame(minHeight: Grid.touch)
                    }
                }
            }
        }
        .navigationTitle(T("Study time"))
        .task(id: "\(period)|\(offset)") {
            core.cmd(["cmd": "studytime_view", "period": period, "offset": offset, "tz": tz])
            try? await Task.sleep(for: .milliseconds(150))
            st = await core.state("studytime")
        }
        .onChange(of: period) { _, _ in offset = 0 }
    }

    private func label(_ b: JSON, _ i: Int) -> String {
        if !b["hour"].isNull { return "\(b["hour"].int)h" }
        if !b["month"].isNull { return "\(b["month"].int)" }
        let d = b["date"].str
        return d.count >= 10 ? String(d.suffix(2)) : "\(i + 1)"
    }

    private func activity(_ id: String) -> String {
        switch id {
        case "review": return T("Flashcards")
        case "lesson": return T("Lessons")
        case "quiz": return T("Quizzes")
        case "pomodoro": return T("Pomodoro")
        default: return T("Study")
        }
    }

    private func dur(_ secs: Int) -> String {
        let h = secs / 3600, m = (secs % 3600) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }
}
