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

    /// Keeps access to the folder picked in Files. Gives why it could not, or nil when it is kept.
    @discardableResult
    func setFolder(_ url: URL) -> String? {
        // a folder from the picker is reachable even when this says no (already open): the bookmark decides
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var why = ""
        // the full bookmark first, Apple's minimal one (its sample for picked folders) if that one is refused
        for opts in [URL.BookmarkCreationOptions(), .minimalBookmark] {
            do {
                let data = try url.bookmarkData(options: opts, includingResourceValuesForKeys: nil, relativeTo: nil)
                var stale = false
                // kept only if it opens again: otherwise the screen would still say "Not chosen" with no reason
                guard (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)) != nil else {
                    why = T("The folder could not be opened again.")
                    continue
                }
                UserDefaults.standard.set(data, forKey: bookmarkKey)
                return nil
            } catch {
                why = error.localizedDescription
            }
        }
        return T("Could not keep access to that folder.") + " " + why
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
        write { file in
            guard let file else { done?(T("The backup could not be saved.")); return }
            let files = self.copyToFiles(file)
            let msg = self.resolve() == nil ? files : self.copyToCloud(file)
            self.pruneLocal()
            done?(msg)
        }
    }

    /// A new backup file in the app's folder (nil when it could not be written). The same .rhb as the Qt app's
    /// (Windows, Linux, Android): any of them restores it.
    func write(done: @escaping @MainActor (URL?) -> Void) {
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
            done(size > 0 ? dest : nil)
        }
    }

    /// Once a day (or as chosen), when the app opens: a fresh backup in Files (On My iPhone > ReelHouse > Backups),
    /// and in the iCloud Drive folder when one was chosen.
    func dailyIfDue() {
        if let last, Date().timeIntervalSince(last) < Double(max(20, everyHours - 4)) * 3600 { return }
        backupNow()
    }

    /// The app's own folder in Files (Info.plist shares Documents): "On My iPhone > ReelHouse > Backups". It needs no
    /// folder access, so it works where picking an iCloud folder does not (HP 2026-12-24: Open did nothing there);
    /// from it a backup can be moved anywhere, AirDropped to a PC, or restored.
    var filesDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
    }

    @discardableResult
    func copyToFiles(_ file: URL) -> String {
        let fm = FileManager.default
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        let dst = filesDir.appendingPathComponent(file.lastPathComponent)
        try? fm.removeItem(at: dst)
        guard (try? fm.copyItem(at: file, to: dst)) != nil else { return T("Backup saved on the iPhone.") }
        UserDefaults.standard.set(Date(), forKey: lastKey)
        prune(filesDir)
        return T("Backup saved in Files: On My iPhone > ReelHouse > Backups.")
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

    /// Restores a backup the user picked (from iCloud Drive or anywhere in Files; made on any version of the app).
    /// A copy only in iCloud is downloaded first: that happens off the main thread, so the screen stays alive.
    func restore(_ picked: URL, done: @escaping @MainActor (String) -> Void) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(picked.lastPathComponent.isEmpty ? "restore.rhb" : picked.lastPathComponent)
        Task.detached(priority: .userInitiated) {
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            try? fm.removeItem(at: tmp)
            // an iCloud file not on the iPhone yet: ask for it (the coordinated read below waits for it)
            try? fm.startDownloadingUbiquitousItem(at: picked)
            var ok = false
            var err: NSError?
            NSFileCoordinator().coordinate(readingItemAt: picked, options: [.withoutChanges], error: &err) { url in
                ok = (try? fm.copyItem(at: url, to: tmp)) != nil
            }
            let copied = ok
            let why = err.map { " " + $0.localizedDescription } ?? ""
            await MainActor.run {
                guard copied else { done(T("The backup could not be read.") + why); return }
                Core.shared.cmd(["cmd": "restore_backup", "path": tmp.path])
                done(T("Restoring…"))
            }
        }
    }
}

struct BackupScreen: View {
    @State private var status = ""
    @State private var busy = false
    @State private var refresh = 0
    @AppStorage("cloudBackupEvery") private var every = 24
    @AppStorage("cloudBackupKeep") private var keepN = 10
    private let cloud = CloudBackup.shared

