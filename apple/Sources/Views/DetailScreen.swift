import SwiftUI

/// A title page. The wallpaper on top, then the logo, the facts, the description, the seasons and the episodes;
/// Play / Continue sits at the bottom in the thumb zone (HP: frequent actions at the bottom). The streams open as a
/// sheet only once an episode (or "Choose a source") is tapped, so the page keeps the whole screen until then.
struct DetailScreen: View {
    let id: String
    @Binding var path: [Route]
    @State private var showStreams = false
    @State private var moreText = false
    /// the wallpaper has scrolled away: the top bar gets its background and the title, so back and the heart never
    /// sit bare on top of the episodes
    @State private var scrolled = false
    private var core: Core { Core.shared }

    private var d: JSON { core.detail["meta"]["id"].str == id ? core.detail : .null }
    private var meta: JSON { d["meta"] }
    private var isSeries: Bool { meta["kind"].str != "movie" && !meta["videos"].arr.isEmpty }
    private var season: Int { d["season"].int }
    private var episodes: [JSON] { meta["videos"].arr.filter { $0["season"].int == season } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 16) {
                    facts
                    if let desc = meta["description"].text {
                        Text(desc)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(moreText ? nil : 4)
                            .fixedSize(horizontal: false, vertical: true)
                            .onTapGesture { withAnimation { moreText.toggle() } }
                    }
                    genres
                    ScoresRow(d: d)
                    if isSeries { seasonsAndEpisodes } else { movieSources }
                    DetailExtras(d: d)
                }
                .pageMargins()
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .ignoresSafeArea(edges: .top)
        .onScrollGeometryChange(for: Bool.self) { g in g.contentOffset.y + g.contentInsets.top > 230 } action: { _, on in
            withAnimation(.easeOut(duration: 0.2)) { scrolled = on }
        }
        .navigationTitle(scrolled ? meta["name"].str : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        // HP 2026-12-04: the floating tab bar (home, search) sat on Play and on the episodes; a title page is a step
        // inside a tab, so the tab bar steps aside while it is open (Apple Music and TV do the same)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { core.cmd(["cmd": "toggle_favorite", "item": meta.any]) } label: {
                    Image(systemName: meta["favorite"].bool ? "heart.fill" : "heart")
                }
                .accessibilityLabel(T("Favorite"))
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .sheet(isPresented: $showStreams) { StreamsSheet(open: $showStreams) }
        .overlay { if d.isNull { ProgressView() } }
    }

    // MARK: parts

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: d["background"].url ?? meta["background"].url ?? meta["poster"].url)
                .frame(height: 300)
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.4), .clear, Color(.systemBackground).opacity(0.7), Color(.systemBackground)],
                                   startPoint: .top, endPoint: .bottom)
                }
            Group {
                if let logo = meta["logo"].url {
                    RemoteImage(url: logo, contentMode: .fit, placeholder: .clear)
                        .frame(width: 260, height: 90, alignment: .bottomLeading)
                        .accessibilityLabel(meta["name"].str)
                } else {
                    Text(meta["name"].str)
                        .font(.system(size: 30, weight: .heavy))
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .pageMargins()
        }
        .frame(height: 300)
    }

    private var facts: some View {
        let parts = [meta["releaseInfo"].str, meta["runtime"].str, meta["rating"].text.map { "★ " + $0 } ?? ""].filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 4) {
            if !parts.isEmpty || !meta["age"].isNull {
                HStack(spacing: 8) {
                    // the age rating (Brazilian ClassInd band) from MyAnimeList, TMDB, IMDb or the genres
                    AgeBadge(age: meta["age"], size: 24)
                    if !parts.isEmpty {
                        Text(parts.joined(separator: "  ·  "))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // rated 18 while Preferences block adult content: nothing of it plays
            if meta["blocked"].bool {
                Label(T("Content rated 18+ is blocked in Preferences"), systemImage: "hand.raised.fill")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            let t = d["times"]
            let times = [t["left"].str, t["season"].str, t["series"].str].filter { !$0.isEmpty }.map { T($0) }
            if !times.isEmpty {
                Text(times.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var genres: some View {
        // the chips of the core (genres of the addon and of MyAnimeList) open more titles of that genre, as in Qt
        let chips = d["genreChips"].arr
        let g = chips.isEmpty ? meta["genres"].arr.map { $0.str }.filter { !$0.isEmpty } : chips.map { $0["label"].text ?? $0["name"].str }
        return Group {
            if !g.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Grid.gutter) {
                        ForEach(Array(g.enumerated()), id: \.offset) { i, x in
                            Button {
                                let c = i < chips.count ? chips[i] : JSON.null
                                let name = c["name"].text ?? x
                                let kind = c["kind"].text ?? (meta["kind"].str == "movie" ? "movie" : "series")
                                core.cmd(["cmd": "open_genre", "id": c["id"].int, "name": name, "kind": kind])
                                path.append(.genre(name: name, kind: kind))
                            } label: {
                                Text(x).font(.caption.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: Grid.touch)
                                    .background(Color(.secondarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    private var seasonsAndEpisodes: some View {
        VStack(alignment: .leading, spacing: 12) {
            let seasons = d["seasons"].arr.map { $0.int }
            HStack {
                if seasons.count > 1 {
                    Menu {
                        ForEach(seasons, id: \.self) { s in
                            Button(s == 0 ? T("Specials") : T("Season") + " \(s)") { core.cmd(["cmd": "set_season", "season": s]) }
                        }
                    } label: {
                        Label(season == 0 ? T("Specials") : T("Season") + " \(season)", systemImage: "chevron.down")
                            .labelStyle(TitleTrailingIcon())
                            .font(.title3.weight(.bold))
                    }
                    .tint(.primary)
                } else {
                    Text(T("Episodes")).font(.title3.weight(.bold))
                }
                Spacer()
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(episodes, id: \.self) { e in
                    Button {
                        core.cmd(["cmd": "choose_episode", "id": e["id"].str, "label": "S\(pad2(e["season"].int))E\(pad2(e["episode"].int))"])
                        showStreams = true
                    } label: {
                        EpisodeRow(e: e)
                    }
                    .buttonStyle(PressableStyle())
                    .contextMenu {
                        Button { core.cmd(["cmd": "toggle_watched", "id": e["id"].str]) } label: {
                            Label(e["watched"].bool ? T("Mark as not watched") : T("Mark as watched"), systemImage: e["watched"].bool ? "eye.slash" : "eye")
                        }
                        Section {
                            Button { core.cmd(["cmd": "mark", "scope": "before", "id": e["id"].str, "watched": true]) } label: {
                                Label(T("Mark all before this as watched"), systemImage: "arrow.up.to.line")
                            }
                            Button { core.cmd(["cmd": "mark", "scope": "after", "id": e["id"].str, "watched": false]) } label: {
                                Label(T("Mark all after this as not watched"), systemImage: "arrow.down.to.line")
                            }
                            Button { core.cmd(["cmd": "mark", "scope": "season", "id": e["id"].str, "watched": true]) } label: {
                                Label(T("Mark the season as watched"), systemImage: "checkmark.circle")
                            }
                            Button { core.cmd(["cmd": "mark", "scope": "all", "id": e["id"].str, "watched": true]) } label: {
                                Label(T("Mark the whole series as watched"), systemImage: "checkmark.seal")
                            }
                            Button { core.cmd(["cmd": "mark", "scope": "season", "id": e["id"].str, "watched": false]) } label: {
                                Label(T("Mark the season as not watched"), systemImage: "circle")
                            }
                        }
                    }
                }
            }
        }
    }

    private var movieSources: some View {
        Button {
            core.cmd(["cmd": "streams", "kind": meta["kind"].str, "id": meta["id"].str, "label": ""])
            showStreams = true
        } label: {
            Label(T("Choose a source"), systemImage: "list.bullet").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: Grid.touch)
        }
        .modifier(PlainGlass())
    }

    private var bottomBar: some View {
        let prog = d["progress"]
        let resumes = prog["position"].num > 0
        let title = resumes ? T("Continue") + (prog["label"].text.map { "  ·  " + $0 } ?? "") : T("Play")
        return HStack(spacing: Grid.gutter) {
            PrimaryButton(title: title, systemImage: "play.fill") { play() }
            RoundButton(systemImage: meta["inLibrary"].bool ? "checkmark" : "plus", label: T("My list")) {
                core.cmd(["cmd": "toggle_library", "item": meta.any])
            }
            DetailMoreMenu(isSeries: isSeries)
        }
        .pageMargins()
        .padding(.top, 8)
        .padding(.bottom, 8)
        // its own background, so the episodes scrolling under it never show through Play and the + button
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-actions")
        .opacity(d.isNull ? 0 : 1)
    }

    private func play() {
        let prog = d["progress"]
        if prog["position"].num > 0 {
            core.cmd(["cmd": "resume", "index": prog["index"].int])
        } else if isSeries {
            let v = meta["videos"].arr
            let e = v.first { !$0["watched"].bool && $0["season"].int != 0 } ?? v.first
            if let e {
                core.cmd(["cmd": "play_best", "kind": meta["kind"].str, "id": meta["id"].str, "videoId": e["id"].str,
                          "label": "S\(pad2(e["season"].int))E\(pad2(e["episode"].int))"])
            }
        } else if !d["streams"]["list"].arr.isEmpty {
            core.cmd(["cmd": "play", "index": 0])
        } else {
            core.cmd(["cmd": "play_best", "kind": meta["kind"].str, "id": meta["id"].str, "videoId": ""])
        }
    }
}

/// One episode: still, number and name, date or watched mark, downloaded state.
struct EpisodeRow: View {
    let e: JSON
    private var blurred: Bool {
        let g = Core.shared.prefs["general"]
        return !e["watched"].bool && (g["blur_unwatched"].isNull || g["blur_unwatched"].bool)
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                RemoteImage(url: e["thumbnail"].url)
                    .frame(width: 128, height: 72)
                    // episodes not watched yet are blurred so their pictures do not spoil the story (as on the
                    // computer; Preferences > Playback "Blur unwatched episodes", on by default)
                    .blur(radius: blurred ? 10 : 0, opaque: true)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                if e["watched"].bool {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(4)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(e["episode"].int). " + (e["title"].text ?? T("Episode") + " \(e["episode"].int)"))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let r = e["released"].text { Text(String(r.prefix(10))).font(.caption).foregroundStyle(.secondary) }
                    switch e["state"].str {
                    case "saved": Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundStyle(.green)
                    case "downloading": Text("\(e["percent"].int)%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    default: EmptyView()
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .foregroundStyle(.primary)
    }
}

/// The sources of the chosen episode or film: the best first, with quality, size, seeders and audio languages.
struct StreamsSheet: View {
    @Binding var open: Bool
    @State private var opened: Set<String> = []
    @State private var openedFor = ""
    private var core: Core { Core.shared }
    private static let groups = [("4k", "4K"), ("1080", "1080p"), ("720", "720p"), ("low", "Below 720p")]
    private static let perGroup = 2

    private static func group(_ s: JSON) -> String {
        let r = s["res"].int
        return r >= 2160 ? "4k" : r >= 1080 ? "1080" : r >= 720 ? "720" : "low"
    }

    var body: some View {
        let st = core.detail["streams"]
        let rows = st["list"].arr
        NavigationStack {
            List {
                if st["loading"].bool {
                    HStack(spacing: 12) { ProgressView(); Text(T("Looking for sources…")).foregroundStyle(.secondary) }
                }
                // by resolution like the Qt app: the two best of each, the rest behind "Show N more"; a copy saved on
                // disk is always shown
                ForEach(Self.groups, id: \.0) { key, label in
                    let idx = rows.indices.filter { Self.group(rows[$0]) == key }
                    if !idx.isEmpty {
                        let isOpen = opened.contains(key)
                        let extra = idx.dropFirst(Self.perGroup).filter { !rows[$0]["local"].bool }.count
                        Section {
                            ForEach(Array(idx.enumerated()), id: \.element) { n, i in
                                if isOpen || n < Self.perGroup || rows[i]["local"].bool {
                                    Button {
                                        core.cmd(["cmd": "play", "index": i])
                                        open = false
                                    } label: { StreamRow(s: rows[i]) }
                                    .foregroundStyle(.primary)
                                    .listRowBackground(rows[i]["local"].bool ? Color.green.opacity(0.12) : nil)
                                }
                            }
                            if extra > 0 {
                                Button {
                                    withAnimation { if isOpen { opened.remove(key) } else { opened.insert(key) } }
                                } label: {
                                    Text(isOpen ? T("Show less") : T("Show %1 more").replacingOccurrences(of: "%1", with: "\(extra)"))
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: Grid.touch, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                            }
                        } header: {
                            HStack {
                                Text(T(label)).font(.headline).foregroundStyle(.primary)
                                Text("\(idx.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !st["loading"].bool && rows.isEmpty {
                    AraraEmpty(mood: "sad", title: T("No sources found."),
                               message: (st["errors"].arr.map { friendly($0.str) } + [T("Add stream addons in Preferences, Addons, or turn on Real-Debrid in Accounts.")]).joined(separator: "\n"))
                }
            }
            .navigationTitle(st["label"].text ?? T("Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Close")) { open = false } } }
            .onChange(of: st["label"].str, initial: true) { _, l in if l != openedFor { openedFor = l; opened = [] } }
        }
        .glassSheet([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// A country code ("br", "jp", "us") as its flag emoji.
func flagEmoji(_ code: String) -> String {
    let c = code.uppercased()
    guard c.count == 2, c.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return "🏳️" }
    return String(String.UnicodeScalarView(c.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
}

/// One stream like the Qt StreamRow: the headline with a flag for each audio language it carries, a few detail
/// lines, the addon, and badges for the quality, the seeders (coloured by how many) and the size. A copy saved on
/// disk is framed in green.
struct StreamRow: View {
    let s: JSON
    var body: some View {
        let saved = s["local"].bool
        let audio = s["audio"].arr
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: saved ? "arrow.down.circle.fill" : "play.circle.fill")
                .font(.title2)
                .foregroundStyle(saved ? Color.green : Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(s["headline"].text ?? s["name"].str)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !audio.isEmpty || s["multiAudio"].bool {
                    HStack(spacing: 4) {
                        ForEach(Array(audio.prefix(4).enumerated()), id: \.offset) { _, a in
                            Text(flagEmoji(a["flag"].str)).font(.callout).accessibilityLabel(a["lang"].str)
                        }
                        if audio.count > 4 {
                            Text("+\(audio.count - 4)").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        } else if s["multiAudio"].bool && audio.count < 2 {
                            Text("MULTI").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(Array(s["lines"].arr.prefix(saved ? 4 : 3).enumerated()), id: \.offset) { _, l in
                    Text(l.str).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(saved ? T("Saved on disk") : s["addon"].str + (s["isTorrent"].bool ? " · " + T("torrent") : ""))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(saved ? Color.green : Color.secondary)
                    .lineLimit(1)
                badges
            }
        }
        .padding(.vertical, 6)
        .overlay {
            if saved { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.green, lineWidth: 1.5).padding(-6) }
        }
    }

    @ViewBuilder private var badges: some View {
        let seeds = s["seeders"].int
        let size = s["sizeText"].text ?? (s["sizeState"].str == "looking" ? T("size…") : nil)
        let level: Color = seeds >= 20 ? .green : seeds >= 5 ? .yellow : .red
        HStack(spacing: 6) {
            if let q = s["quality"].text {
                Text(q).font(.caption.weight(.heavy))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            }
            if seeds > 0 {
                Text("▲ \(seeds)").font(.caption.weight(.heavy).monospacedDigit())
                    .foregroundStyle(level)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(level.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(level.opacity(0.6), lineWidth: 1))
                    .accessibilityLabel("\(seeds) seeders")
            }
            if let size {
                Text(size).font(.caption.weight(s["sizeText"].text != nil ? .bold : .regular))
                    .foregroundStyle(s["sizeText"].text != nil ? .primary : .secondary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}
