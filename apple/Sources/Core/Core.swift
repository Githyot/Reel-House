import AVFoundation
import Foundation
import Observation
import UIKit

/// The Rust core (the same static library as the Qt app, C interface in qt/src/bridge.h), seen by SwiftUI.
/// Every call into the core runs on one serial queue, off the main thread, so the interface never waits for it.
/// Like the Qt bridge (qt/src/corebridge.cpp) it polls the core 20 times a second, and refetches only the states
/// whose events came in.
@Observable @MainActor
final class Core {
    static let shared = Core()

    var home: JSON = .null
    var search: JSON = .null
    var library: JSON = .null
    var detail: JSON = .null
    var player: JSON = .null
    /// `player` without the parts that change while it plays (clock, numbers, notices): for lists and menus
    var playerSlow: JSON = .null
    var settings: JSON = .null
    var prefs: JSON = .null
    var notices: JSON = .null
    var genre: JSON = .null
    var manga: JSON = .null
    var study: JSON = .null
    var learn: JSON = .null
    var shared: JSON = .null
    /// X-Ray of the playing video (cast in the scene, music, trivia), read while its sheet is open
    var xray: JSON = .null
    /// the video's clock as the X-Ray last saw it (kept out of `xray`, see assign)
    var xrayPos: Double = 0
    /// connection state {online, network, forced} (src/connectivity.rs)
    var net: JSON = .null
    /// the last seek-bar preview picture the core made ({t, path}, event "thumb")
    var thumb: JSON = .null
    /// the last line of each kind of check (Real-Debrid test, translator test...), shown under its button
    var infos: [String: String] = [:]
    @ObservationIgnored var extPort = 0
    /// bumped when the mode changes from More: the app shows that mode's first tab
    var homeTick = 0
    var tasks: JSON = .null
    var profiles: JSON = .null
    /// sync between devices (src/controller_sync.rs): server, account of the profile in use, last run
    var sync: JSON = .null
    var calendar: JSON = .null
    var toast: String?
    var banner: JSON = .null
    var started = false
    var playing = false
    /// grows each time the core opened a title page by itself (a notice, the next episode...)
    var detailOpened = 0

    var mode: String { manga["mode"].text ?? "video" }
    var uiLang: String { prefs["uiLang"].text ?? String(Locale.preferredLanguages.first?.prefix(2) ?? "en") }

    @ObservationIgnored nonisolated(unsafe) var bridge: OpaquePointer?
    @ObservationIgnored nonisolated let queue = DispatchQueue(label: "org.reelhouse.core", qos: .userInitiated)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var tasksRaw = ""
    @ObservationIgnored private var trCache: [String: String] = [:]
    @ObservationIgnored var frameHandler: (() -> Void)?
    nonisolated static let framePending = FrameFlag()
    /// the extensions page is open: their list lives in the prefs state but changes with the "manga" events
    nonisolated(unsafe) static var watchPrefs = false
    /// Learn is on screen (or a lesson is open): its state changes with the "study" events
    nonisolated(unsafe) static var watchLearn = false
    nonisolated(unsafe) static var watchShared = false
    nonisolated(unsafe) static var watchXray = false

