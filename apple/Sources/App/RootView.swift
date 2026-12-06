import SwiftUI

enum AppTab: Hashable { case discover, library, updates, history, more, search }

/// The app's frame: Apple's own tab bar (Liquid Glass on iOS 26), the player over everything while it plays, the
/// toasts, and the layout grid when asked for.
struct RootView: View {
    @State private var tab: AppTab = {
        switch TestEnv.tab {
        case "library": return .library
        case "more": return .more
        case "search": return .search
        default: return .discover
        }
    }()
    private var core: Core { Core.shared }

    var body: some View {
        TabView(selection: $tab) {
            Tab(core.mode == "study" ? T("Decks") : core.mode == "images" || core.mode == "text" ? T("Explore") : T("Discover"), systemImage: core.mode == "study" ? "rectangle.stack.fill" : core.mode == "images" || core.mode == "text" ? "safari.fill" : "play.house.fill", value: AppTab.discover) {
                switch core.mode {
                case "images": MangaExploreScreen()
                case "text": MangaExploreScreen(shelf: .novel).id("text-explore")
                case "study": StudyDecksScreen()
                default: DiscoverScreen()
                }
            }
            Tab(core.mode == "study" ? T("Learn") : T("Library"), systemImage: core.mode == "study" ? "graduationcap.fill" : "books.vertical.fill", value: AppTab.library) {
                switch core.mode {
                case "images": MangaLibraryScreen()
                case "text": MangaLibraryScreen(shelf: .novel).id("text-library")
                case "study": LearnScreen()
                default: LibraryScreen()
                }
            }
            // Images and Text (HP 2026-12-06, as other readers): Updates and History are tabs; their search is
            // Explore's, which asks every source (five tabs is what the bar holds without a "More" overflow)
            if core.mode == "images" || core.mode == "text" {
                Tab(T("Updates"), systemImage: "bell.badge.fill", value: AppTab.updates) {
                    if core.mode == "text" { MangaUpdatesTab(shelf: .novel).id("text-updates") } else { MangaUpdatesTab() }
                }
                Tab(T("History"), systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                    if core.mode == "text" { MangaHistoryTab(shelf: .novel).id("text-history") } else { MangaHistoryTab() }
                }
            }
            Tab(T("More"), systemImage: "ellipsis.circle.fill", value: AppTab.more) {
                MoreScreen()
            }
            if core.mode != "images" && core.mode != "text" {
                Tab(value: AppTab.search, role: .search) {
                    SearchScreen()
                }
            }
        }
        .modifier(MinimizingTabBar())
        // Preferences > Appearance: light / dark and the accent colour, as in the Qt app
        .preferredColorScheme(core.g["color_scheme"].str == "light" ? .light : core.g["color_scheme"].str == "dark" ? .dark : nil)
        .tint(Color(hex: core.g["accent"].str))
        // a mode chosen in More: straight to its first page
        .onChange(of: core.homeTick) { _, _ in withAnimation { tab = .discover } }
        .fullScreenCover(isPresented: Binding(
            get: { core.player["active"].bool },
            set: { if !$0 { core.cmd(["cmd": "close_player"]) } }
        )) {
            PlayerScreen()
        }
        .fullScreenCover(isPresented: Binding(
            get: { core.mangaReaderOpen },
            set: { if !$0 { core.cmd(["cmd": "manga_close_reader"]) } }
        )) {
            MangaReaderScreen()
        }
        .fullScreenCover(isPresented: Binding(
            get: { core.novelReaderOpen },
            set: { if !$0 { core.cmd(["cmd": "novel_close_reader"]) } }
        )) {
            NovelReaderScreen()
        }
        .fullScreenCover(isPresented: Binding(
            get: { !core.study["session"].isNull },
            set: { if !$0 { core.cmd(["cmd": "study_close"]) } }
        )) {
            StudyReviewScreen()
        }
        .fullScreenCover(isPresented: Binding(
            get: { !core.learn["session"].isNull },
            set: { if !$0 { core.cmd(["cmd": "learn_quit"]) } }
        )) {
            LessonScreen()
        }
        .overlay(alignment: .bottom) { ToastView() }
        .overlay(alignment: .bottom) { OfflinePill() }
        .overlay(alignment: .top) { AraraBanner() }
        .overlay { if TestEnv.grid { GridOverlay() } }
    }
}

/// iOS 26: the tab bar shrinks while a page scrolls down, as in Apple's own apps.
struct MinimizingTabBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}

/// No internet, or the offline mode chosen in Preferences (same as Qt's OfflinePill): a small pill above
/// the tab bar. Downloaded chapters, novels and videos still open. Tapped: turns the chosen offline mode off.
struct OfflinePill: View {
    private var core: Core { Core.shared }

    var body: some View {
        let net = core.net
        if !net["online"].isNull && !net["online"].bool {
            let forced = net["forced"].bool
            Button {
                if forced { core.cmd(["cmd": "offline_mode", "on": false]) { _ in Core.shared.refresh(["prefs", "net"]) } }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash").foregroundStyle(forced ? Color.secondary : Color.orange)
                    Text(forced ? T("Offline mode") : T("No connection")).font(.footnote.weight(.semibold))
                    Text(T("showing what is downloaded")).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: Grid.touch)
                .glassCapsule()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Grid.margin)
            .padding(.bottom, 60)
            .accessibilityIdentifier("offline-pill")
        }
    }
}

/// The core's short messages ("Added to the library"...), above the tab bar for three seconds.
struct ToastView: View {
    @State private var shown: String?
    private var core: Core { Core.shared }

    var body: some View {
        Group {
            if let shown {
                Text(shown)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .glassCapsule()
                    .padding(.horizontal, Grid.margin)
                    .padding(.bottom, 116)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: shown)
        .onChange(of: core.toast) { _, t in
            guard let t else { return }
            shown = friendly(t)
            core.toast = nil
            Task {
                try? await Task.sleep(for: .seconds(3))
                if shown == t { shown = nil }
            }
        }
    }
}

extension View {
    /// Apple's Liquid Glass on iOS 26, the thin material before it.
    @ViewBuilder func glassCapsule(interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if interactive { self.glassEffect(.regular.interactive(), in: Capsule()) } else { self.glassEffect(.regular, in: Capsule()) }
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder func glassRect(_ radius: CGFloat, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if interactive { self.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: radius, style: .continuous)) } else { self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous)) }
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder func glassCircle(interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            if interactive { self.glassEffect(.regular.interactive(), in: Circle()) } else { self.glassEffect(.regular, in: Circle()) }
        } else {
            self.background(.ultraThinMaterial, in: Circle())
        }
    }
}


extension Color {
    /// "#RRGGBB" (or "RRGGBB"); nil (the app's own accent) when empty or not a colour
    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        let rgb = h.count == 8 ? v & 0xFFFFFF : v
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

extension View {
    /// A sheet that stays see-through glass at every height (HP, 2026-12-06: iOS turns a sheet pulled to full
    /// height white and opaque). Lists and forms inside drop their own solid background so the glass shows.
    func glassSheet(_ detents: Set<PresentationDetent>) -> some View {
        self
            .scrollContentBackground(.hidden)
            .presentationDetents(detents)
            .presentationBackground(.ultraThinMaterial)
    }
}
