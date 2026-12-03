import QtQuick
import QtQuick.Controls
import QtQuick.Shapes
import Reelhouse 1.0

// The progress panel at the bottom left (GTK tasks.rs): work in the background (downloads, translations, searches), each
// with a Cancel button, like the operations list of GNOME Files. It can show one summary bar instead of one bar per task,
// and it can shrink to a round button with a progress ring.
Item {
    id: tp
    readonly property var items: Core.tasks.items !== undefined ? Core.tasks.items : []
    property bool compact: false
    // The list button shows every episode of each download, each with its own Cancel (HP, 2026-11-29).
    property bool episodes: docked
    // Inside the downloads popover of the sidebar (SidebarNav): no card of its own, no minimize, with the history.
    property bool docked: false
    readonly property var history: Core.tasks.history !== undefined ? Core.tasks.history : []
    signal openedTitle()
    property bool minimized: false
    readonly property var known: items.filter(function(t) { return t.fraction !== null && t.fraction !== undefined })
    readonly property real overall: known.length === 0 ? -1 : known.reduce(function(a, t) { return a + t.fraction }, 0) / known.length
    visible: items.length > 0 || (docked && history.length > 0)
    width: minimized ? ring.width : card.width
    height: minimized ? ring.height : card.height

    // An Adwaita progress bar: 6 px trough, accent fill; without a fraction it pulses.
    component Bar: Rectangle {
        id: bar
        property real fraction: -1
        width: parent ? parent.width : 100
        height: 6
        radius: 3
        color: Theme.c.fill
        clip: true
        Rectangle {
            visible: bar.fraction >= 0
            height: parent.height
            radius: 3
            width: parent.width * Math.max(0, Math.min(1, bar.fraction))
            color: Theme.c.accent
            Behavior on width { NumberAnimation { duration: 200 } }
        }
        Rectangle {
            id: pulse
            visible: bar.fraction < 0
            height: parent.height
            radius: 3
            width: parent.width * 0.25
            color: Theme.c.accent
            SequentialAnimation on x {
                running: pulse.visible && tp.visible
                loops: Animation.Infinite
                NumberAnimation { from: 0; to: bar.width * 0.75; duration: 900; easing.type: Easing.InOutQuad }
                NumberAnimation { from: bar.width * 0.75; to: 0; duration: 900; easing.type: Easing.InOutQuad }
            }
        }
    }

    Rectangle {
        id: card
        visible: !tp.minimized
        width: 330
        height: cardCol.implicitHeight + 24
        radius: Theme.shape.popover
        color: tp.docked ? "transparent" : Theme.c.popover
        border.width: tp.docked ? 0 : 1
        border.color: Theme.c.border
        Column {
            id: cardCol
            x: 14
            y: 12
            width: parent.width - 26
            spacing: 10
            Item {
                width: parent.width
                height: 32
                Text { anchors.verticalCenter: parent.verticalCenter; text: tp.items.length > 0 ? Core.tr(Core.uiLang, "Background tasks") : Core.tr(Core.uiLang, "Nothing downloading"); color: Theme.c.textDim; font.pixelSize: 13; font.weight: Font.Bold; font.family: Theme.type.family }
                Row {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    spacing: 4
                    FlatButton { kind: "flatround"; glyph: "list"; implicitWidth: 32; implicitHeight: 32; checkable: true; checked: tp.episodes; onClicked: tp.episodes = !tp.episodes; ToolTip.visible: !Theme.mobile && (hovered); ToolTip.text: Core.tr(Core.uiLang, "Show the episodes") }
                    FlatButton { visible: !tp.docked; kind: "flatround"; glyph: "down"; implicitWidth: 32; implicitHeight: 32; onClicked: tp.minimized = true; ToolTip.visible: !Theme.mobile && (hovered); ToolTip.text: Core.tr(Core.uiLang, "Minimize") }
                }
            }
            // One row per task.
            Column {
                visible: !tp.compact
                width: parent.width
                spacing: 12
                Repeater {
                    model: tp.items
                    delegate: Item {
                        required property var modelData
                        width: parent.width
                        height: Math.max(rowCol.implicitHeight, 34)
                        Column {
                            id: rowCol
                            anchors { left: parent.left; right: stopBtn.left; rightMargin: 10; verticalCenter: parent.verticalCenter }
                            spacing: 3
                            Text { width: parent.width; elide: Text.ElideRight; text: modelData.title; color: Theme.c.text; font.pixelSize: 15; font.weight: Font.Bold; font.family: Theme.type.family }
                            Text { width: parent.width; elide: Text.ElideRight; text: modelData.what + (modelData.detail ? " · " + modelData.detail : ""); color: Theme.c.textDim; font.pixelSize: 13; font.family: Theme.type.family }
                            Item { width: 1; height: 2 }
                            Bar { fraction: modelData.fraction === null || modelData.fraction === undefined ? -1 : modelData.fraction }
                            // Every episode of the download, each cancellable on its own.
                            Column {
                                id: epList
                                readonly property var files: modelData.files !== undefined ? modelData.files : []
                                visible: tp.episodes && files.length > 0
                                width: parent.width
                                topPadding: 6
                                ListView {
                                    width: parent.width
                                    height: Math.min(contentHeight, 260)
                                    clip: true
                                    interactive: contentHeight > height
                                    boundsBehavior: Flickable.StopAtBounds
                                    ScrollBar.vertical: ScrollBar { }
                                    model: epList.visible ? epList.files : []
                                    delegate: Item {
                                        id: epRow
                                        required property var modelData
                                        width: ListView.view.width
                                        height: 30
                                        Text {
                                            anchors { left: parent.left; right: epStop.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                            elide: Text.ElideRight
                                            text: (epRow.modelData.episode !== null && epRow.modelData.episode !== undefined
                                                   ? (epRow.modelData.season !== null && epRow.modelData.season !== undefined ? "S" + epRow.modelData.season + " · " : "") + Core.tr(Core.uiLang, "Episode") + " " + epRow.modelData.episode
                                                   : epRow.modelData.name)
                                                  + (epRow.modelData.done ? " · " + Core.tr(Core.uiLang, "Saved on disk") : "")
                                            color: epRow.modelData.done ? Theme.c.textDim : Theme.c.text
                                            font.pixelSize: 13
                                            font.family: Theme.type.family
                                        }
                                        FlatButton {
                                            id: epStop
                                            visible: !epRow.modelData.done
                                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                                            kind: "flatround"
                                            glyph: "close"
                                            implicitWidth: 26
                                            implicitHeight: 26
                                            ToolTip.visible: !Theme.mobile && (hovered)
                                            ToolTip.text: Core.tr(Core.uiLang, "Cancel this episode")
                                            onClicked: Core.cmd({cmd: "cancel_task", key: epRow.modelData.key})
                                        }
                                    }
                                }
                            }
                        }
                        FlatButton {
                            id: stopBtn
                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                            kind: "flatround"
                            glyph: "close"
                            implicitWidth: 34
                            implicitHeight: 34
                            ToolTip.visible: !Theme.mobile && (hovered)
                            ToolTip.text: Core.tr(Core.uiLang, "Cancel")
                            onClicked: Core.cmd({cmd: "cancel_task", key: modelData.key})
                        }
                    }
                }
            }
            // The summary.
            Column {
                visible: tp.compact
                width: parent.width
                spacing: 3
                Text { width: parent.width; elide: Text.ElideRight; text: tp.items.length === 1 ? tp.items[0].title : tp.items.length + " tasks"; color: Theme.c.text; font.pixelSize: 15; font.weight: Font.Bold; font.family: Theme.type.family }
                Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: tp.overall >= 0 ? Math.round(tp.overall * 100) + "%" : (tp.items.length === 1 ? tp.items[0].what : Core.tr(Core.uiLang, "Working…"))
                    color: Theme.c.textDim
                    font.pixelSize: 13
                    font.family: Theme.type.family
                }
                Item { width: 1; height: 2 }
                Bar { fraction: tp.overall }
            }
            // What was downloaded before (docked only): opens the title.
            Column {
                visible: tp.docked && tp.history.length > 0
                width: parent.width
                spacing: 4
                Item { width: 1; height: 4 }
                Text { text: Core.tr(Core.uiLang, "History"); color: Theme.c.textDim; font.pixelSize: 13; font.weight: Font.Bold; font.family: Theme.type.family }
                ListView {
                    width: parent.width
                    height: Math.min(contentHeight, 300)
                    clip: true
                    interactive: contentHeight > height
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar { }
                    model: tp.docked ? tp.history : []
                    delegate: Rectangle {
                        id: hRow
                        required property var modelData
                        width: ListView.view.width
                        height: 52
                        radius: Theme.shape.small
                        color: hArea.containsMouse ? Theme.c.hover : "transparent"
                        Image {
                            id: hPoster
                            x: 4
                            anchors.verticalCenter: parent.verticalCenter
                            width: 30; height: 44
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            source: hRow.modelData.poster ? hRow.modelData.poster : ""
                        }
                        Column {
                            anchors { left: hPoster.right; leftMargin: 10; right: parent.right; rightMargin: 6; verticalCenter: parent.verticalCenter }
                            spacing: 2
                            Text { width: parent.width; elide: Text.ElideRight; text: hRow.modelData.name; color: Theme.c.text; font.pixelSize: 14; font.weight: Font.Bold; font.family: Theme.type.family }
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                text: hRow.modelData.episodes + " " + Core.tr(Core.uiLang, hRow.modelData.episodes === 1 ? "episode" : "episodes") + " · " + (hRow.modelData.complete ? Core.tr(Core.uiLang, "Saved on disk") : Core.tr(Core.uiLang, "Downloading"))
                                color: Theme.c.textDim
                                font.pixelSize: 12
                                font.family: Theme.type.family
                            }
                        }
                        MouseArea {
                            id: hArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Core.cmd({cmd: "open_detail", item: {id: hRow.modelData.id, kind: hRow.modelData.kind, name: hRow.modelData.name, poster: hRow.modelData.poster || ""}})
                                tp.openedTitle()
                            }
                        }
                    }
                }
            }
        }
    }

    // The round button: a ring that fills as the work goes, with an arrow in the middle.
    Rectangle {
        id: ring
        visible: tp.minimized
        width: 52
        height: 52
        radius: 26
        color: ringArea.containsMouse ? Qt.lighter(Theme.c.popover, 1.15) : Theme.c.popover
        border.width: 1
        border.color: Theme.c.border
        Shape {
            anchors.centerIn: parent
            width: 44
            height: 44
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: "#59808080"
                strokeWidth: 3.5
                fillColor: "transparent"
                PathAngleArc { centerX: 22; centerY: 22; radiusX: 19; radiusY: 19; startAngle: 0; sweepAngle: 360 }
            }
            ShapePath {
                strokeColor: Theme.c.accent
                strokeWidth: 3.5
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                PathAngleArc { centerX: 22; centerY: 22; radiusX: 19; radiusY: 19; startAngle: -90; sweepAngle: 360 * Math.max(0, tp.overall) }
            }
        }
        Icon { anchors.centerIn: parent; name: "download"; size: 18 }
        MouseArea { id: ringArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: tp.minimized = false }
        ToolTip.visible: !Theme.mobile && (ringArea.containsMouse)
        ToolTip.text: Core.tr(Core.uiLang, "Background tasks")
    }
}
