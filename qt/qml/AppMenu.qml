import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// libadwaita-like popover menu. It is drawn inside the window, so it has proper rounded corners.
Menu {
    id: m
    padding: 6
    // iPhone: the menu is the system's action sheet instead (Platform.nativeMenu); this one closes at once, unseen
    readonly property bool sheetOnPhone: Platform.nativeBars === true
    property int token: 0
    property var shown: []
    onAboutToShow: if (m.sheetOnPhone) {
        const items = [], list = []
        for (let i = 0; i < m.count; ++i) {
            const it = m.itemAt(i)
            if (!it || it.visible === false) continue
            if (it.text === undefined) { items.push({ sep: true }); list.push(null); continue }
            items.push({ label: it.text, enabled: it.enabled, checked: it.checkable && it.checked })
            list.push(it)
        }
        items.push({ cancel: Core.tr(Core.uiLang, "Cancel") }); list.push(null)
        m.shown = list
        m.token = Math.floor(Math.random() * 1000000000)
        Platform.nativeMenu(m.token, m.title || "", items)
        Qt.callLater(m.close)
    }
    opacity: m.sheetOnPhone ? 0 : 1
    Connections {
        target: m.sheetOnPhone ? Platform : null
        function onNativeMenuPicked(token, index) {
            if (token !== m.token || index < 0) return
            const it = m.shown[index]
            if (it && it.enabled) it.triggered()
        }
    }
    background: Glass { implicitWidth: 200; radius: Theme.shape.popover !== undefined ? Theme.shape.popover : 12; level: "regular"; shadow: true }
    delegate: AppMenuItem {
        id: mi
        implicitHeight: 36
        implicitWidth: 200
        contentItem: Text {
            text: mi.text
            color: mi.enabled ? Theme.c.text : Theme.c.textDim
            font.pixelSize: 15
            font.family: Theme.type.family
            verticalAlignment: Text.AlignVCenter
            leftPadding: 6
        }
        indicator: Item {}
        background: Rectangle {
            radius: 8
            color: mi.highlighted ? Theme.c.hover : "transparent"
        }
    }
}
