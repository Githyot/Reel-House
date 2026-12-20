import UIKit

/// Every text box of the app gets a way to put the keyboard away (HP, 2026-12-06): an "OK" bar above the
/// keyboard, a tap outside the box, and a drag on any scrolling page. Done in UIKit once for the whole app,
/// so SwiftUI fields, multi-line boxes (UITextView) and fields inside sheets all get it.
/// HP 2026-12-20 (photo of the Search tab): the bar with OK sat between the floating search bar and the keyboard,
/// pushing the search bar up over the posters, and its OK only closed the keyboard without searching. Search boxes
/// get no extra bar now: the keyboard's own blue key reads "OK" and searches (then the keyboard goes). In the other
/// boxes OK does what the keyboard's return does (sends the box, as its onSubmit) and then closes the keyboard.
@MainActor
enum KeyboardDone {
    private static var started = false
    /// the box being typed in, for OK to send it
    private static weak var editing: UIView?

    static func start() {
        guard !started else { return }
        started = true
        // drag a list or page down: the keyboard follows the finger away
        UIScrollView.appearance().keyboardDismissMode = .interactive
        let nc = NotificationCenter.default
        nc.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { attach(n.object as? UITextField) }
        }
        nc.addObserver(forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { attach(n.object as? UITextView) }
        }
        nc.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { addTapCatcher() }
        }
        // HP 2026-12-06 "nenhum botão funciona": a tap recognizer left on the window after the first keyboard took
        // the taps of SwiftUI's buttons for good. It lives only while the keyboard is up now.
        nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { removeTapCatcher() }
        }
    }

    /// The bar with OK on the right, above the keyboard.
    private static func bar() -> UIToolbar {
        let t = UIToolbar(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44))
        let ok = UIBarButtonItem(title: T("OK"), style: .done, target: Closer.shared, action: #selector(Closer.ok))
        ok.accessibilityIdentifier = "keyboard-ok"
        t.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), ok]
        t.sizeToFit()
        return t
    }

    private static func attach(_ v: (UIView & UITextInput)?) {
        guard let v else { return }
        editing = v
        if let s = v as? UISearchTextField {
            // the keyboard's own key is the OK of a search box: "OK" in Portuguese (Done in English), and it searches
            s.returnKeyType = .done
            s.enablesReturnKeyAutomatically = true
            // no autocorrect bubble ("Gin tama") over the search bar: names of shows are not dictionary words
            s.autocorrectionType = .no
            s.spellCheckingType = .no
            s.inlinePredictionType = .no
            s.inputAccessoryView = nil
            s.reloadInputViews()
            return
        }
        if let f = v as? UITextField, f.inputAccessoryView == nil { f.inputAccessoryView = bar(); f.reloadInputViews() }
        if let t = v as? UITextView, t.isEditable, t.inputAccessoryView == nil { t.inputAccessoryView = bar(); t.reloadInputViews() }
    }

    /// A tap anywhere outside a text box closes the keyboard; the tap still reaches what was tapped.
    private static func addTapCatcher() {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows where !(w.gestureRecognizers ?? []).contains(where: { $0.name == "keyboard-tap" }) {
                let tap = UITapGestureRecognizer(target: Closer.shared, action: #selector(Closer.tapped(_:)))
                tap.name = "keyboard-tap"
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = Closer.shared
                w.addGestureRecognizer(tap)
            }
        }
    }

    private static func removeTapCatcher() {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows {
                for g in w.gestureRecognizers ?? [] where g.name == "keyboard-tap" { w.removeGestureRecognizer(g) }
            }
        }
    }

    @MainActor
    final class Closer: NSObject, UIGestureRecognizerDelegate {
        static let shared = Closer()
        /// OK above the keyboard: the box is sent as by the keyboard's return key, then the keyboard goes
        @objc func ok() {
            if let f = KeyboardDone.editing as? UITextField, f.isFirstResponder {
                _ = f.delegate?.textFieldShouldReturn?(f)
            }
            close()
        }
        @objc func close() {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        // the keyboard goes away a moment after the tap: closing it at once moves the page (the safe area grows) while
        // the finger is still on a button, and the button (or an alert's Create) then drops the tap
        @objc func tapped(_ g: UITapGestureRecognizer) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.close() } }
        }
        // a tap inside a text box (to move the cursor) keeps the keyboard
        nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            MainActor.assumeIsolated {
                var v = touch.view
                while let x = v {
                    if x is UITextField || x is UITextView { return false }
                    // an alert's own buttons close it, and its keyboard with it
                    if NSStringFromClass(type(of: x)).contains("Alert") { return false }
                    v = x.superview
                }
                return true
            }
        }
        nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
