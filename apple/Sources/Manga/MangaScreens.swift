import SwiftUI

/// A manga / comic series as the core describes it (id, title, cover, description, status, year, tags, authors).
struct Series: Identifiable, Hashable {
    let json: JSON
    var id: String { json["id"].str }
    var title: String { json["title"].str }
    var cover: URL? { json["cover"].url }
}

enum MangaRoute: Hashable { case series(id: String) }

/// The Images mode (manga, comics) and the Text mode (novels) share their pages: the same shapes in the core, under
/// `manga` and `manga.novels`, with commands named manga_… and novel_….
enum Shelf: Hashable {
    case manga, novel
    var prefix: String { self == .manga ? "manga" : "novel" }
    @MainActor var root: JSON { self == .manga ? Core.shared.manga : Core.shared.manga["novels"] }
    func cmd(_ name: String) -> String { prefix + "_" + name }
}

extension Core {
    var mangaReaderOpen: Bool { !manga["reader"].isNull }
    var novelReaderOpen: Bool { !manga["novels"]["reader"].isNull }

    func openSeries(_ s: Series, shelf: Shelf, path: Binding<[MangaRoute]>) {
        cmd(["cmd": shelf.cmd("open"), "series": s.json.any])
        path.wrappedValue.append(.series(id: s.id))
    }
}

/// A cover with its title under it (2:3), like the posters of the Video mode.
struct CoverCard: View {
    let s: Series
    var width: CGFloat
    var badge: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RemoteImage(url: s.cover)
                .frame(width: width, height: width * Grid.posterRatio)
                .clipShape(RoundedRectangle(cornerRadius: Grid.cardRadius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule()).padding(6)
                    }
                }
            Text(s.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
                .frame(width: width, height: 36, alignment: .topLeading)
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }
}

/// Covers in three columns between the margins.
struct CoverGrid<Footer: View>: View {
    let items: [Series]
    let shelf: Shelf
    @Binding var path: [MangaRoute]
    var badges: [String: Int] = [:]
    @ViewBuilder var footer: () -> Footer

    @State private var width: CGFloat = Grid.screen.width

    var body: some View {
        // the width is read without a GeometryReader around the scroll view (that one kept the last row under the
        // tab bar: the scroll view lost the bar's safe area)
        let w = max(80, (width - 2 * Grid.margin - 4 * Grid.gutter) / 3)
        ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: Grid.gutter * 2, alignment: .top), count: 3),
                          alignment: .leading, spacing: Grid.rowSpacing) {
                    ForEach(items) { s in
                        Button { Core.shared.openSeries(s, shelf: shelf, path: $path) } label: { CoverCard(s: s, width: w, badge: badges[s.id] ?? 0) }
                            .buttonStyle(PressableStyle())
                    }
                }
                .pageMargins()
                .padding(.vertical, 16)
                footer()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Explore (Images mode): the titles of a source, popular or latest, and the search; the source is chosen in the bar.
