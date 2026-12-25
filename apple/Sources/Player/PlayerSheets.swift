import SwiftUI

/// The torrent numbers on the loading screen (peers, speed, how much is in), as the Qt player shows them, so a slow
/// start reads as "few peers" and not as a frozen app. The core refreshes them every two seconds.
struct LoadingNumbers: View {
    let stats: [JSON]

    private func value(_ key: String) -> String? {
        stats.first(where: { $0.arr.first?.str == key })?.arr.dropFirst().first?.text
    }

    var body: some View {
        let peers = value("Peers"), speed = value("Speed"), done = value("Completed"), got = value("Downloaded")
        if peers != nil || speed != nil {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    if let peers { pill("person.2.fill", "\(peers) " + T("peers")) }
                    if let speed { pill("arrow.down.circle.fill", speed) }
                    if let done { pill("chart.pie.fill", done) }
                }
                if let done, let pct = Double(done.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) {
                    ProgressView(value: min(max(pct / 100, 0), 1)).tint(.white).frame(maxWidth: 260)
                }
                if let got { Text(got).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7)) }
            }
        } else if let t = value("Torrent") {
            Text(T(t)).font(.caption).foregroundStyle(.white.opacity(0.7))
        }
    }

    private func pill(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.15)))
    }
}

/// The episodes of the season inside the player (the Qt side panel): the current one marked, the watched ones
/// ticked; a tap plays it.
struct EpisodesSheet: View, Equatable {
    /// the same panel whatever the player around it does: it reads the core itself, so the clock ticking in the
    /// player (5 times a second) does not rebuild its list while it scrolls (HP 2026-12-24)
    nonisolated static func == (a: EpisodesSheet, b: EpisodesSheet) -> Bool { true }
    @Environment(\.dismiss) private var dismiss
    /// set when it is a side panel over the video (Qt's edge drawers) instead of a sheet
    var close: (() -> Void)? = nil
    init(close: (() -> Void)? = nil) { self.close = close }
    private func done() { if let close { close() } else { dismiss() } }
    private var core: Core { Core.shared }

    var body: some View {
        let p = core.playerSlow
        PanelFrame(title: T("Episodes"), id: "episodes", drawer: close != nil, close: done) {
            ScrollViewReader { proxy in
                List(p["episodes"].arr, id: \.["id"].str) { e in
                    Button {
                        let label = String(format: "S%02dE%02d", e["season"].int, e["episode"].int)
                        core.cmd(["cmd": "play_episode", "id": e["id"].str, "label": label])
                        done()
                    } label: {
                        HStack(spacing: 12) {
                            RemoteImage(url: e["thumbnail"].url ?? p["episodeFallback"].url, placeholder: Color.gray.opacity(0.25))
                                .frame(width: 112, height: 63)
                                .blur(radius: p["blurUnwatched"].bool && !e["watched"].bool && !e["current"].bool ? 8 : 0)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .bottomTrailing) {
                                    if e["watched"].bool {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green).padding(4)
                                    }
                                }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(T("Episode") + " \(e["episode"].int)").font(.caption).foregroundStyle(.secondary)
                                Text(e["title"].text ?? T("Episode") + " \(e["episode"].int)")
                                    .font(.subheadline.weight(e["current"].bool ? .bold : .regular)).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if e["current"].bool { Image(systemName: "play.fill").foregroundStyle(Color.accentColor) }
                        }
                        .frame(minHeight: Grid.touch)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(e["current"].bool ? Color.accentColor.opacity(0.15) : nil)
                    .id(e["id"].str)
                }
                .onAppear {
                    if let cur = p["episodes"].arr.first(where: { $0["current"].bool }) { proxy.scrollTo(cur["id"].str, anchor: .center) }
                }
            }
        } lead: { EmptyView() } trail: { EmptyView() }
        .preferredColorScheme(.dark)
    }
}

/// The frame of a player panel. As a side drawer over the video it draws its own header (title in the middle, the
/// panel's buttons and Close inside the drawer, never cut by its rounded edge) and lets the drawer's glass show
/// through the list; as a sheet it is a plain navigation stack with its bar.
struct PanelFrame<Content: View, Lead: View, Trail: View>: View {
    let title: String
    let id: String
    let drawer: Bool
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let lead: () -> Lead
    @ViewBuilder let trail: () -> Trail

