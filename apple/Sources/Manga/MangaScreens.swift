import SwiftUI
import PhotosUI
import UIKit

/// A manga / comic series as the core describes it (id, title, cover, description, status, year, tags, authors).
struct Series: Identifiable, Hashable {
    let json: JSON
    var id: String { json["id"].str }
    var title: String { json["title"].str }
    var cover: URL? { json["cover"].url }
}

enum MangaRoute: Hashable { case series(id: String), updates, history, marks }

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
                // 18 (adult content): the Brazilian rating square in the top left corner
                .overlay(alignment: .topLeading) {
                    if s.json["age"]["adult"].bool { AgeBadge(age: s.json["age"], size: 22).padding(6) }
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
    var menu: ((Series) -> AnyView)? = nil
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
                            .contextMenu { if let menu { menu(s) } }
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
    @State private var global = false
    @State private var passSite: URL?
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack(path: $path) {
            let list = shelf.root["list"]
            let items = list["items"].arr.map(Series.init)
            Group {
            if global {
                // the search goes to every source, answers grouped by source (HP 2026-12-06)
                SourceSearchResults(shelf: shelf, path: $path)
            } else {
            CoverGrid(items: items, shelf: shelf, path: $path) {
                if list["loading"].bool {
                    ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24)
                } else if list["more"].bool {
                    Button(T("Load more")) { core.cmd(["cmd": shelf.cmd("more")]) }.modifier(PlainGlass()).padding(.bottom, 24)
                        .frame(maxWidth: .infinity)
                } else if items.isEmpty {
                    VStack(spacing: 12) {
                        // what really happened, not "add an extension" when extensions are installed (HP 2026-12-06):
                        // the error of the list, else the state of the extensions, and the technical text under it
                        let noSources = shelf.root["sources"].arr.isEmpty
                        let status = shelf == .manga ? core.manga["status"].str : ""
                        let err = list["error"].text ?? (noSources && !status.isEmpty ? status : nil)
                        AraraEmpty(mood: err == nil ? "sleep" : "sad", title: T("Nothing here yet"),
                                   message: err.map(friendly) ?? (noSources ? (shelf == .manga ? T("Add an extension source in Preferences.") : T("Install a plugin in Preferences → Text.")) : ""))
                        if let err, friendly(err) != T(err) {
                            Text(err).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                .multilineTextAlignment(.center).pageMargins()
                        }
                        // a bot check (403 / Cloudflare): pass it in the browser, then the list is asked again
                        if shelf == .novel, let err, SitePass.needed(err),
                           let site = shelf.root["sources"].arr.first(where: { $0["id"].str == shelf.root["source"].str })?["site"].url {
                            Button { passSite = site } label: {
                                Label(T("Open the site to pass its check"), systemImage: "safari").frame(minHeight: Grid.touch).padding(.horizontal, 16)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button {
                            if shelf == .manga { core.cmd(["cmd": "suwayomi_enter"]) }
                            core.cmd(["cmd": shelf.cmd("browse"), "what": what])
                        } label: { Text(T("Try again")).frame(minHeight: Grid.touch).padding(.horizontal, 16) }
                        .modifier(PlainGlass())
                        NavigationLink { SourcesManagerScreen(shelf: shelf) } label: {
                            Label(shelf == .manga ? T("Extensions") : T("Plugins"), systemImage: "puzzlepiece.extension")
                                .frame(minHeight: Grid.touch).padding(.horizontal, 16)
                        }
                        .modifier(PlainGlass())
                    }
                }
            }
            }
            }
            .navigationTitle(T("Explore"))
            .sheet(item: $passSite) { site in
                SitePassSheet(site: site) { core.cmd(["cmd": shelf.cmd("browse"), "what": what]) }
            }
            .searchable(text: $query, prompt: shelf == .manga ? T("Search every extension") : T("Search every plugin"))
            .onSubmit(of: .search) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard !q.isEmpty else { return }
                global = true
                core.cmd(["cmd": shelf.cmd("search_all"), "text": q, "sources": shelf.searchIds])
            }
            .onChange(of: query) { _, q in
                if q.isEmpty && global { global = false; core.cmd(["cmd": shelf.cmd("search_all_close")]) }
            }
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
            .task {
                // the extensions are asked for whenever Images is shown (Qt's suwayomi_enter; without it the sources
                // were only read when the app started in Images, and Explore said none was installed)
                if shelf == .manga { core.cmd(["cmd": "suwayomi_enter"]) }
                if shelf.root["list"]["items"].arr.isEmpty { core.cmd(["cmd": shelf.cmd("browse"), "what": what]) }
            }
            .navigationDestination(for: MangaRoute.self) { r in
                if case .series(let id) = r { SeriesScreen(id: id, shelf: shelf, path: $path) }
            }
        }
        .onChange(of: path.count) { old, new in if new < old { core.cmd(["cmd": shelf.cmd("close")]) } }
    }
}

