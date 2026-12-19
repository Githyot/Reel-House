import SwiftUI
import UIKit

/// The turns the app allows (HP 2026-12-06: "a auto rotação não funciona"): every screen follows the phone, upside
/// down left out as Apple's apps do on iPhone. The player asks for landscape when it opens and the phone can still be
/// turned by hand.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// the turns allowed right now when a screen holds them (the player: landscape only, HP 2026-12-18: "ninguém vê
    /// vídeo no vertical"); nil = every screen follows the phone
    nonisolated(unsafe) static var lock: UIInterfaceOrientationMask?
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let l = AppDelegate.lock { return l }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
}

@main
struct ReelHouseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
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
    /// the player's controls stay on screen (the player test taps them without racing their 3 s hiding)
    static let keepControls = env["REELHOUSE_KEEP_CONTROLS"] == "1"
}
