import PhotosUI
import SwiftUI
import UserNotifications

// MARK: release calendar

/// The episodes of the series in the library that come out in the next days (the core's calendar: Cinemeta /
/// TVmaze dates), grouped by day. A tap opens the series.
struct CalendarScreen: View {
    @Binding var path: [Route]
    @State private var picked: String?
    @State private var monthOffset = 0
    private var core: Core { Core.shared }

    var body: some View {
        let cal = core.calendar
        let entries = cal["entries"].arr
        let days = Dictionary(grouping: entries, by: { $0["date"].str })
        List {
            if cal["loading"].bool && entries.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text(T("Loading…")).foregroundStyle(.secondary) }
            } else if !cal["hasSeries"].bool {
                AraraEmpty(mood: "think", title: T("No series in the library"),
                           message: T("Add series to the library to see when their episodes come out."))
            } else if entries.isEmpty {
                AraraEmpty(mood: "sleep", title: T("Nothing coming out soon"))
            }
            if !entries.isEmpty {
                Section { MonthGrid(days: Set(days.keys.map { String($0.prefix(10)) }), picked: $picked, offset: $monthOffset) }
            }
            ForEach(days.keys.sorted().filter { picked == nil || String($0.prefix(10)) == picked }, id: \.self) { d in
                Section(dayTitle(d)) {
                    ForEach(Array((days[d] ?? []).enumerated()), id: \.offset) { _, e in
                        Button { open(e["showId"].str) } label: {
                            HStack(spacing: 12) {
                                RemoteImage(url: e["poster"].url).frame(width: 44, height: 66)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e["show"].str).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    Text([e["label"].str, e["title"].str].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: Grid.touch)
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            if let info = cal["info"].text {
                Section { Text(T(info)).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(T("Release calendar"))
        .navigationBarTitleDisplayMode(.inline)
        .task { core.cmd(["cmd": "load_calendar"]) { _ in Core.shared.refresh(["calendar"]) } }
        .refreshable { core.cmd(["cmd": "load_calendar"]) { _ in Core.shared.refresh(["calendar"]) } }
    }

    private func open(_ id: String) {
        guard let it = core.library["items"].arr.first(where: { $0["id"].str == id }) else { return }
        core.openDetail(Item(json: it), path: $path)
    }

    private func dayTitle(_ d: String) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: String(d.prefix(10))) else { return d }
        let c = Calendar.current
        if c.isDateInToday(date) { return T("Today") }
        if c.isDateInTomorrow(date) { return T("Tomorrow") }
        let out = DateFormatter()
        out.locale = Locale(identifier: core.uiLang)
        out.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return out.string(from: date).capitalized(with: out.locale)
    }
}

// MARK: profiles

/// The round picture of a profile: one of the twelve ready-made ones (a colour gradient with a white symbol, as
/// ProfileAvatar.qml) or the person's own photo.
struct ProfileAvatar: View {
    var preset: Int
    var photo: String = ""
    var size: CGFloat = 44
    static let looks: [(Color, Color, String)] = [
        (Color(hex: 0x42A5F5), Color(hex: 0x1565C0), "person.fill"),
        (Color(hex: 0xFFCA28), Color(hex: 0xFF8F00), "star.fill"),
        (Color(hex: 0xEF5350), Color(hex: 0xC62828), "heart.fill"),
        (Color(hex: 0x7986CB), Color(hex: 0x3949AB), "music.note"),
        (Color(hex: 0xA1887F), Color(hex: 0x6D4C41), "pawprint.fill"),
        (Color(hex: 0xBA68C8), Color(hex: 0x7B1FA2), "gamecontroller.fill"),
        (Color(hex: 0x66BB6A), Color(hex: 0x2E7D32), "puzzlepiece.fill"),
        (Color(hex: 0xF06292), Color(hex: 0xC2185B), "paintbrush.fill"),
        (Color(hex: 0x4DB6AC), Color(hex: 0x00796B), "globe"),
        (Color(hex: 0x5C6BC0), Color(hex: 0x1A237E), "moon.fill"),
        (Color(hex: 0x90A4AE), Color(hex: 0x455A64), "bolt.fill"),
        (Color(hex: 0xFFA726), Color(hex: 0xE65100), "face.smiling.fill"),
    ]
    var body: some View {
        let look = ProfileAvatar.looks[((preset % 12) + 12) % 12]
        ZStack {
            if !photo.isEmpty, let img = UIImage(contentsOfFile: photo) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [look.0, look.1], startPoint: .top, endPoint: .bottom)
                Image(systemName: look.2).font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The people who use the app on this phone, each with their own library, progress and settings.
struct ProfilesScreen: View {
    @State private var editing: JSON?
    @State private var adding = false
    private var core: Core { Core.shared }

    var body: some View {
        let p = core.profiles
        let list = p["list"].arr
        List {
            Section {
                ForEach(Array(list.enumerated()), id: \.offset) { _, pr in
                    HStack(spacing: 12) {
                        Button { switchTo(pr) } label: {
                            HStack(spacing: 12) {
                                ProfileAvatar(preset: pr["preset"].int, photo: pr["photo"].str)
                                Text(ProfilesScreen.shownName(pr)).font(.body.weight(pr["active"].bool ? .semibold : .regular)).lineLimit(1)
                                Spacer(minLength: 8)
                                if pr["active"].bool { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                            .frame(minHeight: Grid.touch)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        Button { editing = pr } label: {
                            Image(systemName: "pencil").frame(width: Grid.touch, height: Grid.touch)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(T("Edit"))
                    }
                    .swipeActions {
                        if !pr["main"].bool && !pr["active"].bool {
                            Button(role: .destructive) { core.cmd(["cmd": "profile_delete", "id": pr["id"].str]) { _ in Core.shared.refresh(["profiles"]) } } label: {
                                Label(T("Delete"), systemImage: "trash")
                            }
                        }
                    }
                }
            } footer: {
                Text(T("Each profile has its own library, progress and settings."))
            }
            if list.count < max(1, p["max"].int) {
                Section {
                    Button { adding = true } label: { Label(T("Add a profile"), systemImage: "person.badge.plus").frame(minHeight: Grid.touch) }
                }
            }
            // HP 2026-12-20: the profiles go with the sync account (the list and each one's things are kept there)
            Section {
                NavigationLink { SyncScreen() } label: {
                    if let mail = p["account"].text {
                        Label(T("Account: %1").replacingOccurrences(of: "%1", with: mail), systemImage: "person.crop.circle.badge.checkmark").lineLimit(1)
                    } else {
                        Label(T("Sync between devices"), systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .frame(minHeight: Grid.touch)
            } footer: {
                Text(p["account"].text != nil
                     ? T("All profiles go with this account: sign in on another device and the same people appear there, each with their own library, progress and study.")
                     : T("Sign in to sync to keep the profiles on every device."))
            }
        }
        .navigationTitle(T("Profiles"))
        .task { core.refresh(["profiles"]) }
        .sheet(isPresented: $adding) { ProfileEditor(profile: nil) }
        .sheet(item: Binding(get: { editing.map { IdentifiedJSON(json: $0) } }, set: { editing = $0?.json })) { e in ProfileEditor(profile: e.json) }
    }

    /// The main profile keeps no name until one is typed: it shows "Main profile" (as Qt's ProfilePopover).
    static func shownName(_ pr: JSON) -> String {
        pr["name"].text ?? (pr["main"].bool ? T("Main profile") : T("Profile"))
    }

    private func switchTo(_ pr: JSON) {
        guard !pr["active"].bool else { return }
        core.cmd(["cmd": "profile_switch", "id": pr["id"].str]) { _ in
            Core.shared.refresh(["profiles", "home", "library", "detail", "notices", "prefs", "settings", "manga", "study", "calendar"])
        }
    }
}

struct IdentifiedJSON: Identifiable {
    let json: JSON
    var id: String { json["id"].str }
}

/// A new profile, or one being changed: the name, a ready-made picture or a photo from the library.
struct ProfileEditor: View {
    let profile: JSON?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var preset = 0
    @State private var photoPath = ""
    @State private var pick: PhotosPickerItem?
    @State private var photoChanged = false
    @State private var presetChanged = false
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        ProfileAvatar(preset: preset, photo: photoPath, size: 96)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section(T("Name")) {
                    TextField(T("Name"), text: $name).textInputAutocapitalization(.words)
                }
                Section(T("Picture")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Grid.gutter), count: 4), spacing: 12) {
                        ForEach(0..<12, id: \.self) { i in
                            Button { preset = i; photoPath = ""; presetChanged = true; photoChanged = false } label: {
                                ProfileAvatar(preset: i, size: 56)
                                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: preset == i && photoPath.isEmpty ? 3 : 0))
                                    .frame(minWidth: Grid.touch, minHeight: Grid.touch)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                    PhotosPicker(selection: $pick, matching: .images) {
                        Label(T("Choose a photo"), systemImage: "photo").frame(minHeight: Grid.touch)
                    }
                }
            }
            .navigationTitle(profile == nil ? T("Add a profile") : T("Edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Save"), action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let p = profile { name = p["name"].str; preset = p["preset"].int; photoPath = p["photo"].str }
            }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
                          let path = ProfileEditor.square(img) else { return }
                    photoPath = path; photoChanged = true; presetChanged = false
                }
            }
        }
    }

    /// The photo cut square and made 256 × 256 (a PNG the core moves into the profile's folder).
    static func square(_ img: UIImage) -> String? {
        let side: CGFloat = 256
        let s = img.size
        guard s.width > 0, s.height > 0 else { return nil }
        let k = side / min(s.width, s.height)
        let w = s.width * k, h = s.height * k
        let f = UIGraphicsImageRendererFormat.default()
        f.scale = 1
        let out = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
            img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        guard let png = out.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-\(UUID().uuidString).png")
        do { try png.write(to: url) } catch { return nil }
        return url.path
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let done: @MainActor (JSON) -> Void = { _ in Core.shared.refresh(["profiles"]) }
        if let p = profile {
            let id = p["id"].str
            if n != p["name"].str { core.cmd(["cmd": "profile_rename", "id": id, "name": n], then: done) }
            if photoChanged { core.cmd(["cmd": "profile_avatar", "id": id, "photo": photoPath], then: done) }
            else if presetChanged { core.cmd(["cmd": "profile_avatar", "id": id, "preset": preset], then: done) }
        } else {
            var c: [String: Any] = ["cmd": "profile_add", "name": n, "preset": preset]
            if photoChanged { c["photo"] = photoPath }
            core.cmd(c, then: done)
        }
        dismiss()
    }
}

// MARK: notifications

/// New episodes (the bell's notices) as iPhone notifications: each notice is announced once, the app's badge shows
/// how many are in the bell, and a tap on a notification opens its episode.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var asked = false
    private let seenKey = "notifiedNotices"

    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    func update(_ notices: JSON) {
        let items = notices["items"].arr.filter { $0["bannerKind"].str.isEmpty }
        let center = UNUserNotificationCenter.current()
        center.setBadgeCount(items.count)
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        // the first time, what is already in the bell is not announced (only what comes later)
        if !UserDefaults.standard.bool(forKey: "notifierPrimed") {
            UserDefaults.standard.set(true, forKey: "notifierPrimed")
            UserDefaults.standard.set(items.map { $0["id"].str }, forKey: seenKey)
            return
        }
        let fresh = items.filter { !seen.contains($0["id"].str) }
        guard !fresh.isEmpty else { return }
        // the first time there is something to tell, the person is asked if notifications may be shown
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
        }
        for n in fresh.prefix(5) {
            let c = UNMutableNotificationContent()
            c.title = n["title"].str
            c.body = [n["label"].str, n["episodeTitle"].str].filter { !$0.isEmpty }.joined(separator: " · ")
            c.sound = .default
            c.userInfo = ["notice": n["id"].str]
            center.add(UNNotificationRequest(identifier: "notice-" + n["id"].str, content: c, trigger: nil))
        }
        for n in fresh { seen.insert(n["id"].str) }
        // only the notices still in the bell are remembered
        let ids = Set(items.map { $0["id"].str })
        UserDefaults.standard.set(Array(seen.intersection(ids)), forKey: seenKey)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["notice"] as? String else { return }
        await MainActor.run { Core.shared.cmd(["cmd": "open_notice", "id": id]) }
    }
}

/// The whole month in a grid (Qt's calendar): days with episodes get a dot; a tap shows only that day.
private struct MonthGrid: View {
    let days: Set<String>
    @Binding var picked: String?
    @Binding var offset: Int

    var body: some View {
        let cal = Calendar.current
        let first = cal.date(byAdding: .month, value: offset, to: cal.date(from: cal.dateComponents([.year, .month], from: Date()))!)!
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let fmt: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
        let today = fmt.string(from: Date())
        VStack(spacing: 8) {
            HStack {
                Button { offset -= 1; picked = nil } label: { Image(systemName: "chevron.left").frame(width: Grid.touch, height: Grid.touch) }
                    .accessibilityLabel(T("Earlier"))
                Spacer()
                Text(first.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button { offset += 1; picked = nil } label: { Image(systemName: "chevron.right").frame(width: Grid.touch, height: Grid.touch) }
                    .accessibilityLabel(T("Later"))
            }
            .buttonStyle(.borderless)
            let symbols = cal.veryShortStandaloneWeekdaySymbols
            let order = (0..<7).map { symbols[($0 + cal.firstWeekday - 1) % 7] }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(order.enumerated()), id: \.offset) { _, d in
                    Text(d).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(0..<(lead + count), id: \.self) { i in
                    if i < lead {
                        Color.clear.frame(height: Grid.touch)
                    } else {
                        let date = cal.date(byAdding: .day, value: i - lead, to: first)!
                        let key = fmt.string(from: date)
                        let has = days.contains(key)
                        Button { picked = picked == key ? nil : key } label: {
                            VStack(spacing: 2) {
                                Text("\(i - lead + 1)").font(.subheadline.weight(key == today ? .bold : .regular))
                                Circle().fill(has ? Color.accentColor : .clear).frame(width: 5, height: 5)
                            }
                            .frame(maxWidth: .infinity, minHeight: Grid.touch)
                            .background(picked == key ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(has ? Color.primary : Color.secondary)
                    }
                }
            }
            if picked != nil {
                Button(T("Show every day")) { picked = nil }.buttonStyle(.borderless).frame(minHeight: Grid.touch)
            }
        }
    }
}