    var body: some View {
        if drawer {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    lead().frame(minWidth: Grid.touch, minHeight: Grid.touch)
                    Spacer(minLength: 8)
                    trail().frame(minWidth: Grid.touch, minHeight: Grid.touch)
                    Button(action: close) {
                        Image(systemName: "xmark").font(.body.weight(.semibold))
                            .frame(width: Grid.touch, height: Grid.touch).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(T("Close"))
                    .accessibilityIdentifier("\(id)-close")
                }
                .foregroundStyle(.white)
                .overlay {
                    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, Grid.touch * 2 + 8)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("\(id)-header")
                content()
                    .scrollContentBackground(.hidden)
                    .listStyle(.plain)
            }
            // the drawer already sits inside the safe area: the list must not add the screen's insets again
            .ignoresSafeArea(.container, edges: .horizontal)
        } else {
            NavigationStack {
                content()
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { lead() }
                        ToolbarItem(placement: .topBarTrailing) { trail() }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel(T("Close"))
                        }
                    }
            }
        }
    }
}

/// X-Ray (the Qt XRayPanel): who is in this scene, the whole cast, the music and the trivia, with the source and
/// Fetch, more about a person on a tap, and the feedback note.
struct XRaySheet: View, Equatable {
    /// the same panel whatever the player around it does: it reads the core itself, so the clock ticking in the
    /// player (5 times a second) does not rebuild its list while it scrolls (HP 2026-12-24)
    nonisolated static func == (a: XRaySheet, b: XRaySheet) -> Bool { true }
    @Environment(\.dismiss) private var dismiss
    /// set when it is a side panel over the video (Qt's edge drawers) instead of a sheet
    var close: (() -> Void)? = nil
    init(close: (() -> Void)? = nil) { self.close = close }
    private func done() { if let close { close() } else { dismiss() } }
    @State private var tab = "scene"
    @State private var open: Set<String> = []
    @State private var feedback = false
    @State private var note = ""
    private var core: Core { Core.shared }
    private var x: JSON { core.xray }
    private var items: [JSON] { x["data"]["items"].arr }

    private func now(_ kind: String) -> [JSON] {
        let pos = core.xrayPos
        return items.filter { $0["type"].str == kind && pos >= $0["start_time"].num && pos < $0["end_time"].num
            && !(kind == "music" && $0["end_time"].num >= 1e8) }
    }
    private func all(_ kind: String) -> [JSON] { items.filter { $0["type"].str == kind } }