/// The source of Explore (the user's extensions; none come with the app). Favourite sources sit at the top (HP
/// 2026-12-16), and one can be the default: Explore opens on it when the app starts (Qt's pins, *_default).
struct SourceMenu: View {
    let shelf: Shelf
    private var core: Core { Core.shared }
    private var pinsKey: String { shelf == .manga ? "general.manga_pins" : "general.novel_pins" }
    private var defaultKey: String { shelf == .manga ? "general.manga_default" : "general.novel_default" }

    @ViewBuilder private func row(_ s: JSON, cur: String, def: String) -> some View {
        Button { core.cmd(["cmd": shelf.cmd("set_source"), "id": s["id"].str]) } label: {
            let name = s["name"].str + (s["code"].text.map { " (\($0.uppercased()))" } ?? "") + (s["id"].str == def ? " · " + T("default") : "")
            if s["id"].str == cur { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }

    var body: some View {
        let sources = shelf.root["sources"].arr
        let cur = shelf.root["source"].str
        let pins = shelf.root["pins"].arr.map(\.str)
        let def = shelf.root["defaultSource"].str
        let favs = pins.compactMap { p in sources.first { $0["id"].str == p } }
        Menu {
            // the source on screen: favourite it, make it the default
            if !cur.isEmpty {
                Section {
                    Button {
                        let next = pins.contains(cur) ? pins.filter { $0 != cur } : pins + [cur]
                        core.set(pinsKey, next)
                    } label: {
                        pins.contains(cur) ? Label(T("Remove from favourites"), systemImage: "star.slash") : Label(T("Add to favourites"), systemImage: "star")
                    }
                    Button {
                        core.set(defaultKey, def == cur ? "" : cur)
                    } label: {
                        def == cur ? Label(T("Stop opening on this source"), systemImage: "house.slash") : Label(T("Open on this source"), systemImage: "house")
                    }
                }
            }
            if !favs.isEmpty {
                Section(T("Favourites")) {
                    ForEach(favs, id: \.self) { s in row(s, cur: cur, def: def) }
                }
            }
            Section(favs.isEmpty ? "" : T("All sources")) {
                ForEach(sources.filter { !pins.contains($0["id"].str) }, id: \.self) { s in row(s, cur: cur, def: def) }
            }
        } label: {
            Label(sources.first { $0["id"].str == cur }?["name"].text ?? T("Source"), systemImage: "chevron.down")
                .labelStyle(TitleTrailingIcon())
                .font(.headline)
        }
        .onChange(of: core.g[shelf == .manga ? "manga_pins" : "novel_pins"]) { _, _ in core.refresh(["manga"]) }
        .onChange(of: core.g[shelf == .manga ? "manga_default" : "novel_default"]) { _, _ in core.refresh(["manga"]) }
    }
}

/// The shelf (Images mode library): the series added, with their unread chapters, and the recent reading.
struct MangaLibraryScreen: View {
    var shelf: Shelf = .manga
    @State private var path: [MangaRoute] = []
    @State private var query = ""
    @State private var category = ""
    @State private var askCategory = false
    @State private var newCategory = ""
    @State private var coverFor = ""
    @State private var askBook = false
    @State private var bookTitle = ""
    @State private var picking = false
    @State private var picked: PhotosPickerItem?
    @State private var options = false
    private var core: Core { Core.shared }

    private func go(_ r: MangaRoute) {
        options = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { path.append(r) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            let lib = shelf.root["library"].arr
            let pins = Set(core.g["manga_pins"].arr.map(\.str))
            let cats = shelf.root["categories"].arr.map(\.str)
            let shown = lib.filter { j in
                (category.isEmpty || j["categories"].arr.map(\.str).contains(category))
                    && (query.isEmpty || j["title"].str.localizedCaseInsensitiveContains(query))
            }
            // pinned series first (Qt: "pin to the top")
            let items = (shown.filter { pins.contains($0["id"].str) } + shown.filter { !pins.contains($0["id"].str) }).map(Series.init)
            let badges = Dictionary(lib.map { ($0["id"].str, $0["unread"].int) }, uniquingKeysWith: { a, _ in a })
            Group {
                if lib.isEmpty {
                    AraraEmpty(mood: "think", title: T("Your library is empty"), message: T("Add series with + on their page."))
                } else {
                    VStack(spacing: 0) {
                        if !cats.isEmpty { categoryBar(cats) }
                        CoverGrid(items: items, shelf: shelf, path: $path, badges: badges, menu: { s in AnyView(menu(s, cats: cats, pins: pins)) }) {
                            if items.isEmpty { Text(T("Nothing here.")).foregroundStyle(.secondary).padding() }
                        }
                    }
                }
            }
            .navigationTitle(T("Library"))
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: T("Search the library"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // a sheet from the bottom, not a menu: the menu opened over the title and hid its own button
                    // (HP 2026-12-06); Updates and History live here so the tab bar stays the same in every mode
                    Button { options = true } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel(T("More"))
                        .accessibilityIdentifier("library-options")
                }
            }
            .sheet(isPresented: $options) {
                NavigationStack {
                    List {
                        Section {
                            Button { go(.updates) } label: { Label(T("Updates"), systemImage: "bell.badge") }
                            Button { go(.history) } label: { Label(T("History"), systemImage: "clock.arrow.circlepath") }
                            Button { go(.marks) } label: { Label(T("Highlights"), systemImage: "highlighter") }
                        }
                        Section {
                            Button { options = false; core.cmd(["cmd": shelf.cmd("refresh_library")]) } label: { Label(T("Check for new chapters"), systemImage: "arrow.clockwise") }
                            Button { options = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { askCategory = true } } label: { Label(T("New category"), systemImage: "folder.badge.plus") }
                            if shelf == .novel {
                                Button { options = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { askBook = true } } label: { Label(T("Write a book of your own"), systemImage: "square.and.pencil") }
                            }
                            if !category.isEmpty {
                                Button(role: .destructive) {
                                    options = false
                                    core.cmd(["cmd": shelf.cmd("remove_category"), "name": category])
                                    category = ""
                                } label: { Label(T("Delete this category"), systemImage: "folder.badge.minus") }
                            }
                        }
                    }
                    .navigationTitle(T("Library"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Close")) { options = false } } }
                }
                .glassSheet([.medium, .large])
            }
            .alert(T("New book"), isPresented: $askBook) {
                TextField(T("Title"), text: $bookTitle)
                Button(T("Create")) {
                    let t = bookTitle.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { core.cmd(["cmd": "novel_new_book", "title": t]) }
                    bookTitle = ""
                }
                Button(T("Cancel"), role: .cancel) { bookTitle = "" }
            }
            .alert(T("New category"), isPresented: $askCategory) {
                TextField(T("Name"), text: $newCategory)
                Button(T("Create")) {
                    let n = newCategory.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { core.cmd(["cmd": shelf.cmd("add_category"), "name": n]) }
                    newCategory = ""
                }
                Button(T("Cancel"), role: .cancel) { newCategory = "" }
            }
            .navigationDestination(for: MangaRoute.self) { r in
                switch r {
                case .series(let id): SeriesScreen(id: id, shelf: shelf, path: $path)
                case .updates: MangaUpdatesScreen(shelf: shelf, path: $path)
                case .history: MangaHistoryScreen(shelf: shelf, path: $path)
                case .marks: MarksScreen(shelf: shelf, path: $path)
                }
            }
            .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
            .onChange(of: picked) { _, it in
                guard let it else { return }
                let id = coverFor
                Task {
                    defer { picked = nil }
                    guard let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data),
                          let jpg = img.jpegData(compressionQuality: 0.9) else { core.toast = T("Could not read that image."); return }
                    let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("cover-\(Int(Date().timeIntervalSince1970)).jpg")
                    guard (try? jpg.write(to: URL(fileURLWithPath: path))) != nil else { return }
                    core.cmd(["cmd": shelf.cmd("set_cover"), "id": id, "file": path]) { r in
                        if !r["ok"].isNull && !r["ok"].bool { Core.shared.toast = r["error"].str }
                    }
                }
            }
        }
        .onChange(of: path.count) { old, new in if new < old { core.cmd(["cmd": shelf.cmd("close")]) } }
    }

    private func categoryBar(_ cats: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Grid.gutter) {
                chip("", T("All"))
                ForEach(cats, id: \.self) { c in chip(c, c) }
            }
            .pageMargins()
            .padding(.vertical, 6)
        }
    }

