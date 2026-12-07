import UIKit

/// The night filter (Qt's general.night_filter, Preferences > Appearance): a warm colour over the whole app, readers
/// and player included, in a window of its own that takes no touches.
@MainActor
enum NightFilter {
    private static var window: UIWindow?

    static func apply(_ value: Int) {
        let v = max(0, min(100, value))
        if v == 0 { window?.isHidden = true; return }
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let w = PassThroughWindow(windowScene: scene)
            w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
            w.isUserInteractionEnabled = false
            w.accessibilityElementsHidden = true
            let vc = UIViewController()
            vc.view.isUserInteractionEnabled = false
            w.rootViewController = vc
            window = w
        }
        window?.rootViewController?.view.backgroundColor = UIColor(red: 1, green: 0.55, blue: 0.08, alpha: CGFloat(v) / 100 * 0.4)
        window?.isHidden = false
    }

    private final class PassThroughWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }
}
