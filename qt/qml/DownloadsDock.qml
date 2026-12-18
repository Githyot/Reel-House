import QtQuick
import QtQuick.Controls
import QtQuick.Shapes
import Reelhouse 1.0

// The downloads button docked at the bottom of the fixed sidebar (HP, 2026-11-29: the floating button covered what was
// under it). It shows what is downloading with a ring that fills; a click opens the running tasks (each episode can be
// cancelled) and the history of what was downloaded before.
Rectangle {
    id: dd
    readonly property var items: Core.tasks.items !== undefined ? Core.tasks.items : []
    readonly property var history: Core.tasks.history !== undefined ? Core.tasks.history : []
    readonly property var known: items.filter(function(t) { return t.fraction !== null && t.fraction !== undefined })
    readonly property real overall: known.length === 0 ? -1 : known.reduce(function(a, t) { return a + t.fraction }, 0) / known.length
    readonly property bool busy: items.length > 0
    visible: busy || history.length > 0
    implicitHeight: 48
    radius: Theme.shape.small
    color: area.containsMouse || pop.visible ? Theme.c.hover : "transparent"

    Item {
        id: badge
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        width: 32
        height: 32
        Shape {
            anchors.fill: parent
            visible: dd.busy
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: "#59808080"
                strokeWidth: 3
                fillColor: "transparent"
                PathAngleArc { centerX: 16; centerY: 16; radiusX: 14; radiusY: 14; startAngle: 0; sweepAngle: 360 }
            }
            ShapePath {
                strokeColor: Theme.c.accent
                strokeWidth: 3
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                PathAngleArc { centerX: 16; centerY: 16; radiusX: 14; radiusY: 14; startAngle: -90; sweepAngle: 360 * Math.max(0, dd.overall) }
            }
        }
        Icon { anchors.centerIn: parent; name: "download"; size: 16 }
    }
    Column {
        anchors { left: badge.right; leftMargin: 10; right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        spacing: 1
        Text { width: parent.width; elide: Text.ElideRight; text: Core.tr(Core.uiLang, "Downloads"); color: Theme.c.text; font.pixelSize: 14; font.weight: Font.Bold; font.family: Theme.type.family }
        Text {
            width: parent.width
            elide: Text.ElideRight
            text: dd.busy ? (dd.items.length === 1 ? dd.items[0].title : dd.items.length + " " + Core.tr(Core.uiLang, "tasks")) + (dd.overall >= 0 ? " · " + Math.round(dd.overall * 100) + "%" : "")
                          : Core.tr(Core.uiLang, "History")
            color: Theme.c.textDim
            font.pixelSize: 12
            font.family: Theme.type.family
        }
    }
    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: pop.visible ? pop.close() : pop.openRight(dd)
    }
    Popover {
        id: pop
        contentItem: TaskPanel {
            docked: true
            onOpenedTitle: pop.close()
        }
    }
}