    private func chip(_ key: String, _ label: String) -> some View {
        Button { category = key } label: {
            Text(label).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: Grid.touch)
                .background(category == key ? Color.accentColor.opacity(0.3) : Color(.secondarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func menu(_ s: Series, cats: [String], pins: Set<String>) -> some View {
        let pinned = pins.contains(s.id)
        Button {
            var list = core.g["manga_pins"].arr.map(\.str)
            if pinned { list.removeAll { $0 == s.id } } else { list.insert(s.id, at: 0) }
            core.set("general.manga_pins", list)
        } label: { Label(pinned ? T("Unpin") : T("Pin to the top"), systemImage: pinned ? "pin.slash" : "pin") }
        if !cats.isEmpty {
            let mine = s.json["categories"].arr.map(\.str)
            Menu {
                ForEach(cats, id: \.self) { c in
                    Button {
                        let next = mine.contains(c) ? mine.filter { $0 != c } : mine + [c]
                        core.cmd(["cmd": shelf.cmd("set_categories"), "id": s.id, "cats": next])
                    } label: {
                        if mine.contains(c) { Label(c, systemImage: "checkmark") } else { Text(c) }
                    }
                }
            } label: { Label(T("Categories"), systemImage: "folder") }
        }
        // your own picture as the cover (Qt: "Change cover"), and back to the original
        Button { coverFor = s.id; picking = true } label: { Label(T("Change the cover"), systemImage: "photo") }
        Button { core.cmd(["cmd": shelf.cmd("set_cover"), "id": s.id, "file": ""]) } label: {
            Label(T("Original cover"), systemImage: "arrow.uturn.backward")
        }
        Button(role: .destructive) { core.cmd(["cmd": shelf.cmd("toggle_library"), "series": s.json.any]) } label: {
            Label(T("Remove from the library"), systemImage: "trash")
        }
    }
}

/// What was read, by day, newest first, with a search (Qt history page). A tab of its own in the Images and Text
/// modes (HP 2026-12-06): big covers, the chapter, when; the cover opens the series, "continue" the chapter; a
/// swipe or the bin takes a line out, the toolbar clears it all.
struct MangaHistoryScreen: View {
    var shelf: Shelf = .manga
    @Binding var path: [MangaRoute]
    @State private var query = ""
    @State private var askClear = false
    private var core: Core { Core.shared }
    var body: some View {
        let all = shelf.root["history"].arr.filter { query.isEmpty || $0["title"].str.localizedCaseInsensitiveContains(query) }
        let day = { (h: JSON) in Date(timeIntervalSince1970: h["at"].num).formatted(date: .complete, time: .omitted) }
        let days = Dictionary(grouping: all, by: day)
        let uniq = all.map(day).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        List {
            if all.isEmpty {
                AraraEmpty(mood: "sleep", title: query.isEmpty ? T("Nothing read yet") : T("Nothing found"))
                    .listRowBackground(Color.clear)
            }
            ForEach(uniq, id: \.self) { d in
                Section(d) {
                    ForEach(days[d] ?? [], id: \.self) { h in
                        HistoryRow(h: h, shelf: shelf, path: $path)
                            .swipeActions { Button(role: .destructive) { remove(h) } label: { Label(T("Remove"), systemImage: "trash") } }
                    }
                }
            }
        }
        .navigationTitle(T("History"))
        .searchable(text: $query, prompt: T("Search the history"))
        .toolbar {
            if !shelf.root["history"].arr.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { askClear = true } label: { Image(systemName: "trash") }.accessibilityLabel(T("Clear the history"))
                }
            }
        }
        .confirmationDialog(T("Clear the history"), isPresented: $askClear) {
            Button(T("Clear the history"), role: .destructive) { core.cmd(["cmd": shelf.cmd("history_remove")]) }
        }
    }

    private func remove(_ h: JSON) { core.cmd(["cmd": shelf.cmd("history_remove"), "seriesId": h["seriesId"].str]) }
}

private struct HistoryRow: View {
    let h: JSON
    let shelf: Shelf
    @Binding var path: [MangaRoute]
    private var core: Core { Core.shared }
    private var series: Series { Series(json: .object(["id": .string(h["seriesId"].str), "title": .string(h["title"].str), "cover": .string(h["cover"].str)])) }

