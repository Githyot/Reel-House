import Charts
import SwiftUI
import WebKit

// The rest of the Study mode on the iPhone, as the computer app's StudyPage: a deck's statistics, the card browser
// (search, edit, delete), the AnkiWeb account (sync) and AnkiWeb's shared decks (search, look, download).

// MARK: statistics

struct StudyStatsScreen: View {
    let deck: JSON
    private var core: Core { Core.shared }

    var body: some View {
        let st = core.study["stats"]
        List {
            if st.isNull {
                HStack(spacing: 8) { ProgressView(); Text(T("Loading…")).foregroundStyle(.secondary) }
            } else {
                Section {
                    AraraSays(mood: st["today"].int > 0 ? "happy" : "think", moment: st["today"].int > 0 ? "review" : "idle")
                }
                Section(T("Today")) {
                    LabeledContent(T("Reviews"), value: "\(st["today"].int)")
                    LabeledContent(T("Again"), value: "\(st["todayAgain"].int)")
                    LabeledContent(T("Retention"), value: "\(Int((st["retention"].num * 100).rounded()))%")
                    LabeledContent(T("All reviews"), value: "\(st["totalReviews"].int)")
                }
                Section(T("Reviews in the last 30 days")) {
                    bars(st["last30"].arr.map { $0.int }, label: T("Reviews"), past: true)
                }
                Section(T("Due in the next days")) {
                    bars(st["forecast"].arr.map { $0.int }, label: T("Cards"), past: false)
                }
                Section(T("Cards")) {
                    count(T("New"), st["new"].int, .blue)
                    count(T("Learning"), st["learning"].int, .red)
                    count(T("Young"), st["young"].int, .green)
                    count(T("Mature"), st["mature"].int, Color(hex: 0x2E7D32))
                    count(T("Suspended"), st["suspended"].int, .secondary)
                }
            }
        }
        .navigationTitle(deck["short"].text ?? deck["name"].str)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { core.cmd(["cmd": "study_stats", "did": deck["id"].int]) { _ in Core.shared.refresh(["study"]) } }
        .onDisappear { core.cmd(["cmd": "study_stats_close"]) }
    }

    private func count(_ title: String, _ n: Int, _ c: Color) -> some View {
        HStack {
            Circle().fill(c).frame(width: 10, height: 10)
            Text(title)
            Spacer()
            Text("\(n)").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func bars(_ v: [Int], label: String, past: Bool) -> some View {
        Chart {
            ForEach(Array(v.enumerated()), id: \.offset) { i, n in
                BarMark(x: .value(T("Day"), past ? i - v.count + 1 : i), y: .value(label, n))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in AxisGridLine(); AxisValueLabel() }
        }
        .frame(height: 160)
        .padding(.vertical, 8)
        .accessibilityLabel(label)
    }
}

// MARK: card browser

struct CardBrowserScreen: View {
    let deck: JSON
    @State private var query = ""
    @State private var editing: JSON?
    private var core: Core { Core.shared }

    var body: some View {
        let b = core.study["browse"]
        List {
            ForEach(b["rows"].arr, id: \.self) { r in
                Button { editing = r } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r["front"].str).font(.body.weight(.medium)).lineLimit(2)
                        if let back = r["back"].text { Text(back).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        HStack(spacing: 6) {
                            Text(T(kindName(r["kind"].str))).font(.caption.weight(.semibold)).foregroundStyle(kindColor(r["kind"].str))
                            if let due = r["due"].text { Text("· " + due).font(.caption).foregroundStyle(.secondary) }
                            if let d = r["deck"].text { Text("· " + d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                    .frame(minHeight: Grid.touch, alignment: .leading)
                }
                .foregroundStyle(.primary)
                .swipeActions {
                    Button(role: .destructive) { core.cmd(["cmd": "study_delete_note", "nid": r["nid"].int]) { _ in browse() } } label: {
                        Label(T("Delete"), systemImage: "trash")
                    }
                }
            }
            if !b.isNull && b["rows"].arr.isEmpty {
                AraraEmpty(mood: "think", title: T("No cards found")).listRowBackground(Color.clear)
            }
        }
        .searchable(text: $query, prompt: T("Search the cards"))
        .onSubmit(of: .search) { browse() }
        .onChange(of: query) { _, q in if q.isEmpty { browse() } }
        .navigationTitle(T("Browse"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { browse() }
        .onDisappear { core.cmd(["cmd": "study_browse_close"]) }
        .sheet(item: Binding(get: { editing.map { IdentifiedNote(json: $0) } }, set: { editing = $0?.json })) { e in
            NoteEditor(note: e.json) { browse() }
        }
    }

    private func browse() {
        core.cmd(["cmd": "study_browse", "did": deck["id"].int, "q": query]) { _ in Core.shared.refresh(["study"]) }
    }
    private func kindName(_ k: String) -> String { k == "new" ? "New" : (k == "review" ? "Review" : "Learning") }
    private func kindColor(_ k: String) -> Color { k == "new" ? .blue : (k == "review" ? .green : .red) }
}

struct IdentifiedNote: Identifiable {
    let json: JSON
    var id: Int { json["nid"].int }
}

/// The fields of a note, changed and saved.
struct NoteEditor: View {
    let note: JSON
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var fields: [String] = []
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(fields.indices, id: \.self) { i in
                    Section(i == 0 ? T("Front") : (i == 1 ? T("Back") : "\(i + 1)")) {
                        TextField("", text: $fields[i], axis: .vertical).lineLimit(1...8)
                    }
                }
            }
            .navigationTitle(T("Edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Save")) {
                        core.cmd(["cmd": "study_edit_note", "nid": note["nid"].int, "fields": fields]) { _ in saved() }
                        dismiss()
                    }
                }
            }
            .onAppear { fields = note["fields"].arr.map { $0.str } }
        }
    }
}

// MARK: AnkiWeb

/// The AnkiWeb account: sign in, sync the collection both ways, and the shared decks.
struct AnkiWebScreen: View {
    @State private var user = ""
    @State private var pass = ""
    private var core: Core { Core.shared }