    var body: some View {
        List {
            Section {
                LabeledContent(T("iCloud Drive folder"), value: cloud.folderName ?? T("Not chosen"))
                Button(cloud.folderName == nil ? T("Choose a folder in iCloud Drive") : T("Change the folder")) {
                    FilesPicker.present(types: [.folder], asCopy: false) { url in
                        guard let url else { return }
                        if let why = cloud.setFolder(url) { status = why; refresh += 1; return }
                        refresh += 1
                        busy = true; status = T("Folder chosen:") + " " + url.lastPathComponent + ". " + T("Saving the backup…")
                        cloud.backupNow { msg in busy = false; status = msg; refresh += 1 }
                    }
                }
                if cloud.folderName != nil {
                    Button(T("Stop copying to iCloud"), role: .destructive) { cloud.forget(); refresh += 1 }
                }
            } footer: {
                Text(T("When the app is opened, a backup of everything (settings, accounts and their keys, library, progress, addons, study cards) is saved in this folder.") + " "
                     + T("It is also always saved in Files: On My iPhone > ReelHouse > Backups."))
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
                Button {
                    // a copy of the file is handed over (Files downloads one that is only in iCloud first); any file
                    // can be picked, as a backup sent from a PC or an Android phone may have lost its type on the way
                    FilesPicker.present(types: [UTType(exportedAs: "app.reelhouse.backup"), .data, .item], asCopy: true) { url in
                        guard let url else { return }
                        busy = true; status = T("Restoring…")
                        cloud.restore(url) { msg in busy = false; status = msg }
                    }
                } label: { Label(T("Restore a backup…"), systemImage: "icloud.and.arrow.down") }
                // to a PC or an Android phone (AirDrop, Mail, Drive, Files…): the same file restores there
                Button {
                    busy = true; status = T("Saving the backup…")
                    cloud.write { file in
                        busy = false
                        if let file { status = ""; FilesPicker.share(file) } else { status = T("The backup could not be saved.") }
                    }
                } label: { Label(T("Send the backup to another device…"), systemImage: "square.and.arrow.up") }
                .disabled(busy)
                // a copy saved where the user picks in Files (iCloud Drive included): needs no lasting folder access
                Button {
                    busy = true; status = T("Saving the backup…")
                    cloud.write { file in
                        busy = false
                        guard let file else { status = T("The backup could not be saved."); return }
                        status = cloud.copyToFiles(file)
                        FilesPicker.export(file) { saved in if saved { status = T("Backup saved.") } }
                    }
                } label: { Label(T("Save a copy in iCloud Drive or Files…"), systemImage: "folder.badge.plus") }
                .disabled(busy)
                if let last = cloud.last {
                    LabeledContent(T("Last copy"), value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text(T("The backup holds your accounts' keys: keep the iCloud folder private.") + " "
                     + T("The same file opens in Reelhouse on Windows, Linux, Android and iPhone: Preferences > Backup > Restore a backup."))
            }
        }
        .id(refresh)
        .navigationTitle(T("Backup and iCloud"))
    }
}

/// Apple's Files picker and share sheet, presented by UIKit over whatever is on screen. The SwiftUI ways
/// (`.fileImporter`, a `.sheet` holding the picker) stacked on this screen and the picked backup never came back
/// (HP's recording, 2026-12-20: tapping a .rhb did nothing).
@MainActor
enum FilesPicker {
    private static var delegate: Delegate?

    static func present(types: [UTType], asCopy: Bool, done: @escaping @MainActor (URL?) -> Void) {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        p.allowsMultipleSelection = false
        let d = Delegate { url in
            delegate = nil
            done(url)
        }
        delegate = d
        p.delegate = d
        top()?.present(p, animated: true)
    }

    /// "Save to Files": the user picks where the copy goes (iCloud Drive, On My iPhone, Drive…).
    static func export(_ file: URL, done: @escaping @MainActor (Bool) -> Void) {
        let p = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        let d = Delegate { url in
            delegate = nil
            done(url != nil)
        }
        delegate = d
        p.delegate = d
        top()?.present(p, animated: true)
    }

    static func share(_ file: URL) {
        let vc = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let top = top() {
            // iPad: the sheet needs an anchor
            vc.popoverPresentationController?.sourceView = top.view
            vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            top.present(vc, animated: true)
        }
    }

    private static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var vc = window?.rootViewController
        while let next = vc?.presentedViewController, !next.isBeingDismissed { vc = next }
        return vc
    }

    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        let done: @MainActor (URL?) -> Void
        init(done: @escaping @MainActor (URL?) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let url = urls.first
            Task { @MainActor in done(url) }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Task { @MainActor in done(nil) }
        }
    }
}
