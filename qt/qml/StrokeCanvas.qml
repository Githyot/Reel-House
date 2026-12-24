import QtQuick
import Reelhouse 1.0

// The square of the writing practice (WritingPage): guide lines in a cross, the strokes drawn with the finger, a pen
// or the mouse, and the animation of the stroke order. Every stroke is in KanjiVG's 109 × 109 box, as flat arrays
// [x, y, x, y…]; the page sends each finished stroke to the core (write_check) and gives back the strokes that fit.
// Only the first touch draws (a palm resting on the screen does not), and a page around it cannot scroll while the
// finger is in the square (preventStealing).
Item {
    id: sc
    // the strokes of the character, in order
    property var model: []
    // "copy" (the whole character in grey, numbers and arrows), "hint" (only the start of the next stroke), "memory"
    property string level: "copy"
    // the strokes accepted so far, as they should be (the core's shape), drawn in ink
    property var fitted: []
    // show where the next stroke starts (the Hint button, or the "hint" level)
    property bool showStart: level === "hint"
    property bool locked: false
    // the animation of the order: -1 off, else how far it got (2.5 = two strokes and half of the third)
    property real anim: -1
    // only this stroke is animated (after three misses on it); -1 = every stroke
    property int animOnly: -1
    readonly property bool drawing: area.pressed
    readonly property real k: width / 109
    readonly property real pen: Math.max(4, 4.2 * k)
    property var current: []
    property var wrong: []
    signal drawn(var pts)
    implicitWidth: 360
    implicitHeight: width

    function clear() { current = []; wrong = []; anim = -1; ink.requestPaint() }
    function flashWrong(pts) { wrong = pts; wrongFade.restart(); ink.requestPaint() }
    function playOrder() { animOnly = -1; animRun.stop(); animRun.from = 0; animRun.to = model.length; animRun.duration = Math.max(600, model.length * 650); animRun.start() }
    function playStroke(i) { animOnly = i; animRun.stop(); animRun.from = i; animRun.to = i + 1; animRun.duration = 900; animRun.start() }
    onModelChanged: { animRun.stop(); clear(); guide.requestPaint() }
    onLevelChanged: guide.requestPaint()
    onShowStartChanged: guide.requestPaint()
    onFittedChanged: { guide.requestPaint(); ink.requestPaint() }
    onWidthChanged: { guide.requestPaint(); ink.requestPaint() }
    onAnimChanged: ink.requestPaint()

    NumberAnimation { id: animRun; target: sc; property: "anim"; easing.type: Easing.Linear; onFinished: { sc.anim = -1; sc.animOnly = -1 } }
    Timer { id: wrongFade; interval: 650; onTriggered: { sc.wrong = []; ink.requestPaint() } }

    // length-based part of a stroke: the points of the first `f` (0..1) of it
    function part(s, f) {
        if (f >= 1) return s
        let total = 0
        for (let i = 2; i < s.length; i += 2) total += Math.hypot(s[i] - s[i - 2], s[i + 1] - s[i - 1])
        const want = total * f
        const out = [s[0], s[1]]
        let acc = 0
        for (let i = 2; i < s.length; i += 2) {
            const d = Math.hypot(s[i] - s[i - 2], s[i + 1] - s[i - 1])
            if (acc + d >= want) {
                const t = d > 0 ? (want - acc) / d : 0
                out.push(s[i - 2] + (s[i] - s[i - 2]) * t, s[i - 1] + (s[i + 1] - s[i - 1]) * t)
                return out
            }
            acc += d
            out.push(s[i], s[i + 1])
        }
        return out
    }
    function line(ctx, s) {
        if (!s || s.length < 2) return
        ctx.beginPath()
        ctx.moveTo(s[0] * k, s[1] * k)
        if (s.length === 2) ctx.lineTo(s[0] * k + 0.1, s[1] * k + 0.1)
        for (let i = 2; i < s.length; i += 2) ctx.lineTo(s[i] * k, s[i + 1] * k)
        ctx.stroke()
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.look === "android" ? 24 : Theme.look === "apple" ? 20 : 12
        color: Theme.c.card
        border.color: Theme.c.border
        border.width: 1
    }

    // the cross, the grey character (copy), the numbers and arrows, the start of the next stroke
    Canvas {
        id: guide
        anchors.fill: parent
        renderStrategy: Canvas.Cooperative
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            const w = width, h = height
            ctx.strokeStyle = Theme.c.border
            ctx.lineWidth = 1
            ctx.setLineDash([6, 6])
            ctx.beginPath(); ctx.moveTo(w / 2, 8); ctx.lineTo(w / 2, h - 8); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(8, h / 2); ctx.lineTo(w - 8, h / 2); ctx.stroke()
            ctx.setLineDash([])
            const m = sc.model
            if (sc.level === "copy") {
                ctx.lineCap = "round"; ctx.lineJoin = "round"
                ctx.strokeStyle = Qt.rgba(Theme.c.textDim.r, Theme.c.textDim.g, Theme.c.textDim.b, 0.28)
                ctx.lineWidth = sc.pen
                for (let i = 0; i < m.length; ++i) sc.line(ctx, m[i])
                // number at the start, arrow a third of the way, for the strokes still to draw
                ctx.font = "bold " + Math.round(Math.max(11, 4.6 * sc.k)) + "px sans-serif"
                for (let i = sc.fitted.length; i < m.length; ++i) {
                    const s = m[i]
                    if (s.length < 4) continue
                    const a = Math.min(s.length - 4, Math.max(0, Math.floor(s.length / 6) * 2))
                    const x0 = s[a] * sc.k, y0 = s[a + 1] * sc.k, x1 = s[a + 2] * sc.k, y1 = s[a + 3] * sc.k
                    const ang = Math.atan2(y1 - y0, x1 - x0)
                    ctx.fillStyle = Theme.c.accent
                    ctx.save(); ctx.translate(x1, y1); ctx.rotate(ang)
                    ctx.beginPath(); ctx.moveTo(sc.pen * 0.9, 0); ctx.lineTo(-sc.pen * 0.5, -sc.pen * 0.7); ctx.lineTo(-sc.pen * 0.5, sc.pen * 0.7); ctx.closePath(); ctx.fill()
                    ctx.restore()
                    // the number sits beside the start, away from the stroke's first direction
                    const nx = s[0] * sc.k - Math.cos(ang) * sc.pen * 1.6 - Math.sin(ang) * sc.pen * 1.1
                    const ny = s[1] * sc.k - Math.sin(ang) * sc.pen * 1.6 + Math.cos(ang) * sc.pen * 1.1
                    ctx.fillStyle = i === sc.fitted.length ? Theme.c.accent : Theme.c.textDim
                    ctx.textAlign = "center"; ctx.textBaseline = "middle"
                    ctx.fillText(String(i + 1), nx, ny)
                }
            }
            if (sc.showStart && sc.fitted.length < m.length) {
                const s = m[sc.fitted.length]
                ctx.fillStyle = Theme.c.accent
                ctx.beginPath(); ctx.arc(s[0] * sc.k, s[1] * sc.k, sc.pen * 0.9, 0, Math.PI * 2); ctx.fill()
                ctx.strokeStyle = Theme.c.accent; ctx.lineWidth = 2
                ctx.beginPath(); ctx.arc(s[0] * sc.k, s[1] * sc.k, sc.pen * 1.8, 0, Math.PI * 2); ctx.stroke()
            }
        }
    }

    // the ink: the accepted strokes, the one being drawn, a refused one fading, the animation
    Canvas {
        id: ink
        anchors.fill: parent
        renderStrategy: Canvas.Cooperative
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            ctx.lineCap = "round"; ctx.lineJoin = "round"
            ctx.lineWidth = sc.pen
            ctx.strokeStyle = Theme.c.text
            const f = sc.fitted
            for (let i = 0; i < f.length; ++i) sc.line(ctx, f[i])
            if (sc.wrong.length > 1) { ctx.strokeStyle = Theme.c.error; sc.line(ctx, sc.wrong) }
            if (sc.current.length > 1) { ctx.strokeStyle = Theme.c.accent; sc.line(ctx, sc.current) }
            if (sc.anim >= 0) {
                const m = sc.model
                ctx.strokeStyle = Theme.c.accent
                const from = sc.animOnly >= 0 ? sc.animOnly : 0
                for (let i = from; i < m.length && i < sc.anim; ++i) sc.line(ctx, sc.part(m[i], Math.min(1, sc.anim - i)))
            }
        }
    }

    MouseArea {
        id: area
        anchors.fill: parent
        enabled: !sc.locked
        preventStealing: true
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.CrossCursor
        function at(mx, my) { return [Math.max(0, Math.min(109, mx / sc.k)), Math.max(0, Math.min(109, my / sc.k))] }
        onPressed: function(e) { if (sc.anim >= 0) { animRun.stop(); sc.anim = -1 } sc.current = at(e.x, e.y); ink.requestPaint() }
        onPositionChanged: function(e) {
            if (!pressed) return
            const p = at(e.x, e.y), c = sc.current
            // a point every half unit of the box is plenty
            if (c.length >= 2 && Math.hypot(p[0] - c[c.length - 2], p[1] - c[c.length - 1]) < 0.5) return
            c.push(p[0], p[1])
            sc.current = c
            ink.requestPaint()
        }
        onReleased: { const pts = sc.current; sc.current = []; ink.requestPaint(); if (pts.length >= 2) sc.drawn(pts) }
        onCanceled: { sc.current = []; ink.requestPaint() }
    }
}