    var body: some View {
        let a = core.study["ankiweb"]
        Form {
            if a["logged"].bool {
                Section {
                    LabeledContent(T("Account"), value: a["user"].str)
                    Button {
                        core.cmd(["cmd": "ankiweb_sync"])
                    } label: {
                        HStack {
                            Label(T("Sync now"), systemImage: "arrow.triangle.2.circlepath")
                            if a["busy"].bool { Spacer(); ProgressView() }
                        }
                        .frame(minHeight: Grid.touch)
                    }
                    .disabled(a["busy"].bool)
                    if let s = a["status"].text { Text(T(s)).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    LabeledContent(T("Due today"), value: "\(a["due"].int)")
                    LabeledContent(T("Reviewed today"), value: "\(a["reviewedToday"].int)")
                    LabeledContent(T("Cards"), value: "\(a["cards"].int)")
                }
                Section {
                    Button(T("Sign out"), role: .destructive) { core.cmd(["cmd": "ankiweb_logout"]) { _ in Core.shared.refresh(["study"]) } }
                }
            } else {
                Section {
                    TextField(T("Email"), text: $user).textContentType(.username).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(T("Password"), text: $pass).textContentType(.password)
                    Button(T("Sign in")) {
                        core.cmd(["cmd": "ankiweb_login", "user": user.trimmingCharacters(in: .whitespaces), "pass": pass]) { _ in
                            Core.shared.refresh(["study"])
                        }
                        pass = ""
                    }
                    .disabled(user.isEmpty || pass.isEmpty || a["busy"].bool)
                    if let s = a["status"].text { Text(T(s)).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text(T("Your decks and reviews stay the same on the phone, the computer and AnkiWeb."))
                }
            }
            Section {
                NavigationLink { SharedDecksScreen() } label: { Label(T("Shared decks"), systemImage: "square.stack.3d.down.right") }
            }
        }
        .navigationTitle("AnkiWeb")
        .task { core.refresh(["study"]) }
    }
}

// MARK: shared decks

struct SharedDecksScreen: View {
    @State private var query = ""
    private var core: Core { Core.shared }

    var body: some View {
        let s = core.shared
        List {
            if s["loading"].bool {
                HStack(spacing: 8) { ProgressView(); Text(T("Searching…")).foregroundStyle(.secondary) }
            }
            if let e = s["error"].text { Text(T(e)).foregroundStyle(.secondary) }
            let dl = s["dl"]
            if !dl.isNull {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dl["title"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(dl["stage"].str == "import" ? T("Importing…") : T("Downloading…")).font(.caption).foregroundStyle(.secondary)
                        if dl["pct"].num >= 0 { ProgressView(value: dl["pct"].num, total: 100) } else { ProgressView() }
                    }
                }
            }
            if !s["searched"].bool {
                // the front page: the categories
                ForEach(Array(s["categories"].arr.enumerated()), id: \.offset) { _, g in
                    Section(T(g["label"].str)) {
                        ForEach(Array(g["items"].arr.enumerated()), id: \.offset) { _, c in
                            Button(T(c["label"].str)) { search(cat: c["key"].str, page: 0) }
                                .frame(minHeight: Grid.touch)
                        }
                    }
                }
            } else {
                Section {
                    ForEach(s["results"].arr, id: \.self) { r in
                        NavigationLink { SharedDeckInfoScreen(id: r["id"].int) } label: { SharedRow(r: r) }
                    }
                } header: {
                    HStack {
                        Text([s["catLabel"].text.map { T($0) }, "\(s["total"].int)"].compactMap { $0 }.joined(separator: " · "))
                        Spacer()
                        Menu {
                            Picker(T("Sort"), selection: Binding(get: { s["sort"].str }, set: { search(cat: s["cat"].str, page: 0, sort: $0) })) {
                                Text(T("Rating")).tag("rating")
                                Text(T("Newest")).tag("modified")
                                Text(T("Most cards")).tag("notes")
                                Text(T("Name")).tag("title")
                            }
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel(T("Sort"))
                    }
                }
                if s["pages"].int > 1 {
                    HStack {
                        Button { search(cat: s["cat"].str, page: s["page"].int - 1) } label: { Image(systemName: "chevron.left").frame(width: Grid.touch, height: Grid.touch) }
                            .disabled(s["page"].int <= 0)
                        Spacer()
                        Text("\(s["page"].int + 1) / \(s["pages"].int)").monospacedDigit()
                        Spacer()
                        Button { search(cat: s["cat"].str, page: s["page"].int + 1) } label: { Image(systemName: "chevron.right").frame(width: Grid.touch, height: Grid.touch) }
                            .disabled(s["page"].int + 1 >= s["pages"].int)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .searchable(text: $query, prompt: T("Search the shared decks"))
        .onSubmit(of: .search) { search(cat: "", page: 0) }
        .onChange(of: query) { _, q in if q.isEmpty { search(cat: "", page: 0) } }
        .navigationTitle(T("Shared decks"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { SharedBrowser.enter() }
        .onDisappear { SharedBrowser.leave() }
    }

    private func search(cat: String, page: Int, sort: String? = nil) {
        core.cmd(["cmd": "shared_search", "q": query, "cat": cat, "page": page, "sort": sort ?? core.shared["sort"].str]) { _ in
            Core.shared.refresh(["shared"])
        }
    }
}

private struct SharedRow: View {
    let r: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(r["title"].str).font(.body.weight(.medium)).lineLimit(2)
            HStack(spacing: 10) {
                if r["score"].int >= 0 { Label("\(r["score"].int)%", systemImage: "hand.thumbsup").foregroundStyle(.green) }
                Label("\(r["notes"].int)", systemImage: "rectangle.on.rectangle")
                if r["audio"].int > 0 { Image(systemName: "speaker.wave.2") }
                if r["images"].int > 0 { Image(systemName: "photo") }
                Text(r["date"].str)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: Grid.touch, alignment: .leading)
    }
}

struct SharedDeckInfoScreen: View {
    let id: Int
    private var core: Core { Core.shared }

    var body: some View {
        let i = core.shared["info"]
        let ready = i["id"].int == id && !i["loading"].bool && i["error"].str.isEmpty && !i["title"].str.isEmpty
        let dl = core.shared["dl"]
        List {
            if !ready {
                if let e = i["error"].text, i["id"].int == id { Text(T(e)).foregroundStyle(.secondary) }
                else { HStack(spacing: 8) { ProgressView(); Text(T("Loading…")).foregroundStyle(.secondary) } }
            } else {
                Section {
                    Text(i["title"].str).font(.title3.weight(.bold))
                    HStack(spacing: 12) {
                        if i["score"].int >= 0 { Label("\(i["score"].int)%", systemImage: "hand.thumbsup").foregroundStyle(.green) }
                        Label("\(i["notes"].int)", systemImage: "rectangle.on.rectangle")
                        Text(i["size"].str)
                        Text(i["date"].str)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Button {
                        core.cmd(["cmd": "shared_download", "id": id]) { _ in Core.shared.refresh(["shared"]) }
                    } label: {
                        Label(T("Download to Study"), systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity, minHeight: Grid.touch)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!dl.isNull || core.shared["importing"].bool)
                    if !dl.isNull, dl["id"].int == id {
                        if dl["pct"].num >= 0 { ProgressView(value: dl["pct"].num, total: 100) } else { ProgressView() }
                    }
                }
                if let html = i["html"].text {
                    Section(T("Description")) { Text(SharedDeckInfoScreen.plain(html)).font(.subheadline) }
                }
                let samples = i["samples"].arr
                if !samples.isEmpty {
                    Section(T("Sample cards")) {
                        ForEach(Array(samples.enumerated()), id: \.offset) { _, smp in
                            VStack(alignment: .leading, spacing: 8) {
                                SampleCard(html: SharedDeckInfoScreen.sampleHTML(smp))
                                // the sample's sounds, played by the core (Qt does the same)
                                let sounds = smp["sounds"].arr.map(\.str)
                                if !sounds.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(Array(sounds.enumerated()), id: \.offset) { _, u in
                                            Button { core.cmd(["cmd": "shared_play", "url": u]) } label: {
                                                Image(systemName: "speaker.wave.2.fill").frame(width: Grid.touch, height: Grid.touch)
                                            }
                                            .buttonStyle(.borderless)
                                            .accessibilityLabel(T("Play the sound"))
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                let reviews = i["reviews"].arr
                if !reviews.isEmpty {
                    Section(T("Reviews")) {
                        ForEach(Array(reviews.enumerated()), id: \.offset) { _, r in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: r["up"].bool ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                    .foregroundStyle(r["up"].bool ? .green : .red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r["body"].str).font(.subheadline)
                                    Text(r["date"].str).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        // the last section clear of the floating tab bar
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(T("Shared deck"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            SharedBrowser.enter()
            core.cmd(["cmd": "shared_info", "id": id]) { _ in Core.shared.refresh(["shared"]) }
        }
        .onDisappear { SharedBrowser.leave() }
    }

    /// A sample note as a small card (AnkiWeb gives only the fields, not the note's template): the bookkeeping
    /// fields (ids, timestamps, numbers) and repeats are left out, furigana "漢字[かんじ]" becomes ruby, the first
    /// field is the big one and the pictures fit the width.
    static func sampleHTML(_ smp: JSON) -> String {
        var seen = Set<String>()
        var parts: [String] = []
        let skipNames = ["id", "guid", "uuid", "timestamp", "time", "sort", "index", "number", "no", "freq", "frequency", "tags"]
        for f in smp["fields"].arr {
            let name = f["name"].str, text = f["text"].str.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || skipNames.contains(name.lowercased()) { continue }
            if text.range(of: "^[0-9a-fA-F:.\\- ]+$", options: .regularExpression) != nil && text.contains(where: \.isNumber) { continue }
            let key = text.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression).lowercased()
                .replacingOccurrences(of: " ", with: "")
            if seen.contains(key) { continue }
            seen.insert(key)
            var h = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            h = h.replacingOccurrences(of: " ?([^\\s\\[\\]]+?)\\[([^\\]]+)\\]", with: "<ruby>$1<rt>$2</rt></ruby>", options: .regularExpression)
            h = h.replacingOccurrences(of: "\n", with: "<br>")
            parts.append(parts.isEmpty ? "<div class=main>\(h)</div>" : "<div class=f><span class=n>\(name)</span>\(h)</div>")
        }
        for img in smp["images"].arr.map(\.str) { parts.append("<img src=\"\(img)\">") }
        return parts.joined()
    }

    /// The description's HTML as plain text (paragraphs and line breaks kept).
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "</p>", with: "\n\n").replacingOccurrences(of: "</li>", with: "\n")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The shared-deck browser stays open in the core while any of its pages shows. Opening a deck's page hides the list
/// (its onDisappear runs after the new page's onAppear): closing the browser there forgot the deck being loaded and
/// left its page on "Loading…" forever. So the pages count in and out, and the browser closes only when none is left.
@MainActor
enum SharedBrowser {
    private static var pages = 0
    static func enter() {
        pages += 1
        Core.watchShared = true
        if pages == 1 { Core.shared.cmd(["cmd": "shared_open"]) { _ in Core.shared.refresh(["shared"]) } }
    }
    static func leave() {
        pages = max(0, pages - 1)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if pages == 0 { Core.watchShared = false; Core.shared.cmd(["cmd": "shared_close"]) }
        }
    }
}

/// A small HTML card that takes the height of its content (for the samples of a shared deck).
struct SampleCard: View {
    let html: String
    @State private var height: CGFloat = 80
    var body: some View {
        AutoHeightWeb(html: html, height: $height).frame(height: height)
    }
}

struct AutoHeightWeb: UIViewRepresentable {
    let html: String
    @Binding var height: CGFloat
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        w.navigationDelegate = context.coordinator
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.parent = self
        let key = html + (scheme == .dark ? "d" : "l")
        guard context.coordinator.last != key else { return }
        context.coordinator.last = key
        let ink = scheme == .dark ? "#f2f2f7" : "#1c1c1e"
        // the encoding is named twice (meta + load), so accents and kana never come out as Windows-1252 mojibake
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;padding:0;background:transparent;color:\(ink);font:-apple-system-body;font-size:16px;word-wrap:break-word}
        .main{font-size:26px;font-weight:600;margin-bottom:8px}.f{margin:4px 0}.n{display:block;font-size:11px;opacity:.55}
        rt{font-size:.5em;opacity:.8}img{max-width:100%;height:auto;border-radius:8px;margin-top:8px;display:block}</style>
        </head><body>\(html)</body></html>
        """
        w.load(Data(page.utf8), mimeType: "text/html", characterEncodingName: "utf-8", baseURL: URL(string: "about:blank")!)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: AutoHeightWeb
        var last = ""
        init(_ p: AutoHeightWeb) { parent = p }
        func webView(_ w: WKWebView, didFinish _: WKNavigation!) { measure(w); DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.measure(w) } }
        private func measure(_ w: WKWebView) {
            w.evaluateJavaScript("document.body.scrollHeight") { v, _ in
                if let h = v as? CGFloat, h > 0 { DispatchQueue.main.async { self.parent.height = h } }
                else if let n = v as? NSNumber { DispatchQueue.main.async { self.parent.height = CGFloat(truncating: n) } }
            }
        }
    }
}

// MARK: the search tab in the Study mode

/// The search tab in Study (HP 2026-12-06: films and series made no sense here): the decks whose name matches and
/// the cards of every deck whose text matches. A deck opens its review; a card opens its editor.
struct StudySearchScreen: View {
    @State private var query = ""
    @State private var editing: JSON?
    @FocusState private var searching: Bool
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            let q = query.trimmingCharacters(in: .whitespaces)
            let decks = q.isEmpty ? [] : core.study["decks"].arr.filter { $0["name"].str.localizedCaseInsensitiveContains(q) }
            let rows = q.isEmpty ? [] : core.study["browse"]["rows"].arr
            List {
                if q.isEmpty {
                    AraraEmpty(mood: "idle", title: T("Search"), message: T("Decks and cards")).listRowBackground(Color.clear)
                } else if decks.isEmpty && rows.isEmpty {
                    AraraEmpty(mood: "think", title: T("Nothing found")).listRowBackground(Color.clear)
                }
                if !decks.isEmpty {
                    Section(T("Decks")) {
                        ForEach(decks, id: \.self) { d in
                            Button { core.cmd(["cmd": "study_open", "id": d["id"].int]) } label: {
                                HStack {
                                    Text(d["name"].str).lineLimit(2)
                                    Spacer(minLength: 8)
                                    Text("\(d["new"].int + d["learn"].int + d["review"].int)").foregroundStyle(.secondary).monospacedDigit()
                                }
                                .frame(minHeight: Grid.touch)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
                if !rows.isEmpty {
                    Section(T("Cards")) {
                        ForEach(rows, id: \.self) { r in
                            Button { editing = r } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r["front"].str).font(.body.weight(.medium)).lineLimit(2)
                                    if let back = r["back"].text { Text(back).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                                    if let d = r["deck"].text { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                .frame(minHeight: Grid.touch, alignment: .leading)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .navigationTitle(T("Search"))
            .searchable(text: $query, prompt: T("Search decks and cards"))
            .searchFocused($searching)
            .onSubmit(of: .search) { find() }
            .onChange(of: query) { _, q in if q.count >= 2 { find() } }
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if !TestEnv.grid { searching = true } } }
            .onDisappear { core.cmd(["cmd": "study_browse_close"]) }
            .sheet(item: Binding(get: { editing.map { IdentifiedNote(json: $0) } }, set: { editing = $0?.json })) { e in
                NoteEditor(note: e.json) { find() }
            }
        }
    }

    private func find() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        core.cmd(["cmd": "study_browse", "did": 0, "q": q]) { _ in Core.shared.refresh(["study"]) }
    }
}
