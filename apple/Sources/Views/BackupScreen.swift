import SwiftUI
import UniformTypeIdentifiers

/// Copies of the core's backup (everything the app keeps about the user: settings and accounts with their tokens,
/// library, progress, addons, study collection...; src/backup.rs) kept in a folder of the user's iCloud Drive
/// (HP 2026-12-03), so a broken or lost iPhone loses nothing.
///
/// A sideloaded app (free Apple ID) cannot have Apple's iCloud entitlements (CloudKit, key-value store), so the
/// copies go through the Files picker instead: the user picks a folder in iCloud Drive once, the app keeps access to
/// it (a security-scoped bookmark) and writes a backup there every day it is opened, and on demand.
@MainActor
final class CloudBackup {
    static let shared = CloudBackup()
    private let bookmarkKey = "cloudBackupFolder"
    private let lastKey = "cloudBackupLast"
    /// how many copies stay in the folder, and the hours between automatic copies (Qt: Preferences > Backup)
    private var keep: Int { let k = UserDefaults.standard.integer(forKey: "cloudBackupKeep"); return k > 0 ? k : 10 }
    private var everyHours: Int { let h = UserDefaults.standard.integer(forKey: "cloudBackupEvery"); return h > 0 ? h : 24 }

    var folderName: String? { resolve()?.lastPathComponent }
    var last: Date? { UserDefaults.standard.object(forKey: lastKey) as? Date }

    func setFolder(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        }
    }

    func forget() { UserDefaults.standard.removeObject(forKey: bookmarkKey) }

    private func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale { setFolder(url) }
        return url
    }

    /// The local folder the core writes its backups to.
    var localDir: URL { Core.dataDir.appendingPathComponent("backups", isDirectory: true) }

    /// A new backup now, then copied to iCloud Drive when it is written.
    func backupNow(done: (@MainActor (String) -> Void)? = nil) {
        let fm = FileManager.default
        try? fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .gmt, formatOptions: [.withYear, .withMonth, .withDay, .withTime])
            .replacingOccurrences(of: ":", with: "")
        let dest = localDir.appendingPathComponent("reelhouse-backup-\(stamp).rhb")
        Core.shared.cmd(["cmd": "backup_now", "path": dest.path])
        Task { @MainActor in
            // the core writes it in the background: wait until the file stops growing
            var size = -1
            for _ in 0..<240 {
                try? await Task.sleep(for: .seconds(1))
                let s = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                if s > 0 && s == size { break }
                size = s
            }
            guard size > 0 else { done?(T("The backup could not be saved.")); return }
            let msg = self.copyToCloud(dest)
            self.pruneLocal()
            done?(msg)
        }
    }

    /// Once a day, when the app opens: a fresh backup in iCloud Drive (only once a folder was chosen).
    func dailyIfDue() {
        guard resolve() != nil else { return }
        if let last, Date().timeIntervalSince(last) < Double(max(20, everyHours - 4)) * 3600 { return }
        backupNow()
    }

    @discardableResult
    func copyToCloud(_ file: URL) -> String {
        guard let folder = resolve() else { return T("Backup saved on the iPhone.") }
        guard folder.startAccessingSecurityScopedResource() else { return T("No access to the iCloud folder: choose it again.") }
        defer { folder.stopAccessingSecurityScopedResource() }
        var err: NSError?
        var ok = false
        let dst = folder.appendingPathComponent(file.lastPathComponent)
        NSFileCoordinator().coordinate(writingItemAt: dst, options: .forReplacing, error: &err) { url in
            try? FileManager.default.removeItem(at: url)
            ok = (try? FileManager.default.copyItem(at: file, to: url)) != nil
        }
        guard ok else { return T("The copy to iCloud Drive failed.") + (err.map { " " + $0.localizedDescription } ?? "") }
        UserDefaults.standard.set(Date(), forKey: lastKey)
        prune(folder)
        return T("Backup saved in iCloud Drive.")
    }

    /// Only the newest copies stay in the iCloud folder.
    private func prune(_ folder: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let ours = files.filter { $0.lastPathComponent.hasPrefix("reelhouse-backup-") && $0.pathExtension == "rhb" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in ours.dropFirst(keep) {
            NSFileCoordinator().coordinate(writingItemAt: old, options: .forDeleting, error: nil) { try? fm.removeItem(at: $0) }
        }
    }

    /// The iPhone keeps only its 3 newest copies made here (the core prunes its own automatic ones).
    private func pruneLocal() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: localDir, includingPropertiesForKeys: nil) else { return }
        let ours = files.filter { $0.lastPathComponent.hasPrefix("reelhouse-backup-") && $0.lastPathComponent.contains("T") && $0.pathExtension == "rhb" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in ours.dropFirst(3) { try? fm.removeItem(at: old) }
    }

    /// Restores a backup the user picked (from iCloud Drive or anywhere in Files).
    func restore(_ picked: URL) -> String {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(picked.lastPathComponent)
        try? FileManager.default.removeItem(at: tmp)
        var ok = false
        NSFileCoordinator().coordinate(readingItemAt: picked, options: [], error: nil) { url in
            ok = (try? FileManager.default.copyItem(at: url, to: tmp)) != nil
        }
        guard ok else { return T("The backup could not be read.") }
        Core.shared.cmd(["cmd": "restore_backup", "path": tmp.path])
        return T("Restoring…")
    }
}

