import SwiftUI

/// The start page of the Video mode: the featured titles (one per catalog), Continue watching, the favorites and
/// the catalog rows. Catalog (platforms and categories) and the notices sit in Apple's own bar at the top, inside
/// the 16 pt margins; the page runs under the status bar.
struct DiscoverScreen: View {
    @State private var path: [Route] = []
    @State private var platform: String = ""
    private var core: Core { Core.shared }

    private var rows: [JSON] {
        let all = core.home["rows"].arr.filter { !$0["items"].arr.isEmpty }
        return platform.isEmpty ? all : all.filter { $0["platform"].str == platform }
    }
    private var platforms: [String] {
        var seen: [String] = []
        for r in core.home["rows"].arr { let p = r["platform"].str; if !p.isEmpty && !seen.contains(p) { seen.append(p) } }
        return seen
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Grid.rowSpacing) {
                    let hero = core.home["hero"].arr.filter { platform.isEmpty || $0["platform"].str == platform }.map(Item.init)
                    if !hero.isEmpty {
                        HeroCarousel(items: hero, path: $path)
                    } else {
                        Color.clear.frame(height: Grid.safeTop + 44)
                    }
                    let cont = core.home["continue"].arr
                    if !cont.isEmpty {
                        ContinueRow(entries: cont, path: $path)
                    }
                    let favs = core.home["favorites"].arr.map(Item.init)
                    if !favs.isEmpty {
                        PosterRow(title: T("Favorites"), items: favs, path: $path)
                    }
                    // "because you liked": rows the core builds from the titles the
                    // person watched most (same list as Qt's Discover).
                    ForEach(Array(core.home["taste"].arr.filter { !$0["items"].arr.isEmpty }.enumerated()), id: \.offset) { _, r in
                        PosterRow(title: r["title"].str, items: r["items"].arr.map(Item.init), path: $path)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        PosterRow(title: r["title"].str, items: r["items"].arr.map(Item.init), path: $path)
                    }
                    // some addons failed while others answered: say which (Qt lists them too)
                    let errs = core.home["errors"].arr.map(\.str)
                    if !rows.isEmpty && !errs.isEmpty {
                        DisclosureGroup {
                            ForEach(errs, id: \.self) { e in
                                Text(friendly(e)).font(.footnote).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } label: {
                            Label(T("Some addons did not answer") + " (\(errs.count))", systemImage: "exclamationmark.triangle")
                                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                                .frame(minHeight: Grid.touch)
                        }
                        .pageMargins()
                    }
                    if rows.isEmpty {
                        if core.home["loading"].bool || !core.started {
                            LoadingPlaceholder(text: T("Loading catalogs…"))
                        } else {
                            EmptyHome()
                        }
                    }
                }
                .padding(.bottom, Grid.rowSpacing)
            }
            .ignoresSafeArea(edges: .top)
            .refreshable { core.cmd(["cmd": "load_home"]) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    CatalogMenu(platforms: platforms, platform: $platform, path: $path)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NoticesButton(path: $path)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    TasksButton()
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { r in RouteView(route: r, path: $path) }
        }
        .onChange(of: path.count) { old, new in if new < old { core.closeDetailIfLeft(path) } }
        .onChange(of: core.detailOpened) { _, _ in
            let id = core.detail["meta"]["id"].str
            if !id.isEmpty, path.last != .detail(id: id) { path.append(.detail(id: id)) }
        }
    }
}

extension Core {
    /// Back from a title page: the core forgets it (as the Qt page does on its back button).
    func closeDetailIfLeft(_ path: [Route]) {
        if case .detail(let id)? = path.last {
            if detail["meta"]["id"].str != id { cmd(["cmd": "close_detail"]) }
        } else {
            cmd(["cmd": "close_detail", "all": true])
        }
    }
}

/// The page a route leads to.
struct RouteView: View {
    let route: Route
    @Binding var path: [Route]
    var body: some View {
        switch route {
        case .detail(let id): DetailScreen(id: id, path: $path)
        case .genre(let name, let kind): GenreScreen(name: name, kind: kind, path: $path)
        case .calendar: CalendarScreen(path: $path)
        }
    }
}

