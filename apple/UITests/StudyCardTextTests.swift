import XCTest

/// Study cards show their text as written (HP, 2026-12-24: in Claude::Conversa "romântico" came out "romÃ¢ntico" and
/// 恋 as "æ…‹"; the card's HTML went to the web view without naming UTF-8 and was read as Windows-1252). Front and
/// back are checked with kanji, kana and Portuguese accents, on a plain card (web view) and on a Jlab one (tiles).
final class StudyCardTextTests: XCTestCase {
    var app: XCUIApplication!
    static let front = "恋 こい romântico"
    static let back = "japonês: 恋 (こい) romântico"
    /// what UTF-8 bytes look like when read as Windows-1252 / Latin-1
    static let mojibake = ["Ã", "Â", "æ", "ã\u{81}", "â€"]

    private func launch(deck: String, jlab: Bool) {
        continueAfterFailure = true
        app = XCUIApplication()
        var cmds: [[String: Any]] = [
            ["cmd": "study_create_deck", "name": deck],
            ["cmd": "study_add_note", "did": "$deck:\(deck)", "mid": "$model:Basic", "fields": [Self.front, Self.back]],
        ]
        if jlab { cmds.append(["cmd": "jlab_deck", "id": "$deck:\(deck)", "on": true]) }
        cmds.append(["cmd": "study_open", "id": "$deck:\(deck)"])
        let data = try! JSONSerialization.data(withJSONObject: cmds)
        app.launchEnvironment["REELHOUSE_TEST_CMDS"] = String(data: data, encoding: .utf8)
        app.launch()
    }

    /// Every text on screen (the web view's too), once it holds `want`.
    private func screenText(waitingFor want: String, timeout: Double = 15) -> String {
        let end = Date().addingTimeInterval(timeout)
        var all = ""
        repeat {
            // one snapshot of the whole tree (element by element, a toast that goes away midway fails the query)
            all = app.debugDescription
            if all.contains(want) { return all }
            usleep(500_000)
        } while Date() < end
        return all
    }

    /// The lines of the tree that hold card text (kana, kanji or the test's words), for the log.
    static func lines(_ tree: String) -> String {
        tree.split(separator: "\n").filter { l in ["恋", "こい", "rom", "japon", "Ã", "æ"].contains { l.contains($0) } }
            .map { $0.trimmingCharacters(in: .whitespaces) }.prefix(12).joined(separator: " || ")
    }

    private func checkClean(_ text: String, _ side: String) {
        for bad in Self.mojibake {
            XCTAssertFalse(text.contains(bad), "\(side): mojibake \"\(bad)\" in: \(Self.lines(text))")
        }
    }

    private func showAnswer() {
        let b = app.buttons.matching(NSPredicate(format: "label IN %@", ["Show answer", "Mostrar resposta", "Mostrar respuesta"])).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 10), "no Show answer button")
        b.tap()
    }

    func testPlainCardKeepsUTF8() {
        launch(deck: "Claude::Conversa", jlab: false)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 20), "the card's web view did not open")
        let f = screenText(waitingFor: Self.front)
        print("STUDY CARD FRONT: \(Self.lines(f))")
        XCTAssertTrue(f.contains(Self.front), "front not shown as written: \(Self.lines(f))")
        checkClean(f, "front")
        showAnswer()
        let b = screenText(waitingFor: Self.back)
        print("STUDY CARD BACK: \(Self.lines(b))")
        XCTAssertTrue(b.contains(Self.back), "back not shown as written: \(Self.lines(b))")
        XCTAssertTrue(b.contains("japonês") && b.contains("romântico") && b.contains("恋") && b.contains("こい"))
        checkClean(b, "back")
    }

    func testJlabCardKeepsUTF8() {
        launch(deck: "Claude::Jlab UTF8", jlab: true)
        // the front is the sentence as word tiles (a listening card can hide them until the answer): whatever the
        // split, no tile may hold mojibake
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label IN %@", ["Show answer", "Mostrar resposta", "Mostrar respuesta"]))
            .firstMatch.waitForExistence(timeout: 25), "the Jlab review did not open")
        let f = screenText(waitingFor: "恋", timeout: 5)
        print("JLAB CARD FRONT: \(Self.lines(f))")
        checkClean(f, "Jlab front")
        showAnswer()
        // the back field is the card's translation line
        let b = screenText(waitingFor: "japonês")
        print("JLAB CARD BACK: \(Self.lines(b))")
        XCTAssertTrue(b.contains("japonês") && b.contains("romântico"), "Jlab back not as written: \(Self.lines(b))")
        XCTAssertTrue(b.contains("恋"), "Jlab sentence has no 恋 on the answer side: \(Self.lines(b))")
        checkClean(b, "Jlab back")
    }
}
