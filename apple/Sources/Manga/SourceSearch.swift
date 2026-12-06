import SwiftUI

/// The search tab in the Images and Text modes (HP 2026-12-06): the term goes to every source of the mode (the
/// extensions, the novel plugins), and the answers come back grouped by source, as other readers show them: one
/// section per source with its name and what it is doing (looking, how many titles, nothing found, its error), so
/// the user sees which sources work and where each title comes from. Same core as Qt's "search every source".
struct SourceSearchScreen: View {
    let shelf: Shelf
    @State private var path: [MangaRoute] = []
    @State private var query = ""
    @FocusState private var searching: Bool
    private var core: Core { Core.shared }

    private var sourceIds: [String] { shelf.searchIds }

    var body: some View {
        NavigationStack(path: $path) {
            SourceSearchResults(shelf: shelf, path: $path)
            .navigationTitle(T("Search"))
            .searchable(text: $query, prompt: shelf == .manga ? T("Search every extension") : T("Search every plugin"))
            .searchFocused($searching)
            .onAppear {
                if shelf == .manga { core.cmd(["cmd": "suwayomi_enter"]) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if path.isEmpty && !TestEnv.grid { searching = true } }
            }
            .onSubmit(of: .search) {
                let q = query.trimmingCharacters(in: .whitespaces)
                if !q.isEmpty { core.cmd(["cmd": shelf.cmd("search_all"), "text": q, "sources": sourceIds]) }
            }
            .navigationDestination(for: MangaRoute.self) { r in
                if case .series(let id) = r { SeriesScreen(id: id, shelf: shelf, path: $path) }
            }
        }
        .onChange(of: path.count) { old, new in if new < old { core.cmd(["cmd": shelf.cmd("close")]) } }
    }
}

/// One source's answer: its name and state, and its titles in a row that scrolls sideways.
private struct SourceResults: View {
    let group: JSON
    let source: JSON?
    let shelf: Shelf
    @Binding var path: [MangaRoute]

    var body: some View {
        let items = group["items"].arr.map(Series.init)
        let name = source?["name"].text ?? group["source"].str
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RemoteImage(url: source?["icon"].url, placeholder: Color(.tertiarySystemFill))
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name + (source?["code"].text.map { " (\($0.uppercased()))" } ?? ""))
                        .font(.headline).lineLimit(1)
                    Group {
                        if group["loading"].bool { Text(T("Searching…")) }
                        else if let e = group["error"].text { Text(friendly(e)).foregroundStyle(.red) }
                        else if items.isEmpty { Text(T("Nothing found")) }
                        else { Text("\(items.count) " + T("titles")) }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if group["loading"].bool { ProgressView() }
            }
            .pageMargins()
            if !items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Grid.gutter * 2) {
                        ForEach(items) { s in
                            Button { Core.shared.openSeries(s, shelf: shelf, path: $path) } label: { CoverCard(s: s, width: 112) }
                                .buttonStyle(PressableStyle())
                        }
                    }
                    .padding(.horizontal, Grid.margin)
                }
                .scrollClipDisabled()
            }
        }
    }
}

extension Shelf {
    /// The sources of the mode for "search every source": the chosen languages (all of them when none matches).
    @MainActor var searchIds: [String] {
        let all = root["sources"].arr
        let langs = Set(root["langs"].arr.map { $0.str.lowercased() })
        let picked = langs.isEmpty ? all : all.filter { langs.contains($0["lang"].str.lowercased()) || langs.contains($0["code"].str.lowercased()) }
        return (picked.isEmpty ? all : picked).map { $0["id"].str }
    }
}

/// The answers of "search every source", one section per source (the search tab, Explore's search).
struct SourceSearchResults: View {
    let shelf: Shelf
    @Binding var path: [MangaRoute]

    var body: some View {
            let st = shelf.root["searchAll"]
            let sources = Dictionary(shelf.root["sources"].arr.map { ($0["id"].str, $0) }, uniquingKeysWith: { a, _ in a })
            // the sources with titles first, then the ones still looking, then the empty ones, then the failed ones
            let groups = st["groups"].arr.enumerated().sorted { a, b in
                func rank(_ g: JSON) -> Int { !g["items"].arr.isEmpty ? 0 : g["loading"].bool ? 1 : g["error"].str.isEmpty ? 2 : 3 }
                return (rank(a.element), a.offset) < (rank(b.element), b.offset)
            }.map(\.element)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Grid.rowSpacing) {
                    if shelf.root["sources"].arr.isEmpty {
                        // the extensions' state when they are not ready, not "add one" (HP 2026-12-06)
                        let status = shelf == .manga ? Core.shared.manga["status"].str : ""
                        AraraEmpty(mood: "sleep", title: T("Nothing here yet"),
                                   message: !status.isEmpty ? friendly(status) : shelf == .manga ? T("Add an extension source in Preferences.") : T("Install a plugin in Preferences → Text."))
                    } else if groups.isEmpty {
                        AraraEmpty(mood: "idle", title: T("Search"),
                                   message: shelf == .manga ? T("Every extension is searched; the results come grouped by source.")
                                                            : T("Every plugin is searched; the results come grouped by source."))
                    } else {
                        let found = groups.filter { !$0["items"].arr.isEmpty }.count
                        let looking = groups.filter { $0["loading"].bool }.count
                        HStack(spacing: 8) {
                            if looking > 0 { ProgressView() }
                            Text(looking > 0 ? T("Searching…") + " \(groups.count - looking)/\(groups.count)"
                                             : "\(found)/\(groups.count) " + T("sources found titles"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .pageMargins()
                        ForEach(groups, id: \.self) { g in
                            SourceResults(group: g, source: sources[g["source"].str], shelf: shelf, path: $path)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
    }
}
