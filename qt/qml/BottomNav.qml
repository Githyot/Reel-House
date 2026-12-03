import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// The navigation of a phone (and of a narrow Android window), along the bottom: three to five destinations, each an icon
// with its label, and "More" for everything the rail keeps (the mode, the catalog, notifications, reload, preferences).
// Two looks, chosen by the theme (Theme.mob.nav):
//   bar      Material 3 navigation bar: 80 dp, surface-container colour, the selected place in a 64x32 pill
//            (secondary container), 12 sp labels, 48 dp targets;
//   tab-bar  iOS tab bar: 49 pt, a hair line on top, 25 pt symbols with 10-11 pt labels, the selected one in the accent.
// Both stay clear of the home indicator (Theme.safe.bottom).
Rectangle {
    id: bn
    property string tab: "discover"
    property string mtab: "library"
    property string platform: ""
    property var platforms: []
    readonly property string mode: Core.manga.mode || "video"
    readonly property bool study: mode === "study"
    readonly property bool modal: mode === "images" || mode === "text" || mode === "study"
    // Study mode: the page shown (decks, learn, time), set by Main
    property string studyView: "decks"
    // Study > Conversation (KaiwaPage, local AI) is desktop only: not on Android or iOS (a narrow desktop window keeps it)
    readonly property bool talkTab: Qt.platform.os !== "android" && Qt.platform.os !== "ios"
    signal tabSelected(string id)
    signal modeTabSelected(string id)
    signal searchToggled()
    property bool searchOn: false
    signal platformChosen(string name)
    signal categoryChosen(string name, string kind)
    signal prefsRequested()
    signal aboutRequested()
    // Another profile is in use: back to the start page of the mode (its lists now are the other person's).
    function openMore() { morePop.openAbove(moreDest, true, bn.liquid ? 14 : 6) }   // also the test server (testOpen "more")
    function afterSwitch() {
        if (bn.study) bn.modeTabSelected("decks")
        else if (!bn.modal) bn.tabSelected(bn.tab === "search" ? "discover" : bn.tab)
    }
    readonly property var mob: Theme.mob !== undefined ? Theme.mob : ({})
    readonly property bool ios: mob.nav === "tab-bar"
    readonly property real safeBottom: Theme.safe !== undefined && Theme.safe.bottom !== undefined ? Theme.safe.bottom : 0
    readonly property int barH: mob.barH !== undefined ? mob.barH : (ios ? 49 : 80)
    readonly property int labelSize: mob.navLabel !== undefined ? mob.navLabel : (ios ? 11 : 12)
    // iPhone (iOS 26 Liquid Glass): the tab bar floats as a glass capsule over the pages, clear of the screen edges
    readonly property bool liquid: bn.ios && Theme.glass && Qt.platform.os === "ios"
    onTabChanged: Qt.callLater(row.place)
    onMtabChanged: Qt.callLater(row.place)
    onStudyViewChanged: Qt.callLater(row.place)
    onModeChanged: Qt.callLater(row.place)
    readonly property var tabs: bn.study ? [{id: "decks", label: Core.tr(Core.uiLang, "Decks"), icon: "study"}, {id: "learn", label: Core.tr(Core.uiLang, "Learn"), icon: "puzzle"}].concat(bn.talkTab ? [{id: "talk", label: Core.tr(Core.uiLang, "Conversation"), icon: "message"}] : []).concat([{id: "time", label: Core.tr(Core.uiLang, "Time"), icon: "stats"}]) : bn.modal
        ? [{id: "library", label: Core.tr(Core.uiLang, "Library"), icon: "bookmark"}, {id: "explore", label: Core.tr(Core.uiLang, "Explore"), icon: "compass"}, {id: "history", label: Core.tr(Core.uiLang, "History"), icon: "history"}]
        : [{id: "discover", label: Core.tr(Core.uiLang, "Discover"), icon: "compass"}, {id: "library", label: Core.tr(Core.uiLang, "Library"), icon: "star"}, {id: "calendar", label: Core.tr(Core.uiLang, "Calendar"), icon: "calendar"}]
    function selOf(id) {
        return bn.study ? (bn.studyView === "learn" || bn.studyView === "talk" || bn.studyView === "time" ? bn.studyView : "decks") === id
                        : (bn.modal ? bn.mtab : bn.tab) === id
    }
    // iPhone: the bar is UIKit's own Liquid Glass (nativebars_ios.mm, NativeBars.qml); this one keeps the layout, the
    // More menu's anchor and the tests' hooks, unseen
    readonly property bool nativeOn: bn.liquid && Platform.nativeBars === true
    // SF Symbols for the native bar (the app's icons are drawn by Icon.qml)
    readonly property var symbols: ({ compass: "safari", star: "star", calendar: "calendar", bookmark: "books.vertical",
        history: "clock.arrow.circlepath", study: "rectangle.stack", puzzle: "puzzlepiece", message: "bubble.left.and.bubble.right",
        stats: "chart.bar", search: "magnifyingglass", more: "ellipsis" })
    function nativeItems() {
        const out = []
        for (let i = 0; i < bn.tabs.length; ++i) {
            const t = bn.tabs[i]
            out.push({ id: t.id, label: t.label, symbol: bn.symbols[t.icon] || "circle", sel: bn.selOf(t.id) })
        }
        if (!bn.modal && !bn.searchApart) out.push({ id: "search", label: Core.tr(Core.uiLang, "Search"), symbol: bn.symbols.search, sel: bn.tab === "search" })
        // the More tab opens Apple's own menu (UIMenu) with the modes and Preferences
        const menu = bn.moreItems.map(m => ({ id: m.key, label: m.label, symbol: bn.moreSymbols[m.icon] || "", checked: m.on === true, sep: m.key === "sep" }))
        out.push({ id: "more", label: Core.tr(Core.uiLang, "More"), symbol: bn.symbols.more, sel: false, menu: menu })
        return out
    }
    // where the glass capsule is in the window
    // the separate search circle (native bar), in window points; null when Search sits in the bar
    function searchSpec() {
        if (!bn.searchApart) return null
        const r = capsuleRect()
        return { x: r.x + r.width + bn.capGap, y: r.y, w: bn.capH, h: bn.capH, label: Core.tr(Core.uiLang, "Search"),
                 symbol: bn.symbols.search, sel: bn.searchOn === true }
    }
    function capsuleRect() { const p = capsule.mapToItem(null, 0, 0); return Qt.rect(p.x, p.y, capsule.width, capsule.height) }
    readonly property var moreItems: {
        var m = []
        const lbl = {video: Core.tr(Core.uiLang, "Video"), images: Core.tr(Core.uiLang, "Images"), text: Core.tr(Core.uiLang, "Text")}
        m.push({key: "mode:video", label: lbl.video, icon: "play", on: bn.mode === "video"})
        m.push({key: "mode:images", label: lbl.images, icon: "image", on: bn.mode === "images"})
        m.push({key: "mode:text", label: lbl.text, icon: "list", on: bn.mode === "text"})
        m.push({key: "mode:study", label: Core.tr(Core.uiLang, "Study"), icon: "study", on: bn.mode === "study"})
        // HP (2026-12-03): no Research mode (the built-in browser) on the iPhone
        if (Qt.platform.os !== "ios") m.push({key: "mode:research", label: Core.tr(Core.uiLang, "Research"), icon: "globe", on: bn.mode === "research"})
        m.push({key: "sep", label: "", icon: "", on: false})
        // HP (2026-12-02): More holds the modes and Preferences; the rest is in Preferences > General
        m.push({key: "prefs", label: Core.tr(Core.uiLang, "Preferences"), icon: "settings", on: false})
        return m
    }
    function moreAct(k) {
        if (k.indexOf("mode:") === 0) Core.cmd({cmd: "set_mode", mode: k.substring(5)})
        else if (k === "catalog") catPop.openBelow(moreDest, true)
        else if (k === "bell") bellPop.openBelow(moreDest, true)
        else if (k === "profiles") profilePop.openBelow(moreDest, true)
        else if (k === "reload") Core.reloadPictures()
        else if (k === "prefs") bn.prefsRequested()
        else if (k === "about") bn.aboutRequested()
        else if (k === "quit") Qt.quit()
    }
    readonly property var moreSymbols: ({ play: "play.rectangle", image: "photo.on.rectangle", list: "text.book.closed", study: "graduationcap",
        globe: "globe", settings: "gearshape" })
    function nativeActivate(id) {
        if (id.indexOf("mode:") === 0 || id === "prefs") { morePop.close(); bn.moreAct(id); return }
        if (id === "more") { if (morePop.opened) morePop.close(); else bn.openMore() }
        else { morePop.close(); nativeGo(id) }
    }
    function nativeGo(id) {
        if (id === "search") bn.searchToggled()
        else if (bn.modal) bn.modeTabSelected(id)
        else bn.tabSelected(id)
    }
    // Apple's own tab bar on an iPhone 14 Pro (iOS 26, measured in the simulator, HP 2026-12-03 "fora do padrão"):
    // a 62 pt capsule 21 pt from the sides and 21 pt over the bottom edge, and Search as a 62 pt glass circle beside
    // it, 8 pt apart. The same place on every page and after turning the phone.
    readonly property real capH: 62
    readonly property real capSide: 21
    readonly property real capGap: 8
    readonly property bool searchApart: bn.nativeOn && !bn.modal && !bn.study
    readonly property real capBottom: safeBottom > 0 ? 21 : 10
    height: liquid ? capH + capBottom : barH + safeBottom
    color: liquid ? "transparent" : (Theme.c.tabBar !== undefined ? Theme.c.tabBar : Theme.c.surface)
    // iOS: the hair line along the top of the tab bar
    Rectangle { visible: bn.ios && !bn.liquid; anchors { left: parent.left; right: parent.right; top: parent.top } height: 1; color: Theme.c.separator !== undefined ? Theme.c.separator : Theme.c.divider }
    Glass {
        id: capsule
        visible: bn.liquid && !bn.nativeOn
        x: bn.capSide
        width: bn.width - 2 * bn.capSide - (bn.searchApart ? bn.capH + bn.capGap : 0)
        height: bn.capH
        radius: height / 2
        level: "regular"
        solid: Theme.c.window
        shadow: true
    }
    // the selected place: a lighter drop of glass that slides between the tabs
    Rectangle {
        visible: bn.liquid && !bn.nativeOn && row.selX >= 0
        x: row.x + row.selX + 4
        y: 5
        width: row.selW - 8
        height: bn.capH - 10
        radius: height / 2
        color: Theme.scheme === "light" ? "#1a000000" : "#24ffffff"
        border.width: 1
        border.color: Theme.scheme === "light" ? "#14000000" : "#1fffffff"
        Behavior on x { SpringAnimation { spring: 4; damping: 0.32; epsilon: 0.25 } }
        Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
    }

    component Dest: Item {
        id: d
        property string icon: ""
        property string label: ""
        property bool sel: false
        property bool badge: false
        signal activated()
        height: bn.liquid ? bn.capH : bn.barH
        readonly property color ink: bn.ios ? (d.sel ? Theme.c.accent : Theme.c.textDim)
                                            : (d.sel ? (Theme.c.onSecondaryContainer !== undefined ? Theme.c.onSecondaryContainer : Theme.c.text) : Theme.c.textDim)
        // Material: the pill behind the icon (it widens when selected); iOS: nothing behind the symbol
        Rectangle {
            id: pill
            width: bn.ios ? 44 : (d.sel ? 64 : 40); height: bn.ios ? 28 : 32; radius: 16
            x: (parent.width - width) / 2; y: bn.liquid ? 8 : (bn.ios ? 4 : 12)
            color: bn.ios ? "transparent" : (d.sel ? (Theme.c.secondaryContainer !== undefined ? Theme.c.secondaryContainer : Theme.c.sidebarSelected) : (da.containsMouse ? Theme.c.hover : "transparent"))
            Behavior on width { NumberAnimation { duration: Theme.motion.fast; easing.type: Easing.OutCubic } }
            Icon { anchors.centerIn: parent; name: d.icon; size: bn.ios ? 25 : 24; color: d.ink }
            Rectangle { visible: d.badge; x: parent.width / 2 + 6; y: 2; width: 8; height: 8; radius: 4; color: Theme.c.error }
        }
        Text {
            anchors { horizontalCenter: parent.horizontalCenter; top: pill.bottom; topMargin: bn.ios ? 1 : 4 }
            text: d.label; color: d.ink; font.pixelSize: bn.labelSize; font.weight: d.sel ? Font.Bold : Font.Medium; font.family: Theme.type.family
            elide: Text.ElideRight; width: parent.width - 4; horizontalAlignment: Text.AlignHCenter
        }
        // the press ripple's stand-in: the state layer of the whole destination
        Rectangle { anchors.fill: parent; color: Theme.c.text; opacity: da.pressed ? 0.08 : 0 }
        MouseArea { id: da; anchors.fill: parent; hoverEnabled: !Theme.touch; cursorShape: Qt.PointingHandCursor; onClicked: d.activated() }
        Accessible.role: Accessible.Button
        Accessible.name: d.label
    }

    Row {
        id: row
        opacity: bn.nativeOn ? 0 : 1
        anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: bn.liquid ? bn.capSide + 4 : 0; rightMargin: bn.liquid ? bn.capSide + 4 : 0 }
        readonly property int n: bn.study ? (bn.talkTab ? 5 : 4) : (bn.modal ? 4 : 5)
        readonly property real cellW: width / n
        // where the selected tab is (for the sliding glass drop)
        property real selX: -1
        readonly property real selW: cellW
        function place() {
            for (let i = 0; i < children.length; ++i) {
                const c = children[i]
                if (c.visible && c.sel === true) { selX = c.x; return }
            }
            selX = -1
        }
        onWidthChanged: Qt.callLater(place)
        Component.onCompleted: Qt.callLater(place)
        Repeater {
            model: bn.tabs
            delegate: Dest {
                required property var modelData
                width: row.cellW
                icon: modelData.icon; label: modelData.label
                sel: bn.selOf(modelData.id)
                onActivated: bn.modal ? bn.modeTabSelected(modelData.id) : bn.tabSelected(modelData.id)
            }
        }
        Dest { width: row.cellW; visible: !bn.modal; icon: "search"; label: Core.tr(Core.uiLang, "Search"); sel: bn.tab === "search"; onActivated: bn.searchToggled() }
        Dest {
            id: moreDest
            width: row.cellW
            icon: "more"; label: Core.tr(Core.uiLang, "More")
            onActivated: morePop.openAbove(moreDest, true, bn.liquid ? 14 : 6)
            Popover {
                id: morePop
                compact: true          // a small menu over the tab bar at the right, the rest of the screen still usable
                contentItem: Column {
                    width: 230
                    Repeater {
                        model: bn.moreItems
                        delegate: Rectangle {
                            required property var modelData
                            readonly property bool sep: modelData.key === "sep"
                            width: 230; height: sep ? 9 : (bn.ios ? 44 : 56); radius: bn.ios ? Theme.shape.control : 28
                            color: sep ? "transparent" : (modelData.on ? (Theme.c.secondaryContainer !== undefined ? Theme.c.secondaryContainer : Theme.c.sidebarSelected) : (mArea.containsMouse || mArea.pressed ? Theme.c.hover : "transparent"))
                            Rectangle { visible: sep; anchors.centerIn: parent; width: parent.width - 32; height: 1; color: Theme.c.divider }
                            Icon { id: mi; visible: !sep; x: 16; anchors.verticalCenter: parent.verticalCenter; name: modelData.icon; size: 22; color: bn.ios && !modelData.on ? Theme.c.accent : Theme.c.text }
                            Text { visible: !sep; anchors { left: mi.right; leftMargin: 14; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter } elide: Text.ElideRight; text: modelData.label; color: Theme.c.text; font.pixelSize: 16; font.weight: modelData.on ? Font.Bold : Font.Medium; font.family: Theme.type.family }
                            Icon { visible: !sep && modelData.on; anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter } name: "check"; size: 18; color: Theme.c.text }
                            Rectangle {
                                visible: modelData.key === "bell" && Core.notices.items !== undefined && Core.notices.items.length > 0
                                anchors { right: parent.right; rightMargin: 14; verticalCenter: parent.verticalCenter }
                                radius: 9; color: Theme.c.errorBg; width: Math.max(18, bc.implicitWidth + 10); height: 18
                                Text { id: bc; anchors.centerIn: parent; text: Core.notices.items !== undefined ? "" + Core.notices.items.length : ""; color: Theme.c.errorFg; font.pixelSize: 11; font.weight: Font.Bold; font.family: Theme.type.family }
                            }
                            MouseArea {
                                id: mArea; anchors.fill: parent; hoverEnabled: !Theme.touch; enabled: !parent.sep
                                onClicked: { morePop.close(); bn.moreAct(modelData.key) }
                            }
                        }
                    }
                }
            }
            CatalogPopover {
                id: catPop
                platform: bn.platform
                platforms: bn.platforms
                onPlatformChosen: function(name) { bn.platformChosen(name) }
                onCategoryChosen: function(name, kind) { bn.categoryChosen(name, kind) }
            }
            BellPopover { id: bellPop }
            ProfilePopover { id: profilePop; onSwitched: bn.afterSwitch() }
        }
    }
}
