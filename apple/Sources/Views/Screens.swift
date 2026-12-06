import SwiftUI

/// Posters in a grid of three columns between the margins (115 pt each on an iPhone 14 Pro).
struct PosterGrid: View {
    let items: [Item]
    @Binding var path: [Route]
    private let cols = [GridItem(.flexible(), spacing: Grid.gutter * 2, alignment: .top),
                        GridItem(.flexible(), spacing: Grid.gutter * 2, alignment: .top),
                        GridItem(.flexible(), spacing: Grid.gutter * 2, alignment: .top)]

    var body: some View {
        GeometryReader { geo in
            let w = (geo.size.width - 2 * Grid.margin - 4 * Grid.gutter) / 3
            ScrollView {
                LazyVGrid(columns: cols, alignment: .leading, spacing: Grid.rowSpacing) {
                    ForEach(items) { it in
                        Button { Core.shared.openDetail(it, path: $path) } label: { PosterCard(item: it, width: max(80, w)) }
                            .buttonStyle(PressableStyle())
                    }
                }
                .pageMargins()
                .padding(.vertical, 16)
            }
        }
    }
}

/// The library: what the user added, as a grid.
struct LibraryScreen: View {
    @State private var path: [Route] = []
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack(path: $path) {
            let items = core.library["items"].arr.map(Item.init)
            Group {
                if items.isEmpty {
                    AraraEmpty(mood: "think", title: T("Your library is empty"), message: T("Add titles with + on their page."))
                } else {
                    PosterGrid(items: items, path: $path)
                }
            }
            .navigationTitle(T("Library"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(.calendar) } label: { Image(systemName: "calendar") }
                        .accessibilityLabel(T("Release calendar"))
                }
            }
            .navigationDestination(for: Route.self) { r in RouteView(route: r, path: $path) }
        }
        .onChange(of: path.count) { old, new in if new < old { core.closeDetailIfLeft(path) } }
        // the covers and ratings the library does not have yet are looked up in the background (Qt does the same)
        .onAppear { core.cmd(["cmd": "fill_library"]) }
    }
}

/// Search: Apple's search tab; the results come back as the catalogs' rows.
struct SearchScreen: View {
    private var core: Core { Core.shared }
    var body: some View {
        // the search of the mode in use (HP 2026-12-06: it always searched the films and series)
        switch core.mode {
        case "images": SourceSearchScreen(shelf: .manga).id("images")
        case "text": SourceSearchScreen(shelf: .novel).id("text")
        default: VideoSearchScreen()
        }
    }
}

/// The Video mode's search: the results come back as the catalogs' rows.
struct VideoSearchScreen: View {
    @State private var path: [Route] = []
    @State private var query = ""
    @FocusState private var searching: Bool
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Grid.rowSpacing) {
                    // results that already came stay on screen while slower addons still answer
                    let anyResult = core.search["rows"].arr.contains { !$0["items"].arr.isEmpty }
                    if core.search["loading"].bool && !anyResult { LoadingPlaceholder(text: T("Searching…")) }
                    else if core.search["loading"].bool {
                        HStack(spacing: 8) { ProgressView(); Text(T("More addons are still answering…")).font(.footnote).foregroundStyle(.secondary) }
                            .pageMargins()
                    }
                    else if core.search["rows"].arr.allSatisfy({ $0["items"].arr.isEmpty }) {
                        let q = core.search["query"].str
                        AraraEmpty(mood: q.isEmpty ? "idle" : "sad",
                                   title: q.isEmpty ? T("Search") : T("Results for") + " “" + q + "”",
                                   message: q.isEmpty ? T("Films, series, anime") : T("Nothing found"))
                    }
                    ForEach(Array(core.search["rows"].arr.enumerated()), id: \.offset) { _, r in
                        let items = r["items"].arr.map(Item.init)
                        if !items.isEmpty { PosterRow(title: r["title"].str, items: items, path: $path) }
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle(T("Search"))
            .searchable(text: $query, prompt: T("Films, series, anime"))
            // the magnifier tab opens straight into typing (the keyboard comes up)
            .searchFocused($searching)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if path.isEmpty && !TestEnv.grid { searching = true } } }
            .onSubmit(of: .search) { if !query.trimmingCharacters(in: .whitespaces).isEmpty { core.cmd(["cmd": "search", "q": query]) } }
            .navigationDestination(for: Route.self) { r in RouteView(route: r, path: $path) }
        }
        .onChange(of: path.count) { old, new in if new < old { core.closeDetailIfLeft(path) } }
    }
}