    var body: some View {
        PanelFrame(title: "X-Ray", id: "xray", drawer: close != nil, close: done) {
            List {
                Section {
                    // the whole names in a row that scrolls: four segments in the narrow drawer cut them
                    // ("In this sc…", HP 2026-12-25)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([("scene", "In this scene"), ("cast", "All"), ("music", "Music"), ("trivia", "Trivia")], id: \.0) { k, n in
                                Button { tab = k } label: {
                                    Text(T(n)).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                                        .padding(.horizontal, 14).frame(minHeight: 36)
                                        .foregroundStyle(tab == k ? Color.black : Color.white)
                                        .background(Capsule().fill(tab == k ? Color.white : Color.white.opacity(0.14)))
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(tab == k ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch x["status"].str {
                case "ready": content
                case "loading":
                    HStack(spacing: 12) { ProgressView(); Text(T("Looking it up…")).foregroundStyle(.secondary) }
                case "error":
                    AraraEmpty(mood: "sad", title: T("X-Ray"), message: friendly(x["data"].str)) {
                        Button(T("Try again")) { fetch() }
                    }
                default:
                    AraraEmpty(mood: "think", title: "X-Ray", message: T("Who is on screen, the music and trivia of this video.")) {
                        Button(T("Fetch")) { fetch() }
                    }
                }
            }
        } lead: {
            Menu {
                ForEach([("auto", "Automatic"), ("tmdb", "TMDB"), ("mal", "MyAnimeList"), ("imdb", "IMDb")], id: \.0) { k, n in
                    Button {
                        core.cmd(["cmd": "xray_fetch", "source": k])
                    } label: {
                        if x["source"].str == k { Label(T(n), systemImage: "checkmark") } else { Text(T(n)) }
                    }
                }
            } label: { Image(systemName: "arrow.triangle.2.circlepath") }
            .accessibilityLabel(T("Source"))
        } trail: {
            Button { feedback = true } label: { Image(systemName: "text.bubble") }.accessibilityLabel(T("Send feedback"))
        }
        .alert(T("Send feedback"), isPresented: $feedback) {
            TextField(T("What is wrong or missing?"), text: $note)
            Button(T("Send")) {
                let t = note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { core.cmd(["cmd": "feedback_add", "text": t, "place": "player / X-Ray " + tab]) }
                note = ""
            }
            Button(T("Cancel"), role: .cancel) { note = "" }
        }
        .preferredColorScheme(.dark)
        .task {
            // the scene changes as the video plays: read again every second while the sheet is open. (The player
            // keeps the X-Ray's state up to date the whole time it is open: Core.watchXray.)
            var asked = false
            while !Task.isCancelled {
                core.refresh(["xray"])
                try? await Task.sleep(for: .seconds(1))
                // nothing fetched yet for this video: look it up at once, as the Qt panel does, instead of an empty
                // panel waiting for a tap on Fetch (HP 2026-12-18: "o X-Ray não funciona")
                if !asked, ["waiting", "none"].contains(x["status"].str) { asked = true; fetch() }
            }
        }
        .onChange(of: tab) { _, t in
            if t == "trivia", x["episodeTrivia"]["status"].str == "none", x["status"].str != "none" { core.cmd(["cmd": "xray_trivia"]) }
        }
    }

    private func fetch() { core.cmd(["cmd": "xray_fetch", "source": x["source"].text ?? "auto"]) }

    @ViewBuilder private var content: some View {
        switch tab {
        case "scene":
            let scene = now("scene"), cast = now("cast"), music = now("music"), trivia = now("trivia")
            if let s = scene.first { Section { Text(s["name"].str).font(.headline); if let t = s["text"].text { Text(t).font(.subheadline) } } }
            Section(T("On screen")) {
                if cast.isEmpty { Text(T("Nobody known in this scene.")).foregroundStyle(.secondary) }
                ForEach(cast, id: \.self) { person($0) }
            }
            if !music.isEmpty { Section(T("Music")) { ForEach(music, id: \.self) { song($0) } } }
            if !trivia.isEmpty { Section(T("Trivia")) { ForEach(trivia, id: \.self) { fact($0["text"].text ?? $0["name"].str) } } }
        case "cast":
            Section { ForEach(all("cast"), id: \.self) { person($0) } }
            if !all("trailer").isEmpty { Section(T("Trailers")) { ForEach(all("trailer"), id: \.self) { song($0) } } }
        case "music":
            let m = all("music")
            Section {
                if m.isEmpty { Text(T("No music was found.")).foregroundStyle(.secondary) }
                ForEach(m, id: \.self) { song($0) }
            }
        default:
            let t = x["episodeTrivia"]
            Section(T("Episode trivia")) {
                switch t["status"].str {
                case "loading": HStack(spacing: 12) { ProgressView(); Text(T("Looking it up…")).foregroundStyle(.secondary) }
                case "ready":
                    ForEach(t["data"]["items"].arr, id: \.self) { fact($0.str) }
                    Text(T("Source") + ": " + t["data"]["source"].str + " · " + T("Answers made by AI can be wrong."))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(T("Ask again")) { core.cmd(["cmd": "xray_trivia", "again": true]) }
                case "error": Text(T(t["data"].text ?? "No trivia was found for this episode.")).foregroundStyle(.secondary)
                default: Button(T("Look for trivia")) { core.cmd(["cmd": "xray_trivia"]) }
                }
            }
            if !all("trivia").isEmpty { Section(T("About the title")) { ForEach(all("trivia"), id: \.self) { fact($0["text"].text ?? $0["name"].str) } } }
            if let src = x["data"]["sources"].arr.map(\.str).filter({ !$0.isEmpty }) as [String]?, !src.isEmpty {
                Text(T("Sources") + ": " + src.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func person(_ it: JSON) -> some View {
        let ref = it["ref"].str
        let info = x["people"][ref]
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard !ref.isEmpty else { return }
                if open.contains(ref) { open.remove(ref) } else {
                    open.insert(ref)
                    if info.isNull || !info["error"].str.isEmpty { core.cmd(["cmd": "xray_person", "ref": ref]) }
                }
            } label: {
                HStack(spacing: 12) {
                    RemoteImage(url: it["image"].url, placeholder: Color.gray.opacity(0.25))
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(it["name"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                        let sub = [it["role"].str, it["voice"].str.isEmpty ? "" : T("Voice") + ": " + it["voice"].str].filter { !$0.isEmpty }
                        if !sub.isEmpty { Text(sub.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                    if !ref.isEmpty { Image(systemName: open.contains(ref) ? "chevron.up" : "chevron.down").foregroundStyle(.secondary) }
                }
                .frame(minHeight: Grid.touch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.contains(ref) {
                VStack(alignment: .leading, spacing: 4) {
                    if info.isNull || info["loading"].bool { Text(T("Looking it up…")).font(.caption).foregroundStyle(.secondary) }
                    if let e = info["error"].text { Text(T(e)).font(.caption).foregroundStyle(.red) }
                    if let a = info["about"].text { Text(a).font(.footnote) }
                    ForEach(info["facts"].arr, id: \.self) { f in Text("• " + factLine(f.str)).font(.caption).foregroundStyle(.secondary) }
                    if let u = info["url"].url {
                        Link(T("Open the page") + (info["source"].text.map { " (\($0))" } ?? ""), destination: u).font(.footnote)
                    }
                }
            }
        }
    }

    private func song(_ it: JSON) -> some View {
        HStack(spacing: 12) {
            Image(systemName: it["type"].str == "trailer" ? "film" : "music.note").foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(it["name"].str).font(.subheadline.weight(.medium)).lineLimit(2)
                let sub = [it["tag"].str, it["role"].str].filter { !$0.isEmpty }.joined(separator: " · ")
                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let u = it["ref"].url, u.scheme?.hasPrefix("http") == true { Link(destination: u) { Image(systemName: "arrow.up.right.square") } }
        }
        .frame(minHeight: Grid.touch)
    }

    private func fact(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb").foregroundStyle(.yellow)
            Text(text).font(.subheadline)
        }
    }

    /// "Born: 1990" with the label in the interface's language
    private func factLine(_ f: String) -> String {
        guard let r = f.range(of: ": "), r.lowerBound > f.startIndex else { return f }
        return T(String(f[..<r.lowerBound])) + String(f[r.lowerBound...])
    }
}

/// Over the playing video, bottom right like the Qt player: the Skip button for the opening / ending, and the next
/// episode card with its countdown, "Play now" and a close button. They rise above the controls when those show.
struct PlayerExtras: View {
    let raised: Bool
    private var core: Core { Core.shared }

    var body: some View {
        let p = core.player
        VStack(alignment: .trailing, spacing: 12) {
            Spacer()
            if let label = p["skip"]["label"].text {
                Button { core.cmd(["cmd": "skip_segment"]) } label: {
                    Label(T(label), systemImage: "forward.fill").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 6).frame(minHeight: Grid.touch)
                }
                .modifier(ProminentGlass())
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if !p["next"].isNull { NextCard(n: p["next"]).transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .pageMargins()
        // left of the Episodes edge tab, which sits in the middle of the right edge (it covered Skip Opening)
        .padding(.trailing, 44)
        .padding(.bottom, raised ? 110 : 16)
        .animation(.easeOut(duration: 0.25), value: p["skip"]["label"].str)
        .animation(.easeOut(duration: 0.25), value: p["next"].isNull)
    }
}

private struct NextCard: View {
    let n: JSON
    private var core: Core { Core.shared }
    var body: some View {
        let secs = max(0, n["secondsLeft"].num)
        let total = n["total"].num
        HStack(spacing: 12) {
            Button { core.cmd(["cmd": "next_episode"]) } label: {
                RemoteImage(url: n["thumbnail"].url ?? n["fallback"].url, placeholder: Color.white.opacity(0.15))
                    .frame(width: 128, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay { Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).shadow(radius: 4) }
                    .overlay(alignment: .bottomLeading) {
                        if let l = n["label"].text {
                            Text(l).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(.black.opacity(0.6))).padding(4)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Play now"))
            VStack(alignment: .leading, spacing: 4) {
                Text(T("Next episode") + " · \(Int(secs.rounded(.up))) s").font(.caption).foregroundStyle(.white.opacity(0.75))
                Text(n["name"].text ?? n["title"].str).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                ProgressView(value: total > 0 ? min(1, secs / total) : 0).tint(.white)
            }
            .frame(maxWidth: 180, alignment: .leading)
            Button { core.cmd(["cmd": "dismiss_next"]) } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.white).frame(width: Grid.touch, height: Grid.touch)
            }
            .accessibilityLabel(T("Close"))
        }
        .padding(10)
        .glassRect(20)
    }
}

/// Every stream of this episode inside the player, grouped like the title page; a tap switches to it.
struct PlayerSourcesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    var body: some View {
        let p = core.playerSlow
        NavigationStack {
            List(Array(p["streams"].arr.enumerated()), id: \.offset) { i, s in
                Button {
                    core.cmd(["cmd": "switch_stream", "index": i])
                    dismiss()
                } label: {
                    HStack(alignment: .top) {
                        StreamRow(s: s)
                        if p["cur"].int == i { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle(T("Sources"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(T("Close"))
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Arara's invitation in the player: turn on study while watching and choose the language, without leaving the
/// video (on the iPhone it starts off and with no language, so it was easy to miss).
struct StudyQuickSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var core: Core { Core.shared }
    private static let langs = [("ja", "Japanese"), ("en", "English"), ("es", "Spanish"), ("ko", "Korean"), ("zh", "Chinese"),
                                ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese")]
    var body: some View {
        let g = core.prefs["general"]
        NavigationStack {
            List {
                Section {
                    AraraSays(mood: "wave", moment: "study_hello",
                              text: T("I can put the words you learned into the subtitles and ask you about the lines while you watch."))
                }
                Section {
                    Toggle(T("Study while watching"), isOn: Binding(get: { g["study_in_player"].bool }, set: { on in
                        core.set("general.study_in_player", on)
                        if on && g["study_lang"].str.isEmpty {
                            let course = core.learn["course"].str
                            core.set("general.study_lang", course.isEmpty ? "ja" : course)
                        }
                    }))
                    Picker(T("Study language"), selection: Binding(get: { g["study_lang"].str }, set: { core.set("general.study_lang", $0) })) {
                        Text(T("None")).tag("")
                        ForEach(Self.langs, id: \.0) { k, n in Text(T(n)).tag(k) }
                    }
                }
                if g["study_in_player"].bool {
                    Section {
                        Toggle(T("Questions about the lines"), isOn: Binding(get: { g["study_quiz_cards"].bool }, set: { core.set("general.study_quiz_cards", $0) }))
                        Toggle(T("Listening practice (no subtitles)"), isOn: Binding(get: { g["study_quiz_listen"].bool }, set: { core.set("general.study_quiz_listen", $0) }))
                        Toggle(T("Mix studied words into the subtitles"), isOn: Binding(get: { g["study_wordmix"].bool }, set: { core.set("general.study_wordmix", $0) }))
                        if g["study_wordmix"].bool {
                            Toggle(T("Confirm the mixed words"), isOn: Binding(get: { g["study_wordmix_confirm"].bool }, set: { core.set("general.study_wordmix_confirm", $0) }))
                        }
                        Toggle(T("New words from the subtitles"), isOn: Binding(get: { g["study_mining"].bool }, set: { core.set("general.study_mining", $0) }))
                        if g["study_mining"].bool {
                            Stepper(T("New words per episode") + ": \(g["study_mining_max"].int)", value: Binding(get: { g["study_mining_max"].int }, set: { core.set("general.study_mining_max", $0) }), in: 1...50)
                        }
                        Toggle(T("Arara's cues"), isOn: Binding(get: { g["study_mascot_cues"].bool }, set: { core.set("general.study_mascot_cues", $0) }))
                    }
                }
            }
            .navigationTitle(T("Study while watching"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(T("Done")) { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Cut a piece of the episode and save it as a Study card (Qt's clip editor): mark the start and the end
/// while it plays, check the line, save. The core cuts the clip and adds the card.
struct ClipSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var start: Double?
    @State private var end: Double?
    @State private var text = ""
    private var core: Core { Core.shared }

    var body: some View {
        let p = core.player
        let pos = p["pos"].num
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Button { start = pos; if let e = end, e <= pos { end = nil } } label: {
                            Label(T("Start") + (start.map { " " + clockText($0) } ?? ""), systemImage: "arrow.right.to.line")
                        }
                        .frame(minHeight: Grid.touch)
                        Spacer()
                        Button { end = pos } label: {
                            Label(T("End") + (end.map { " " + clockText($0) } ?? ""), systemImage: "arrow.left.to.line")
                        }
                        .frame(minHeight: Grid.touch)
                        .disabled(start == nil || pos <= (start ?? 0))
                    }
                    .buttonStyle(.borderless)
                    if let s = start, let e = end {
                        Text(T("Length") + String(format: ": %.1f s", e - s)).font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(T("Let the video play and tap Start and End at the right moments."))
                }
                Section(T("Text of the card")) {
                    TextField(T("The line"), text: $text, axis: .vertical).lineLimit(2...5)
                    Button(T("Use the subtitle on screen")) { text = p["subText"].str }
                        .disabled(p["subText"].str.isEmpty)
                }
            }
            .navigationTitle(T("Clip to study"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Save")) {
                        if let s = start, let e = end {
                            core.cmd(["cmd": "clip_save", "start": s, "end": e, "text": text.trimmingCharacters(in: .whitespacesAndNewlines)])
                            dismiss()
                        }
                    }
                    .disabled(start == nil || end == nil)
                }
            }
        }
        .onAppear { if text.isEmpty { text = p["subText"].str } }
    }

    private func clockText(_ t: Double) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