    var body: some View {
        HStack(spacing: 12) {
            Button { core.openSeries(series, shelf: shelf, path: $path) } label: {
                HStack(spacing: 12) {
                    RemoteImage(url: h["cover"].url, placeholder: Color.gray.opacity(0.25))
                        .frame(width: 60, height: 90).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(h["title"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(h["label"].str).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Text(Date(timeIntervalSince1970: h["at"].num).formatted(date: .omitted, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                AutoRead.chapter = h["chapterId"].str
                core.openSeries(series, shelf: shelf, path: $path)
            } label: { Image(systemName: "play.fill").frame(width: Grid.touch, height: Grid.touch) }
            .buttonStyle(.borderless)
            .accessibilityLabel(T("Continue"))
            Button(role: .destructive) { core.cmd(["cmd": shelf.cmd("history_remove"), "seriesId": h["seriesId"].str]) } label: {
                Image(systemName: "trash").frame(width: Grid.touch, height: Grid.touch)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(T("Remove"))
        }
        .padding(.vertical, 4)
    }
}

/// Updates (HP 2026-12-06, as other readers have it): the new chapters of the library's series, by day, newest
/// first; a pull (or the button) asks every source again. A line opens its chapter; the cover opens the series.
struct MangaUpdatesScreen: View {
    var shelf: Shelf = .manga
    @Binding var path: [MangaRoute]
    @State private var data: JSON = .null
    private var core: Core { Core.shared }

    var body: some View {
        Group {
            let items = data["items"].arr
            let days = Dictionary(grouping: items) { $0["day"].str }
            let order = items.map { $0["day"].str }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            List {
                if data["refreshing"].bool {
                    HStack(spacing: 8) { ProgressView(); Text(T("Looking for new chapters…")).font(.footnote).foregroundStyle(.secondary) }
                }
                if items.isEmpty && !data.isNull {
                    AraraEmpty(mood: "sleep", title: T("No new chapters"),
                               message: shelf.root["library"].arr.isEmpty ? T("Add series with + on their page.") : T("Pull down to look again."))
                        .listRowBackground(Color.clear)
                }
                ForEach(order, id: \.self) { d in
                    Section(dayName(d)) {
                        ForEach(days[d] ?? [], id: \.self) { u in
                            let s = Series(json: u["series"])
                            Button {
                                AutoRead.chapter = u["chapterId"].str
                                core.openSeries(s, shelf: shelf, path: $path)
                            } label: {
                                HStack(spacing: 12) {
                                    RemoteImage(url: s.cover, placeholder: Color.gray.opacity(0.25))
                                        .frame(width: 44, height: 66).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(s.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        Text(u["label"].str).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: Grid.touch)
                                .contentShape(Rectangle())
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .navigationTitle(T("Updates"))
            .refreshable { refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(T("Look for new chapters"))
                }
            }
        }
        .task(id: "\(shelf.root["library"].arr.map { $0["unread"].int })") { await load() }
        .onAppear { refresh() }
        // while the sources are asked, look again every few seconds
        .task(id: data["refreshing"].bool) {
            while data["refreshing"].bool && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await load()
            }
        }
    }

    private func refresh() {
        core.cmd(["cmd": shelf.cmd("refresh_library")]) { _ in Task { await load() } }
    }
    private func load() async { data = await core.state("updates:" + (shelf == .manga ? "manga" : "novel")) }
    private func dayName(_ d: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let date = f.date(from: d) else { return d }
        if Calendar.current.isDateInToday(date) { return T("Today") }
        if Calendar.current.isDateInYesterday(date) { return T("Yesterday") }
        return date.formatted(date: .complete, time: .omitted)
    }
}

/// A series: cover, facts, description, the chapters; Read / Continue at the bottom (thumb zone).
struct SeriesScreen: View {
    let id: String
    var shelf: Shelf = .manga
    @Binding var path: [MangaRoute]
    @State private var moreText = false
    @State private var newestFirst = false
    @State private var askChapter = false
    @State private var chapterTitle = ""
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
                        // when the newest chapter came out (HP 2026-12-06: is the series still going or left?)
                        if let last = lastUpdate(chapters) {
                            Label(last, systemImage: "calendar.badge.clock").font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary).lineLimit(2)
                        }
                        // the age rating (genres, MangaDex, an adult source)
                        AgeBadge(age: s["age"], size: 26)
                    }
                }
                .listRowInsets(EdgeInsets(top: 12, leading: Grid.margin, bottom: 12, trailing: Grid.margin))
                // rated 18 while Preferences block adult content: its chapters do not open
                if s["blocked"].bool {
                    Label(T("Content rated 18+ is blocked in Preferences"), systemImage: "hand.raised.fill")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                    .contextMenu {
                        Button { core.cmd(["cmd": shelf.cmd("mark"), "series": id, "id": ch["id"].str, "read": !ch["read"].bool]) } label: {
                            Label(ch["read"].bool ? T("Mark as unread") : T("Mark as read"), systemImage: "eye")
                        }
                        Button { core.cmd(["cmd": shelf.cmd("mark_before"), "id": ch["id"].str]) } label: {
                            Label(T("Mark everything before this as read"), systemImage: "text.badge.checkmark")
                        }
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
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // the page of the book on the site of its source, to check there what it is (HP 2026-12-25)
                    if let web = v["web"].url {
                        Link(destination: web) { Label(T("Open on the source's site"), systemImage: "safari") }
                    }
                    Button { core.cmd(["cmd": shelf.cmd("mark_all"), "read": true]) } label: { Label(T("Mark all as read"), systemImage: "checkmark.circle") }
                    Button { core.cmd(["cmd": shelf.cmd("mark_all"), "read": false]) } label: { Label(T("Mark all as unread"), systemImage: "circle") }
                    if shelf == .novel && v["own"].bool {
                        Button { askChapter = true } label: { Label(T("Add a chapter"), systemImage: "plus.square.on.square") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel(T("More"))
            }
        }
        .alert(T("New chapter"), isPresented: $askChapter) {
            TextField(T("Title"), text: $chapterTitle)
            Button(T("Add")) {
                let t = chapterTitle.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { core.cmd(["cmd": "novel_add_chapter", "title": t]) }
                chapterTitle = ""
            }
            Button(T("Cancel"), role: .cancel) { chapterTitle = "" }
        }
        .safeAreaInset(edge: .bottom) {
            // the core picks it (same as the Qt app): never read = chapter 1; started = where it stopped, or the next one
            // (HP 2026-12-25: it opened the newest chapter, the chapters come oldest first)
            let next = v["next"].str
            let cur = chapters.first { !next.isEmpty && $0["id"].str == next } ?? chapters.first { !$0["read"].bool } ?? chapters.first
            if let cur {
                VStack(spacing: 0) {
                    Divider()
                    PrimaryButton(title: (v["started"].bool ? T("Continue") : T("Read")) + "  ·  " + (cur["label"].text ?? cur["title"].str),
                                  systemImage: "book.fill") {
                        core.cmd(["cmd": shelf.cmd("read"), "id": cur["id"].str])
                    }
                    .pageMargins()
                    .padding(.vertical, 8)
                }
                // a solid bar: the chapters scroll under it, never show through the button
                .background(.bar)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("series-actions")
            }
        }
        // the series page has its own bottom bar (Read): the tab bar steps aside, as on the title page of a video
        .toolbar(.hidden, for: .tabBar)
        .overlay { if v.isNull { ProgressView() } }
        // a chapter picked in Updates or History opens as soon as the series' chapters are in
        .task(id: chapters.count) {
            guard !AutoRead.chapter.isEmpty, chapters.contains(where: { $0["id"].str == AutoRead.chapter }) else { return }
            let c = AutoRead.chapter
            AutoRead.chapter = ""
            core.cmd(["cmd": shelf.cmd("read"), "id": c])
        }
    }
}

/// Highlights (HP 2026-12-06): the passages marked in the reader, by title, newest first; a tap opens the chapter
/// exactly at the passage; a swipe takes one out.
struct MarksScreen: View {
    let shelf: Shelf
    @Binding var path: [MangaRoute]
    @State private var marks: [JSON] = []
    @State private var query = ""
    private var core: Core { Core.shared }

    var body: some View {
        let mine = marks.filter { ($0["kind"].str == "manga") == (shelf == .manga) }
            .filter { query.isEmpty || $0["text"].str.localizedCaseInsensitiveContains(query) || $0["title"].str.localizedCaseInsensitiveContains(query) }
        let titles = mine.map { $0["title"].str }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        List {
            if mine.isEmpty {
                AraraEmpty(mood: "sleep", title: query.isEmpty ? T("No highlights yet") : T("Nothing found"),
                           message: query.isEmpty ? T("Hold a paragraph in the reader to highlight it.") : "")
                    .listRowBackground(Color.clear)
            }
            ForEach(titles, id: \.self) { t in
                Section(t) {
                    ForEach(mine.filter { $0["title"].str == t }, id: \.self) { m in
                        Button { open(m) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(m["text"].str).font(.body).lineLimit(6)
                                    .padding(.leading, 10)
                                    .overlay(alignment: .leading) { Rectangle().fill(Color.yellow).frame(width: 3) }
                                Text([m["chapterLabel"].str, Date(timeIntervalSince1970: m["at"].num).formatted(date: .abbreviated, time: .shortened)].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: Grid.touch, alignment: .leading)
                        }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            Button(role: .destructive) {
                                core.cmd(["cmd": "marks_remove", "id": m["id"].str]) { _ in Task { await load() } }
                            } label: { Label(T("Remove"), systemImage: "trash") }
                        }
                        .contextMenu {
                            Button { UIPasteboard.general.string = m["text"].str } label: { Label(T("Copy"), systemImage: "doc.on.doc") }
                        }
                    }
                }
            }
        }
        .navigationTitle(T("Highlights"))
        .searchable(text: $query)
        .task { await load() }
    }

    private func load() async { marks = await core.state("marks").arr }

    private func open(_ m: JSON) {
        AutoRead.chapter = m["chapterId"].str
        AutoRead.place = m["place"].int
        let s = Series(json: .object(["id": .string(m["seriesId"].str), "title": .string(m["title"].str), "cover": .string(m["cover"].str)]))
        core.openSeries(s, shelf: shelf, path: $path)
    }
}

/// "Last update: 12 Mar 2026 (3 days ago)" from the chapters' dates (ISO "2026-03-12…" or what the site wrote).
@MainActor func lastUpdate(_ chapters: [JSON]) -> String? {
    let iso = DateFormatter(); iso.dateFormat = "yyyy-MM-dd"; iso.locale = Locale(identifier: "en_US_POSIX")
    let loose = DateFormatter(); loose.dateFormat = "MMM d, yyyy"; loose.locale = Locale(identifier: "en_US_POSIX")
    let dates = chapters.compactMap { c -> Date? in
        let p = c["published"].str
        return iso.date(from: String(p.prefix(10))) ?? loose.date(from: p)
    }
    guard let d = dates.max() else { return nil }
    let ago = RelativeDateTimeFormatter()
    ago.locale = Locale(identifier: Core.shared.uiLang.isEmpty ? "en" : Core.shared.uiLang)
    return T("Last update") + ": " + d.formatted(date: .abbreviated, time: .omitted) + " (" + ago.localizedString(for: d, relativeTo: Date()) + ")"
}

/// The chapter to open once its series page has its chapters (Updates, History: "continue here").
@MainActor enum AutoRead {
    static var chapter = ""
    /// the paragraph (Text) or page (Images) to show once the chapter is open: a highlight's place
    static var place = -1
}
