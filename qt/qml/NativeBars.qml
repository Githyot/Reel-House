import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// iPhone: the tab bar and the top buttons (Catalog, bell) are UIKit's own Liquid Glass over the Qt view
// (Platform.setNativeTabBar / setNativeButtons, nativebars_ios.mm). The QML bar and buttons stay in place, unseen, for
// the layout; this keeps the native ones on top of them: same place, same items, the selected tab, the colours of the
// theme. A native piece hides while its QML twin is hidden (player, reader, a deep page) or while a sheet or dialog
// lies over its place (UIKit draws above every QML popup). Taps come back here and go to the QML twin.
Item {
    id: nb
    property Item nav: null
    property Item head: null
    property Item reader: null   // the iPhone reader's back and page pills (MangaReaderPage)
    property Item player: null   // the player's big play / pause (PlayerPage)
    readonly property bool on: Platform.nativeBars === true && nav !== null && nav.nativeOn === true
    property string lastTab: ""
    property string lastButtons: ""

    function hit(a, b) {
        return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
    }
    // the popups, sheets and dialogs QML shows in its overlay, a little smaller than drawn (only popups: the overlay also
    // holds full-window holders that are see-through, such as BannerHost and the loading screen)
    function covers() {
        const out = []
        const ov = nb.Overlay.overlay
        if (!ov) return out
        for (let i = 0; i < ov.children.length; ++i) {
            const c = ov.children[i]
            if (!c.visible || c.opacity < 0.05 || c.width < 2 || c.height < 2) continue
            if (String(c).indexOf("QQuickPopupItem") !== 0 && c.nativeCover !== true) continue
            const p = c.mapToItem(null, 0, 0)
            out.push(Qt.rect(p.x + 4, p.y + 4, c.width - 8, c.height - 8))
        }
        return out
    }
    function free(r, cov) {
        for (let i = 0; i < cov.length; ++i) if (hit(r, cov[i])) return false
        return true
    }
    function sync() {
        if (!nb.on) {
            if (nb.lastTab !== "off") {
                Platform.setNativeTabBar({ visible: false })
                Platform.setNativeButtons([])
                nb.lastTab = "off"; nb.lastButtons = ""
            }
            return
        }
        const cov = covers()
        const dark = Theme.scheme !== "light"
        const ink = "" + Theme.c.text
        const r = nav.capsuleRect()
        const tab = { visible: nav.visible && nav.opacity > 0.05 && free(r, cov), x: r.x, y: r.y, w: r.width, h: r.height,
                      dark: dark, accent: "" + Theme.c.accent, ink: "" + Theme.c.textDim, items: nav.nativeItems() }
        const ss = nav.searchSpec ? nav.searchSpec() : null
        if (ss && free(Qt.rect(ss.x, ss.y, ss.w, ss.h), cov)) tab.search = ss
        const k = JSON.stringify(tab)
        if (k !== nb.lastTab) { nb.lastTab = k; Platform.setNativeTabBar(tab) }

        const btns = (head ? head.nativeButtons() : []).concat(reader && reader.nativeButtons ? reader.nativeButtons() : [])
                                .concat(player && player.visible && player.nativeButtons ? player.nativeButtons() : [])
        for (let i = 0; i < btns.length; ++i) {
            const b = btns[i]
            const own = b.id.indexOf("reader-") === 0 || b.id.indexOf("player-") === 0
            b.visible = b.visible && (own || head.opacity > 0.05) && free(Qt.rect(b.x, b.y, b.w, b.h), cov)
            if (b.dark === undefined) b.dark = dark
            if (b.ink === undefined) b.ink = ink
        }
        const kb = JSON.stringify(btns)
        if (kb !== nb.lastButtons) { nb.lastButtons = kb; Platform.setNativeButtons(btns) }
    }
    Timer { interval: 100; repeat: true; running: nb.on || nb.lastTab !== "off"; triggeredOnStart: true; onTriggered: nb.sync() }
    Connections {
        target: Platform
        function onNativeTab(id) { if (nb.nav) nb.nav.nativeActivate(id); Qt.callLater(nb.sync) }
        function onNativeButton(id) {
            if (id.indexOf("reader-") === 0) { if (nb.reader) nb.reader.nativeTap(id) }
            else if (id.indexOf("player-") === 0) { if (nb.player) nb.player.nativeTap(id) }
            else if (nb.head) nb.head.nativeTap(id)
            Qt.callLater(nb.sync)
        }
    }
}
