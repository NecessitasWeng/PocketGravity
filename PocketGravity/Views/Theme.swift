import SwiftUI
import UIKit

enum PGTheme {
    static let accentIndigo = Color(red: 0.388, green: 0.400, blue: 0.945)
    static let accentCyan = Color(red: 0.024, green: 0.714, blue: 0.831)
    static let accentEmerald = Color(red: 0.063, green: 0.725, blue: 0.506)
    static let accentAmber = Color(red: 0.961, green: 0.620, blue: 0.043)
    static let accentRose = Color(red: 0.957, green: 0.247, blue: 0.369)

    static let brandGradient = LinearGradient(
        colors: [accentIndigo, accentCyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let canvasBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.055, blue: 0.082, alpha: 1.0)
            : UIColor(red: 0.965, green: 0.972, blue: 0.985, alpha: 1.0)
    })

    static let cardBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.078, green: 0.098, blue: 0.145, alpha: 1.0)
            : UIColor.white
    })

    static let elevatedSurface = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.114, green: 0.141, blue: 0.204, alpha: 1.0)
            : UIColor(red: 0.933, green: 0.945, blue: 0.969, alpha: 1.0)
    })

    static let codeBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.035, green: 0.047, blue: 0.075, alpha: 1.0)
            : UIColor(red: 0.110, green: 0.125, blue: 0.165, alpha: 1.0)
    })

    static let subtleBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.09)
            : UIColor.black.withAlphaComponent(0.08)
    })

    static let primaryText = Color(uiColor: .label)
    static let secondaryText = Color(uiColor: .secondaryLabel)
}

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
