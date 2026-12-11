import UIKit

/// Клавиатура прячется от нажатия в любое место мимо неё и мимо полей ввода.
/// Само нажатие при этом срабатывает как обычно (кнопка нажмётся).
@MainActor
final class KeyboardDismisser: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardDismisser()
    private weak var window: UIWindow?

    func install() {
        guard window == nil,
              let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first
        else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        w.addGestureRecognizer(tap)
        window = w
    }

    @objc private func tapped() { window?.endEditing(true) }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let x = v {
            if x is UITextField || x is UITextView { return false }   // нажали в поле — клавиатуру не трогаем
            if String(describing: type(of: x)).contains("EditMenu") { return false }   // меню «Вставить / Копировать»
            v = x.superview
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
