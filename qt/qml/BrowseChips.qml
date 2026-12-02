import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// A phone's Discover: ways to find things without typing, as on the desktop's Catalog menu. A first line of chips picks the
// platform (Netflix, Crunchyroll...) and the kind (Anime, Movies, Series); the second line holds the genres of that kind,
// and a tap on one opens its page. Both lines scroll sideways.
Column {
    id: bc
    property string platform: ""
    property var platforms: []
    property int kind: 0                       // 0 anime, 1 movies, 2 series
    property var cats: ({})
    signal platformChosen(string name)
    signal categoryChosen(string name, string kind)
    spacing: 10
    Component.onCompleted: cats = Core.state("categories") || ({})
    readonly property var genres: kind === 0 ? (cats.anime || []) : (kind === 1 ? (cats.movie || []) : (cats.series || []))

    component Chip: Rectangle {
        id: ch
        property string text: ""
        property bool on: false
        property bool menu: false
        signal clicked()
        height: 34
        radius: height / 2
        width: chRow.implicitWidth + 28
        color: on ? Theme.c.accent : (chArea.pressed ? Theme.c.selected : Theme.c.hover)
        border.width: on ? 0 : 1
        border.color: Theme.c.divider
        Row {
            id: chRow
            anchors.centerIn: parent
            spacing: 4
            Text { text: ch.text; color: ch.on ? Theme.c.accentFg : Theme.c.text; font.pixelSize: 14; font.weight: Font.DemiBold; font.family: Theme.type.family; anchors.verticalCenter: parent.verticalCenter }
            Icon { visible: ch.menu; name: "down"; size: 14; anchors.verticalCenter: parent.verticalCenter }
        }
        MouseArea { id: chArea; anchors.fill: parent; onClicked: ch.clicked() }
    }

    ListView {
        id: top
        width: parent.width
        height: 34
        orientation: ListView.Horizontal
        spacing: 8
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: 4
        delegate: Chip {
            id: dch
            required property int index
            text: index === 0 ? (bc.platform === "" ? Core.tr(Core.uiLang, "Platforms") : bc.platform) : [Core.tr(Core.uiLang, "Anime"), Core.tr(Core.uiLang, "Movies"), Core.tr(Core.uiLang, "Series")][index - 1]
            menu: index === 0
            on: index === 0 ? bc.platform !== "" : bc.kind === index - 1
            onClicked: index === 0 ? platPop.openBelow(dch) : (bc.kind = index - 1)
        }
    }
    ListView {
        width: parent.width
        height: 34
        visible: bc.genres.length > 0
        orientation: ListView.Horizontal
        spacing: 8
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: bc.genres
        delegate: Chip {
            required property var modelData
            text: modelData
            onClicked: bc.categoryChosen(modelData, bc.kind === 0 ? "anime" : (bc.kind === 1 ? "movie" : "series"))
        }
    }
    CatalogPopover {
        id: platPop
        startPage: "platforms"
        platform: bc.platform
        platforms: bc.platforms
        onPlatformChosen: function(name) { bc.platformChosen(name) }
        onCategoryChosen: function(name, kind) { bc.categoryChosen(name, kind) }
    }
}
