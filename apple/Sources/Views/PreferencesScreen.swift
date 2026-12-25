import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Preferences on the iPhone: Apple's own grouped lists, one page per part of the app, over the core's settings
/// (`set_setting {path, value}` writes one value and saves; the page reads them back from the "prefs" state).
struct PreferencesScreen: View {
    var body: some View {
        List { PreferenceLinks() }
            .navigationTitle(T("Preferences"))
            .task { Core.shared.refresh(["prefs"]) }
    }
}

/// The pages of the settings in clear groups (the More tab shows them at the top, HP 2026-12-06).
struct PreferenceLinks: View {
    var body: some View {
        Section(T("Look and use")) {
            NavigationLink { AppearancePrefs() } label: { Label(T("Appearance"), systemImage: "paintbrush") }
            NavigationLink { PlaybackPrefs() } label: { Label(T("Playback"), systemImage: "play.rectangle") }
            NavigationLink { ReadingPrefs() } label: { Label(T("Reading"), systemImage: "book") }
            NavigationLink { SubtitlePrefs() } label: { Label(T("Subtitles and translation"), systemImage: "captions.bubble") }
        }
        Section(T("Study")) {
            NavigationLink { StudyPrefs() } label: { Label(T("Study"), systemImage: "graduationcap") }
            NavigationLink { NoticePrefs() } label: { Label(T("Reminders"), systemImage: "bell.badge") }
        }
        Section(T("Sources and accounts")) {
            NavigationLink { AddonsPrefs() } label: { Label(T("Addons"), systemImage: "puzzlepiece.extension") }
            NavigationLink { AccountsPrefs() } label: { Label(T("Accounts and keys"), systemImage: "person.badge.key") }
            NavigationLink { NetworkPrefs() } label: { Label(T("Connection & privacy"), systemImage: "network") }
        }
        Section(T("Your data")) {
            NavigationLink { SyncScreen() } label: { Label(T("Sync between devices"), systemImage: "arrow.triangle.2.circlepath") }
            NavigationLink { BackupScreen() } label: { Label(T("Backup and iCloud"), systemImage: "icloud") }
        }
    }
}

extension Core {
    /// general.* and the other sections of the settings, as the prefs state has them
    var g: JSON { prefs["general"] }
    func set(_ path: String, _ value: Any) {
        cmd(["cmd": "set_setting", "path": path, "value": value]) { _ in Core.shared.refresh(["prefs", "settings"]) }
    }
}

/// A picker row bound to one setting.
private struct PickRow: View {
    let title: String
    let path: String
    let options: [(String, String)]   // (value, label)
    let current: String
    var body: some View {
        Picker(title, selection: Binding(get: { current }, set: { Core.shared.set(path, $0) })) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }
}

private struct IntPickRow: View {
    let title: String
    let path: String
    let options: [(Int, String)]
    let current: Int
    var body: some View {
        Picker(title, selection: Binding(get: { current }, set: { Core.shared.set(path, $0) })) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }
}

