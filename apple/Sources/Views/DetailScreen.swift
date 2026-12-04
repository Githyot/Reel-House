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
                    if isSeries { seasonsAndEpisodes } else { movieSources }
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
            if !parts.isEmpty {
                Text(parts.joined(separator: "  ·  "))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let left = d["times"]["left"].text {
                Text(T(left)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var genres: some View {
        let g = meta["genres"].arr.map { $0.str }.filter { !$0.isEmpty }
        return Group {
            if !g.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Grid.gutter) {
                        ForEach(g, id: \.self) { x in
                            Text(x).font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color(.secondarySystemFill), in: Capsule())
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
    private var core: Core { Core.shared }

    var body: some View {
        let st = core.detail["streams"]
        NavigationStack {
            List {
                if st["loading"].bool {
                    HStack(spacing: 12) { ProgressView(); Text(T("Looking for sources…")).foregroundStyle(.secondary) }
                }
                ForEach(Array(st["list"].arr.enumerated()), id: \.offset) { i, s in
                    Button {
                        core.cmd(["cmd": "play", "index": i])
                        open = false
                    } label: {
                        StreamRow(s: s)
                    }
                    .foregroundStyle(.primary)
                }
                if !st["loading"].bool && st["list"].arr.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(T("No sources found.")).font(.headline)
                        ForEach(st["errors"].arr.map { $0.str }, id: \.self) { e in Text(e).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle(st["label"].text ?? T("Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(T("Close")) { open = false } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct StreamRow: View {
    let s: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let q = s["quality"].text {
                    Text(q).font(.caption.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                }
                Text(s["headline"].text ?? s["name"].str)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let facts = [s["sizeText"].str, s["seeders"].int > 0 ? "▲ \(s["seeders"].int)" : "", s["addon"].str,
                         s["audio"].arr.map { $0["lang"].str }.joined(separator: " ")].filter { !$0.isEmpty }
            if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}
