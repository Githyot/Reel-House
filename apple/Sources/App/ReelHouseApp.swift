import SwiftUI

@main
struct ReelHouseApp: App {
    init() {
        Core.shared.start()
        Notifier.shared.start()
        KeyboardDone.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// Testing aids, read once at launch (the simulator test sets them).
enum TestEnv {
    static let env = ProcessInfo.processInfo.environment
    /// draw the layout grid over the app (pictures for HP)
    static let grid = env["REELHOUSE_GRID"] == "1"
    /// start on this tab (discover, library, more, search)
    static let tab = env["REELHOUSE_TAB"] ?? ""
}
