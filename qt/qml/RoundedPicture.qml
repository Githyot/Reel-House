import QtQuick
import QtQuick.Window
import QtQuick.Effects
import Reelhouse 1.0

// A picture cut to a rounded rectangle.
Item {
    id: rp
    property string url: ""
    property real radius: Theme.shape.poster
    property color placeholder: Theme.c.placeholder
    property alias status: pic.status
    property alias fillMode: pic.fillMode
    property real zoom: 1             // the picture grows inside its frame (GTK: .poster-card:hover .poster-pic scale 1.12)
    property string fallback: ""
    property string title: ""         // a cover can be found by the name when the address does not work
    Behavior on zoom { NumberAnimation { duration: Theme.motion.fast; easing.type: Easing.OutCubic } }
    property real blur: 0             // 0..1 (episodes not watched yet are blurred so they do not spoil the story)
    // iPhone (the shader is built there): the cover is cut in one pass straight from the picture's texture, without
    // the two offscreen layers per cover below (most of the cost of the rows scrolling in)
    readonly property bool fast: Platform.liquidShader === true && rp.blur <= 0 && pic.fillMode === Image.PreserveAspectCrop
    Rectangle { anchors.fill: parent; radius: rp.radius; color: rp.placeholder }
    PosterImage {
        id: pic
        anchors.centerIn: parent
        width: rp.width * rp.zoom
        height: rp.height * rp.zoom
        url: rp.url
        fallback: rp.fallback
        title: rp.title
        // Decoded at the size the screen really draws (frame x the screen's pixel ratio), in steps of 32 px so a window
        // being resized does not reload every cover. The provider also asks TMDB/Kitsu for their smaller file.
        readonly property real dpr: Math.max(1, Screen.devicePixelRatio)
        sourceSize.width: rp.width > 1 ? Math.ceil(rp.width * dpr / 32) * 32 : 0
        sourceSize.height: rp.height > 1 ? Math.ceil(rp.height * dpr / 32) * 32 : 0
        visible: !rp.fast
        layer.enabled: !rp.fast && pic.status === Image.Ready
        layer.effect: MultiEffect {
            maskEnabled: true
            blurEnabled: rp.blur > 0
            blur: rp.blur
            blurMax: 32
            autoPaddingEnabled: false
            maskSource: maskItem
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1.0
        }
    }
    ShaderEffect {
        visible: rp.fast && pic.status === Image.Ready && rp.width > 1 && rp.height > 1
        anchors.fill: parent
        property var source: pic
        readonly property real dpr: Math.max(1, Screen.devicePixelRatio)
        property size size: Qt.size(rp.width * dpr, rp.height * dpr)
        property real radius: Math.min(rp.radius, Math.min(rp.width, rp.height) / 2) * dpr
        // PreserveAspectCrop: the middle of the picture that fills the frame, smaller again by the zoom
        readonly property real imgAr: pic.implicitHeight > 0 ? pic.implicitWidth / pic.implicitHeight : 1
        readonly property real boxAr: rp.height > 0 ? rp.width / rp.height : 1
        property size crop: Qt.size((imgAr > boxAr ? boxAr / imgAr : 1) / rp.zoom, (imgAr > boxAr ? 1 : imgAr / boxAr) / rp.zoom)
        property real fade: pic.opacity
        fragmentShader: rp.fast ? "qrc:/shaders/roundpic.frag.qsb" : ""
    }
    Item {
        id: maskItem
        anchors.fill: pic
        visible: false
        layer.enabled: !rp.fast
        Rectangle { anchors.centerIn: parent; width: rp.width; height: rp.height; radius: rp.radius; color: "black" }
    }
}