struct MangaExploreScreen: View {
    var shelf: Shelf = .manga
    @State private var path: [MangaRoute] = []
    @State private var query = ""
    @State private var what = "popular"
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack(path: $path) {
            let list = shelf.root["list"]
            let items = list["items"].arr.map(Series.init)
            CoverGrid(items: items, shelf: shelf, path: $path) {
                if list["loading"].bool {
                    ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24)
                } else if list["more"].bool {
                    Button(T("Load more")) { core.cmd(["cmd": shelf.cmd("more")]) }.modifier(PlainGlass()).padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                } else if items.isEmpty {
                    VStack(spacing: 12) {
                        AraraEmpty(mood: list["error"].isNull ? "sleep" : "sad", title: T("Nothing here yet"),
                                   message: list["error"].text.map(friendly) ?? T("Add an extension source in Preferences."))
                        NavigationLink { SourcesManagerScreen(shelf: shelf) } label: {
                            Label(shelf == .manga ? T("Extensions") : T("Plugins"), systemImage: "puzzlepiece.extension")
                                .frame(minHeight: Grid.touch).padding(.horizontal, 16)
                        }
                        .modifier(PlainGlass())
                    }
                }
            }
            .navigationTitle(T("Explore"))
            .searchable(text: $query, prompt: T("Search this source"))
            .onSubmit(of: .search) { core.cmd(["cmd": shelf.cmd("browse"), "what": "search", "text": query]) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SourceMenu(shelf: shelf) }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SourcesManagerScreen(shelf: shelf) } label: { Image(systemName: "puzzlepiece.extension") }
                        .accessibilityLabel(shelf == .manga ? T("Extensions") : T("Plugins"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("", selection: $what) {
                        Text(T("Popular")).tag("popular")
                        Text(T("Latest")).tag("latest")
                    }
                    .pickerStyle(.menu)
                }
            }
            .onChange(of: what) { _, w in core.cmd(["cmd": shelf.cmd("browse"), "what": w]) }
            .task { if shelf.root["list"]["items"].arr.isEmpty { core.cmd(["cmd": shelf.cmd("browse"), "what": what]) } }
            .navigationDestination(for: MangaRoute.self) { r in
                if case .series(let id) = r { SeriesScreen(id: id, shelf: shelf, path: $path) }
            }
        }
        .onChange(of: path.count) { old, new in if new < old { core.cmd(["cmd": shelf.cmd("close")]) } }
    }
}

