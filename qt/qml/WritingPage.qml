import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// The writing practice: drawing hiragana, katakana and kanji stroke by stroke, checked by the core as each stroke
// ends (src/strokes.rs, src/writing.rs, src/controller_writing.rs). It is opened from Learn > Characters (the chart
// shared with the lessons, KanaChart.qml) and covers that page while a practice runs: start(set) with "row…",
// "chars:…", "due", "group:N" or "kanji". A new character goes through three levels in the same session: Copy (the
// whole character in grey, numbered), With hints (only the start of the next stroke) and From memory (an empty
// square); only From memory counts for the review, as a card of the decks Escrita::*. A review starts at From memory.
Item {
    id: wp
    function tr(s) { return Core.tr(Core.uiLang, s) }
    function quip(m) { const r = Core.state("mascot:" + Core.uiLang + ":" + m); return r && r.text ? r.text : "" }
    // the practice ended (or was left): the page under it reads its state again
    signal closed()
    readonly property real cw: Math.min(820, width - (Theme.mobile ? 24 : Theme.spacing.page * 2))
    readonly property real x0: (width - cw) / 2

    // ---- the session ----
    property var items: []
    property int idx: 0
    property int lvl: 0
    readonly property bool inSession: items.length > 0
    readonly property var it: inSession && idx < items.length ? items[idx] : null
    readonly property var levels: it ? (it.review === true ? ["memory"] : ["copy", "hint", "memory"]) : []
    readonly property string level: levels.length > 0 ? levels[Math.min(lvl, levels.length - 1)] : "copy"
    property var raw: []
    property var fitted: []
    property var errors: []
    property int sameErr: 0
    property int hints: 0
    property bool revealed: false
    property bool finished: false
    property int suggest: 0
    property string msg: ""
    property bool msgBad: false

    function start(set) {
        const r = Core.cmd({cmd: "write_session", set: set})
        if (!r || r.ok === false || !r.data) return
        items = r.data.items
        idx = 0; lvl = 0
        resetChar()
    }
    function resetChar() {
        raw = []; fitted = []; sameErr = 0; hints = 0; revealed = false; finished = false; suggest = 0; msg = ""; msgBad = false
        const n = it ? it.count : 0
        const e = []
        for (let i = 0; i < n; ++i) e.push(0)
        errors = e
        if (pad) { pad.clear(); pad.showStart = level === "hint" }
        if (it && it.audio && it.audio !== "") Qt.callLater(play)
    }
    function play() { if (it && it.audio) Core.cmd({cmd: "learn_play", url: it.audio, slow: false}) }
    function leave() { items = []; closed() }
    function next() {
        if (lvl < levels.length - 1) { lvl++; resetChar(); return }
        if (idx + 1 < items.length) { idx++; lvl = 0; resetChar(); return }
        leave()
    }
    function onStroke(pts) {
        if (!it || finished) return
        const r = Core.cmd({cmd: "write_check", c: it.c, strokes: raw.concat([pts]), level: level})
        if (!r || r.ok === false || !r.data) return
        const d = r.data
        if (d.ok) {
            raw = raw.concat([pts]); fitted = fitted.concat([d.fit]); sameErr = 0; msg = ""
            pad.showStart = level === "hint"
            if (d.done) finish()
            return
        }
        const e = errors.slice(); e[d.index] = (e[d.index] || 0) + 1; errors = e
        sameErr++
        pad.flashWrong(pts)
        msgBad = true
        if (sameErr >= 3) { msg = tr("Watch how this stroke goes"); pad.playStroke(d.index); return }
        msg = d.reason === "backwards" ? tr("Start from the other end")
            : d.reason === "later" ? tr("That stroke comes later")
            : d.reason === "similar" ? tr("That looks like %1").replace("%1", d.similar)
            : tr("Try again, following the line")
    }
    function finish() {
        finished = true
        msgBad = false
        pad.playOrder()
        if (level === "memory") {
            const r = Core.cmd({cmd: "write_suggest", errors: errors, hints: hints, revealed: revealed})
            suggest = r && r.data ? r.data.ease : 3
            msg = suggest >= 4 ? tr("Perfect!") : suggest === 3 ? tr("Good, one stroke missed") : suggest === 2 ? tr("Almost there") : tr("Let's see it again soon")
        } else {
            msg = level === "copy" ? tr("Now with only hints") : tr("Now from memory")
        }
    }
    function grade(e) {
        Core.cmd({cmd: "write_grade", c: it.c, ease: e, errors: errors})
        next()
    }
    function undo() {
        if (finished || raw.length === 0) return
        raw = raw.slice(0, raw.length - 1); fitted = fitted.slice(0, fitted.length - 1); msg = ""
        pad.showStart = level === "hint"
    }
    function clearAll() { if (finished) return; raw = []; fitted = []; msg = ""; pad.clear(); pad.showStart = level === "hint" }
    property StrokeCanvas pad: null

    // ================= the square =================
    // the practice covers the page under it (Learn > Characters)
    Rectangle { anchors.fill: parent; visible: wp.inSession; color: Theme.c.window; MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onWheel: function(w) { w.accepted = true } } }
    Flickable {
        id: drawView
        anchors.fill: parent
        visible: wp.inSession
        contentWidth: width
        contentHeight: draw.height + 32
        clip: true
        // never scrolls while a finger is in the square
        interactive: !(wp.pad && wp.pad.drawing)
        boundsBehavior: Flickable.StopAtBounds
        Column {
            id: draw
            x: wp.x0
            y: 4
            width: wp.cw
            spacing: 10

            StudyHeader {
                title: wp.it ? (wp.idx + 1) + " / " + wp.items.length : ""
                subtitle: wp.level === "copy" ? wp.tr("Copy over the grey character") : wp.level === "hint" ? wp.tr("With hints: only where each stroke starts") : wp.tr("From memory")
                onBack: wp.leave()
                FlatButton {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: wp.it !== null && (wp.it.audio || "") !== ""
                    kind: "flat"; glyph: "volume"
                    ToolTip.visible: hovered; ToolTip.text: wp.tr("Listen")
                    onClicked: wp.play()
                }
            }

            // the sound, and for a kanji the reading and the meaning
            Column {
                width: parent.width
                spacing: 2
                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: wp.it ? (wp.level === "memory" && !wp.finished ? wp.it.reading : (wp.it.c + "  " + wp.it.reading)) : ""
                    color: Theme.c.text
                    font.pixelSize: 26; font.weight: Font.Bold; font.family: Theme.type.family
                    wrapMode: Text.Wrap
                }
                Lbl {
                    visible: wp.it !== null && (wp.it.meaning || "") !== ""
                    width: parent.width; horizontalAlignment: Text.AlignHCenter; dim: true; wrapMode: Text.Wrap
                    text: wp.it ? wp.it.meaning : ""
                }
            }

            StrokeCanvas {
                id: canvas
                width: Math.min(parent.width, Math.max(220, wp.height - 330), 520)
                anchors.horizontalCenter: parent.horizontalCenter
                model: wp.it ? wp.it.strokes : []
                level: wp.level
                fitted: wp.fitted
                locked: wp.finished
                onDrawn: function(pts) { wp.onStroke(pts) }
                Component.onCompleted: wp.pad = canvas
            }

            Lbl {
                width: parent.width
                height: Math.max(implicitHeight, 22)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                bold: wp.msgBad
                color: wp.msgBad ? Theme.c.errorText : Theme.c.text
                text: wp.msg
            }
            Lbl {
                visible: wp.finished && wp.it !== null && (wp.it.example || "") !== ""
                width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap; size: 18
                text: wp.it ? wp.it.example : ""
            }

            // the tools while drawing
            Flow {
                visible: !wp.finished
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, implicitWidth > 0 ? implicitWidth : parent.width)
                spacing: 8
                FlatButton { kind: "plain"; glyph: "play"; text: wp.tr("Show the order"); onClicked: { if (wp.level === "memory") wp.revealed = true; canvas.playOrder() } }
                FlatButton { kind: "plain"; glyph: "info"; text: wp.tr("Hint"); onClicked: { wp.hints++; if (wp.level === "copy") canvas.playStroke(wp.fitted.length); else canvas.showStart = true } }
                FlatButton { kind: "plain"; glyph: "undo"; text: wp.tr("Undo"); enabled: wp.fitted.length > 0; onClicked: wp.undo() }
                FlatButton { kind: "plain"; glyph: "eraser"; text: wp.tr("Clear"); enabled: wp.fitted.length > 0; onClicked: wp.clearAll() }
            }

            // done: next level, or the grade from memory (the suggested one first; any can be chosen)
            Row {
                visible: wp.finished && wp.level !== "memory"
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 8
                FlatButton { kind: "plain"; glyph: "refresh"; text: wp.tr("Watch again"); onClicked: canvas.playOrder() }
                FlatButton { kind: "suggested"; text: wp.tr("Continue"); onClicked: wp.next() }
            }
            Grid {
                visible: wp.finished && wp.level === "memory"
                anchors.horizontalCenter: parent.horizontalCenter
                columns: Theme.mobile ? 2 : 4
                spacing: 8
                Repeater {
                    model: [{e: 1, t: "Again"}, {e: 2, t: "Hard"}, {e: 3, t: "Good"}, {e: 4, t: "Easy"}]
                    delegate: FlatButton {
                        required property var modelData
                        implicitWidth: Theme.mobile ? (draw.width - 8) / 2 : 130
                        kind: wp.suggest === modelData.e ? "suggested" : "plain"
                        text: wp.tr(modelData.t)
                        onClicked: wp.grade(modelData.e)
                    }
                }
            }
        }
    }
}
