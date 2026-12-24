import QtQuick
import QtQuick.Controls
import Reelhouse 1.0

// Sync between devices (src/sync.rs, src/controller_sync.rs): the person's own Supabase project, then the account of
// the profile in use. Shown at the top of General > Backup.
PrefGroup {
    id: sg
    readonly property var s: Core.sync || ({})
    readonly property bool signed: s.signedIn === true
    readonly property bool configured: s.configured === true
    readonly property string busy: s.busy || ""
    property bool editServer: false
    function tt(t) { return Core.tr(Core.uiLang, t) }
    function when(t) { return t > 0 ? new Date(t * 1000).toLocaleString(Qt.locale(), "yyyy-MM-dd HH:mm") : tt("Never") }
    function run(c) {
        var r = Core.cmd(c)
        if (r && r.ok === false && r.error) err = tt(r.error)
        else err = ""
    }
    property string err: ""
    title: tt("Sync between devices")
    description: tt("Your library, progress, shelves, highlights and study collection follow you on every device signed in to the same account. Settings, addons and logins stay on each device.")

    // ---- the server: the person's Supabase project ----
    PrefRow {
        visible: !sg.configured || sg.editServer
        title: sg.tt("Server (Supabase)")
        subtitle: sg.tt("Your own free Supabase project. In supabase.com make a project, run the SQL from the guide once, then copy the Project URL and the publishable (anon) key from Project Settings > API.")
        FlatButton { anchors.verticalCenter: parent.verticalCenter; text: sg.tt("Guide"); implicitHeight: 34; onClicked: Qt.openUrlExternally("https://github.com/Githyot/Reel-House/blob/main/docs/sync-supabase.md") }
    }
    PrefEntry {
        id: urlField
        visible: !sg.configured || sg.editServer
        first: false
        title: sg.tt("Project URL")
        placeholder: "https://xxxx.supabase.co"
        text: sg.s.url || ""
    }
    PrefEntry {
        id: keyField
        visible: !sg.configured || sg.editServer
        first: false
        title: sg.tt("Publishable (anon) key")
        password: true
        text: sg.s.key || ""
    }
    PrefButton {
        visible: !sg.configured || sg.editServer
        first: false
        title: sg.tt("Save server")
        label: sg.tt("Save server"); kind: "suggested"
        onActivated: { sg.run({cmd: "sync_server", url: urlField.value, key: keyField.value}); if (sg.err === "") sg.editServer = false }
    }
    PrefRow {
        visible: sg.configured && !sg.editServer
        title: sg.tt("Server (Supabase)")
        subtitle: sg.s.url || ""
        selectable: true
        FlatButton { anchors.verticalCenter: parent.verticalCenter; kind: "flat"; glyph: "edit"; implicitWidth: 34; implicitHeight: 34; ToolTip.visible: hovered; ToolTip.text: sg.tt("Server (Supabase)"); onClicked: sg.editServer = true }
    }

    // ---- the app's account (every profile goes with it) ----
    PrefEntry {
        id: mailField
        visible: sg.configured && !sg.signed
        first: false
        title: sg.tt("E-mail")
        placeholder: "voce@exemplo.com"
    }
    PrefEntry {
        id: passField
        visible: sg.configured && !sg.signed
        first: false
        title: sg.tt("Password")
        password: true
    }
    PrefRow {
        visible: sg.configured && !sg.signed
        first: false
        title: sg.tt("Not signed in")
        subtitle: sg.tt("All profiles go with this account: sign in on another device and the same people appear there, each with their own library, progress and study.")
        FlatButton {
            anchors.verticalCenter: parent.verticalCenter; implicitHeight: 34
            text: sg.tt("Create account"); enabled: sg.busy === ""
            onClicked: sg.run({cmd: "sync_sign_up", email: mailField.value, password: passField.value})
        }
        FlatButton {
            anchors.verticalCenter: parent.verticalCenter; implicitHeight: 34; kind: "suggested"
            text: sg.busy === "signin" ? sg.tt("Signing in…") : sg.tt("Sign in"); enabled: sg.busy === ""
            onClicked: { sg.run({cmd: "sync_sign_in", email: mailField.value, password: passField.value}); passField.clear() }
        }
    }
    PrefButton {
        visible: sg.signed
        first: false
        highlight: true
        title: sg.tt("Signed in as %1").arg(sg.s.email || "")
        subtitle: sg.tt("Last sync") + ": " + sg.when(sg.s.lastOk || 0) + ((sg.s.lastNote || "") !== "" ? " · " + sg.tt(sg.s.lastNote) : "")
        label: sg.busy === "run" ? sg.tt("Syncing…") : sg.tt("Sync now"); kind: "suggested"
        enabled: sg.busy === ""
        onActivated: sg.run({cmd: "sync_now"})
    }
    PrefSwitch {
        visible: sg.signed
        title: sg.tt("Sync by itself"); subtitle: sg.tt("Every few minutes while the app is open, and when something changes.")
        checked: sg.s.auto === true
        onToggled: function(on) { sg.run({cmd: "sync_auto", on: on}) }
    }
    PrefSwitch {
        visible: sg.signed
        title: sg.tt("Study media"); subtitle: sg.tt("Also sync the pictures, sounds and clips of the study cards (uses the 1 GB of the free plan).")
        checked: sg.s.media === true
        onToggled: function(on) { sg.run({cmd: "sync_media", on: on}) }
    }
    // the translator "Claude in the chat" (src/translators/chat.rs) for the subtitles, the novels and the manga pages
    PrefSwitch {
        visible: sg.signed
        title: sg.tt("Translate with Claude in the chat"); subtitle: sg.tt("Subtitles, novels and the text read on manga pages go to this Supabase project; ask Claude in the chat to translate the pending requests and they appear here.")
        checked: sg.s.chat === true
        onToggled: function(on) { sg.run({cmd: "sync_chat", on: on}) }
    }
    // Claude in the chat with the Study cards (src/tutor.rs): reads the cards, grades answers, adds the words it taught
    PrefSwitch {
        visible: sg.signed
        title: sg.tt("Study with Claude in the chat"); subtitle: sg.tt("Your Study cards go to this Supabase project so Claude, in the chat, can read them, quiz you in conversation, mark what you got right or wrong and add the words it teaches to the deck Claude::Conversa.")
        checked: sg.s.tutor === true
        onToggled: function(on) { sg.run({cmd: "sync_tutor", on: on}) }
    }
    PrefRow {
        visible: sg.signed && sg.s.tutor === true && (sg.s.tutorNote || "") !== ""
        title: sg.tt("Claude in the chat")
        subtitle: sg.tt(sg.s.tutorNote || "")
        selectable: true
    }
    PrefButton {
        visible: sg.signed
        title: sg.tt("Sign out")
        label: sg.tt("Sign out")
        enabled: sg.busy === ""
        onActivated: sg.run({cmd: "sync_sign_out"})
    }
    PrefRow {
        readonly property string msg: sg.err !== "" ? sg.err : (sg.s.pending === true ? sg.tt("Waiting to apply what came from your other devices (close the video, the reader or the review).") : sg.tt(sg.s.status || sg.s.lastError || ""))
        visible: msg !== ""
        title: sg.tt("Status")
        subtitle: msg
        selectable: true
    }
}