/// A category (genre) of a kind, as a grid; more pages load at the end.
struct GenreScreen: View {
    let name: String
    let kind: String
    @Binding var path: [Route]
    private var core: Core { Core.shared }

    var body: some View {
        let g = core.genre
        let items = g["items"].arr.map(Item.init)
        Group {
            if items.isEmpty && g["loading"].bool {
                LoadingPlaceholder(text: T("Loading…"))
            } else {
                PosterGrid(items: items, path: $path)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if g["more"].bool {
                ToolbarItem(placement: .bottomBar) { Button(T("Load more")) { core.cmd(["cmd": "genre_more"]) } }
            }
        }
        .onDisappear { core.cmd(["cmd": "close_genre"]) }
    }
}

/// More: the modes (Video, Images, Text, Study) and the app's settings, as Apple's own list.
struct MoreScreen: View {
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            List {
                Section(T("Mode")) {
                    ForEach([("video", "Video", "play.rectangle"), ("images", "Images", "photo.on.rectangle"),
                             ("text", "Text", "text.book.closed"), ("study", "Study", "graduationcap")], id: \.0) { m in
                        Button {
                            core.cmd(["cmd": "set_mode", "mode": m.0]) { _ in Core.shared.homeTick += 1 }
                        } label: {
                            HStack {
                                Label(T(m.1), systemImage: m.2)
                                Spacer()
                                if core.mode == m.0 { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
                Section {
                    NavigationLink { ProfilesScreen() } label: {
                        let me = core.profiles["list"].arr.first(where: { $0["active"].bool })
                        HStack(spacing: 12) {
                            ProfileAvatar(preset: me?["preset"].int ?? 0, photo: me?["photo"].str ?? "", size: 32)
                            Text(me?["name"].text ?? T("Profiles"))
                        }
                    }
                }
                .task { core.refresh(["profiles"]) }
                Section {
                    NavigationLink { PreferencesScreen() } label: { Label(T("Preferences"), systemImage: "gearshape") }
                    NavigationLink { BackupScreen() } label: { Label(T("Backup and iCloud"), systemImage: "icloud") }
                    NavigationLink { AboutScreen() } label: { Label(T("About"), systemImage: "info.circle") }
                }
            }
            .navigationTitle(T("More"))
        }
    }
}

struct AboutScreen: View {
    var body: some View {
        List {
            Section {
                AraraSays(mood: "wave", moment: "tap", size: 88)
            }
            LabeledContent("ReelHouse", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            Text(T("The iPhone app in Swift, on the same core as the desktop app."))
                .font(.footnote).foregroundStyle(.secondary)
            Text(T("Arara, our hyacinth macaw, keeps you company (and runs on energy drinks)."))
                .font(.footnote).foregroundStyle(.secondary)
            Section(T("Made with")) {
                ForEach(["mpv / libmpv", "MPVKit", "FFmpeg", "libass", "Anime4K (MIT)", "rqbit", "QuickJS", "SQLite"], id: \.self) { Text($0).font(.footnote) }
            }
            Section {
                Text(T("GNU General Public License, version 3")).font(.footnote)
                Link(T("Source code"), destination: URL(string: "https://github.com/Githyot/Reel-House")!).font(.footnote)
            }
            Section {
                // the debug report of the core, to send when something goes wrong (the owner sends logs from Windows too)
                let f = Core.shared.prefs["extra"]["debugFile"].str
                if !f.isEmpty, FileManager.default.fileExists(atPath: f) {
                    ShareLink(item: URL(fileURLWithPath: f)) { Label(T("Send the diagnostic report"), systemImage: "ladybug") }
                } else {
                    Text(T("No diagnostic report yet.")).font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text(T("Diagnostics")) }
        }
        .navigationTitle(T("About"))
    }
}