private struct SwitchRow: View {
    let title: String
    var subtitle: String? = nil
    let path: String
    let on: Bool
    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { Core.shared.set(path, $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct StepRow: View {
    let title: String
    let path: String
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    var unit: String = ""
    var body: some View {
        Stepper(value: Binding(get: { value }, set: { Core.shared.set(path, $0) }), in: range, step: step) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value)\(unit)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// A key typed by the user, saved when the field is left or Return is pressed (shown as dots).
private struct KeyRow: View {
    let title: String
    let path: String
    let value: String
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        SecureField(title, text: $text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .focused($focused)
            .onAppear { text = value }
            .onSubmit { save() }
            .onChange(of: focused) { _, f in if !f { save() } }
    }
    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t != value { Core.shared.set(path, t) }
    }
}

struct AppearancePrefs: View {
    private var core: Core { Core.shared }
    var body: some View {
        let g = core.g
        Form {
            Section {
                PickRow(title: T("Style"), path: "general.color_scheme",
                        options: [("system", T("Follow the system")), ("light", T("Light")), ("dark", T("Dark"))],
                        current: g["color_scheme"].text ?? "system")
                PickRow(title: T("UI language"), path: "general.ui_language",
                        options: [("system", T("Automatic (main language)")), ("en", "English"), ("pt", "Português (Brasil)"), ("es", "Español")],
                        current: g["ui_language"].text ?? g["language"].text ?? "system")
            }
            Section {
                let accents = core.prefs["extra"]["accents"].arr
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button { core.set("general.accent", "") } label: {
                            Circle().fill(Color("AccentColor")).frame(width: 36, height: 36)
                                .overlay(Circle().strokeBorder(Color.primary, lineWidth: g["accent"].str.isEmpty ? 3 : 0))
                                .frame(width: Grid.touch, height: Grid.touch)
                        }
                        .accessibilityLabel(T("Default"))
                        ForEach(accents, id: \.self) { a in
                            Button { core.set("general.accent", a["hex"].str) } label: {
                                Circle().fill(Color(hex: a["hex"].str) ?? .accentColor).frame(width: 36, height: 36)
                                    .overlay(Circle().strokeBorder(Color.primary, lineWidth: g["accent"].str.lowercased() == a["hex"].str.lowercased() ? 3 : 0))
                                    .frame(width: Grid.touch, height: Grid.touch)
                            }
                            .accessibilityLabel(T(a["name"].str))
                        }
                    }
                }
            } header: { Text(T("Accent colour")) }
            Section {
                StepRow(title: T("Night filter (less blue light)"), path: "general.night_filter", value: g["night_filter"].int, range: 0...100, step: 10, unit: "%")
            } footer: {
                Text(T("Warms the whole app. The text reader has its own, which works only while you read"))
            }
            Section {
                SwitchRow(title: T("Blur unwatched episodes"), subtitle: T("Hides the pictures of episodes you have not watched, so they do not spoil the story"),
                          path: "general.blur_unwatched", on: g["blur_unwatched"].bool)
            }
        }
        .navigationTitle(T("Appearance"))
    }
}

struct PlaybackPrefs: View {
    private var core: Core { Core.shared }
    var body: some View {
        let g = core.g
        Form {
            Section(T("Playback")) {
                PickRow(title: T("When I choose a title"), path: "general.pick_mode",
                        options: [("ask", T("Let me choose the torrent")), ("best", T("Start the best stream"))],
                        current: g["pick_mode"].text ?? "ask")
                IntPickRow(title: T("Preferred quality"), path: "general.preferred_height",
                           options: [(480, "480p"), (720, "720p"), (1080, "1080p"), (2160, "4K")],
                           current: g["preferred_height"].int == 0 ? 1080 : g["preferred_height"].int)
                SwitchRow(title: T("Play the next episode by itself"), subtitle: T("When an episode ends, the next one starts"),
                          path: "general.autoplay_next", on: g["autoplay_next"].bool)
                StepRow(title: T("Next episode card"), path: "general.next_popup_secs", value: g["next_popup_secs"].int == 0 ? 30 : g["next_popup_secs"].int,
                        range: 5...120, step: 5, unit: " s")
                StepRow(title: T("Skip button"), path: "general.skip_seconds", value: g["skip_seconds"].int == 0 ? 90 : g["skip_seconds"].int,
                        range: 5...300, step: 5, unit: " s")
            }
            // the automatic stream rule (Qt: Preferences > Playback): a pattern the best stream's name must match
            Section {
                KeyField(title: "1080p.*web", value: g["autoplay_rule"].str, secure: false) { core.set("general.autoplay_rule", $0) }
            } header: {
                Text(T("Automatic stream rule"))
            } footer: {
                Text(T("When the app starts the best stream by itself, it first looks for one whose name matches this pattern. Empty = any."))
            }
            Section(T("Torrents")) {
                StepRow(title: T("Buffer"), path: "general.buffer_seconds", value: g["buffer_seconds"].int == 0 ? 12 : g["buffer_seconds"].int,
                        range: 4...120, step: 2, unit: " s")
                SwitchRow(title: T("Delete watched episodes"), path: "general.delete_watched", on: g["delete_watched"].bool)
                IntPickRow(title: T("Space for torrents"), path: "general.cache_limit_gb",
                           options: [(0, T("No limit")), (5, "5 GB"), (10, "10 GB"), (20, "20 GB"), (50, "50 GB")],
                           current: g["cache_limit_gb"].int)
                Button(T("Clear the torrent cache"), role: .destructive) { core.cmd(["cmd": "clear_torrent_cache"]) }
                NavigationLink { TorrentsScreen() } label: { Label(T("Torrents on the phone"), systemImage: "externaldrive") }
                SwitchRow(title: T("Previews on the seek bar"), path: "general.thumbnails", on: g["thumbnails"].bool)
            }
            Section {
                let x = core.prefs["extra"], u = core.prefs["upscaling"]
                LabeledContent(T("Shaders"), value: "\(x["shadersPresent"].int) / \(x["shadersTotal"].int)")
                if x["shadersPresent"].int < x["shadersTotal"].int {
                    Button(T("Download the shaders")) { core.cmd(["cmd": "download_shaders"]) { _ in Core.shared.refresh(["prefs"]) } }
                }
                if let i = core.infos["shaders"] { Text(i).font(.footnote).foregroundStyle(.secondary) }
                PickRow(title: T("Quality"), path: "upscaling.quality",
                        options: [("Fast", T("Fast (best on the phone)")), ("HQ", T("High quality"))],
                        current: u["quality"].text ?? "HQ")
                if let info = x["modeInfo"].text { Text(T(info)).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Anime4K") } footer: {
                Text(T("Choose the mode in the player, in the subtitles menu. On the iPhone the Fast quality keeps the video smooth."))
            }
        }
        .navigationTitle(T("Playback"))
    }
}

struct ReadingPrefs: View {
    private var core: Core { Core.shared }
    var body: some View {
        let g = core.g
        Form {
            Section(T("Images")) {
                SwitchRow(title: T("Data saver"), subtitle: T("Smaller pictures of the pages, when the source has them"),
                          path: "general.manga_saver", on: g["manga_saver"].bool)
                SwitchRow(title: T("Read the text as the pages appear"), path: "general.reader_ocr", on: g["reader_ocr"].bool)
                SwitchRow(title: T("Show adult content"), path: "general.show_nsfw", on: g["show_nsfw"].bool && !g["block_adult"].bool)
                    .disabled(g["block_adult"].bool)
                SwitchRow(title: T("Tap the page sides to turn pages"), path: "general.reader_taps", on: g["reader_taps"].isNull || g["reader_taps"].bool)
            }
            Section {
                let have = g["manga_langs"].arr.map(\.str)
                ForEach([("en", "English"), ("pt-br", "Português (Brasil)"), ("es", "Español"), ("es-la", "Español (LatAm)"), ("ja", "日本語"),
                         ("fr", "Français"), ("it", "Italiano"), ("de", "Deutsch"), ("ko", "한국어"), ("zh", "中文")], id: \.0) { k, n in
                    Toggle(n, isOn: Binding(get: { have.contains(k) }, set: { on in
                        var next = have.filter { $0 != k }
                        if on { next.append(k) }
                        if next.isEmpty { next = ["en"] }
                        core.set("general.manga_langs", next)
                    }))
                }
            } header: { Text(T("Chapter languages")) } footer: {
                Text(T("Only chapters in these languages are listed."))
            }
            Section {
                PickRow(title: T("Reading service"), path: "general.ocr_provider",
                        options: [("ocrspace", "OCR.space"), ("vision", "Google Cloud Vision")], current: g["ocr_provider"].text ?? "ocrspace")
                KeyRow(title: T("API key (optional for OCR.space)"), path: "general.ocr_key", value: g["ocr_key"].str)
                PickRow(title: T("Language written on the pages"), path: "general.ocr_lang",
                        options: [("jpn", T("Japanese")), ("kor", T("Korean")), ("chs", T("Chinese")), ("eng", T("English")), ("auto", T("Automatic"))],
                        current: g["ocr_lang"].text ?? "jpn")
                PickRow(title: T("Translate into"), path: "general.reader_translate",
                        options: [("", T("Off"))] + PageText.targets.map { ($0.0, $0.0 == "app" ? T($0.1) : $0.1) },
                        current: g["reader_translate"].str)
            } header: {
                Text(T("Text of the pages"))
            } footer: {
                Text(T("The reader reads the speech bubbles (OCR); tap a bubble to see it translated. The page is sent to the reading service."))
            }
            Section(T("Text")) {
                StepRow(title: T("Text size"), path: "general.novel_size", value: g["novel_size"].int == 0 ? 19 : g["novel_size"].int, range: 12...32, step: 1)
            }
        }
        .navigationTitle(T("Reading"))
    }
}

struct StudyPrefs: View {
    private var core: Core { Core.shared }
    private let langs: [(String, String)] = [("", "—"), ("ja", "日本語"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
                                             ("it", "Italiano"), ("ko", "한국어"), ("zh", "中文"), ("ru", "Русский"), ("pt", "Português")]
    var body: some View {
        let g = core.g
        Form {
            Section {
                PickRow(title: T("Study language"), path: "general.study_lang", options: langs, current: g["study_lang"].str)
                SwitchRow(title: T("Study while watching"), path: "general.study_in_player", on: g["study_in_player"].bool)
                SwitchRow(title: T("Hints"), path: "general.study_hints", on: g["study_hints"].bool)
                SwitchRow(title: T("Arara's cues"), subtitle: T("The mascot shows up when study mode hides what you already know"),
                          path: "general.study_mascot_cues", on: g["study_mascot_cues"].bool)
            }
            // the writing practice (Study > Writing): new kanji of the user's decks per day, apart from the daily goal
            Section(footer: Text(T("Writing practice, from the kanji of your decks; apart from the daily goal"))) {
                StepRow(title: T("New kanji to write per day"), path: "general.writing_new", value: g["writing_new"].isNull ? 5 : g["writing_new"].int, range: 0...50, step: 1)
            }
            if g["study_in_player"].bool {
                Section {
                    StepRow(title: T("Questions"), path: "general.study_quiz_rate", value: g["study_quiz_rate"].int, range: 0...100, step: 10, unit: "%")
                    SwitchRow(title: T("Questions about the lines"), path: "general.study_quiz_cards", on: g["study_quiz_cards"].bool)
                    SwitchRow(title: T("Listening practice (no subtitles)"), path: "general.study_quiz_listen", on: g["study_quiz_listen"].bool)
                    SwitchRow(title: T("Mix studied words into the subtitles"), path: "general.study_wordmix", on: g["study_wordmix"].bool)
                    if g["study_wordmix"].bool {
                        StepRow(title: T("Mixed words"), path: "general.study_wordmix_rate", value: g["study_wordmix_rate"].int, range: 0...100, step: 10, unit: "%")
                        SwitchRow(title: T("Show the reading"), path: "general.study_wordmix_reading", on: g["study_wordmix_reading"].bool)
                    }
                } header: {
                    Text(T("While watching"))
                }
            }
            Section {
                SwitchRow(title: T("Karaoke"), subtitle: T("Song lyrics light up word by word"), path: "general.karaoke", on: g["karaoke"].bool)
                if g["karaoke"].bool {
                    // the look of the lyrics (Qt's karaoke styles); "as in the file" keeps the song's own
                    SwitchRow(title: T("Lyrics at the top"), path: "general.karaoke_top", on: g["karaoke_top"].bool)
                    StepRow(title: T("Size"), path: "general.karaoke_size", value: g["karaoke_size"].int == 0 ? 100 : g["karaoke_size"].int, range: 50...200, step: 10, unit: "%")
                    PickRow(title: T("Bold"), path: "general.karaoke_bold", options: [("", T("As in the file")), ("on", T("Bold")), ("off", T("Not bold"))], current: g["karaoke_bold"].str)
                    IntPickRow(title: T("Shadow"), path: "general.karaoke_shadow", options: [(-1, T("As in the file")), (0, T("None")), (2, T("Small")), (4, T("Medium")), (8, T("Large"))],
                               current: g["karaoke_shadow"].isNull ? -1 : g["karaoke_shadow"].int)
                    StepRow(title: T("Distance from the edge"), path: "general.karaoke_margin", value: g["karaoke_margin"].int, range: 0...300, step: 10)
                    PickRow(title: T("Colour of the lyrics"), path: "general.karaoke_color",
                            options: [("", T("As in the file")), ("accent", T("Accent colour")), ("#ffffff", T("White")), ("#ffd400", T("Yellow")), ("#5ec8ff", T("Blue"))],
                            current: g["karaoke_color"].str)
                    PickRow(title: T("Colour still to be sung"), path: "general.karaoke_unfilled",
                            options: [("", T("Automatic")), ("#ffffff", T("White")), ("#9e9e9e", T("Gray")), ("#000000", T("Black"))],
                            current: g["karaoke_unfilled"].str)
                }
            }
            // the sounds of the cards (Qt: study_set_volume), heard in the review
            Section {
                Stepper(value: Binding(get: { g["study_volume"].isNull ? 100 : g["study_volume"].int },
                                       set: { v in core.cmd(["cmd": "study_set_volume", "volume": v]) { _ in Core.shared.refresh(["prefs"]) } }),
                        in: 0...100, step: 10) {
                    HStack { Text(T("Volume of the card sounds")); Spacer(); Text("\(g["study_volume"].isNull ? 100 : g["study_volume"].int)%").foregroundStyle(.secondary).monospacedDigit() }
                }
            }
            // AnkiConnect on a computer of the same network: the player's "Send this line to Anki"
            Section {
                KeyField(title: "http://192.168.0.10:8765", value: g["autocards_url"].str, secure: false) { core.set("general.autocards_url", $0) }
                KeyField(title: T("Deck"), value: g["autocards_deck"].str, secure: false) { core.set("general.autocards_deck", $0) }
                KeyField(title: T("Note type"), value: g["autocards_model"].str, secure: false) { core.set("general.autocards_model", $0) }
                KeyField(title: T("Sentence field"), value: g["autocards_f_sentence"].str, secure: false) { core.set("general.autocards_f_sentence", $0) }
                KeyField(title: T("Word field"), value: g["autocards_f_expression"].str, secure: false) { core.set("general.autocards_f_expression", $0) }
                KeyField(title: T("Picture field"), value: g["autocards_f_picture"].str, secure: false) { core.set("general.autocards_f_picture", $0) }
                KeyField(title: T("Sound field"), value: g["autocards_f_audio"].str, secure: false) { core.set("general.autocards_f_audio", $0) }
                Button(T("Test the connection")) { core.cmd(["cmd": "autocards_test"]) }.frame(minHeight: Grid.touch)
                if let i = core.infos["autocards"] { Text(i).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text(T("Cards in Anki on the computer"))
            } footer: {
                Text(T("With Anki and AnkiConnect open on a computer of the same Wi-Fi, the player sends the line on screen, its sound and picture, as a card."))
            }
        }
        .navigationTitle(T("Study"))
    }
}

struct NetworkPrefs: View {
    private var core: Core { Core.shared }
    @State private var pv: JSON = .null
    @State private var proxy = ""
    @State private var importing = false

    var body: some View {
        Form {
            Section {
                Toggle(T("Offline mode"), isOn: Binding(get: { core.g["offline_mode"].bool },
                                                         set: { on in core.cmd(["cmd": "offline_mode", "on": on]) { _ in Core.shared.refresh(["prefs"]) } }))
            }
            // age ratings (core controller_age.rs): titles rated 18 and adult sources hidden and refused, as in Qt
            Section {
                SwitchRow(title: T("Block content rated 18+"),
                          subtitle: T("Adult videos, manga and novels and the sources for adults stop showing in lists, searches and the library, and do not load"),
                          path: "general.block_adult", on: core.g["block_adult"].bool)
            } header: { Text(T("Age rating")) } footer: {
                Text(T("Titles show their rating the Brazilian way (L, 10, 12, 14, 16, 18) on the title page; covers of adult titles carry the 18 badge"))
            }
            // IP protection (Qt's Preferences > Privacy): WARP for free, your own WireGuard file, a proxy, or Tor.
            Section {
                Picker(T("Protection"), selection: Binding(get: { pv["mode"].str.isEmpty ? "off" : pv["mode"].str }, set: { m in
                    if m == "wireguard" && !pv["wg_has"].bool { core.cmd(["cmd": "privacy_warp"]) }
                    else { core.cmd(["cmd": "privacy_set", "mode": m]) }
                })) {
                    Text(T("Off")).tag("off")
                    Text("WireGuard / WARP").tag("wireguard")
                    Text(T("Proxy")).tag("proxy")
                    Text("Tor").tag("tor")
                }
                if !pv["message"].str.isEmpty {
                    Text(pv["message"].str).font(.footnote).foregroundStyle(.secondary)
                }
                if pv["progress"].int > 0 && pv["progress"].int < 100 {
                    ProgressView(value: Double(pv["progress"].int), total: 100)
                }
            } header: {
                Text(T("IP protection"))
            } footer: {
                Text(T("Hides your address from torrent peers and sites. WARP is free and is made with one tap."))
            }
            if pv["mode"].str == "wireguard" || pv["mode"].str.isEmpty || pv["mode"].str == "off" {
                Section("WireGuard") {
                    if pv["wg_has"].bool {
                        LabeledContent(pv["wg_name"].str.isEmpty ? T("Tunnel") : pv["wg_name"].str, value: pv["wg_summary"].str)
                    }
                    Button { core.cmd(["cmd": "privacy_warp"]) } label: { Label(T("Use Cloudflare WARP (free)"), systemImage: "bolt.shield") }
                        .frame(minHeight: Grid.touch)
                    Button { importing = true } label: { Label(T("Open a WireGuard file…"), systemImage: "doc") }
                        .frame(minHeight: Grid.touch)
                }
            }
            if pv["mode"].str == "proxy" {
                Section(T("Proxy")) {
                    TextField("socks5://user:pass@host:port", text: $proxy)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .frame(minHeight: Grid.touch)
                    Button(T("Save")) { core.cmd(["cmd": "privacy_set", "mode": "proxy", "proxy_url": proxy]) }
                        .frame(minHeight: Grid.touch)
                }
            }
            if pv["mode"].str == "tor" {
                Section {
                    Toggle(T("Torrents through Tor too (slow)"), isOn: Binding(get: { pv["torrent_over_tor"].bool },
                                                                              set: { core.cmd(["cmd": "privacy_set", "torrent_over_tor": $0]) }))
                }
            }
            Section {
                Button { core.cmd(["cmd": "privacy_check"]) } label: { Label(T("Check my IP"), systemImage: "magnifyingglass") }
                    .frame(minHeight: Grid.touch)
                if !pv["exit_ip"].str.isEmpty { LabeledContent(T("Address seen by the internet"), value: pv["exit_ip"].str) }
                if !pv["check_error"].str.isEmpty { Text(pv["check_error"].str).font(.footnote).foregroundStyle(.red) }
            }
        }
        .navigationTitle(T("Connection & privacy"))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .text]) { r in
            guard case .success(let url) = r else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { core.toast = T("Could not read that file."); return }
            core.cmd(["cmd": "privacy_set", "mode": "wireguard", "wg_conf": text, "wg_name": url.deletingPathExtension().lastPathComponent])
        }
        .task {
            var first = true
            while !Task.isCancelled {
                pv = await core.state("privacy")
                if first { proxy = pv["proxy_url"].str; first = false }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct AddonsPrefs: View {
    /// A repository of extensions or a list of novel plugins the user added, taken away again.
    private func removeRepo(_ r: String) {
        let c = Core.shared
        if c.g["images_repo"].str == r { c.set("general.images_repo", "") }
        else if c.g["text_repo"].str == r { c.set("general.text_repo", "") }
        else { c.cmd(["cmd": "suwayomi_remove_repo", "url": r]) { _ in Core.shared.refresh(["prefs", "manga"]) } }
    }
    @State private var url = ""
    private var core: Core { Core.shared }
    var body: some View {
        let addons = core.prefs["extra"]["addons"].arr
        Form {
            Section {
                ForEach(addons, id: \.self) { a in
                    Toggle(isOn: Binding(get: { a["enabled"].bool }, set: { on in
                        core.cmd(["cmd": "toggle_addon", "url": a["url"].str, "on": on]) { _ in Core.shared.refresh(["prefs"]) }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a["name"].text ?? a["url"].str).lineLimit(2)
                            Text(a["url"].str).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            core.cmd(["cmd": "remove_addon", "url": a["url"].str]) { _ in Core.shared.refresh(["prefs"]) }
                        } label: { Label(T("Remove"), systemImage: "trash") }
                    }
                }
                if addons.isEmpty { Text(T("No addons yet")).foregroundStyle(.secondary) }
            } footer: {
                Text(T("You can add your own addons and extensions. None come preconfigured."))
            }
            // extension repositories (Images) and novel plugin lists (Text) the user added
            let repos = core.g["suwayomi_repos"].arr.map(\.str) + [core.g["images_repo"].str, core.g["text_repo"].str].filter { !$0.isEmpty }
            if !repos.isEmpty {
                Section(T("Sources")) {
                    ForEach(repos, id: \.self) { r in
                        HStack {
                            Text(r).font(.footnote).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            Button(role: .destructive) { removeRepo(r) } label: {
                                Image(systemName: "trash").frame(width: Grid.touch, height: Grid.touch)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(T("Remove"))
                        }
                    }
                }
            }
            // one box for everything, as in the computer app: a video addon (Stremio manifest), a repository of manga
            // extensions, a list of novel plugins, many links at once, or a pack (JSON by mode, with what to install)
            Section {
                TextField(T("Link, several links or a pack"), text: $url, axis: .vertical)
                    .lineLimit(2...8)
                    .font(.footnote.monospaced())
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .frame(minHeight: Grid.touch)
                HStack(spacing: Grid.gutter) {
                    Button {
                        if let t = UIPasteboard.general.string { url = t }
                    } label: { Label(T("Paste"), systemImage: "doc.on.clipboard").frame(maxWidth: .infinity, minHeight: Grid.touch) }
                    .buttonStyle(.bordered)
                    Button {
                        add()
                    } label: { Label(T("Add"), systemImage: "plus").frame(maxWidth: .infinity, minHeight: Grid.touch) }
                    .buttonStyle(.borderedProminent)
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text(T("Add an addon"))
            } footer: {
                Text(T("Video addons, manga extension repositories and novel plugin lists. A pack with many links works too."))
            }
        }
        .navigationTitle(T("Addons"))
    }

    private func add() {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        core.cmd(["cmd": "add_any_addon", "url": text, "kind": "auto"]) { _ in Core.shared.refresh(["prefs"]) }
        url = ""
    }
}

struct AccountsPrefs: View {
    private var core: Core { Core.shared }
    var body: some View {
        let logged = core.prefs["extra"]["malLogged"].bool
        Form {
            Section("MyAnimeList") {
                if logged {
                    if let info = core.prefs["extra"]["malListInfo"].text { Text(info).font(.footnote).foregroundStyle(.secondary) }
                    Button(T("Refresh the list")) { core.cmd(["cmd": "refresh_mal_list"]) }
                    Button(T("Sign out"), role: .destructive) { core.cmd(["cmd": "mal_logout"]) { _ in Core.shared.refresh(["prefs"]) } }
                } else {
                    Button(T("Sign in")) { core.cmd(["cmd": "mal_login"]) }
                    // the browser did not come back to the app: paste the address it ended on (Qt: mal_finish_with)
                    KeyField(title: T("Paste the address the browser ended on"), value: "", secure: false) { u in
                        if !u.isEmpty { core.cmd(["cmd": "mal_finish_with", "url": u]) { _ in Core.shared.refresh(["prefs"]) } }
                    }
                    if let i = core.infos["mal"] { Text(i).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            ServiceAccounts()
        }
        .navigationTitle(T("Accounts and keys"))
    }
}

/// Real-Debrid, Anime Skip and the TMDB / OMDb keys (the Qt Accounts dialog).
private struct ServiceAccounts: View {
    @State private var skipPass = ""
    private var core: Core { Core.shared }
    var body: some View {
        let rd = core.prefs["debrid"], skip = core.prefs["anime_skip"], md = core.prefs["metadata"]
        Section {
            Toggle(T("Use Real-Debrid for torrents"), isOn: Binding(get: { rd["enabled"].bool }, set: { core.set("debrid.enabled", $0) }))
            KeyField(title: T("API token"), value: rd["api_key"].str) { core.set("debrid.api_key", $0) }
            Button(T("Test the token")) { core.cmd(["cmd": "test_real_debrid"]) }
            if let i = core.infos["realdebrid"] ?? core.infos["real_debrid"] { Text(i).font(.footnote).foregroundStyle(.secondary) }
            Link(T("Get your API token"), destination: URL(string: "https://real-debrid.com/apitoken")!)
        } header: { Text("Real-Debrid") } footer: {
            Text(T("With a debrid account the torrents are downloaded by the service, not shared from your phone."))
        }
        Section {
            Toggle(T("Show the skip button"), isOn: Binding(get: { skip["enabled"].bool }, set: { core.set("anime_skip.enabled", $0) }))
            Toggle(T("Skip automatically"), isOn: Binding(get: { skip["auto_skip"].bool }, set: { core.set("anime_skip.auto_skip", $0) }))
            KeyField(title: T("Client ID"), value: skip["client_id"].str, secure: false) { core.set("anime_skip.client_id", $0) }
            if skip["token"].str.isEmpty {
                KeyField(title: T("Email or username"), value: skip["email"].str, secure: false) { core.set("anime_skip.email", $0) }
                SecureField(T("Password"), text: $skipPass).textContentType(.password)
                Button(T("Log in")) {
                    core.cmd(["cmd": "anime_skip_login", "email": skip["email"].str, "password": skipPass]) { _ in Core.shared.refresh(["prefs"]) }
                    skipPass = ""
                }
            } else {
                Button(T("Log out"), role: .destructive) { core.cmd(["cmd": "anime_skip_logout"]) { _ in Core.shared.refresh(["prefs"]) } }
            }
            Link(T("Get a client ID"), destination: URL(string: "https://anime-skip.com/account")!)
        } header: { Text("Anime Skip") }
        Section {
            KeyField(title: T("TMDB API key or read access token"), value: md["tmdb_key"].str) { core.set("metadata.tmdb_key", $0) }
            KeyField(title: T("OMDb API key (backup for posters and titles)"), value: md["omdb_key"].str) { core.set("metadata.omdb_key", $0) }
            Link(T("Get a free OMDb key"), destination: URL(string: "https://www.omdbapi.com/apikey.aspx")!)
        } header: { Text("TMDB / OMDb / IMDb") } footer: {
            Text(T("Posters, ratings and details of films and series (IMDb ratings come through OMDb)."))
        }
    }
}

/// A key or name typed once: saved when the field is left or Return is pressed.
private struct KeyField: View {
    let title: String
    let value: String
    var secure = true
    let save: (String) -> Void
    @State private var text = ""
    @State private var loaded = false
    var body: some View {
        Group {
            if secure { SecureField(title, text: $text) } else { TextField(title, text: $text) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { save(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .onDisappear { if text != value { save(text.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        .onAppear { if !loaded { text = value; loaded = true } }
    }
}


/// Subtitles (the Qt Preferences page): languages, cleaning, sync, the look on the video and the translator.
struct SubtitlePrefs: View {
    private var core: Core { Core.shared }
    private static let langs = [("pt", "Português (Brasil)"), ("en", "English"), ("es", "Español"), ("ja", "日本語"), ("fr", "Français"),
                                ("de", "Deutsch"), ("it", "Italiano"), ("ko", "한국어"), ("zh", "中文")]
    var body: some View {
        let sb = core.prefs["subtitles"], st = sb["style"]
        Form {
            Section {
                SwitchRow(title: T("Subtitles"), path: "subtitles.enabled", on: sb["enabled"].bool)
                PickRow(title: T("My language"), path: "subtitles.target_lang", options: Self.langs, current: sb["target_lang"].text ?? "pt")
                SwitchRow(title: T("Remove the notes for the deaf"), subtitle: T("[music], (laughs), JOHN:"), path: "subtitles.strip_sdh", on: sb["strip_sdh"].bool)
                SwitchRow(title: T("Line up with the speech by itself"), path: "subtitles.auto_sync", on: sb["auto_sync"].bool)
            }
            Section(T("Look")) {
                StepRow(title: T("Size"), path: "subtitles.style.size", value: st["size"].int == 0 ? 55 : st["size"].int, range: 20...120, step: 5, unit: "")
                ColorRow(title: T("Text colour"), path: "subtitles.style.text_color", value: st["text_color"].str)
                ColorRow(title: T("Outline colour"), path: "subtitles.style.border_color", value: st["border_color"].str)
                SwitchRow(title: T("Bold"), path: "subtitles.style.bold", on: st["bold"].bool)
                SwitchRow(title: T("Background box"), path: "subtitles.style.bg_enabled", on: st["bg_enabled"].bool)
                if st["bg_enabled"].bool {
                    ColorRow(title: T("Box colour"), path: "subtitles.style.bg_color", value: st["bg_color"].str)
                    StepRow(title: T("Box opacity"), path: "subtitles.style.bg_opacity", value: st["bg_opacity"].int, range: 0...100, step: 10, unit: "%")
                }
                StepRow(title: T("Position"), path: "subtitles.style.position", value: st["position"].int == 0 ? 95 : st["position"].int, range: 0...100, step: 5, unit: "%")
                SwitchRow(title: T("Use this style on styled subtitles too"), path: "subtitles.style.force_style", on: st["force_style"].bool)
            }
            Section {
                PickRow(title: T("Translator"), path: "subtitles.provider",
                        options: [("none", T("None")), ("libretranslate", "LibreTranslate"), ("gemini", "Gemini"), ("claude", "Claude"), ("openai", "OpenAI")],
                        current: sb["provider"].text ?? "none")
                switch sb["provider"].str {
                case "libretranslate":
                    KeyRow(title: T("Server address"), path: "subtitles.libre_url", value: sb["libre_url"].str)
                    KeyRow(title: T("API key"), path: "subtitles.libre_key", value: sb["libre_key"].str)
                case "gemini": KeyRow(title: T("API key"), path: "subtitles.gemini_key", value: sb["gemini_key"].str)
                case "claude": KeyRow(title: T("API key"), path: "subtitles.claude_key", value: sb["claude_key"].str)
                case "openai":
                    KeyRow(title: T("API key"), path: "subtitles.openai_key", value: sb["openai_key"].str)
                    KeyRow(title: T("Server address"), path: "subtitles.openai_base", value: sb["openai_base"].str)
                default: EmptyView()
                }
                if sb["provider"].str != "none" && !sb["provider"].str.isEmpty {
                    Button(T("Test the translator")) { core.cmd(["cmd": "test_translator"]) }
                    if let i = core.infos["translator"] { Text(i).font(.footnote).foregroundStyle(.secondary) }
                }
                NavigationLink { TranslatorsScreen() } label: { Label(T("Compare the translators"), systemImage: "gauge.with.dots.needle.33percent") }
            } header: { Text(T("Translation")) } footer: {
                Text(T("Translates subtitles, manga balloons and novels into your language."))
            }
        }
        .navigationTitle(T("Subtitles and translation"))
    }
}

/// Arara's reminders: on or off, the quiet hours and an example.
struct NoticePrefs: View {
    private var core: Core { Core.shared }
    var body: some View {
        let g = core.g
        Form {
            Section {
                SwitchRow(title: T("Arara's reminders"), subtitle: T("Streak at risk, daily goal, cards waiting"), path: "general.banners", on: g["banners"].bool)
            }
            if g["banners"].bool {
                Section {
                    IntPickRow(title: T("Quiet from"), path: "general.banner_quiet_from", options: (0..<24).map { ($0, String(format: "%02d:00", $0)) },
                               current: g["banner_quiet_from"].int)
                    IntPickRow(title: T("Quiet until"), path: "general.banner_quiet_to", options: (0..<24).map { ($0, String(format: "%02d:00", $0)) },
                               current: g["banner_quiet_to"].int)
                } header: { Text(T("Quiet hours")) }
                Section {
                    ForEach([("streak", T("Streak at risk")), ("goal", T("Daily goal")), ("review", T("Cards waiting")), ("quest", T("Quests")), ("idle", T("Come back"))], id: \.0) { k, n in
                        Button(n) { core.cmd(["cmd": "banner_test", "kind": k]) }
                    }
                } header: { Text(T("See an example")) }
            }
        }
        .navigationTitle(T("Reminders"))
    }
}

/// A colour setting ("#RRGGBB") with the system colour picker.
private struct ColorRow: View {
    let title: String
    let path: String
    let value: String
    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(hex: value) ?? .white }, set: { c in
            let u = UIColor(c)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            u.getRed(&r, green: &g, blue: &b, alpha: &a)
            Core.shared.set(path, String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255)))
        }), supportsOpacity: false)
    }
}


/// Every translator with its state: test one or all with the same sentence, see the time and the result
/// (Qt: Preferences > Translators, translator_test / translator_test_all).
struct TranslatorsScreen: View {
    @State private var text = ""
    @State private var tr: JSON = .null
    private var core: Core { Core.shared }
    var body: some View {
        Form {
            Section {
                TextField(tr["sample"].str.isEmpty ? T("Sentence to translate") : tr["sample"].str, text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .frame(minHeight: Grid.touch)
                Button { core.cmd(["cmd": "translator_test_all", "text": text, "target": ""]) } label: {
                    Label(T("Test all"), systemImage: "play.circle").frame(minHeight: Grid.touch)
                }
            } footer: {
                Text(T("Translates the sentence into") + " " + tr["target"].str + ".")
            }
            Section {
                ForEach(tr["list"].arr, id: \.self) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(t["name"].str).font(.headline)
                            if t["free"].bool { Text(T("Free")).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(.green.opacity(0.2), in: Capsule()) }
                            Spacer()
                            Button(T("Test")) { core.cmd(["cmd": "translator_test", "id": t["id"].str, "text": text, "target": ""]) }
                                .buttonStyle(.bordered)
                                .disabled(!t["ready"].bool)
                                .frame(minHeight: Grid.touch)
                        }
                        switch t["state"].str {
                        case "running": HStack(spacing: 6) { ProgressView(); Text(T("Testing...")).font(.footnote) }
                        case "ok":
                            Text("\(t["ms"].int) ms · " + t["text"].str).font(.footnote).foregroundStyle(.secondary)
                        case "error": Text(t["text"].str).font(.footnote).foregroundStyle(.red)
                        default:
                            Text(t["ready"].bool ? T("Ready") : T("Needs a key in Preferences")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(T("Translators"))
        .task {
            while !Task.isCancelled {
                Core.shared.refresh(["prefs"])
                tr = core.prefs["extra"]["translators"]
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// The torrents kept on the phone, by title, with their size; swipe one away to free the space (Qt: remove_torrent).
struct TorrentsScreen: View {
    @State private var st: JSON = .null
    private var core: Core { Core.shared }
    private func load() async { st = await core.state("torrents") }
    var body: some View {
        List {
            Section {
                LabeledContent(T("Total"), value: st["total"].str)
                LabeledContent(T("Saved"), value: st["saved"].str)
                LabeledContent(T("Cache"), value: st["cache"].str)
            }
            ForEach(st["groups"].arr, id: \.self) { g in
                Section(g["title"].str) {
                    ForEach(g["rows"].arr, id: \.self) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r["title"].str).lineLimit(2)
                                Text(r["detail"].str).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(r["size"].str).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                            Button(role: .destructive) {
                                core.cmd(["cmd": "remove_torrent", "key": r["key"].str]) { _ in Task { await load() } }
                            } label: { Image(systemName: "trash").frame(width: Grid.touch, height: Grid.touch) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(T("Remove"))
                        }
                        .frame(minHeight: Grid.touch)
                    }
                }
            }
            if st["groups"].arr.isEmpty {
                Text(T("No torrents on the phone.")).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(T("Torrents"))
        .task { await load() }
        .refreshable { await load() }
    }
}
