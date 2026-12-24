import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// Study > Writing: drawing hiragana, katakana and kanji stroke by stroke, checked by the core as each stroke ends
// (src/strokes.rs, src/writing.rs, src/controller_writing.rs). First the choice of what to practise (the charts by
// row, coloured by what is known; the look-alikes; the kanji of the user's decks; what is due today), then the
// square (StrokeCanvas). A new character goes through three levels in the same session: Copy (the whole character
// in grey, numbered), With hints (only the start of the next stroke) and From memory (an empty square); only From
// memory counts for the review, as a card of the decks Escrita::*. A review starts at From memory.
Item {
    id: wp
    function tr(s) { return Core.tr(Core.uiLang, s) }
    function quip(m) { const r = Core.state("mascot:" + Core.uiLang + ":" + m); return r && r.text ? r.text : "" }
    property var ws: ({})
    function refresh() { ws = Core.state("writing") || ({}) }
    onVisibleChanged: if (visible) refresh()
    Component.onCompleted: refresh()
    readonly property real cw: Math.min(820, width - (Theme.mobile ? 24 : Theme.spacing.page * 2))
    readonly property real x0: (width - cw) / 2
    property string script: "h"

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
        if (!r || r.ok === false || !r.data) { msg = r && r.error ? tr(r.error) : ""; return }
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
    function leave() { items = []; refresh() }
    function next() {
        if (lvl < levels.length - 1) { lvl++; resetChar(); return }
        if (idx + 1 < items.length) { idx++; lvl = 0; resetChar(); return }
        leave()
        msg = tr("Well done! Practice finished.")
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
    function cellColor(s) {
        if (!(s > 0)) return Theme.c.fill
        const a = Theme.c.accent
        return Qt.rgba(a.r, a.g, a.b, 0.18 + 0.72 * Math.min(1, s))
    }
    property StrokeCanvas pad: null

    // ================= the choice =================
    Flickable {
        anchors.fill: parent
        visible: !wp.inSession
        contentWidth: width
        contentHeight: choice.height + 48
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        Column {
            id: choice
            x: wp.x0
            y: 4
            width: wp.cw
            spacing: 14

            StudyHeader {
                backButton: false
                title: wp.tr("Writing")
                subtitle: wp.tr("Draw with your finger, a pen or the mouse; each stroke is checked as you lift it")
            }

            Row {
                spacing: 12
                width: parent.width
                Mascot { id: arara; mood: (wp.ws.due || []).length > 0 ? "wave" : "happy"; size: 72; anchors.verticalCenter: parent.verticalCenter }
                Lbl {
                    width: parent.width - arara.width - 12
                    anchors.verticalCenter: parent.verticalCenter
                    wrapMode: Text.Wrap
                    text: wp.msg !== "" ? wp.msg : ((wp.ws.due || []).length > 0 ? wp.tr("Arara kept %1 characters for you to write today.").replace("%1", (wp.ws.due || []).length) : wp.tr("Writing helps you remember the shape. Pick a row to start."))
                }
            }

            // what is due today
            StudySurface {
                visible: (wp.ws.due || []).length > 0
                width: parent.width
                height: dueRow.implicitHeight + 28
                Row {
                    id: dueRow
                    x: 16; y: 14
                    width: parent.width - 32
                    spacing: 12
                    Column {
                        width: parent.width - dueBtn.width - 12
                        anchors.verticalCenter: parent.verticalCenter
                        Lbl { text: wp.tr("Review today"); bold: true }
                        Lbl { width: parent.width; elide: Text.ElideRight; dim: true; text: (wp.ws.due || []).join(" ") }
                    }
                    FlatButton { id: dueBtn; kind: "suggested"; text: wp.tr("Write") + " (" + (wp.ws.due || []).length + ")"; anchors.verticalCenter: parent.verticalCenter; onClicked: wp.start("due") }
                }
            }

            Segmented {
                model: [{id: "h", label: wp.tr("Hiragana")}, {id: "k", label: wp.tr("Katakana")}]
                current: wp.script
                fitWidth: Theme.mobile ? parent.width : 0
                onPicked: function(id) { wp.script = id }
            }

            // the chart of the script: tap a row to practise it
            Repeater {
                model: wp.script === "h" ? (wp.ws.hiragana || []) : (wp.ws.katakana || [])
                delegate: Column {
                    id: sec
                    required property var modelData
                    required property int index
                    width: choice.width
                    spacing: 6
                    readonly property real cell: Math.min(64, Math.floor((width - 4 * 6) / 5))
                    Lbl { text: wp.tr(sec.modelData.name); bold: true; dim: true }
                    Repeater {
                        model: sec.modelData.rows
                        delegate: Item {
                            id: rowItem
                            required property var modelData
                            required property int index
                            width: sec.width
                            height: sec.cell
                            Rectangle {
                                anchors.fill: rowCells
                                anchors.margins: -3
                                radius: 10
                                color: rowMa.containsMouse ? Theme.c.hover : "transparent"
                            }
                            Row {
                                id: rowCells
                                spacing: 6
                                Repeater {
                                    model: rowItem.modelData
                                    delegate: Rectangle {
                                        required property var modelData
                                        width: sec.cell; height: sec.cell
                                        radius: Theme.look === "android" ? 14 : 8
                                        color: modelData ? wp.cellColor(modelData.s) : "transparent"
                                        border.color: modelData && modelData.due ? Theme.c.warning : "transparent"
                                        border.width: 2
                                        Column {
                                            anchors.centerIn: parent
                                            visible: parent.modelData !== null
                                            Text { anchors.horizontalCenter: parent.horizontalCenter; text: parent.parent.modelData ? parent.parent.modelData.c : ""; color: (parent.parent.modelData && parent.parent.modelData.s > 0.5) ? Theme.c.accentFg : Theme.c.text; font.pixelSize: Math.round(sec.cell * 0.42); font.family: Theme.type.family }
                                            Text { anchors.horizontalCenter: parent.horizontalCenter; text: parent.parent.modelData ? parent.parent.modelData.r : ""; color: (parent.parent.modelData && parent.parent.modelData.s > 0.5) ? Theme.c.accentFg : Theme.c.textDim; font.pixelSize: Math.max(10, Math.round(sec.cell * 0.17)); font.family: Theme.type.family }
                                        }
                                    }
                                }
                            }
                            MouseArea {
                                id: rowMa
                                anchors.fill: rowCells
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: wp.start("row:" + wp.script + ":" + sec.index + ":" + rowItem.index)
                                ToolTip.visible: containsMouse; ToolTip.delay: 600; ToolTip.text: wp.tr("Practise this row")
                            }
                        }
                    }
                }
            }

            // characters that are easily confused
            Lbl { text: wp.tr("Look-alikes"); bold: true; dim: true }
            Flow {
                width: parent.width
                spacing: 8
                Repeater {
                    model: wp.ws.similar || []
                    delegate: FlatButton {
                        required property var modelData
                        required property int index
                        kind: "plain"; pill: true
                        text: modelData.chars.join(" ")
                        font.pixelSize: 18
                        onClicked: wp.start("group:" + index)
                    }
                }
            }

            // the kanji of the user's own cards
            Lbl { text: wp.tr("My decks"); bold: true; dim: true }
            StudySurface {
                width: parent.width
                height: kcol.implicitHeight + 28
                Column {
                    id: kcol
                    x: 16; y: 14
                    width: parent.width - 32
                    spacing: 10
                    Lbl {
                        width: parent.width; wrapMode: Text.Wrap; dim: true
                        text: (wp.ws.kanji || []).length === 0 ? wp.tr("The kanji of your Study cards show up here.")
                            : wp.tr("%1 new kanji a day (Preferences > Study), apart from the daily goal.").replace("%1", wp.ws.newPerDay !== undefined ? wp.ws.newPerDay : 5)
                    }
                    Flow {
                        width: parent.width
                        spacing: 6
                        Repeater {
                            model: wp.ws.kanji || []
                            delegate: Rectangle {
                                required property var modelData
                                width: 44; height: 44
                                radius: 8
                                color: wp.cellColor(modelData.s)
                                border.color: modelData.due ? Theme.c.warning : "transparent"
                                border.width: 2
                                Text { anchors.centerIn: parent; text: parent.modelData.c; font.pixelSize: 22; font.family: Theme.type.family; color: parent.modelData.s > 0.5 ? Theme.c.accentFg : Theme.c.text }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: wp.start("chars:" + parent.modelData.c) }
                            }
                        }
                    }
                    FlatButton {
                        visible: (wp.ws.kanjiNext || 0) > 0
                        kind: "suggested"
                        text: wp.tr("Practise %1 kanji").replace("%1", wp.ws.kanjiNext || 0)
                        onClicked: wp.start("kanji")
                    }
                }
            }
            Lbl {
                width: parent.width; wrapMode: Text.Wrap; dim: true; size: 12
                text: wp.tr("Stroke data: KanjiVG by Ulrich Apel, CC BY-SA 3.0")
            }
        }
    }

    // ================= the square =================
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
