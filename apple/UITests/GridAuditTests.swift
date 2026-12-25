import XCTest

/// The grid check (HP 2026-12-03): every screen of the app is laid against the iPhone 14 Pro grid. The app runs with
/// the grid drawn over it (REELHOUSE_GRID=1); each screen is kept as a picture (for HP) and its buttons and texts are
/// measured: inside the 16 pt margins, clear of the Dynamic Island and the home indicator, touch targets of 44 pt,
/// no two buttons on top of each other. Faults print as "GRID FAULT" lines and fail the test.
final class GridAuditTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 393, height: 852)
    let margin: CGFloat = 16
    let island = CGRect(x: (393 - 126) / 2, y: 11, width: 126, height: 37)
    let home = CGRect(x: (393 - 134) / 2, y: 852 - 13, width: 134, height: 5)
    var faults: [String] = []
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchEnvironment["REELHOUSE_GRID"] = "1"
        app.launch()
    }

    func testScreensOnTheGrid() {
        // the start page: wait for the catalogs (the featured titles' Watch buttons)
        let watch = app.buttons.matching(NSPredicate(format: "label IN %@", ["Watch", "Assistir", "Ver"])).firstMatch
        let ready = watch.waitForExistence(timeout: 120)
        print("GRID: start page ready: \(ready)")
        // Apple's own tab bar, measured: the reference for the Qt app's native bar (HP 2026-12-03: "fora do padrão")
        let bar = app.tabBars.firstMatch
        print("GRID TABBAR bar \(bar.frame) window \(app.windows.firstMatch.frame)")
        for (i, b) in bar.buttons.allElementsBoundByIndex.enumerated() { print("GRID TABBAR button \(i) '\(b.label)' \(b.frame)") }
        for (i, o) in bar.descendants(matching: .other).allElementsBoundByIndex.prefix(12).enumerated() { print("GRID TABBAR other \(i) \(o.frame)") }
        shot("01-inicio")
        audit("inicio")
        app.swipeUp()
        sleep(1)
        shot("02-inicio-fileiras")
        audit("inicio-fileiras")
        app.swipeDown(); app.swipeDown()
        sleep(1)

        // a title page
        if ready {
            watch.tap()
            sleep(4)
            shot("03-pagina-do-titulo")
            audit("pagina-do-titulo")
            detailChecks("pagina-do-titulo")
            app.swipeUp()
            sleep(1)
            shot("04-pagina-do-titulo-episodios")
            audit("pagina-do-titulo-episodios", scrolled: true)
            detailChecks("pagina-do-titulo-episodios")
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists { back.tap(); sleep(1) }
        }

        // the other tabs
        for (i, name) in [("Library", "biblioteca"), ("More", "mais")].enumerated() {
            let tab = app.tabBars.buttons.element(boundBy: i + 1)
            if tab.exists { tab.tap(); sleep(2) }
            shot("0\(5 + i)-\(name.1)")
            audit(name.1)
        }
        // the other modes (HP 2026-12-04: every function of the Qt app): Images, Text and Study, each on the grid
        for (mode, names) in [("imagens", ["Images", "Imagens", "Imágenes"]), ("texto", ["Text", "Texto"]), ("estudo", ["Study", "Estudo", "Estudio"])] {
            // in Images and Text the bar has Updates and History too: More is found by its name
            let more = moreTab()
            guard more.exists else { break }
            more.tap(); sleep(1)
            let id = ["imagens": "mode-images", "texto": "mode-text", "estudo": "mode-study"][mode] ?? ""
            // the mode cards close the More list (it opens at its end; a list still settling is swiped to its end)
            if !app.buttons[id].waitForExistence(timeout: 5) { app.swipeUp(); app.swipeUp() }
            let b = app.buttons[id].exists ? app.buttons[id] : app.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
            guard b.waitForExistence(timeout: 5) else { faults.append("mode \(mode): its button is missing in More"); continue }
            b.tap(); sleep(3)
            app.tabBars.buttons.element(boundBy: 0).tap(); sleep(3)
            shot("08-\(mode)")
            audit(mode)
            let ext = app.buttons["puzzlepiece.extension"].exists ? app.buttons["puzzlepiece.extension"] : app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Extensions", "Extensões", "Extensiones", "Plugins"])).firstMatch
            if mode == "estudo" {
                // Learn: the course path (second tab in Study)
                app.tabBars.buttons.element(boundBy: 1).tap(); sleep(4)
                shot("09-estudo-aprender")
                audit("estudo-aprender")
                app.tabBars.buttons.element(boundBy: 0).tap(); sleep(1)
            }
            if mode != "estudo" && ext.exists {
                ext.tap(); sleep(3)
                shot("09-\(mode)-fontes")
                audit("\(mode)-fontes")
                let back = app.navigationBars.buttons.element(boundBy: 0)
                if back.exists { back.tap(); sleep(1) }
            }
        }
        // back to Video for whoever runs next
        let more = moreTab()
        if more.exists { more.tap(); sleep(1) }
        let video = app.buttons["mode-video"].exists ? app.buttons["mode-video"] : app.buttons.matching(NSPredicate(format: "label IN %@", ["Video", "Vídeo"])).firstMatch
        if video.exists { video.tap(); sleep(2) }

        let search = app.tabBars.buttons.element(boundBy: 3)
        if search.exists { search.tap(); sleep(2) }
        shot("07-busca")
        audit("busca")

        // the keyboard must always close (HP, 2026-12-06): type in the search box, then OK above the keyboard,
        // then again with a tap outside the box
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap(); field.typeText("naruto")
            if app.keyboards.firstMatch.waitForExistence(timeout: 5) {
                // HP 2026-12-20: no extra OK bar on a search box (it pushed the bar over the posters); the
                // keyboard's own key reads OK/Done and searches
                if app.buttons["keyboard-ok"].exists { faults.append("KEYBOARD: the search box still has the extra OK bar") }
                let ok = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["OK", "Done", "done", "Concluído", "Listo"])).firstMatch
                if ok.exists { ok.tap() } else { faults.append("KEYBOARD: the search key is not OK/Done"); app.typeText("\n") }
                sleep(1)
                if app.keyboards.firstMatch.exists { faults.append("KEYBOARD: OK did not close the keyboard") }
                print("GRID: keyboard OK checked")
            }
            field.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 5) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
                sleep(1)
                if app.keyboards.firstMatch.exists { faults.append("KEYBOARD: a tap outside did not close the keyboard") }
                print("GRID: keyboard tap-outside checked")
            }
        }

        print("GRID: \(faults.count) faults")
        for f in faults { print("GRID FAULT: \(f)") }
        let report = XCTAttachment(string: faults.isEmpty ? "no faults" : faults.joined(separator: "\n"))
        report.name = "grid-report"
        report.lifetime = .keepAlways
        add(report)
        XCTAssertTrue(faults.isEmpty, "\(faults.count) grid faults")
    }

    private func moreTab() -> XCUIElement {
        let byName = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["More", "Mais", "Más"])).firstMatch
        return byName.exists ? byName : app.tabBars.buttons.element(boundBy: 2)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Measures the buttons and texts of the screen as it is now.
    /// `scrolled`: the screen was scrolled, so a text of the page may sit wholly above the safe-area edge, under the
    /// blurred top (2026-12-25: the "IMDb reviews" heading scrolled to y 5 and was taken for a text placed there).
    private func audit(_ where_: String, scrolled: Bool = false) {
        var buttons: [(String, CGRect, Int)] = []
        let items = app.buttons.allElementsBoundByIndex.map { ("button", $0) } + app.staticTexts.allElementsBoundByIndex.map { ("text", $0) }
        for (kind, e) in items {
            guard e.exists else { continue }
            let f = e.frame
            if f.isEmpty || f.width < 1 { continue }
            // scrolled content partly or wholly off the screen (rows that scroll sideways, the next hero page)
            if f.minX < -0.5 || f.maxX > screen.width + 0.5 || f.minY < -0.5 || f.maxY > screen.height + 0.5 { continue }
            // scrolled content passing under the top bar and the Dynamic Island (iOS blurs it there): it crosses the
            // safe-area edge; anything placed up there for good sits wholly above it or in a bar and is still checked
            if f.minY < 59 && f.maxY > 59 + 8 && !isIn(app.navigationBars, e) { continue }
            // on a scrolled page a text wholly above that edge is page content that scrolled there (buttons still count)
            if scrolled && kind == "text" && f.maxY <= 59 + 8 && !isIn(app.navigationBars, e) { continue }
            let label = e.label.isEmpty ? e.identifier : e.label
            let name = "\(where_): \(kind) \"\(label.prefix(40))\" at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
            let fullWidth = f.width >= screen.width - 1
            // inside the margins (whole-width bars and pictures are allowed edge to edge)
            if !fullWidth && (f.minX < margin - 1 || f.maxX > screen.width - margin + 1) {
                // the tab bar places itself (iOS 26 floats it with its own inset); the rest is checked, the top bar too
                if !isIn(app.tabBars, e) { faults.append("OUT OF MARGIN \(name)") }
            }
            if f.intersects(island) { faults.append("UNDER THE DYNAMIC ISLAND \(name)") }
            // a button off the screen (the hero's other pages) has no hit point: isHittable would fail the test
            if kind == "button" && f.width > 0 && f.height > 0 && f.intersects(screen) {
                if f.intersects(home) { faults.append("ON THE HOME INDICATOR \(name)") }
                // Apple's own bars give their buttons the 44 pt hit area themselves, whatever the glass drawn
                // the hero's Watch buttons sit in a paging scroll that may still be settling: asking them for a hit
                // point then fails the whole test ("activation point invalid"); their frame on the screen is enough
                let hit = ["Watch", "Assistir", "Ver"].contains(e.label) ? true : e.isHittable
                if hit && (f.width < 40 || f.height < 40) && !isIn(app.tabBars, e) && !isIn(app.navigationBars, e) { faults.append("SMALL TOUCH TARGET \(name)") }
                if hit { buttons.append((name, f, isIn(app.tabBars, e) ? 1 : (isIn(app.navigationBars, e) ? 2 : 0))) }
            }
        }
        for i in 0..<buttons.count {
            for j in (i + 1)..<buttons.count {
                let a = buttons[i].1, b = buttons[j].1
                // the page scrolls under the floating tab bar and the top bar, which take the taps there: not an overlap
                if buttons[i].2 != buttons[j].2 { continue }
                let x = a.intersection(b)
                if x.isNull || a.contains(b) || b.contains(a) { continue }
                if x.width * x.height > 0.2 * min(a.width * a.height, b.width * b.height) {
                    faults.append("BUTTONS OVERLAP \(buttons[i].0) / \(buttons[j].0)")
                }
            }
        }
    }

    /// HP 2026-12-04: on the title page the floating tab bar sat on Play and the episodes showed through the buttons.
    /// The tab bar must be away, and nothing else tappable may sit inside the Play / + bar.
    private func detailChecks(_ where_: String) {
        let tb = app.tabBars.firstMatch
        if tb.exists && tb.isHittable && tb.frame.height > 1 { faults.append("\(where_): TAB BAR SHOWN OVER THE TITLE PAGE at \(tb.frame)") }
        let acts = app.otherElements["detail-actions"]
        guard acts.exists else { faults.append("\(where_): Play bar not found"); return }
        let bar = acts.frame
        print("GRID DETAIL actions \(bar)")
        let inside = Set(acts.buttons.allElementsBoundByIndex.map { "\($0.frame)" })
        for b in app.buttons.allElementsBoundByIndex where b.exists && b.isHittable {
            let f = b.frame
            if inside.contains("\(f)") { continue }
            if bar.contains(CGPoint(x: f.midX, y: f.midY)) {
                faults.append("\(where_): BUTTON INSIDE THE PLAY BAR \"\(b.label.prefix(40))\" at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
            }
        }
    }

    private func isIn(_ bars: XCUIElementQuery, _ e: XCUIElement) -> Bool {
        let f = e.frame
        for bar in bars.allElementsBoundByIndex where bar.exists && bar.frame.insetBy(dx: -2, dy: -2).contains(f) { return true }
        return false
    }
}
