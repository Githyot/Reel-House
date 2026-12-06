import XCTest

/// Every button answers (HP, 2026-12-06: "cliques sem registro de função"). On the main screens each button on
/// screen is tapped once; the screen must change (a page, a sheet, a menu, a new state). Buttons that change
/// nothing print as "TAP NO RESPONSE" lines; after each tap the screen is brought back.
final class TapAuditTests: XCTestCase {
    var app: XCUIApplication!
    var silent: [String] = []

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
    }

    /// Opens the screen to test from a fresh start.
    private func open(_ screen: String) -> Bool {
        let watch = app.buttons.matching(NSPredicate(format: "label IN %@", ["Watch", "Assistir", "Ver"])).firstMatch
        switch screen {
        case "detail":
            guard watch.waitForExistence(timeout: 120) else { return false }
            watch.tap(); sleep(4); return true
        case "library":
            let t = app.tabBars.buttons.element(boundBy: 1); guard t.waitForExistence(timeout: 30) else { return false }
            t.tap(); sleep(2); return true
        case "more":
            let t = app.tabBars.buttons.element(boundBy: 2); guard t.waitForExistence(timeout: 30) else { return false }
            t.tap(); sleep(2); return true
        default:
            _ = watch.waitForExistence(timeout: 120); return true
        }
    }

    private func onScreen() -> [(String, CGRect)] {
        app.buttons.allElementsBoundByIndex.compactMap { b in
            // isHittable fails the test for buttons off the screen (the hero's other pages): the frame decides
            guard b.exists else { return nil }
            let f = b.frame
            guard f.width > 1, f.minY > 50, f.maxY < 800, f.minX >= 0, f.maxX <= 393 else { return nil }
            if app.tabBars.firstMatch.exists && app.tabBars.firstMatch.frame.intersects(f) { return nil }
            let l = b.label.isEmpty ? b.identifier : b.label
            return l.isEmpty ? nil : (l, f)
        }
    }

    private func check(_ screen: String) {
        guard open(screen) else { print("TAP: \(screen) not reached"); return }
        let list = Array(onScreen().prefix(25))
        let home = Set(list.map(\.0))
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
            // back to the screen: close a menu or sheet, go back a page; a fresh start when that is not enough
            for step in 0..<4 {
                if Set(onScreen().map(\.0)).isSuperset(of: home.intersection(Set(list.prefix(5).map(\.0)))) && !app.sheets.firstMatch.exists { break }
                switch step {
                case 0: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
                case 1: app.swipeDown(velocity: .fast)
                case 2: let back = app.navigationBars.buttons.element(boundBy: 0); if back.exists { back.tap() }
                default: app.terminate(); app.launch(); _ = open(screen)
                }
                sleep(1)
            }
        }
    }

    func testButtonsRespond() {
        for s in ["start", "detail", "library", "more"] { check(s) }
        print("TAP: \(silent.count) silent buttons")
        let r = XCTAttachment(string: silent.isEmpty ? "every button answered" : silent.joined(separator: "\n"))
        r.name = "tap-report"; r.lifetime = .keepAlways
        add(r)
    }
}
