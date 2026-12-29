import SwiftUI
import UIKit

/// Kettu-inspired neutral + semantic design token system (100% iOS 15.0+ native).
/// Philosophy: neutral paper / warm charcoal surfaces; color only carries semantic meaning
/// (fox-orange = working/waiting, control-blue = actions/links, violet = Auto, green/red = diff & status).
enum PGTheme {
    // MARK: - Dynamic Color Builder

    private static func dynamic(light: UInt32, lightAlpha: CGFloat = 1.0, dark: UInt32, darkAlpha: CGFloat = 1.0) -> Color {
        Color(uiColor: UIColor { trait in
            let hex = trait.userInterfaceStyle == .dark ? dark : light
            let alpha = trait.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        })
    }

    // MARK: - Neutral Grounds

    /// Main canvas (`#FFFFFF` light / `#141416` dark) — zero blue-navy tint.
    static let canvasBackground = dynamic(light: 0xFFFFFF, dark: 0x141416)
    /// Desk backdrop behind grouped cards (`#F6F6F7` light / `#0E0E10` dark).
    static let deskBackground = dynamic(light: 0xF6F6F7, dark: 0x0E0E10)
    /// Primary elevated card surface (`#FFFFFF` light / `#212124` dark).
    static let cardBackground = dynamic(light: 0xFFFFFF, dark: 0x212124)
    /// Sunk surface for chips, pills, and secondary buttons (`#F4F4F5` light / `#2A2A2D` dark).
    static let elevatedSurface = dynamic(light: 0xF4F4F5, dark: 0x2A2A2D)
    /// Lifted control surface on top of subtle ground (`#FFFFFF` light / `#333336` dark).
    static let raisedSurface = dynamic(light: 0xFFFFFF, dark: 0x333336)
    /// Outer composer tray (`#F4F4F4` light / `#1D1D20` dark).
    static let composerTray = dynamic(light: 0xF4F4F4, dark: 0x1D1D20)
    /// Inner composer input card (`#FFFFFF` light / `#1B1B1E` dark).
    static let composerCard = dynamic(light: 0xFFFFFF, dark: 0x1B1B1E)
    /// User message bubble fill (subtle neutral translucent ink).
    static let userBubbleBackground = dynamic(light: 0x000000, lightAlpha: 0.045, dark: 0xFFFFFF, darkAlpha: 0.07)
    static let userBubbleText = dynamic(light: 0x1F1F1F, dark: 0xECECEE)
    /// Sunken code / diff container (`#F5F5F7` light / `#1B1B1F` dark).
    static let codeBackground = dynamic(light: 0xF5F5F7, dark: 0x1B1B1F)
    static let codeHeaderBackground = dynamic(light: 0x000000, lightAlpha: 0.035, dark: 0xFFFFFF, darkAlpha: 0.045)
    static let codeText = dynamic(light: 0x1F1F1F, dark: 0xE6E8EC)

    // MARK: - Inks & Hairline Borders

    static let primaryText = dynamic(light: 0x1F1F1F, dark: 0xE9E9EA)
    static let proseText = dynamic(light: 0x000000, lightAlpha: 0.82, dark: 0xFFFFFF, darkAlpha: 0.86)
    static let secondaryText = dynamic(light: 0x5C5C5C, dark: 0xABABAD)
    static let tertiaryText = dynamic(light: 0x6E6E6E, dark: 0x98989B)
    static let faintText = dynamic(light: 0x9A9A9A, dark: 0x77777A)

    static let subtleBorder = dynamic(light: 0x000000, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.085)
    static let hairlineBorder = dynamic(light: 0x000000, lightAlpha: 0.11, dark: 0xFFFFFF, darkAlpha: 0.13)
    static let strongBorder = dynamic(light: 0x000000, lightAlpha: 0.18, dark: 0xFFFFFF, darkAlpha: 0.20)
    static let selectedFill = dynamic(light: 0x000000, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.11)

    // MARK: - Monochrome High-Contrast Controls (Send / Stop / Active Filter Pill)

    static let inkFill = dynamic(light: 0x1B1C1F, dark: 0xECECEE)
    static let onInkFill = dynamic(light: 0xFFFFFF, dark: 0x141416)

    // MARK: - Semantic Accents

    /// Control blue — primary interactive actions, links, rings, charts.
    static let controlBlue = dynamic(light: 0x0060E2, dark: 0x5B9AFF)
    /// Soft translucent slate-blue primary action button background & text (Kettu approval button).
    static let primaryButtonBg = dynamic(light: 0x0060E2, lightAlpha: 0.11, dark: 0x5B9AFF, darkAlpha: 0.22)
    static let primaryButtonInk = dynamic(light: 0x0A59CC, dark: 0xA3C6FF)

    /// Fox orange — agent working, waiting for you, Needs-You ring, inline code tint.
    static let foxOrange = Color(red: 0.949, green: 0.345, blue: 0.106) // #F2581B
    static let attentionText = dynamic(light: 0xC2410C, dark: 0xFB8A55)
    static let attentionDot = dynamic(light: 0xFA5615, dark: 0xFA6E28)
    static let attentionTint = dynamic(light: 0xFFF4EE, dark: 0x2E211B)
    static let attentionRing = dynamic(light: 0xFA5615, lightAlpha: 0.32, dark: 0xFA6E28, darkAlpha: 0.38)