    /// The data folder of the Qt app (Qt's AppDataLocation on iOS), so the library, progress and settings carry over.
    nonisolated static var dataDir: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Reelhouse/Reelhouse", isDirectory: true)
    }

    func start() {
        guard !started else { return }
        started = true
        let fm = FileManager.default
        let data = Core.dataDir
        try? fm.createDirectory(at: data, withIntermediateDirectories: true)
        setenv("REELHOUSE_DATA", data.path, 0)
        setenv("REELHOUSE_SYSTEM_LANG", Locale.current.identifier, 0)
        setenv("TMPDIR", NSTemporaryDirectory(), 0)
        Core.copyBundled(to: data)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        // manga pages are upscaled with Core ML (PageUpscaler); the core must know before it starts
        PageUpscaler.register()
        queue.async {
            let b = rh_new()
            Task { @MainActor in
                Core.shared.bridge = b
                Core.shared.afterStart()
            }
        }
    }

    private func afterStart() {
        guard let b = bridge else { toast = "The core could not start."; return }
        ImageLoader.shared.setProxyPort(Int(rh_privacy_port()))
        // one redraw asked of the main thread at a time: mpv calls this for every frame, and a queue of redraws there
        // left the touches waiting (the player's buttons seemed dead)
        rh_set_frame_callback(b, { _ in
            guard Core.framePending.testAndSet() else { return }
            DispatchQueue.main.async {
                Core.framePending.clear()
                MainActor.assumeIsolated { Core.shared.frameHandler?() }
            }
        }, nil)
        refresh(["settings", "prefs", "notices", "profiles", "manga", "library", "study", "net"])
        cmd(["cmd": "load_home"])
        Player.shared.prepare()
        startExtensionHost()
        // back from the background: iOS closed the app's listening sockets while it was suspended
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                Core.shared.reopenExtensionHost(); Core.shared.hello()
                // the extensions' sources again if they were lost while the app slept
                if Core.shared.mode == "images" { Core.shared.cmd(["cmd": "suwayomi_enter"]) }
            }
            // IP protection's gateway too (covers and plugins went through a closed port: all refused)
            DispatchQueue.global(qos: .userInitiated).async { ImageLoader.shared.setProxyPort(Int(rh_privacy_heal())) }
        }
        // Arara's reminders start once the core knows the time zone and language (notify_study.rs), as in the Qt app
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Core.shared.hello() }
        // study time (StudyTimeBeacon in Qt): a ping every 20 s while the app is on screen
        let ping = Timer(timeInterval: 20, repeats: true) { _ in
            Task { @MainActor in
                guard UIApplication.shared.applicationState == .active else { return }
                Core.shared.cmd(["cmd": "time_ping", "focused": true, "input": true, "tz": TimeZone.current.secondsFromGMT() / 60])
            }
        }
        RunLoop.main.add(ping, forMode: .common)
        if let extra = ProcessInfo.processInfo.environment["REELHOUSE_TEST_CMDS"],
           let arr = try? JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [[String: Any]] {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                for c in arr {
                    Core.shared.cmd(await Core.shared.testResolve(c))
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        // the daily copy of everything to the user's iCloud Drive folder (BackupScreen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { CloudBackup.shared.dailyIfDue() }
        let t = Timer(timeInterval: 0.05, repeats: true) { _ in Task { @MainActor in Core.shared.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The manga extensions run inside the app on the Java VM linked into the device build (src/exthost_ios.rs,
    /// Sources/JVM/ExtJVM.mm); the core is told the host's port, as the Qt app did. Booting takes about a second.
    private func startExtensionHost() {
        #if REELHOUSE_IOS_JVM
        let dir = Core.dataDir.appendingPathComponent("extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bundle = Bundle.main.bundlePath
        queue.async {
            let port = bundle.withCString { b in dir.path.withCString { d in rh_ios_ext_host_start(b, d) } }
            Task { @MainActor in Core.shared.extPort = Int(port); Core.shared.cmd(["cmd": "ext_host", "port": Int(port), "dir": dir.path]) }
        }
        #endif
    }

    /// The extension host's local server again, on a new port if iOS closed the old one; the core is told.
    func hello() {
        cmd(["cmd": "banner_hello", "tz": TimeZone.current.secondsFromGMT() / 60, "lang": uiLang])
    }

    func reopenExtensionHost() {
        #if REELHOUSE_IOS_JVM
        let dir = Core.dataDir.appendingPathComponent("extensions", isDirectory: true)
        queue.async {
            let port = dir.path.withCString { rh_ios_ext_host_relisten($0) }
            Task { @MainActor in
                guard port != 0, Int(port) != Core.shared.extPort else { return }
                Core.shared.extPort = Int(port)
                Core.shared.cmd(["cmd": "ext_host", "port": Int(port), "dir": dir.path])
            }
        }
        #endif
    }

    // MARK: commands and states

    /// Sends a command (the same JSON the QML pages send). `then` gets the core's answer on the main thread.
    func cmd(_ c: [String: Any], then: (@MainActor (JSON) -> Void)? = nil) {
        guard let b = bridge,
              let data = try? JSONSerialization.data(withJSONObject: c),
              let s = String(data: data, encoding: .utf8) else { return }
        queue.async {
            let r = s.withCString { Core.take(rh_cmd(b, $0)) }
            if let then { Task { @MainActor in then(r) } }
        }
    }

    /// Tests only (REELHOUSE_TEST_CMDS): ids the test cannot know ahead are named instead and found in the study
    /// state when the command is sent: "$deck:Name" is that deck's id, "$model:Name" that note type's id.
    func testResolve(_ c: [String: Any]) async -> [String: Any] {
        guard c.values.contains(where: { ($0 as? String)?.hasPrefix("$") == true }) else { return c }
        let st = await state("study")
        var out = c
        for (k, v) in c {
            guard let s = v as? String else { continue }
            if s.hasPrefix("$deck:") {
                let name = String(s.dropFirst(6))
                out[k] = st["decks"].arr.first { $0["name"].str == name }?["id"].int ?? 0
            } else if s.hasPrefix("$model:") {
                let name = String(s.dropFirst(7))
                out[k] = st["models"].arr.first { $0["name"].str == name }?["id"].int ?? 0
            }
        }
        return out
    }

    /// One state of the core, fetched now.
    func state(_ name: String) async -> JSON {
        guard let b = bridge else { return .null }
        return await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: name.withCString { Core.take(rh_state(b, $0)) }) }
        }
    }

    /// "Check the connection" (About): the core's checks, as plain lines (slow: real requests).
    func diagnose() async -> String {
        guard let b = bridge else { return "no core" }
        return await withCheckedContinuation { cont in
            queue.async {
                var text = ""
                if let p = rh_diagnose(b) { text = String(cString: p); rh_free_str(p) }
                cont.resume(returning: text)
            }
        }
    }

    func refresh(_ names: [String]) {
        guard let b = bridge else { return }
        queue.async {
            var out: [String: JSON] = [:]
            for n in names { out[n] = n.withCString { Core.take(rh_state(b, $0)) } }
            Task { @MainActor in Core.shared.assign(out) }
        }
    }

    /// The interface's words in the user's language (the core's own table, src/i18n.rs).
    func tr(_ text: String) -> String {
        let lang = uiLang
        let key = lang + "\u{1}" + text
        if let hit = trCache[key] { return hit }
        var out = text
        lang.withCString { l in text.withCString { t in
            if let r = rh_tr(l, t) { out = String(cString: r); rh_free_str(r) }
        } }
        trCache[key] = out
        return out
    }

    nonisolated static func take(_ p: UnsafeMutablePointer<CChar>?) -> JSON {
        guard let p else { return .null }
        let s = String(cString: p)
        rh_free_str(p)
        return JSON(text: s)
    }

    // MARK: the poll

    private func tick() {
        guard let b = bridge, !polling else { return }
        polling = true
        ticks += 1
        let n = ticks
        queue.async {
            let r = Core.take(rh_poll(b))
            var want = Set<String>()
            var others: [JSON] = []
            for e in r["events"].arr {
                switch e["e"].str {
                case "home", "progress": want.insert("home")
                case "search": want.insert("search")
                case "library": want.insert("library")
                case "detail", "mal": want.insert("detail")
                case "player": want.insert("player")
                case "notices": want.formUnion(["notices", "home", "library"])
                case "genre": want.insert("genre")
                case "calendar": want.insert("calendar")
                case "manga": want.insert("manga"); if Core.watchPrefs { want.insert("prefs") }
                case "mode": want.formUnion(["manga", "prefs"])
                case "study": want.insert("study"); if Core.watchLearn { want.insert("learn") }; if Core.watchShared { want.insert("shared") }
                case "profiles": want.formUnion(["profiles", "sync"])
                case "sync": want.insert("sync")
                case "xray": if Core.watchXray { want.insert("xray") }
                case "net": want.insert("net")
                case "downloads": want.insert("detail")
                case "info": want.insert("prefs"); others.append(e)
                case "restored": want.formUnion(["home", "library", "detail", "notices", "prefs", "settings", "manga", "study", "profiles"]); if Core.watchLearn { want.insert("learn") }
                default: others.append(e)
                }
            }
            let playing = r["playing"].bool
            if playing && n % 5 == 0 { want.insert("player") }
            var states: [String: JSON] = [:]
            for w in want { states[w] = w.withCString { Core.take(rh_state(b, $0)) } }
            var tasks: String?
            if n % 10 == 0, let raw = rh_state(b, "tasks") { tasks = String(cString: raw); rh_free_str(raw) }
            Task { @MainActor in
                let c = Core.shared
                c.polling = false
                c.playing = playing
                c.assign(states)
                if let tasks, tasks != c.tasksRaw { c.tasksRaw = tasks; c.tasks = JSON(text: tasks) }
                for e in others { c.handle(e) }
            }
        }
    }

    /// The fields of the player's state that change many times a second while it plays.
    nonisolated static let fastPlayerKeys: Set<String> = ["pos", "paused", "volume", "stats", "statusLine", "statusSub",
        "message", "subMessage", "buffering", "flash", "studyCue", "studyNotice", "studyQuiz", "next", "skip", "thumb",
        "studyMarks", "cache", "subText", "subStart", "subEnd"]

    nonisolated static func slowPlayer(_ v: JSON) -> JSON {
        guard case .object(var o) = v else { return v }
        for k in fastPlayerKeys { o.removeValue(forKey: k) }
        return .object(o)
    }

    private func assign(_ states: [String: JSON]) {
        for (k, v) in states {
            switch k {
            case "home": home = v
            case "search": search = v
            case "library": library = v
            case "detail": detail = v
            case "player":
                player = v
                // the lists over the video (episodes, sources, X-Ray, the track menu) read this calmer copy: the
                // clock and the download numbers change it several times a second, and a list rebuilt that often
                // stopped its scroll and jumped back (HP 2026-12-18, as the readers did before)
                let slow = Core.slowPlayer(v)
                if slow != playerSlow { playerSlow = slow }
            case "settings": settings = v
            case "prefs": prefs = v; trCache.removeAll()
            case "notices": notices = v; Notifier.shared.update(v)
            case "genre": genre = v
            case "calendar": calendar = v
            case "manga": manga = v
            case "study": study = v
            case "learn": learn = v; Core.watchLearn = Core.watchLearn || !v["session"].isNull
            case "profiles": profiles = v
            case "sync": sync = v
            case "shared": shared = v
            case "xray":
                // its clock lives apart: the X-Ray reads again every second, and only "In this scene" follows the
                // clock; the other tabs' lists stay as they are while they scroll
                let pos = v["pos"].num
                var rest = v
                if case .object(var o) = v { o.removeValue(forKey: "pos"); rest = .object(o) }
                if rest != xray { xray = rest }
                if pos != xrayPos { xrayPos = pos }
            case "net": net = v
            default: break
            }
        }
    }

    private func handle(_ e: JSON) {
        switch e["e"].str {
        case "toast": toast = e["text"].text.map { tr($0) }
        case "banner": banner = e
        case "open_detail": detailOpened += 1; refresh(["detail"])
        case "open_url": if let u = e["url"].url { UIApplication.shared.open(u) }
        case "privacy": ImageLoader.shared.setProxyPort(e["proxy_port"].int)
        case "playback": refresh(["player"])
        case "thumb": thumb = e
        // what the addon box did ("Installed X.", "Adding 9 links…", an error), shown like the computer app's line
        case "info":
            if let t = e["text"].text { infos[e["kind"].str] = tr(t) }
            if e["kind"].str == "addon", let t = e["text"].text { toast = tr(t) }
        default: break
        }
    }

    // MARK: files that ride inside the app

    /// The course packs and kana sounds (assets/learn, assets/kana) are copied to the data folder, where the core
    /// looks for them, when missing or changed (as main.cpp does for the Qt app).
    nonisolated static func copyBundled(to data: URL) {
        let fm = FileManager.default
        guard let res = Bundle.main.resourceURL?.appendingPathComponent("Bundled") else { return }
        for sub in ["learn", "kana"] {
            let from = res.appendingPathComponent(sub), to = data.appendingPathComponent(sub)
            guard let files = try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            for f in files {
                let dst = to.appendingPathComponent(f.lastPathComponent)
                let a = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                let b = (try? dst.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
                if a == b { continue }
                try? fm.removeItem(at: dst)
                try? fm.copyItem(at: f, to: dst)
            }
        }
    }
}

/// Shorthand for the interface's words.
@MainActor func T(_ s: String) -> String { Core.shared.tr(s) }

/// A flag set from mpv's thread and cleared on the main thread (one pending redraw at a time).
final class FrameFlag: @unchecked Sendable {
    private var on = false
    private let lock = NSLock()
    /// true when it was off (and is on now)
    func testAndSet() -> Bool { lock.lock(); defer { lock.unlock() }; if on { return false }; on = true; return true }
    func clear() { lock.lock(); on = false; lock.unlock() }
}