struct BackupScreen: View {
    @State private var picking: PickKind?
    @State private var status = ""
    @State private var busy = false
    @State private var refresh = 0
    @AppStorage("cloudBackupEvery") private var every = 24
    @AppStorage("cloudBackupKeep") private var keepN = 10
    private let cloud = CloudBackup.shared

    enum PickKind: Identifiable { case folder, restore; var id: Int { self == .folder ? 0 : 1 } }

    var body: some View {
        List {
            Section {
                LabeledContent(T("iCloud Drive folder"), value: cloud.folderName ?? T("Not chosen"))
                Button(cloud.folderName == nil ? T("Choose a folder in iCloud Drive") : T("Change the folder")) { picking = .folder }
                if cloud.folderName != nil {
                    Button(T("Stop copying to iCloud"), role: .destructive) { cloud.forget(); refresh += 1 }
                }
            } footer: {
                Text(T("When the app is opened, a backup of everything (settings, accounts and their keys, library, progress, addons, study cards) is saved in this folder."))
            }
            Section(T("Options")) {
                Picker(T("How often"), selection: $every) {
                    Text(T("Every day")).tag(24); Text(T("Every 3 days")).tag(72); Text(T("Every week")).tag(168)
                }
                Picker(T("Copies kept"), selection: $keepN) {
                    ForEach([3, 5, 10, 20, 30], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle(T("Include the study media (pictures, sounds, clips)"), isOn: Binding(get: { Core.shared.prefs["backup"]["media"].bool },
                                                                                             set: { Core.shared.set("backup.media", $0) }))
            }
            Section {
                Button {
                    busy = true; status = T("Saving the backup…")
                    cloud.backupNow { msg in busy = false; status = msg; refresh += 1 }
                } label: {
                    HStack { Label(T("Back up now"), systemImage: "icloud.and.arrow.up"); Spacer(); if busy { ProgressView() } }
                }
                .disabled(busy)
                Button { picking = .restore } label: { Label(T("Restore a backup…"), systemImage: "icloud.and.arrow.down") }
                if let last = cloud.last {
                    LabeledContent(T("Last copy"), value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text(T("The backup holds your accounts' keys: keep the iCloud folder private."))
            }
        }
        .id(refresh)
        .navigationTitle(T("Backup and iCloud"))
        .sheet(item: $picking) { kind in
            DocumentPicker(types: kind == .folder ? [.folder] : [UTType(filenameExtension: "rhb") ?? .data, .zip, .data]) { url in
                picking = nil
                guard let url else { return }
                if kind == .folder {
                    cloud.setFolder(url); refresh += 1
                    busy = true; status = T("Saving the backup…")
                    cloud.backupNow { msg in busy = false; status = msg; refresh += 1 }
                } else {
                    status = cloud.restore(url)
                }
            }
            .ignoresSafeArea()
        }
    }
}

/// Apple's Files picker (iCloud Drive and the rest), for a folder or a file.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let done: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        p.delegate = context.coordinator
        p.allowsMultipleSelection = false
        return p
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: (URL?) -> Void
        init(done: @escaping (URL?) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls.first) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(nil) }
    }
}
