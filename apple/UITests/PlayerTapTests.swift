import XCTest

/// The player's buttons do what they say (HP, 2026-12-18: "botões do player ainda não fazem nada"). A real video
/// (a 2 min test picture in this bundle) plays in the simulator's mpv, and every control is tapped the way a finger
/// does it (a touch at the button's place, through the whole screen's hit testing); each tap must change the player:
/// pause shows Play, ±10 s moves the clock, the X-Ray and the track menu open, Mute turns into Unmute, Close closes.
final class PlayerTapTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        let video = Bundle(for: PlayerTapTests.self).path(forResource: "player-test", ofType: "mp4") ?? ""
        let cmds: [[String: Any]] = [["cmd": "play_url", "url": video, "title": "Player test"]]
        let data = try! JSONSerialization.data(withJSONObject: cmds)
        app.launchEnvironment["REELHOUSE_TEST_CMDS"] = String(data: data, encoding: .utf8)
        // the controls stay up: each tap below is about its button, not about the 3 s hiding
        app.launchEnvironment["REELHOUSE_KEEP_CONTROLS"] = "1"
        app.launch()
    }

    private func tapAt(_ e: XCUIElement) {
        let f = e.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
    }

    /// The clock on the left of the seek bar, in seconds.
    private func position() -> Double? {
        let t = app.staticTexts["player-pos"]
        guard t.exists else { return nil }
        let parts = t.label.split(separator: ":").compactMap { Double($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The controls hide by themselves after 3 s of playing: a tap on an empty part of the video brings them back.
    private func showControls() {
        let pp = app.buttons["player-playpause"]
        if pp.exists && pp.isHittable { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.55)).tap()
        _ = pp.waitForExistence(timeout: 3)
    }

    /// The whole element is on the screen (HP 2026-12-24: "janelas do player quando abre ficam fora do eixo").
    private func onScreen(_ e: XCUIElement, _ what: String) {
        let win = app.windows.firstMatch.frame
        let f = e.frame
        print("PLAYER TAP: \(what) at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) in \(Int(win.width))×\(Int(win.height))")
        XCTAssertTrue(e.exists && !f.isEmpty && win.insetBy(dx: -1, dy: -1).contains(f), "\(what) is off the screen: \(f) in \(win)")
    }

    private func wait(_ what: String, timeout: Double = 4, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return true }
            usleep(200_000)
        }
        print("PLAYER TAP FAILED: \(what)")
        return false
    }

    func testPlayerButtonsWork() {
        let pp = app.buttons["player-playpause"]
        // the video starts 3 s after the app (REELHOUSE_TEST_CMDS); the controls come with the playing picture
        if !pp.waitForExistence(timeout: 120) {
            print("PLAYER TAP DEBUG: \(app.debugDescription.prefix(3000))")
            XCTFail("the player never showed its controls"); return
        }
        sleep(1)
        showControls()
        print("PLAYER TAP: playing, button says \(pp.label)")

        // pause: the button turns into Play (and the controls stay while paused)
        let wasLabel = pp.label
        tapAt(pp)
        XCTAssertTrue(wait("play/pause did not change (\(wasLabel))") { pp.exists && pp.label != wasLabel }, "play/pause")
        print("PLAYER TAP: after play/pause the button says \(pp.label)")

        // ahead 10 s and back 10 s move the clock
        showControls()
        if let p0 = position() {
            tapAt(app.buttons["player-fwd10"])
            XCTAssertTrue(wait("+10 s did not move the clock from \(p0)") { (position() ?? p0) >= p0 + 8 }, "+10 s")
            let p1 = position() ?? p0
            showControls()
            tapAt(app.buttons["player-back10"])
            XCTAssertTrue(wait("-10 s did not move the clock from \(p1)") { (position() ?? p1) <= p1 - 8 }, "-10 s")
            print("PLAYER TAP: clock \(p0) → \(p1) → \(position() ?? -1)")
        } else {
            XCTFail("no clock on the seek bar")
        }

        // the audio menu opens, and Mute in it mutes (the menu shows Unmute the next time)
        showControls()
        tapAt(app.buttons["player-audio"])
        let mute = app.buttons.matching(NSPredicate(format: "label IN %@", ["Mute", "Silenciar"])).firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 4), "the track menu did not open")
        if mute.exists {
            mute.tap()
            sleep(2)
            showControls()
            tapAt(app.buttons["player-audio"])
            let unmute = app.buttons.matching(NSPredicate(format: "label IN %@", ["Unmute", "Ativar som", "Activar sonido"])).firstMatch
            XCTAssertTrue(unmute.waitForExistence(timeout: 4), "Mute did nothing")
            if unmute.exists { unmute.tap(); sleep(1) }
        }

        // the X-Ray: the tab on the left edge opens its drawer, a second tap closes it
        showControls()
        tapAt(app.buttons["player-xray"])
        let scene = app.buttons.matching(NSPredicate(format: "label IN %@", ["In this scene", "Nesta cena", "En esta escena"])).firstMatch
        XCTAssertTrue(scene.waitForExistence(timeout: 4), "the X-Ray did not open")
        sleep(1)
        onScreen(scene, "X-Ray tabs")
        let xbar = app.otherElements["xray-header"]
        onScreen(xbar, "X-Ray title bar")
        onScreen(app.buttons["xray-close"], "X-Ray close button")
        // the drawer's buttons are not cut by its rounded edge, and the player's controls are not left under it
        // (HP 2026-12-25 prints: the reload button cut on the left, the edge tab over the pause button)
        let xclose = app.buttons["xray-close"].frame
        XCTAssertTrue(xclose.minX >= xbar.frame.minX && xclose.maxX <= xbar.frame.maxX + 1 && xclose.width >= 40, "the X-Ray Close button is cut (\(xclose) in \(xbar.frame))")
        XCTAssertFalse(app.buttons["player-playpause"].exists && app.buttons["player-playpause"].isHittable, "the controls stay under the open X-Ray")
        // not glued to the edge, under the Dynamic Island and the round corner of the lying phone
        XCTAssertTrue(xbar.frame.minX >= 40, "the X-Ray drawer sits at the screen's edge (\(xbar.frame))")
        tapAt(app.buttons["player-xray"])
        XCTAssertTrue(wait("the X-Ray did not close") { !scene.exists }, "X-Ray closes")

        // [A]: openings and endings skipped by themselves, switched on and off again
        showControls()
        let auto = app.buttons["player-autoskip"]
        let before = auto.value as? String ?? ""
        tapAt(auto)
        XCTAssertTrue(wait("auto skip did not switch (\(before))") { (auto.value as? String ?? "") != before }, "auto skip")
        sleep(1)
        showControls()
        tapAt(auto)
        _ = wait("auto skip did not switch back") { (auto.value as? String ?? "") == before }

        // the speed menu: 2× plays twice as fast (the button then shows 2×)
        showControls()
        tapAt(app.buttons["player-speed"])
        let two = app.buttons["2×"]
        XCTAssertTrue(two.waitForExistence(timeout: 4), "the speed menu did not open")
        if two.exists {
            two.tap()
            XCTAssertTrue(wait("2× did not change the speed") { (app.buttons["player-speed"].value as? String) == "2×" }, "speed")
            sleep(1)
            showControls()
            tapAt(app.buttons["player-speed"])
            if app.buttons["1×"].waitForExistence(timeout: 4) { app.buttons["1×"].tap(); sleep(1) }
        }

        // Statistics (More menu): its window opens whole on the lying screen, and its Close closes it
        showControls()
        tapAt(app.buttons["player-more"])
        let statsItem = app.buttons.matching(NSPredicate(format: "label IN %@", ["Statistics", "Estatísticas", "Estadísticas"])).firstMatch
        XCTAssertTrue(statsItem.waitForExistence(timeout: 4), "the More menu did not open")
        if statsItem.exists {
            statsItem.tap()
            // the sheet's own bar, by its title (the player's screen has a hidden bar of its own)
            let bar = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["Statistics", "Estatísticas", "Estadísticas"])).firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 4), "Statistics did not open")
            sleep(1)
            onScreen(bar, "Statistics title bar")
            let x = bar.buttons.firstMatch
            onScreen(x, "Statistics close button")
            if x.exists { tapAt(x) }
            XCTAssertTrue(wait("Statistics did not close") { !bar.exists }, "Statistics closes")
            sleep(1)
        }

        // the screen: the player is lying down, and the scale button changes how the picture fills it
        let win = app.windows.firstMatch.frame
        print("PLAYER TAP: window \(Int(win.width))×\(Int(win.height))")
        showControls()
        let scale = app.buttons["player-scale"]
        let scaleBefore = scale.label
        tapAt(scale)
        XCTAssertTrue(wait("the scale button did nothing (\(scaleBefore))") { scale.exists && scale.label != scaleBefore }, "scale")

        // play again: the button turns back into Pause
        showControls()
        let pausedLabel = pp.label
        tapAt(pp)
        XCTAssertTrue(wait("play did not resume (\(pausedLabel))") { pp.exists && pp.label != pausedLabel }, "resume")

        // a list over the playing video stays as it is (HP 2026-12-18: the lists in the player jumped back like the
        // readers' did, rebuilt with every tick of the clock): the speed menu, open while the clock moves for a few
        // seconds, still shows the same items at the same places. (Scrolling a menu from a test is not reliable:
        // XCUITest loses the frames of its items while it moves.)
        showControls()
        tapAt(app.buttons["player-speed"])
        // "2×", not the current "1×": the chosen item carries a checkmark that XCUITest cannot hit-test
        let one = app.buttons["2×"]
        if one.waitForExistence(timeout: 4) {
            sleep(1)
            // the menu first settles (iOS opens it with a morph from its button and may place it again once):
            // the same frame for a whole second, within 6 s
            var at = one.frame
            var still = 0
            for _ in 0..<30 where still < 5 {
                usleep(200_000)
                let f = one.exists ? one.frame : .null
                if f == at && !f.isEmpty && f.minX.isFinite { still += 1 } else { still = 0; at = f }
            }
            print("PLAYER TAP: menu settled at \(at) (\(still >= 5))")
            // watched 15 times over 3 s: a list rebuilt by the clock loses its item for a moment or moves it
            var seen: [String] = []
            for _ in 0..<15 {
                usleep(200_000)
                seen.append(one.exists ? (one.frame == at ? "=" : "moved \(one.frame)") : "gone")
            }
            print("PLAYER TAP: menu over 3 s: \(seen.joined(separator: " "))")
            XCTAssertTrue(!at.isEmpty && seen.allSatisfy { $0 == "=" }, "the menu changed while the video played: \(seen)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            sleep(1)
        } else {
            XCTFail("the speed menu did not open the second time")
        }

        // close: the player goes away
        showControls()
        tapAt(app.buttons["player-close"])
        XCTAssertTrue(wait("Close did not close the player", timeout: 6) { !app.buttons["player-playpause"].exists }, "close")
        print("PLAYER TAP: done")
    }
}