/// Nothing to show: no catalogs (no addon yet) or they failed.
struct EmptyHome: View {
    private var core: Core { Core.shared }
    var body: some View {
        VStack(spacing: 16) {
            Arara(mood: core.home["errors"].arr.isEmpty ? "sleep" : "sad", size: 104)
            Text(T("No catalogs yet")).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            ForEach(core.home["errors"].arr.prefix(3).map { $0.str }, id: \.self) { e in
                Text(friendly(e)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: Grid.gutter) {
                Button(T("Try again")) { core.cmd(["cmd": "load_home"]) }
                    .frame(minHeight: Grid.touch).modifier(PlainGlass())
                NavigationLink { AddonsPrefs() } label: { Text(T("Addons and accounts")).frame(minHeight: Grid.touch) }
                    .modifier(PlainGlass())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 320)
        .pageMargins()
    }
}

/// The featured titles: full-width wallpapers that page sideways, the logo (or name), the genres and the year,
/// and the Play / My list buttons inside the margins near the bottom.
struct HeroCarousel: View {
    let items: [Item]
    @Binding var path: [Route]
    @State private var page: String?
    private let height: CGFloat = 540

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(items.prefix(12)) { it in
                    HeroPage(item: it, path: $path)
                        .containerRelativeFrame(.horizontal)
                        .id(it.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .frame(height: height)
        .overlay(alignment: .bottom) {
            HStack(spacing: 6) {
                ForEach(items.prefix(12)) { it in
                    Capsule().fill(.white.opacity((page ?? items.first?.id) == it.id ? 0.95 : 0.35))
                        .frame(width: (page ?? items.first?.id) == it.id ? 16 : 6, height: 6)
                }
            }
            .animation(.spring(duration: 0.3), value: page)
            .padding(.bottom, 8)
        }
    }
}

struct HeroPage: View {
    let item: Item
    @Binding var path: [Route]
    private var core: Core { Core.shared }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: item.background)
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.35), .clear, .clear, .black.opacity(0.55), .black.opacity(0.9)],
                                   startPoint: .top, endPoint: .bottom)
                }
            VStack(alignment: .leading, spacing: 12) {
                if let logo = item.logo {
                    RemoteImage(url: logo, contentMode: .fit, placeholder: .clear)
                        .frame(width: 240, height: 88, alignment: .bottomLeading)
                        .accessibilityLabel(item.name)
                } else {
                    Text(item.name)
                        .font(.system(size: 30, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let genres = item.json["genres"].arr.prefix(3).map(\.str).joined(separator: " · ")
                let meta = [item.json["releaseInfo"].str, item.json["rating"].text.map { "★ " + $0 } ?? "", genres].filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: "  ·  "))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                // the synopsis, short (Qt's hero shows it too)
                if let about = item.json["description"].text, !about.isEmpty {
                    Text(about)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Grid.gutter) {
                    PrimaryButton(title: T("Watch"), systemImage: "play.fill") {
                        core.openDetail(item, path: $path)
                    }
                    RoundButton(systemImage: item.json["inLibrary"].bool ? "checkmark" : "plus", label: T("My list")) {
                        core.cmd(["cmd": "toggle_library", "item": item.json.any])
                    }
                }
            }
            .padding(.horizontal, Grid.margin)
            .padding(.bottom, 32)
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { core.openDetail(item, path: $path) }
    }
}

/// Continue watching: wide cards with the episode and how far it got.
struct ContinueRow: View {
    let entries: [JSON]
    @Binding var path: [Route]
    private var core: Core { Core.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(T("Continue watching")).font(.title3.weight(.bold)).pageMargins()
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Grid.gutter + 4) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { i, e in
                        let it = Item(json: e)
                        Button { core.cmd(["cmd": "resume", "index": i]) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .bottom) {
                                    RemoteImage(url: e["background"].url ?? e["poster"].url)
                                        .frame(width: 232, height: 130)
                                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.white)
                                        .frame(width: 44, height: 44).glassCircle(interactive: false)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    GeometryReader { g in
                                        Capsule().fill(.white.opacity(0.35)).frame(height: 4)
                                            .overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: g.size.width * min(1, e["fraction"].num), height: 4) }
                                    }
                                    .frame(height: 4).padding(.horizontal, 8).padding(.bottom, 8)
                                }
                                .frame(width: 232, height: 130)
                                .clipShape(RoundedRectangle(cornerRadius: Grid.cardRadius, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(it.name).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    Text(e["label"].str).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .frame(width: 232, alignment: .leading)
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .contextMenu {
                            Button { core.openDetail(it, path: $path) } label: { Label(T("Open"), systemImage: "info.circle") }
                            Button { core.cmd(["cmd": "toggle_favorite", "item": e.any]) } label: {
                                Label(e["favorite"].bool ? T("Remove from favorites") : T("Add to favorites"), systemImage: e["favorite"].bool ? "heart.slash" : "heart")
                            }
                            Button(role: .destructive) { core.cmd(["cmd": "remove_progress", "id": it.id]) } label: { Label(T("Remove"), systemImage: "trash") }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, Grid.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// The Catalog menu: show one platform's rows only, or open a category.
struct CatalogMenu: View {
    let platforms: [String]
    @Binding var platform: String
    @Binding var path: [Route]
    @State private var cats: JSON = .null
    private var core: Core { Core.shared }

    var body: some View {
        Menu {
            Section(T("Platforms")) {
                Button { platform = "" } label: { if platform.isEmpty { Label(T("All"), systemImage: "checkmark") } else { Text(T("All")) } }
                ForEach(platforms, id: \.self) { p in
                    Button { platform = p } label: { if platform == p { Label(p, systemImage: "checkmark") } else { Text(p) } }
                }
            }
            ForEach(["anime", "movie", "series"], id: \.self) { kind in
                let names = cats[kind].arr.map { $0.str }.filter { !$0.isEmpty }
                if !names.isEmpty {
                    Menu(T(kind == "anime" ? "Anime" : kind == "movie" ? "Movies" : "Series")) {
                        ForEach(names, id: \.self) { n in
                            Button(n) { core.cmd(["cmd": "open_genre", "id": 0, "name": n, "kind": kind]); path.append(.genre(name: n, kind: kind)) }
                        }
                    }
                }
            }
        } label: {
            Label(platform.isEmpty ? T("Catalog") : platform, systemImage: "chevron.down")
                .labelStyle(TitleTrailingIcon())
                .font(.headline)
        }
        .task { cats = await core.state("categories") }
    }
}

struct TitleTrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title.lineLimit(1); configuration.icon.font(.caption.weight(.bold)) }
    }
}

