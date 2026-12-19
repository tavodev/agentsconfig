import SwiftUI
import AppKit

/// Dual-mode WCAG AAA / APCA neutral color tokens derived from the approved
/// Stitch `DESIGN.md`: Neutral Paper Light Mode + True Neutral Graphite Dark Mode
/// (zero blue cast, zero pure-black halation, colorblind-safe semantic ramps).
struct CPTheme {
    let scheme: ColorScheme

    var isDark: Bool { scheme == .dark }

    // MARK: Surfaces (tonal stepping, zero blue cast in dark mode)

    /// Base window canvas (`#F6F7F8` Light / `#161618` Dark)
    var canvas: Color { isDark ? Color(hex: 0x161618) : Color(hex: 0xF6F7F8) }
    /// Sidebar & persistent top chrome (`#EFEFF1` Light / `#1C1C1F` Dark)
    var sidebar: Color { isDark ? Color(hex: 0x1C1C1F) : Color(hex: 0xEFEFF1) }
    /// Elevated cards & primary panels (`#FFFFFF` Light / `#222225` Dark)
    var card: Color { isDark ? Color(hex: 0x222225) : Color(hex: 0xFFFFFF) }
    /// Hover / active selection containers (`#E8EAEE` Light / `#2C2C30` Dark)
    var elevated: Color { isDark ? Color(hex: 0x2C2C30) : Color(hex: 0xE8EAEE) }
    /// Recessed code / JSON / TOML wells (`#F0F2F4` Light / `#111113` Dark)
    var codeWell: Color { isDark ? Color(hex: 0x111113) : Color(hex: 0xF0F2F4) }
    /// Hairline 1px borders (`#D8DCE2` Light / `#323236` Dark)
    var border: Color { isDark ? Color(hex: 0x323236) : Color(hex: 0xD8DCE2) }
    /// Subtle divider (`#E5E8EC` Light / `#28282C` Dark)
    var subtleBorder: Color { isDark ? Color(hex: 0x28282C) : Color(hex: 0xE5E8EC) }

    // MARK: Ink (≥ 14:1 primary, ≥ 6.5–7:1 secondary)

    /// Primary ink (`#111315` Light / `#EDEDEF` Dark)
    var inkPrimary: Color { isDark ? Color(hex: 0xEDEDEF) : Color(hex: 0x111315) }
    /// Secondary ink (`#4B5262` Light / `#A1A1AA` Dark)
    var inkSecondary: Color { isDark ? Color(hex: 0xA1A1AA) : Color(hex: 0x4B5262) }
    /// Muted metadata (`#656D76` Light / `#8E8E98` Dark)
    var inkMuted: Color { isDark ? Color(hex: 0x8E8E98) : Color(hex: 0x656D76) }

    // MARK: Semantic status ramps (calibrated per mode)

    var accent: Color { isDark ? Color(hex: 0x58A6FF) : Color(hex: 0x0969DA) }
    var accentFill: Color { isDark ? Color(hex: 0x1F6FEB) : Color(hex: 0x0969DA) }
    var accentContainer: Color { isDark ? Color(hex: 0x12253A) : Color(hex: 0xDDF4FF) }
    var accentBorder: Color { isDark ? Color(hex: 0x264D78) : Color(hex: 0xB6E3FF) }

    var success: Color { isDark ? Color(hex: 0x3FB950) : Color(hex: 0x116329) }
    var successContainer: Color { isDark ? Color(hex: 0x132A1C) : Color(hex: 0xDAFBE1) }
    var successBorder: Color { isDark ? Color(hex: 0x214D30) : Color(hex: 0xACEEBB) }

    var warning: Color { isDark ? Color(hex: 0xE3B341) : Color(hex: 0x9A6700) }
    var warningContainer: Color { isDark ? Color(hex: 0x2E2410) : Color(hex: 0xFFF8C5) }
    var warningBorder: Color { isDark ? Color(hex: 0x523F1A) : Color(hex: 0xF5E08E) }

    var error: Color { isDark ? Color(hex: 0xF85149) : Color(hex: 0xCF222E) }
    var errorContainer: Color { isDark ? Color(hex: 0x331719) : Color(hex: 0xFFEBE9) }
    var errorBorder: Color { isDark ? Color(hex: 0x5C2629) : Color(hex: 0xFFC1BA) }

    var purple: Color { isDark ? Color(hex: 0xBC8CFF) : Color(hex: 0x8250DF) }
    var purpleContainer: Color { isDark ? Color(hex: 0x251938) : Color(hex: 0xFBEFFF) }
    var purpleBorder: Color { isDark ? Color(hex: 0x452F66) : Color(hex: 0xE3C5FF) }

    func tone(_ tone: SemanticTone) -> (fg: Color, bg: Color, border: Color) {
        switch tone {
        case .neutral: (inkSecondary, elevated, border)
        case .accent:  (accent, accentContainer, accentBorder)
        case .success: (success, successContainer, successBorder)
        case .warning: (warning, warningContainer, warningBorder)
        case .error:   (error, errorContainer, errorBorder)
        case .purple:  (purple, purpleContainer, purpleBorder)
        }
    }
}

enum SemanticTone: Hashable {
    case neutral, accent, success, warning, error, purple
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Reusable Control Plane Primitives

struct StatusPill: View {
    let text: String
    var icon: String? = nil
    var tone: SemanticTone = .neutral
    var monospaced: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let t = CPTheme(scheme: scheme).tone(tone)
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: monospaced ? .monospaced : .default))
                .lineLimit(1)
        }
        .foregroundStyle(t.fg)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(t.bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(t.border, lineWidth: 1))
    }
}

struct StatusDot: View {
    let tone: SemanticTone
    var size: CGFloat = 7
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = CPTheme(scheme: scheme).tone(tone).fg
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

struct CPFilterPill: View {
    let title: String
    var count: Int? = nil
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .opacity(selected ? 0.9 : 0.75)
                }
            }
            .foregroundStyle(selected ? Color.white : theme.inkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? theme.accentFill : theme.card,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(selected ? theme.accentFill : theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct CPCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        content()
            .padding(padding)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1))
    }
}

struct CPSectionHeader: View {
    let title: String
    var trailing: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.inkPrimary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.inkMuted)
            }
        }
    }
}
