import QtQuick
import QtQuick.Effects
import Reelhouse 1.0

// The material of the theme. GNOME: a plain solid panel. Apple (HIG "Materials"): what is behind the panel is read from
// `Theme.backdrop`, blurred and tinted (ultraThin, thin, regular or thick: the thicker, the more opaque), with a hair line
// at the edge. Without a backdrop (or a theme without glass) it falls back to the solid colour.
Item {
    id: g
    property real radius: 12
    property string level: "regular"
    property color solid: Theme.c.popover
    property bool bordered: true
    property bool shadow: false
    // Not on a phone (Theme.mobile): a blurred copy of the backdrop for every panel is too much for a phone GPU, so the
    // panel is the material's tint over the solid colour instead (iOS draws its sheets that way too).
    // iPhone (iOS 26 "Liquid Glass"): the real blur is kept on the phone too, with a brighter rim and a specular sheen
    readonly property bool liquid: Theme.glass && Theme.mobile && Qt.platform.os === "ios"
    // Liquid Glass with real refraction (qt/shaders/liquidglass.frag): the edge bends the backdrop like a lens, splits the
    // colours a little and catches the light. Builds without the compiled shader keep the frosted glass below.
    readonly property bool lens: liquid && Platform.liquidShader === true
    readonly property real bevel: Math.min(radius * 1.1 + 6, Math.min(width, height) / 2)
    readonly property real bendPx: Math.min(18, bevel * 0.6)
    readonly property real pad: Math.ceil(bendPx * 1.3) + 2
    property rect padArea: Qt.rect(0, 0, 1, 1)
    property vector4d validUv: Qt.vector4d(0, 0, 1, 1)
    readonly property bool on: Theme.glass && (!Theme.mobile || liquid) && Theme.backdrop !== null && width > 4 && height > 4
    readonly property var lv: (Theme.material.levels || ({}))[level] || ({})
    property rect area: Qt.rect(0, 0, 1, 1)

    // Where this panel is inside the backdrop (read again when it moves or opens).
    function remap() {
        if (!Theme.backdrop || width <= 0 || height <= 0) return
        const p = g.mapToItem(Theme.backdrop, 0, 0)
        area = Qt.rect(Math.max(0, p.x), Math.max(0, p.y), width, height)
        if (lens) {
            const fx = p.x - pad, fy = p.y - pad, fw = width + 2 * pad, fh = height + 2 * pad
            padArea = Qt.rect(fx, fy, fw, fh)
            const bw = Theme.backdrop.width, bh = Theme.backdrop.height, m = 1.5
            validUv = Qt.vector4d(Math.max(0, -fx + m) / fw, Math.max(0, -fy + m) / fh,
                                  Math.min(fw, bw - fx - m) / fw, Math.min(fh, bh - fy - m) / fh)
        }
    }
    onWidthChanged: remap()
    onHeightChanged: remap()
    onVisibleChanged: if (visible) remap()
    Component.onCompleted: remap()
    Connections { target: Theme; function onBackdropChanged() { g.remap() } }
    Timer { running: g.on && g.visible; interval: 400; repeat: true; onTriggered: g.remap() }

    // a soft shadow under floating panels
    Rectangle {
        visible: g.shadow && g.on
        anchors.fill: parent
        anchors.margins: -1
        radius: g.radius
        color: "transparent"
        layer.enabled: visible
        layer.effect: MultiEffect { shadowEnabled: true; shadowColor: Theme.elevation.shadowColor || "#59000000"; shadowBlur: 1.0; shadowVerticalOffset: Theme.elevation.shadowOffsetY !== undefined ? Theme.elevation.shadowOffsetY : 8; autoPaddingEnabled: true }
    }

    // solid fallback (on a phone the glass theme's tint lies over it, so the panel keeps its tone)
    Rectangle {
        visible: !g.on
        anchors.fill: parent
        radius: g.radius
        color: g.solid
        border.width: g.bordered ? 1 : 0
        border.color: Theme.c.border
        Rectangle { visible: Theme.glass && Theme.mobile; anchors.fill: parent; radius: g.radius; color: g.lv[Theme.scheme === "light" ? "light" : "dark"] || "transparent" }
    }

    // glass: the blurred backdrop, then the tint, then the edge
    Item {
        id: lensBox
        visible: g.on && g.lens
        anchors.fill: parent
        ShaderEffectSource {
            id: lensSnap
            width: g.width + 2 * g.pad; height: g.height + 2 * g.pad
            // half the pixels: it is blurred anyway, and every glass panel renders its piece of the backdrop each frame
            textureSize: Qt.size(Math.ceil(width / 2), Math.ceil(height / 2))
            sourceItem: lensBox.visible ? Theme.backdrop : null
            sourceRect: g.padArea
            live: lensBox.visible && g.visible
            hideSource: false
            visible: false
        }
        MultiEffect {
            id: lensBlur
            width: lensSnap.width; height: lensSnap.height
            source: lensSnap
            blurEnabled: true
            blur: g.lv.blur !== undefined ? g.lv.blur * 0.85 : 0.85
            blurMax: Math.round((Theme.material.blurMax || 48) / 2)   // in the half-size texture
            autoPaddingEnabled: false
        }
        ShaderEffectSource {
            id: lensTex
            width: lensSnap.width; height: lensSnap.height
            textureSize: lensSnap.textureSize
            sourceItem: lensBox.visible ? lensBlur : null
            live: lensBox.visible && g.visible
            hideSource: true
            visible: false
        }
        ShaderEffect {
            anchors.fill: parent
            property var source: lensTex
            property size size: Qt.size(width, height)
            property real radius: g.radius
            property real pad: g.pad
            property real bevel: g.bevel
            property real strength: g.bendPx
            property real dispersion: 0.18
            property real rimLight: g.bordered ? 1.0 : 0.55
            property real saturation: 1.0 + (Theme.material.saturation !== undefined ? Theme.material.saturation : 0.4)
            property real dark: Theme.scheme === "light" ? 0.0 : 1.0
            readonly property color tc: g.lv[Theme.scheme === "light" ? "light" : "dark"] || g.solid
            property vector4d tint: Qt.vector4d(tc.r, tc.g, tc.b, tc.a * 0.85)
            property vector4d valid: g.validUv
            fragmentShader: "qrc:/shaders/liquidglass.frag.qsb"
        }
    }

    Item {
        id: glassBox
        visible: g.on && !g.lens
        anchors.fill: parent
        ShaderEffectSource {
            id: snap
            anchors.fill: parent
            sourceItem: g.lens ? null : Theme.backdrop
            sourceRect: g.area
            live: g.on && !g.lens && g.visible
            hideSource: false
            visible: false
        }
        MultiEffect {
            anchors.fill: parent
            source: snap
            blurEnabled: true
            blur: g.lv.blur !== undefined ? g.lv.blur : 1.0
            blurMax: Theme.material.blurMax || 48
            saturation: Theme.material.saturation !== undefined ? Theme.material.saturation : 0.4
            autoPaddingEnabled: false
            maskEnabled: true
            maskSource: glassMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1.0
        }
        Item {
            id: glassMask
            anchors.fill: parent
            visible: false
            layer.enabled: true
            Rectangle { anchors.fill: parent; radius: g.radius; color: "black" }
        }
        Rectangle { anchors.fill: parent; radius: g.radius; color: g.lv[Theme.scheme === "light" ? "light" : "dark"] || g.solid }
        // the light that catches the top edge, and the hair line all around
        Rectangle {
            anchors.fill: parent
            radius: g.radius
            color: "transparent"
            border.width: g.bordered ? 1 : 0
            border.color: Theme.c.glassBorder
        }
        Rectangle {
            visible: g.bordered
            anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: g.radius * 0.6; rightMargin: g.radius * 0.6; topMargin: 1 }
            height: 1
            color: Theme.c.glassHighlight
        }
        // Liquid Glass: light pooling at the top like a lens, a darker foot, and a bright rim that fades down the sides
        Rectangle {
            visible: g.liquid
            anchors.fill: parent
            radius: g.radius
            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.scheme === "light" ? "#59ffffff" : "#26ffffff" }
                GradientStop { position: 0.45; color: "#00ffffff" }
                GradientStop { position: 1.0; color: Theme.scheme === "light" ? "#0d000000" : "#1f000000" }
            }
        }
        Rectangle {
            visible: g.liquid && g.bordered
            anchors.fill: parent
            radius: g.radius
            color: "transparent"
            border.width: 1
            border.color: Theme.scheme === "light" ? "#b3ffffff" : "#40ffffff"
        }
    }
}
