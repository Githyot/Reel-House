import XCTest

/// Every button answers (HP, 2026-12-06: "cliques sem registro de função", then "você não verificou os botões": the
/// back button of the Text reader did nothing). Two kinds of checks:
/// - the sweep: in every mode (Video, Images, Text, Study) and on every tab, each button on screen is tapped once and
///   the screen must change (a page, a sheet, a menu, a new state); buttons that change nothing print as
///   "TAP NO RESPONSE" lines and are listed in the report;
/// - the flows that must work, asserted (they fail the build): the Text reader's back button closes the reader, the
///   Library's ⋯ sheet opens Updates and History and their back button returns, each mode's search searches that mode.
final class TapAuditTests: XCTestCase {
    var app: XCUIApplication!
    var silent: [String] = []

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
    }

    // MARK: helpers

    private func named(_ names: [String]) -> NSPredicate { NSPredicate(format: "label IN %@", names) }
    /// Puts the keyboard away as a person does: OK above it in plain boxes, the keyboard's own OK/Done key in
    /// search boxes (HP 2026-12-20: search boxes have no extra bar; their key searches).
    private func closeKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        if app.buttons["keyboard-ok"].exists { app.buttons["keyboard-ok"].tap() }
        else {
            let key = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["OK", "Done", "done", "Concluído", "Listo", "Search", "search", "Buscar"])).firstMatch
            if key.exists && key.isEnabled { key.tap() } else { app.typeText("\n") }
        }
        sleep(1)
        // an empty search box keeps its key grey (nothing to search): a tap outside the box closes the keyboard
        // and the round X beside the search bar (iOS 26) leaves the search with its keyboard
        if app.keyboards.firstMatch.exists {
            let x = app.buttons.matching(named(["Close", "Fechar", "Cerrar", "Cancel", "Cancelar"])).firstMatch
            if x.exists && x.isHittable { x.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
            sleep(1)
        }
    }


    private var tabBarShown: Bool {
        let t = app.tabBars.firstMatch
        return t.exists && t.frame.height > 1 && t.buttons.count > 0
    }

    /// Back to a tab's first page: close sheets and menus, go back pages.
    private func toRoot() {
        for _ in 0..<6 {
            if tabBarShown && !app.sheets.firstMatch.exists && app.navigationBars.buttons.matching(named(["Back", "Voltar"])).count == 0 { return }
            let back = app.navigationBars.buttons.matching(named(["Back", "Voltar"])).firstMatch
            if back.exists && back.isHittable { back.tap() }
            else if app.buttons["Close"].exists || app.buttons["Fechar"].exists { (app.buttons["Close"].exists ? app.buttons["Close"] : app.buttons["Fechar"]).tap() }
            else { app.swipeDown(velocity: .fast) }
            sleep(1)
        }
        if !tabBarShown { app.terminate(); app.launch(); _ = app.tabBars.firstMatch.waitForExistence(timeout: 60) }
    }

    /// iOS 26 folds the tab bar into the search field while the search tab is open: back to the full bar.
    private func leaveSearch() {
        closeKeyboard()
        for _ in 0..<3 where app.tabBars.buttons.count < 4 {
            let first = app.tabBars.buttons.firstMatch
            if first.exists { first.tap() } else { app.swipeDown() }
            sleep(1)
        }
    }

    private func tab(_ i: Int) {
        leaveSearch()
        toRoot()
        let more = app.tabBars.buttons.matching(named(["More", "Mais", "Más"])).firstMatch
        if i == 2, more.exists { more.tap() } else if i == 3 {
            // the search tab: the last button of the bar
            let all = app.tabBars.buttons.allElementsBoundByIndex
            all.last?.tap()
        } else { app.tabBars.buttons.element(boundBy: i).tap() }
        sleep(2)
    }

    private func setMode(_ names: [String]) -> Bool {
        tab(2)
        // the mode cards close the More list (it opens at its end)
        let ids = ["Video": "video", "Vídeo": "video", "Images": "images", "Imagens": "images", "Imágenes": "images",
                   "Text": "text", "Texto": "text", "Study": "study", "Estudo": "study", "Estudio": "study"]
        let id = names.compactMap { ids[$0] }.first ?? ""
        var b = app.buttons["mode-" + id]
        if !b.waitForExistence(timeout: 5) {
            app.swipeUp(); app.swipeUp()
            b = app.buttons["mode-" + id].exists ? app.buttons["mode-" + id] : app.buttons.matching(named(names)).firstMatch
        }
        guard b.waitForExistence(timeout: 5) else {
            print("TAP DEBUG More buttons: \(app.buttons.allElementsBoundByIndex.map { $0.identifier + "/" + $0.label })")
            return false
        }
        b.tap(); sleep(3)
        return true
    }

    private func onScreen(skip: Set<String>) -> [(String, CGRect)] {
        app.buttons.allElementsBoundByIndex.compactMap { b in
            // isHittable fails the test for buttons off the screen (the hero's other pages): the frame decides
            guard b.exists else { return nil }
            let f = b.frame
            guard f.width > 1, f.minY > 50, f.maxY < 800, f.minX >= 0, f.maxX <= 393 else { return nil }
            if tabBarShown && app.tabBars.firstMatch.frame.intersects(f) { return nil }
            let l = b.label.isEmpty ? b.identifier : b.label
            return l.isEmpty || skip.contains(l) ? nil : (l, f)
        }
    }

    /// Taps each button of the screen as it is now; `reopen` brings the screen back when a tap left it.
    private func sweep(_ screen: String, skip: Set<String> = [], reopen: () -> Void) {
        let list = Array(onScreen(skip: skip).prefix(12))
        print("TAP: \(screen): \(list.count) buttons")
        for (label, frame) in list {
            let before = app.debugDescription
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            sleep(2)
            if app.debugDescription == before {
                silent.append("\(screen): \"\(label.prefix(40))\" at \(Int(frame.minX)),\(Int(frame.minY))")
                print("TAP NO RESPONSE \(screen): \"\(label.prefix(40))\"")
                continue
            }
            closeKeyboard()
            reopen()
        }
    }

    // MARK: the sweep

    func testButtonsRespond() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        // as a person does: the keyboard was up once before the buttons are tried
        tab(3)
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap(); field.typeText("abc")
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
            closeKeyboard()
        }
        let modeNames = ["Video", "Vídeo", "Images", "Imagens", "Imágenes", "Text", "Texto", "Study", "Estudo", "Estudio"]
        for (mode, names) in [("video", ["Video", "Vídeo"]), ("images", ["Images", "Imagens", "Imágenes"]),
                              ("text", ["Text", "Texto"]), ("study", ["Study", "Estudo", "Estudio"])] {
            guard setMode(names) else { silent.append("\(mode): the mode button is missing"); continue }
            if mode == "video" {
                _ = app.buttons.matching(named(["Watch", "Assistir", "Ver"])).firstMatch.waitForExistence(timeout: 90)
            }
            for (i, name) in [(0, "first tab"), (1, "second tab"), (2, "more"), (3, "search")].enumerated().map({ $0.element }) {
                tab(i)
                // the mode buttons change the mode (checked by setMode); the search tab's field types
                sweep("\(mode) \(name)", skip: i == 2 ? Set(modeNames) : []) { tab(i) }
            }
        }
        _ = setMode(["Video", "Vídeo"])
        print("TAP: \(silent.count) silent buttons")
        for s in silent { print("TAP SILENT: \(s)") }
        let r = XCTAttachment(string: silent.isEmpty ? "every button answered" : silent.joined(separator: "\n"))
        r.name = "tap-report"; r.lifetime = .keepAlways
        add(r)
    }

    // MARK: flows that must work

    /// HP 2026-12-20: OK in the search box did not search, and an extra OK bar pushed the search bar over the
    /// posters. The search box has no extra bar now, and the keyboard's OK key runs the search.
    func testSearchOkSearches() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        _ = setMode(["Video", "Vídeo"])
        tab(3)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "search field")
        field.tap(); field.typeText("gintama")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard")
        XCTAssertFalse(app.buttons["keyboard-ok"].exists, "TAP FLOW: the search box still has the extra OK bar")
        let key = app.keyboards.buttons.matching(named(["OK", "Done", "done", "Concluído", "Listo"])).firstMatch
        XCTAssertTrue(key.exists, "TAP FLOW: the keyboard key of the search is not OK/Done: \(app.keyboards.buttons.allElementsBoundByIndex.map(\.label).suffix(4))")
        if key.exists { key.tap() } else { app.typeText("\n") }
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "TAP FLOW: the keyboard stayed after OK")
        // the search ran: the page shows the query (searching, results header or "nothing found" for it)
        let ran = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@ OR label IN %@", "gintama",
                    ["Searching…", "Pesquisando…", "Buscando…", "More addons are still answering…"])).firstMatch
        XCTAssertTrue(ran.waitForExistence(timeout: 10), "TAP FLOW: OK did not run the search")
        print("TAP FLOW: search OK ran the search")
    }

    /// HP 2026-12-06 "novamente nenhum botão funciona": after the keyboard had been up once, the window kept a tap
    /// catcher that took the buttons' taps. Type in the search, close the keyboard (OK, then a tap outside), and the
    /// buttons must still open their pages.
    func testButtonsWorkAfterTheKeyboard() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        _ = setMode(["Video", "Vídeo"])
        for close in ["ok", "outside"] {
            tab(3)
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "search field")
            field.tap(); field.typeText("abc")
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
            if close == "ok" { closeKeyboard() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
            sleep(1)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "keyboard closed (\(close))")
            tab(2)
            let about = app.buttons.matching(named(["About", "Sobre", "Acerca de"])).firstMatch
            // About is the last row of More's list: scroll it into view (a list builds rows only when they show)
            for _ in 0..<6 where !(about.exists && about.isHittable) { app.tables.firstMatch.exists ? app.tables.firstMatch.swipeUp() : app.collectionViews.firstMatch.swipeUp(); sleep(1) }
            if !about.exists { print("TAP DEBUG more buttons: \(app.buttons.allElementsBoundByIndex.map(\.label))") }
            XCTAssertTrue(about.waitForExistence(timeout: 5), "About in More")
            sleep(2)  // let the list stop moving: a tap on a list that still glides only stops it
            about.tap(); sleep(2)
            // the About page is open when its title is (the connection check sits further down its list)
            let titles = ["About", "Sobre", "Acerca de"]
            let diag = app.navigationBars.matching(NSPredicate(format: "identifier IN %@ OR label IN %@", titles, titles)).firstMatch
            if !diag.waitForExistence(timeout: 3) {
                print("TAP DEBUG after About: bars \(app.navigationBars.allElementsBoundByIndex.map(\.identifier)) buttons \(app.buttons.allElementsBoundByIndex.map(\.label)) keyboard \(app.keyboards.firstMatch.exists)")
            }
            XCTAssertTrue(diag.waitForExistence(timeout: 5), "TAP FLOW: after the keyboard (\(close)) a button did not open its page")
            print("TAP FLOW: buttons work after the keyboard (\(close)): \(diag.exists)")
            // and a second, plain button on that page answers too
            let back = app.navigationBars.buttons.element(boundBy: 0)
            back.tap(); sleep(1)
            XCTAssertTrue(about.waitForExistence(timeout: 5), "TAP FLOW: back from About did not return (\(close))")
        }
    }

    /// HP 2026-12-06: "o botão de voltar no modo texto não funciona". A book of one's own (no plugin needed) is made,
    /// its chapter opened, and the reader's back button must close the reader.
    func testTextReaderBackCloses() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        XCTAssertTrue(setMode(["Text", "Texto"]), "Text mode button")
        tab(1)
        let opts = app.buttons["library-options"]
        XCTAssertTrue(opts.waitForExistence(timeout: 10), "Library ⋯ button")
        opts.tap(); sleep(2)
        let write = app.buttons.matching(named(["Write a book of your own", "Escrever um livro seu", "Escribir un libro propio"])).firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 5), "Write a book in the ⋯ sheet")
        write.tap(); sleep(2)
        let field = app.alerts.firstMatch.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "book title field")
        field.tap(); field.typeText("Livro teste")
        app.alerts.firstMatch.buttons.matching(named(["Create", "Criar", "Crear"])).firstMatch.tap()
        sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists, "TAP FLOW: the alert's Create button did not close the alert")
        // the core opens the new book's page by itself; if it did not, the book is a tile of the library
        if !app.otherElements["series-actions"].waitForExistence(timeout: 5) {
            let book = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Livro teste")).firstMatch
            if !book.waitForExistence(timeout: 10) {
                print("TAP DEBUG library buttons: \(app.buttons.allElementsBoundByIndex.map(\.label))")
                print("TAP DEBUG library texts: \(app.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label))")
            }
            XCTAssertTrue(book.exists, "the new book in the library")
            book.tap(); sleep(3)
        }
        let read = app.otherElements["series-actions"].buttons.firstMatch
        if !read.waitForExistence(timeout: 10) {
            print("TAP DEBUG book page buttons: \(app.buttons.allElementsBoundByIndex.map(\.label)) bars \(app.navigationBars.allElementsBoundByIndex.map(\.identifier))")
        }
        XCTAssertTrue(read.exists, "Read button of the book")
        read.tap(); sleep(3)
        let back = app.buttons.matching(named(["Back", "Voltar"])).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the reader's back button")
        readerLayoutCheck()
        back.tap(); sleep(3)
        XCTAssertTrue(app.otherElements["series-actions"].waitForExistence(timeout: 5), "TAP FLOW: the Text reader's back button did not close the reader")
        print("TAP FLOW: text reader back closes: \(app.otherElements["series-actions"].exists)")
    }

    /// Updates and History are in the Library's ⋯ sheet; each opens and its back button returns to the Library.
    func testLibraryUpdatesAndHistory() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        XCTAssertTrue(setMode(["Images", "Imagens", "Imágenes"]), "Images mode button")
        for (names, title) in [(["Updates", "Atualizações", "Actualizaciones"], "Updates"), (["History", "Histórico", "Historial"], "History"), (["Highlights", "Marcações", "Marcas"], "Highlights")] {
            tab(1)
            let opts = app.buttons["library-options"]
            XCTAssertTrue(opts.waitForExistence(timeout: 10), "Library ⋯ button")
            opts.tap(); sleep(2)
            let b = app.buttons.matching(named(names)).firstMatch
            XCTAssertTrue(b.waitForExistence(timeout: 5), "\(title) in the ⋯ sheet")
            b.tap(); sleep(3)
            XCTAssertTrue(app.navigationBars.matching(named(names)).firstMatch.waitForExistence(timeout: 5) || app.staticTexts.matching(named(names)).firstMatch.exists, "TAP FLOW: \(title) page did not open")
            let back = app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.exists, "back button on \(title)")
            back.tap(); sleep(2)
            XCTAssertTrue(app.buttons["library-options"].waitForExistence(timeout: 5), "TAP FLOW: back from \(title) did not return to the Library")
            print("TAP FLOW: \(title) opens and goes back")
        }
        // the bar keeps the same four places in every mode (HP: muscle memory)
        XCTAssertEqual(app.tabBars.buttons.count, 4, "TAP FLOW: the tab bar must keep four tabs in Images")
        _ = setMode(["Video", "Vídeo"])
    }

    /// The search tab searches the mode in use: decks and cards in Study, every extension in Images.
    func testSearchFollowsTheMode() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        for (names, prompts) in [(["Study", "Estudo", "Estudio"], ["Search decks and cards", "Pesquisar decks e cartões", "Buscar mazos y tarjetas"]),
                                 (["Images", "Imagens", "Imágenes"], ["Search every extension", "Pesquisar em todas as extensões", "Buscar en todas las extensiones"]),
                                 (["Text", "Texto"], ["Search every plugin", "Pesquisar em todos os plugins", "Buscar en todos los plugins"])] {
            XCTAssertTrue(setMode(names), "mode \(names[0])")
            tab(3)
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "search field in \(names[0])")
            let ok = prompts.contains(field.placeholderValue ?? "") || prompts.contains(field.label)
            XCTAssertTrue(ok, "TAP FLOW: the search of \(names[0]) says \"\(field.placeholderValue ?? field.label)\"")
            print("TAP FLOW: search in \(names[0]): \(field.placeholderValue ?? field.label)")
            closeKeyboard()
        }
        _ = setMode(["Video", "Vídeo"])
    }

    /// HP 2026-12-06 "a auto rotação não funciona": the phone lies down and the app turns with it, then stands up again.
    func testTheAppTurnsWithThePhone() {
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 120)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let w = app.windows.firstMatch.frame
        XCTAssertGreaterThan(w.width, w.height, "TAP FLOW: the app did not turn with the phone lying down")
        print("TAP FLOW: lying down the window is \(w.width) x \(w.height)")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        let p = app.windows.firstMatch.frame
        XCTAssertGreaterThan(p.height, p.width, "TAP FLOW: the app did not turn back")
    }

    /// The reader's layout (HP 2026-12-16): the top pills stay below the status bar / Dynamic Island, and the
    /// controls a double tap shows keep one line each (a label wrapped letter by letter made a tall, thin button).
    private func readerLayoutCheck() {
        let top: CGFloat = 54
        let w = app.windows.firstMatch.frame
        for b in app.buttons.allElementsBoundByIndex where b.exists && b.frame.width > 1 && b.frame.maxY < 200 {
            XCTAssertGreaterThanOrEqual(b.frame.minY, top, "GRID READER: '\(b.label)' sits over the status bar at \(b.frame)")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(2)
        var n = 0
        for b in app.buttons.allElementsBoundByIndex where b.exists && b.frame.width > 1 && b.frame.minY > w.height - 260 {
            n += 1
            XCTAssertLessThanOrEqual(b.frame.height, 64, "GRID READER: '\(b.label)' is \(b.frame.height) pt tall (wrapped text?)")
            XCTAssertGreaterThanOrEqual(b.frame.width, 40, "GRID READER: '\(b.label)' is only \(b.frame.width) pt wide")
        }
        print("GRID READER: \(n) control buttons checked")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(1)
    }
}
