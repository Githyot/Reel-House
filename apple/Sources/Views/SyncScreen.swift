import SwiftUI

/// Sync between devices (core src/sync.rs + controller_sync.rs, state "sync", commands sync_*): the person's own
/// Supabase project, then the app's account (every profile goes with it). The same page as Qt's Preferences > Backup > "Sync between
/// devices", so the iPhone, the PC and Android share library, progress, shelves, highlights and the study collection.
struct SyncScreen: View {
    @State private var url = ""
    @State private var key = ""
    @State private var email = ""
    @State private var password = ""
    @State private var editServer = false
    @State private var error = ""
    private var s: JSON { Core.shared.sync }
    private var configured: Bool { s["configured"].bool }
    private var signed: Bool { s["signedIn"].bool }
    private var busy: String { s["busy"].str }

    private func run(_ c: [String: Any]) {
        Core.shared.cmd(c) { r in
            error = r["ok"].bool || r["error"].str.isEmpty ? "" : T(r["error"].str)
            Core.shared.refresh(["sync", "settings", "manga"])
        }
    }

    private func when(_ t: Int) -> String {
        t > 0 ? Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened) : T("Never")
    }

    private var message: String {
        if !error.isEmpty { return error }
        if s["pending"].bool { return T("Waiting to apply what came from your other devices (close the video, the reader or the review).") }
        let st = s["status"].str.isEmpty ? s["lastError"].str : s["status"].str
        return st.isEmpty ? "" : T(st)
    }

    var body: some View {
        List {
            if !configured || editServer {
                Section {
                    TextField(T("Project URL"), text: $url, prompt: Text(verbatim: "https://xxxx.supabase.co"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("sync-url")
                    SecureField(T("Publishable (anon) key"), text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("sync-key")
                    Button(T("Save server")) {
                        run(["cmd": "sync_server", "url": url, "key": key])
                        editServer = false
                    }
                    .accessibilityIdentifier("sync-save-server")
                    Link(T("Guide"), destination: URL(string: "https://github.com/Githyot/Reel-House/blob/main/docs/sync-supabase.md")!)
                } header: {
                    Text(T("Server (Supabase)"))
                } footer: {
                    Text(T("Your own free Supabase project. In supabase.com make a project, run the SQL from the guide once, then copy the Project URL and the publishable (anon) key from Project Settings > API."))
                }
            } else {
                Section(T("Server (Supabase)")) {
                    LabeledContent(T("Project URL"), value: s["url"].str)
                    Button(T("Change")) { url = s["url"].str; key = s["key"].str; editServer = true }
                }
            }
            if configured && !signed {
                Section {
                    TextField(T("E-mail"), text: $email)
                        .keyboardType(.emailAddress).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("sync-email")
                    SecureField(T("Password"), text: $password).textContentType(.password)
                        .accessibilityIdentifier("sync-password")
                } footer: {
                    Text(T("All profiles go with this account: sign in on another device and the same people appear there, each with their own library, progress and study."))
                }
                Section {
                    Button {
                        run(["cmd": "sync_sign_in", "email": email, "password": password]); password = ""
                    } label: {
                        HStack { Text(busy == "signin" ? T("Signing in…") : T("Sign in")); Spacer(); if busy == "signin" { ProgressView() } }
                    }
                    .disabled(!busy.isEmpty)
                    .accessibilityIdentifier("sync-sign-in")
                    Button(T("Create account")) { run(["cmd": "sync_sign_up", "email": email, "password": password]) }
                        .disabled(!busy.isEmpty)
                        .accessibilityIdentifier("sync-sign-up")
                }
            }
            if signed {
                Section {
                    LabeledContent(T("Last sync"), value: when(s["lastOk"].int))
                    if let note = s["lastNote"].text { Text(T(note)).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text(T("Signed in as %1").replacingOccurrences(of: "%1", with: s["email"].str))
                }
                Section {
                    NavigationLink { ProfilesScreen() } label: {
                        Label(T("Profiles"), systemImage: "person.2").badge(s["profiles"].int)
                    }
                } footer: {
                    Text(T("All profiles go with this account: sign in on another device and the same people appear there, each with their own library, progress and study."))
                }
                Section {
                    Toggle(T("Sync by itself"), isOn: Binding(get: { s["auto"].bool }, set: { run(["cmd": "sync_auto", "on": $0]) }))
                    Toggle(T("Study media"), isOn: Binding(get: { s["media"].bool }, set: { run(["cmd": "sync_media", "on": $0]) }))
                } footer: {
                    Text(T("Every few minutes while the app is open, and when something changes."))
                }
                // the translator "Claude in the chat" (core src/translators/chat.rs) for subtitles, novels and manga pages
                Section {
                    Toggle(T("Translate with Claude in the chat"), isOn: Binding(get: { s["chat"].bool }, set: { run(["cmd": "sync_chat", "on": $0]) }))
                        .accessibilityIdentifier("sync-chat")
                } footer: {
                    Text(T("Subtitles, novels and the text read on manga pages go to this Supabase project; ask Claude in the chat to translate the pending requests and they appear here."))
                }
                // Claude in the chat with the Study cards (core src/tutor.rs): reads them, grades answers, adds words
                Section {
                    Toggle(T("Study with Claude in the chat"), isOn: Binding(get: { s["tutor"].bool }, set: { run(["cmd": "sync_tutor", "on": $0]) }))
                        .accessibilityIdentifier("sync-tutor")
                    if s["tutor"].bool && !s["tutorNote"].str.isEmpty {
                        Text(T(s["tutorNote"].str)).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } footer: {
                    Text(T("Your Study cards go to this Supabase project so Claude, in the chat, can read them, quiz you in conversation, mark what you got right or wrong and add the words it teaches to the deck Claude::Conversa."))
                }
                // the frequent action at the bottom, in thumb reach (HP 2026-12-03)
                Section {
                    Button {
                        run(["cmd": "sync_now"])
                    } label: {
                        HStack { Label(busy == "run" ? T("Syncing…") : T("Sync now"), systemImage: "arrow.triangle.2.circlepath"); Spacer(); if busy == "run" { ProgressView() } }
                    }
                    .disabled(!busy.isEmpty)
                    .accessibilityIdentifier("sync-now")
                    Button(T("Sign out"), role: .destructive) { run(["cmd": "sync_sign_out"]) }
                        .disabled(!busy.isEmpty)
                }
            }
            if !message.isEmpty {
                Section(T("Status")) { Text(message).font(.footnote).textSelection(.enabled) }
            }
        }
        .navigationTitle(T("Sync between devices"))
        .task { Core.shared.refresh(["sync"]) }
    }
}
