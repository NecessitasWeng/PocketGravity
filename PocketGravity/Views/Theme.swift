import SwiftUI
import UIKit

enum PGTheme {
    // Calm, high-contrast workbench accents (Kettu-inspired matte obsidian aesthetic, iOS 15+)
    static let accentIndigo = Color(red: 0.357, green: 0.486, blue: 0.980)       // #5B7CFA
    static let accentCyan = Color(red: 0.133, green: 0.722, blue: 0.812)         // #22B8CF
    static let accentEmerald = Color(red: 0.063, green: 0.725, blue: 0.506)      // #10B981
    static let accentAmber = Color(red: 0.961, green: 0.620, blue: 0.043)        // #F59E0B
    static let accentTerracotta = Color(red: 0.918, green: 0.345, blue: 0.047)   // #EA580C
    static let accentRose = Color(red: 0.957, green: 0.247, blue: 0.369)         // #F43F5E

    static let brandGradient = LinearGradient(
        colors: [accentIndigo, accentCyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let warmAlertGradient = LinearGradient(
        colors: [accentAmber, accentTerracotta],
        startPoint: .leading,
        endPoint: .trailing
    )

    // Warm matte charcoal dark canvas & soft neutral light canvas
    static let canvasBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.055, green: 0.063, blue: 0.078, alpha: 1.0) // #0E1014
            : UIColor(red: 0.969, green: 0.973, blue: 0.980, alpha: 1.0) // #F7F8FA
    })

    static let cardBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.086, green: 0.094, blue: 0.118, alpha: 1.0) // #16181E
            : UIColor.white
    })

    static let elevatedSurface = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.129, blue: 0.161, alpha: 1.0) // #1E2129
            : UIColor(red: 0.941, green: 0.949, blue: 0.965, alpha: 1.0) // #F0F2F6
    })

    static let userBubbleBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.141, green: 0.157, blue: 0.204, alpha: 1.0) // #242834 matte slate
            : UIColor(red: 0.914, green: 0.933, blue: 0.988, alpha: 1.0) // #E9EEFC soft tint
    })

    static let userBubbleText = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.961, green: 0.969, blue: 0.980, alpha: 1.0)
            : UIColor(red: 0.082, green: 0.102, blue: 0.157, alpha: 1.0)
    })

    static let codeBackground = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.051, blue: 0.067, alpha: 1.0) // #0B0D11
            : UIColor(red: 0.090, green: 0.102, blue: 0.133, alpha: 1.0) // #171A22
    })

    static let subtleBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.085)
            : UIColor.black.withAlphaComponent(0.075)
    })

    static let diffAddBackground = accentEmerald.opacity(0.14)
    static let diffRemoveBackground = accentRose.opacity(0.14)
    static let diffHeaderBackground = accentIndigo.opacity(0.12)

    static let primaryText = Color(uiColor: .label)
    static let secondaryText = Color(uiColor: .secondaryLabel)
}

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
