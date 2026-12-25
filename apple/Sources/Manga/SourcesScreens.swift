import SwiftUI
import UniformTypeIdentifiers

/// The sources of the Images and Text modes, managed on the phone as in the computer app's Preferences:
/// - Images: the manga / comic extensions offered by the repositories the user added (they run inside the app on the
///   Java VM of the device build), installed or removed one by one;
/// - Text: the novel plugins of the lists the user added, and books of their own (EPUB).
/// Nothing comes preconfigured: the repositories and lists are the user's (Addons, a pack or a link).
struct SourcesManagerScreen: View {
    let shelf: Shelf
    @State private var query = ""
    @State private var importing = false
    @State private var repo = ""
    private var core: Core { Core.shared }

    var body: some View {
        List {
            if shelf == .manga { extensions } else { plugins }
        }
        .searchable(text: $query, prompt: T("Search"))
        .navigationTitle(shelf == .manga ? T("Extensions") : T("Plugins"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if shelf == .novel {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { importing = true } label: { Image(systemName: "square.and.arrow.down") }
                        .accessibilityLabel(T("Import a book"))
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "epub") ?? .data, .plainText],
                      allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { for u in urls { EpubImport.send(u) } }
        }
        .onAppear { Core.watchPrefs = shelf == .manga }
        .onDisappear { Core.watchPrefs = false }
        .task {
            if shelf == .manga { core.cmd(["cmd": "suwayomi_list_exts"]) { _ in Core.shared.refresh(["prefs"]) } }
            else { core.cmd(["cmd": "novel_load_catalog"]) }
        }
        .refreshable {
            if shelf == .manga { core.cmd(["cmd": "suwayomi_list_exts"]) { _ in Core.shared.refresh(["prefs"]) } }
            else { core.cmd(["cmd": "novel_load_catalog"]) }
        }
    }

    private func matches(_ e: JSON) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || e["name"].str.lowercased().contains(q) || e["langName"].str.lowercased().contains(q) || e["lang"].str.lowercased().contains(q)
    }

    // MARK: Images

    @ViewBuilder private var extensions: some View {
        let sw = core.prefs["extra"]["suwayomi"]
        let nsfw = core.g["show_nsfw"].bool && !core.g["block_adult"].bool
        let all = sw["exts"].arr.filter { (nsfw || !$0["nsfw"].bool) && matches($0) }
        let installed = all.filter { $0["installed"].bool }
        let rest = all.filter { !$0["installed"].bool }
        if let st = sw["status"].text {
            Section { Text(friendly(st)).font(.footnote).foregroundStyle(.secondary) }
        }
        // a repository typed by the user (none comes with the app), install many at once, restart the server
        Section {
            TextField(T("Link of an extension repository"), text: $repo)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .frame(minHeight: Grid.touch)
            Button {
                let t = repo.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                core.cmd(["cmd": "suwayomi_add_repo", "text": t]) { _ in
                    Core.shared.cmd(["cmd": "suwayomi_list_exts"]) { _ in Core.shared.refresh(["prefs"]) }
                }
                repo = ""
            } label: { Label(T("Add the repository"), systemImage: "plus") }
            .frame(minHeight: Grid.touch)
            .disabled(repo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let updates = sw["exts"].arr.filter { $0["installed"].bool && $0["update"].bool }.map { $0["pkg"].str }
            if !updates.isEmpty {
                Button { core.cmd(["cmd": "suwayomi_install_many", "pkgs": updates]) } label: {
                    Label(T("Update all") + " (\(updates.count))", systemImage: "arrow.triangle.2.circlepath")
                }
                .frame(minHeight: Grid.touch)
            }
            if !rest.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Button { core.cmd(["cmd": "suwayomi_install_many", "pkgs": rest.map { $0["pkg"].str }]) } label: {
                    Label(T("Install all shown") + " (\(rest.count))", systemImage: "square.and.arrow.down.on.square")
                }
                .frame(minHeight: Grid.touch)
            }
            Button { core.cmd(["cmd": "suwayomi_restart"]) { _ in Core.shared.refresh(["prefs", "manga"]) } } label: {
                Label(T("Restart the extension server"), systemImage: "arrow.clockwise.circle")
            }
            .frame(minHeight: Grid.touch)
        } footer: {
            Text(T("Search first to install every extension found at once (one language, for example)."))
        }
        if sw["repos"].arr.isEmpty {
            Section {
                Text(T("Add an extension repository above or in Preferences > Addons (a link or a pack)."))
                    .foregroundStyle(.secondary)
            }
        }
        if !installed.isEmpty {
            Section(T("Installed")) {
                ForEach(installed, id: \.self) { e in ExtRow(e: e) }
            }
        }
        if !rest.isEmpty {
            Section(T("Available")) {
                ForEach(rest, id: \.self) { e in ExtRow(e: e) }
            }
        }
    }

    // MARK: Text

    @ViewBuilder private var plugins: some View {
        let cat = core.manga["novels"]["catalog"]
        let items = cat["items"].arr.filter(matches)
        let installed = items.filter { $0["installed"].bool }
        let rest = items.filter { !$0["installed"].bool }
        Section {
            Button { importing = true } label: {
                Label(T("Import a book (EPUB or text)"), systemImage: "book.closed").frame(minHeight: Grid.touch)
            }
        } footer: {
            Text(T("Your own books stay on the phone and open in the Text library."))
        }
        if let st = cat["status"].text {
            Section { Text(friendly(st)).font(.footnote).foregroundStyle(.secondary) }
        }
        if !installed.isEmpty {
            Section(T("Installed")) {
                ForEach(installed, id: \.self) { p in PluginRow(p: p) }
            }
        }
        if !rest.isEmpty {
            Section(T("Available")) {
                ForEach(rest, id: \.self) { p in PluginRow(p: p) }
            }
        }
    }
}

