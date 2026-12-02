import QtQuick
import Reelhouse 1.0

// Turns a page of a reader with an animation, the way Apple Books offers it:
//   "slide" - the old page slides away sideways, showing the new one under it;
//   "curl"  - the old page turns over its spine like paper: it lifts, shades towards the fold, and past half-way its
//             back shows (the text through the paper, mirrored and faint), with a soft shadow on the page underneath;
//   "fade"  - a quick cross-fade (Books' "Fast Fade");
//   "none"  - the page changes at once.
// How: a picture of the reader is taken first (grabToImage), then the page is changed under it, then the picture is
// animated away. Place it over the reader's view (same size, above it) and call turn(change, toLeft).
// Following the finger (Books): begin(change, revert, toLeft) when a swipe starts, follow(fraction) while it moves,
// end(commit) when it is let go; a short or backward swipe springs back and calls revert.
Item {
    id: pt
    property Item target: null
    property string style: "slide"
    property bool busy: anim.running || waiting || dragging
    property bool waiting: false
    property bool dragging: false
    property bool toLeft: true        // the old page leaves to the left (forward in a left-to-right book)
    property var shotResult: null     // keeps the grabbed picture alive while it is shown
    property real t: 0                // 0 → 1 while the page goes away
    property color backColor: "transparent"   // the reader's background, under the picture (the view itself is see-through)
    property bool upward: false       // vertical readers: the slide goes up or down instead of sideways
    property var revertFn: null
    property real pendingT: 0         // where the finger is while the picture is still being taken
    property bool pendingEnd: false
    property bool pendingCommit: false
    readonly property bool showing: anim.running || dragging
    enabled: false                    // never takes the pointer from the reader

    function grab(then) {
        waiting = true
        const ok = target.grabToImage(function(res) {
            pt.waiting = false
            pt.shotResult = res
            shot.source = res.url
            then()
        })
        if (!ok) { waiting = false; return false }
        return true
    }

    function turn(change, leftward) {
        if (style === "none" || !target || !target.visible || waiting || dragging || target.width < 2 || target.height < 2) { change(); return }
        if (anim.running) { anim.complete() }
        if (!grab(function() {
            pt.toLeft = leftward
            change()
            pt.t = 0
            anim.from = 0; anim.to = 1
            anim.duration = pt.style === "curl" ? 560 : (pt.style === "fade" ? 180 : 340)
            anim.restart()
        })) change()
    }

    // ---- following the finger ----
    function begin(change, revert, leftward) {
        if (style === "none" || style === "fade" || !target || !target.visible || waiting || target.width < 2) return false
        if (anim.running) anim.complete()
        dragging = true
        pendingT = 0; pendingEnd = false
        if (!grab(function() {
            pt.toLeft = leftward
            change()
            pt.revertFn = revert
            pt.t = pt.pendingT
            if (pt.pendingEnd) pt.end(pt.pendingCommit)
        })) { dragging = false; return false }
        return true
    }
    function follow(frac) {
        const f = Math.max(0, Math.min(1, frac))
        if (waiting) pendingT = f
        else if (dragging) t = f
    }
    function end(commit) {
        if (!dragging) return
        if (waiting) { pendingEnd = true; pendingCommit = commit; return }
        dragging = false
        anim.from = t
        anim.to = commit ? 1 : 0
        // the rest of the way at the finger's pace: a short distance left is quick
        anim.duration = Math.max(140, (pt.style === "curl" ? 520 : 320) * Math.abs(anim.to - t))
        backAnim.revertAfter = !commit
        anim.restart()
    }
    QtObject { id: backAnim; property bool revertAfter: false }

    // the shadow the lifting page casts on the new page, near the spine
    Rectangle {
        visible: pt.showing && pt.style === "curl"
        width: parent.width * 0.4 * (1 - pt.t)
        height: parent.height
        x: pt.toLeft ? 0 : parent.width - width
        opacity: 0.5 * Math.sin(Math.PI * Math.min(1, pt.t * 1.2))
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0; color: pt.toLeft ? "#70000000" : "#00000000" }
            GradientStop { position: 1; color: pt.toLeft ? "#00000000" : "#70000000" }
        }
    }

    Item {
        id: leaf
        visible: pt.showing && !pt.waiting
        width: pt.width
        height: pt.height
        opacity: pt.style === "fade" ? 1 - pt.t : 1
        // slide: straight out to the side (or up and down in a vertical reader)
        x: pt.style === "slide" && !pt.upward ? (pt.toLeft ? -1 : 1) * pt.width * pt.t : 0
        y: pt.style === "slide" && pt.upward ? (pt.toLeft ? -1 : 1) * pt.height * pt.t : 0
        readonly property real angle: pt.style === "curl" ? 180 * pt.t : 0
        readonly property bool backSide: angle > 90
        Rectangle { anchors.fill: parent; color: pt.backColor }
        Image { id: shot; anchors.fill: parent; cache: false; smooth: true }
        // the back of the paper: past half-way the page shows its back, the text faint through it (mirrored by the turn)
        Rectangle {
            visible: leaf.backSide
            anchors.fill: parent
            color: pt.backColor
            opacity: 0.82
        }
        transform: [
            Rotation {
                // curl: the page turns round its spine, in perspective
                origin.x: pt.toLeft ? 0 : leaf.width
                origin.y: leaf.height / 2
                axis { x: 0; y: 1; z: 0 }
                angle: (pt.toLeft ? 1 : -1) * leaf.angle
            },
            Scale {
                // and lifts a little off the book while it turns
                origin.x: pt.toLeft ? 0 : leaf.width
                origin.y: leaf.height / 2
                yScale: pt.style === "curl" ? 1 + 0.03 * Math.sin(Math.PI * pt.t) : 1
                xScale: 1
            }
        ]
        // the slide drags a thin shadow at its trailing edge
        Rectangle {
            visible: pt.style === "slide" && !pt.upward
            width: 28
            height: parent.height
            x: pt.toLeft ? parent.width : -width
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: pt.toLeft ? "#48000000" : "#00000000" }
                GradientStop { position: 1; color: pt.toLeft ? "#00000000" : "#48000000" }
            }
        }
        // curl: the lifting page darkens towards its fold, a light band runs along the bend
        Rectangle {
            visible: pt.style === "curl"
            anchors.fill: parent
            opacity: Math.sin(Math.PI * pt.t) * 0.9
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: pt.toLeft ? "#50000000" : "#00000000" }
                GradientStop { position: 0.6; color: "#18ffffff" }
                GradientStop { position: 1.0; color: pt.toLeft ? "#00000000" : "#50000000" }
            }
        }
    }

    NumberAnimation {
        id: anim
        target: pt
        property: "t"
        from: 0
        to: 1
        duration: 340
        easing.type: pt.style === "curl" ? Easing.OutSine : Easing.OutQuint
        onStopped: {
            if (backAnim.revertAfter && pt.revertFn) pt.revertFn()
            backAnim.revertAfter = false
            pt.revertFn = null
            shot.source = ""
            pt.shotResult = null
        }
    }
}