    /// Auto mode violet.
    static let accentViolet = dynamic(light: 0x7A5CC0, dark: 0xA78DF0)
    static let violetTint = dynamic(light: 0xF2EEFA, dark: 0x29243A)

    /// Done / Online / Diff Added.
    static let accentEmerald = dynamic(light: 0x1A7F4B, dark: 0x5CC08E)
    static let onlineGreen = dynamic(light: 0x2FB26A, dark: 0x2FB26A)
    static let successTint = dynamic(light: 0xEAF1ED, dark: 0x1C2B25)

    /// Warnings & 70% limit.
    static let accentAmber = dynamic(light: 0x936600, dark: 0xD9B463)
    static let limitWarn = dynamic(light: 0xE5A000, dark: 0xD4A017)
    static let warningTint = dynamic(light: 0xF9F4E6, dark: 0x2D281C)

    /// Failures & Diff Removed.
    static let accentRose = dynamic(light: 0xAC3B2D, dark: 0xEA8A7D)
    static let dangerStrong = dynamic(light: 0xDC3F3A, dark: 0xE5605A)
    static let dangerTint = dynamic(light: 0xFAF3F2, dark: 0x2D2022)

    /// Folder & Thread Rail.
    static let folderBlue = dynamic(light: 0x47A5F5, dark: 0x4AA3F0)
    static let threadRail = dynamic(light: 0x7FAFEF, dark: 0x3F6FB8)

    /// Diff line tints.
    static let diffAddBackground = dynamic(light: 0x1A7F4B, lightAlpha: 0.10, dark: 0x3FB978, darkAlpha: 0.14)
    static let diffRemoveBackground = dynamic(light: 0xCF222E, lightAlpha: 0.08, dark: 0xF85149, darkAlpha: 0.12)
    static let diffHeaderBackground = dynamic(light: 0x000000, lightAlpha: 0.04, dark: 0xFFFFFF, darkAlpha: 0.05)

    // MARK: - Preserved Compatibility Aliases

    static let accentIndigo = controlBlue
    static let accentCyan = controlBlue
    static let accentTerracotta = foxOrange

    static let brandGradient = LinearGradient(
        colors: [controlBlue, folderBlue],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let warmAlertGradient = LinearGradient(
        colors: [attentionDot, foxOrange],
        startPoint: .leading,
        endPoint: .trailing
    )

    /// Tasteful muted squircle tints for Agent / Workspace icons (matching Kettu's Bots & Projects palette).
    static let presetPalette: [Color] = [
        dynamic(light: 0xD45E16, dark: 0xF5904C), // warm fox
        dynamic(light: 0x246FD1, dark: 0x68A6F8), // cobalt
        dynamic(light: 0x2A854E, dark: 0x5CC185), // sage
        dynamic(light: 0x7A56C4, dark: 0xA98BE8), // plum
        dynamic(light: 0xC44474, dark: 0xEB7CA4), // berry
        dynamic(light: 0xB07908, dark: 0xE6B84C), // ochre
        dynamic(light: 0x626D7C, dark: 0x9AA4B2)  // slate
    ]

    static func presetColor(for index: Int) -> Color {
        presetPalette[abs(index) % presetPalette.count]
    }
}

// MARK: - Shared Kettu Chrome Components (iOS 15 Safe)

/// Floating frosted circular button used in Kettu's top navigation bars and detached compose action.
struct KettuCircleIcon: View {
    let systemName: String
    var size: CGFloat = 36
    var iconSize: CGFloat = 15
    var foreground: Color = PGTheme.primaryText
    var badgeCount: Int = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(foreground)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(PGTheme.cardBackground.opacity(0.75))
                )
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle()
                        .stroke(PGTheme.hairlineBorder, lineWidth: 0.6)
                )

            if badgeCount > 0 {
                Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(PGTheme.attentionDot)
                    .clipShape(Capsule())
                    .offset(x: 4, y: -4)
            }
        }
    }
}

/// Concise Kettu-style relative timestamp ("刚刚", "3m", "2h", "昨天", "12/28").
enum KettuRelativeTime {
    static func string(from date: Date) -> String {
        let delta = max(0, Int(Date().timeIntervalSince(date)))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60)m" }
        if delta < 86_400 { return "\(delta / 3600)h" }
        if delta < 172_800 { return "昨天" }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd"
        return fmt.string(from: date)
    }

    static func greeting() -> String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 6 { return "夜深了" }
        if hour < 12 { return "上午好" }
        if hour < 18 { return "下午好" }
        return "晚上好"
    }
}

/// Tiny circular context/usage ring gauge (pure SwiftUI iOS 15 safe).
struct KettuRingGauge: View {
    let percent: Int
    var size: CGFloat = 15
    var lineWidth: CGFloat = 2.2

    private var clamped: Double {
        min(1.0, max(0.0, Double(percent) / 100.0))
    }

    private var strokeColor: Color {
        if percent >= 90 { return PGTheme.dangerStrong }
        if percent >= 70 { return PGTheme.limitWarn }
        return PGTheme.controlBlue
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(PGTheme.hairlineBorder, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(strokeColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