/// The bell: the notices (new episodes...) as a sheet.
struct NoticesButton: View {
    @Binding var path: [Route]
    @State private var open = false
    private var core: Core { Core.shared }
    private var count: Int { core.notices["items"].arr.count }

    var body: some View {
        Button { open = true } label: {
            Image(systemName: count > 0 ? "bell.badge" : "bell")
        }
        .accessibilityLabel(T("Notifications"))
        .sheet(isPresented: $open) { NoticesSheet(path: $path, open: $open) }
    }
}

struct NoticesSheet: View {
    @Binding var path: [Route]
    @Binding var open: Bool
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            List {
                let items = core.notices["items"].arr
                if items.isEmpty {
                    AraraEmpty(mood: "sleep", title: T("Nothing new.")).listRowBackground(Color.clear)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, n in
                    Button {
                        core.cmd(["cmd": "open_notice", "id": n["id"].str])
                        open = false
                    } label: {
                        HStack(spacing: 12) {
                            if n["bannerKind"].str.isEmpty {
                                RemoteImage(url: n["poster"].url).frame(width: 44, height: 66).clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                // a Study banner kept in the bell: Arara in its mood
                                Arara(mood: n["mood"].text ?? "idle", size: 44).frame(width: 44, height: 66)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n["title"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text([n["label"].str, n["episodeTitle"].str].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    .swipeActions { Button(role: .destructive) { core.cmd(["cmd": "dismiss_notice", "id": n["id"].str]) } label: { Label(T("Remove"), systemImage: "trash") } }
                }
            }
            .navigationTitle(T("Notifications"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { core.cmd(["cmd": "check_new_episodes"]) } label: { Label(T("Check now"), systemImage: "arrow.clockwise") }
                }
                ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { open = false } }
                ToolbarItem(placement: .bottomBar) { Button(T("Clear all"), role: .destructive) { core.cmd(["cmd": "clear_all_notices"]) } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Work running in the background (downloads, translations) with progress and Cancel (Qt's TaskPanel).
/// Shown only while there is something running.
struct TasksButton: View {
    @State private var tasks: [JSON] = []
    @State private var open = false
    private var core: Core { Core.shared }

    var body: some View {
        Group {
            if !tasks.isEmpty {
                Button { open = true } label: {
                    ZStack {
                        let f = tasks.compactMap { $0["fraction"].isNull ? nil : $0["fraction"].num }
                        Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 3).frame(width: 22, height: 22)
                        Circle().trim(from: 0, to: f.isEmpty ? 0.25 : f.reduce(0, +) / Double(f.count))
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90)).frame(width: 22, height: 22)
                        Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                    }
                    .frame(width: Grid.touch, height: Grid.touch)
                }
                .accessibilityLabel(T("Background tasks"))
            }
        }
        .task {
            while !Task.isCancelled {
                tasks = await core.state("tasks")["items"].arr
                try? await Task.sleep(for: .seconds(tasks.isEmpty ? 5 : 1))
            }
        }
        .sheet(isPresented: $open) {
            NavigationStack {
                List {
                    if tasks.isEmpty { Text(T("Nothing running.")).foregroundStyle(.secondary) }
                    ForEach(tasks, id: \.self) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(t["title"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text([t["what"].str, t["detail"].str].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            if !t["fraction"].isNull { ProgressView(value: min(1, max(0, t["fraction"].num))) }
                            else { ProgressView().progressViewStyle(.linear) }
                            let files = t["files"].arr
                            if !files.isEmpty {
                                Text("\(files.filter { $0["done"].bool }.count)/\(files.count) " + T("files"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Button(T("Cancel"), role: .destructive) { core.cmd(["cmd": "cancel_task", "key": t["key"].str]) }
                                .frame(minHeight: Grid.touch)
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .navigationTitle(T("Background tasks"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { open = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
