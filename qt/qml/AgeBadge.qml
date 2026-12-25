import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// The age rating the Brazilian way (ClassInd colours: L green, 10 blue, 12 yellow, 14 orange, 16 red, 18 black).
// `age` is the core's rating JSON ({age, label, raw, adult}); nothing shows while it is null.
Rectangle {
    id: badge
    property var age: null
    // the size of the square; covers use the small one
    property int size: 24
    readonly property int years: age && age.age !== undefined ? age.age : -1
    readonly property string label: age && age.label ? age.label : ""
    visible: years >= 0 && label !== ""
    width: size
    height: size
    radius: Math.round(size / 5)
    color: years >= 18 ? "#1d1815" : years >= 16 ? "#db2827" : years >= 14 ? "#e67824" : years >= 12 ? "#f2b705" : years >= 10 ? "#0f7dc2" : "#0c9447"
    border.width: years >= 18 ? 1 : 0
    border.color: Qt.rgba(1, 1, 1, 0.55)
    Text {
        anchors.centerIn: parent
        text: badge.label
        color: badge.years === 12 ? "#1d1815" : "#ffffff"
        font.pixelSize: Math.round(badge.size * (badge.label.length > 1 ? 0.5 : 0.58))
        font.weight: Font.ExtraBold
        font.family: Theme.type.family
    }
    HoverHandler { id: hov }
    ToolTip.visible: hov.hovered && !!(badge.age && badge.age.raw)
    ToolTip.text: badge.age && badge.age.raw ? Core.tr(Core.uiLang, "Age rating") + ": " + badge.age.raw : ""
}