private struct ExtRow: View {
    let e: JSON
    private var core: Core { Core.shared }
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: e["icon"].url, placeholder: Color(.secondarySystemFill))
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(e["name"].str).lineLimit(2)
                Text(e["langName"].text ?? e["lang"].str).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if e["update"].bool {
                Button(T("Update")) { core.cmd(["cmd": "suwayomi_install", "pkg": e["pkg"].str]) }.buttonStyle(.bordered)
            }
            Button {
                core.cmd(["cmd": e["installed"].bool ? "suwayomi_uninstall" : "suwayomi_install", "pkg": e["pkg"].str])
            } label: {
                Image(systemName: e["installed"].bool ? "trash" : "arrow.down.circle")
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .buttonStyle(.borderless)
            .tint(e["installed"].bool ? .red : .accentColor)
            .accessibilityLabel(e["installed"].bool ? T("Remove") : T("Install"))
        }
        .frame(minHeight: Grid.touch)
    }
}

private struct PluginRow: View {
    let p: JSON
    private var core: Core { Core.shared }
    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: p["icon"].url, placeholder: Color(.secondarySystemFill))
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(p["name"].str).lineLimit(2)
                Text([p["lang"].str, p["version"].str].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                core.cmd(["cmd": p["installed"].bool ? "novel_remove_plugin" : "novel_install", "id": p["id"].str])
            } label: {
                Image(systemName: p["installed"].bool ? "trash" : "arrow.down.circle")
                    .frame(width: Grid.touch, height: Grid.touch)
            }
            .buttonStyle(.borderless)
            .tint(p["installed"].bool ? .red : .accentColor)
            .accessibilityLabel(p["installed"].bool ? T("Remove") : T("Install"))
        }
        .frame(minHeight: Grid.touch)
    }
}

/// A book picked in Files: copied next to the app's data (the picked file is only lent while it is open), then
/// handed to the core, which keeps it in the Text library.
enum EpubImport {
    @MainActor static func send(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let dir = Core.dataDir.appendingPathComponent("imports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(at: url, to: dst)
            Core.shared.cmd(["cmd": "novel_import", "path": dst.path])
        } catch {
            Core.shared.toast = error.localizedDescription
        }
    }
}