/// The source of Explore (the user's extensions; none come with the app).
struct SourceMenu: View {
    let shelf: Shelf
    private var core: Core { Core.shared }
    var body: some View {
        let sources = shelf.root["sources"].arr
        let cur = shelf.root["source"].str
        Menu {
            ForEach(sources, id: \.self) { s in
                Button { core.cmd(["cmd": shelf.cmd("set_source"), "id": s["id"].str]) } label: {
                    let name = s["name"].str + (s["code"].text.map { " (\($0.uppercased()))" } ?? "")
                    if s["id"].str == cur { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: {
            Label(sources.first { $0["id"].str == cur }?["name"].text ?? T("Source"), systemImage: "chevron.down")
                .labelStyle(TitleTrailingIcon())
                .font(.headline)
        }
    }
}

/// The shelf (Images mode library): the series added, with their unread chapters, and the recent reading.
struct MangaLibraryScreen: View {
    var shelf: Shelf = .manga
    @State private var path: [MangaRoute] = []
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack(path: $path) {
            let lib = shelf.root["library"].arr
            let items = lib.map(Series.init)
            let badges = Dictionary(lib.map { ($0["id"].str, $0["unread"].int) }, uniquingKeysWith: { a, _ in a })
            Group {
                if items.isEmpty {
                    AraraEmpty(mood: "think", title: T("Your library is empty"), message: T("Add series with + on their page."))
                } else {
                    CoverGrid(items: items, shelf: shelf, path: $path, badges: badges) { EmptyView() }
                }
            }
            .navigationTitle(T("Library"))
            .toolbar {
                if shelf == .manga {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { core.cmd(["cmd": "manga_refresh_library"]) } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel(T("Check for new chapters"))
                    }
                }
            }
            .navigationDestination(for: MangaRoute.self) { r in
                if case .series(let id) = r { SeriesScreen(id: id, shelf: shelf, path: $path) }
            }
        }
        .onChange(of: path.count) { old, new in if new < old { core.cmd(["cmd": shelf.cmd("close")]) } }
    }
}

/// A series: cover, facts, description, the chapters; Read / Continue at the bottom (thumb zone).
struct SeriesScreen: View {
    let id: String
    var shelf: Shelf = .manga
    @Binding var path: [MangaRoute]
    @State private var moreText = false
    @State private var newestFirst = false
    private var core: Core { Core.shared }
    private var v: JSON { shelf.root["view"]["series"]["id"].str == id ? shelf.root["view"] : .null }

    var body: some View {
        let s = v["series"]
        let chapters = v["chapters"].arr
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    RemoteImage(url: s["cover"].url)
                        .frame(width: 112, height: 168)
                        .clipShape(RoundedRectangle(cornerRadius: Grid.cardRadius, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s["title"].str).font(.title3.weight(.bold)).lineLimit(4).minimumScaleFactor(0.7)
                            .fixedSize(horizontal: false, vertical: true)
                        let facts = [s["authors"].arr.map { $0.str }.joined(separator: ", "), s["status"].str, s["year"].int > 0 ? "\(s["year"].int)" : ""].filter { !$0.isEmpty }
                        ForEach(facts, id: \.self) { f in Text(f).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
                .listRowInsets(EdgeInsets(top: 12, leading: Grid.margin, bottom: 12, trailing: Grid.margin))
                if let d = s["description"].text {
                    Text(d).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(moreText ? nil : 4)
                        .onTapGesture { withAnimation { moreText.toggle() } }
                }
            }
            Section {
                if v["loading"].bool && chapters.isEmpty { HStack { ProgressView(); Text(T("Loading…")).foregroundStyle(.secondary) } }
                if let e = v["error"].text { Text(e).font(.footnote).foregroundStyle(.red) }
                ForEach(newestFirst ? chapters : chapters.reversed(), id: \.self) { ch in
                    Button { core.cmd(["cmd": shelf.cmd("read"), "id": ch["id"].str]) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ch["label"].text ?? ch["title"].str)
                                    .font(.subheadline.weight(ch["current"].bool ? .bold : .regular))
                                    .foregroundStyle(ch["read"].bool ? .secondary : .primary)
                                    .lineLimit(2)
                                let sub = [ch["published"].str.prefix(10).description, ch["group"].str, ch["current"].bool && ch["page"].int > 0 ? T("Page") + " \(ch["page"].int)" : ""].filter { !$0.isEmpty }
                                if !sub.isEmpty { Text(sub.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                            if ch["read"].bool { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
                        }
                        .frame(minHeight: Grid.touch)
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button { core.cmd(["cmd": shelf.cmd("mark"), "series": id, "id": ch["id"].str, "read": !ch["read"].bool]) } label: {
                            Label(ch["read"].bool ? T("Unread") : T("Read"), systemImage: ch["read"].bool ? "eye.slash" : "eye")
                        }
                        .tint(.accentColor)
                    }
                }
            } header: {
                HStack {
                    Text("\(chapters.count) " + T("chapters"))
                    Spacer()
                    Button { newestFirst.toggle() } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel(T("Order"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { core.cmd(["cmd": shelf.cmd("toggle_library"), "series": s.any]) } label: {
                    Image(systemName: s["inLibrary"].bool ? "checkmark.circle.fill" : "plus.circle")
                }
                .accessibilityLabel(T("My list"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            let cur = chapters.first { $0["current"].bool } ?? chapters.last { !$0["read"].bool } ?? chapters.last
            if let cur {
                VStack(spacing: 0) {
                    Divider()
                    PrimaryButton(title: (chapters.contains { $0["read"].bool } ? T("Continue") : T("Read")) + "  ·  " + (cur["label"].text ?? cur["title"].str),
                                  systemImage: "book.fill") {
                        core.cmd(["cmd": shelf.cmd("read"), "id": cur["id"].str])
                    }
                    .pageMargins()
                    .padding(.vertical, 8)
                }
                // a solid bar: the chapters scroll under it, never show through the button
                .background(.bar)
                .accessibilityIdentifier("series-actions")
            }
        }
        // the series page has its own bottom bar (Read): the tab bar steps aside, as on the title page of a video
        .toolbar(.hidden, for: .tabBar)
        .overlay { if v.isNull { ProgressView() } }
    }
}
