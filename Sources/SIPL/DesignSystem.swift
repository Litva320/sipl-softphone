import AppKit
import SwiftUI

/// One typography source for the whole app.
///
/// SIPL uses Apple's SF Pro system typography throughout the interface. The
/// system API is intentional here: SF Pro Display is a protected system font
/// family and should not be requested by a private font name, otherwise AppKit
/// can silently fall back to an unrelated font. Every app font is one point
/// larger than the old size.
enum SIPLFont {
    static let sizeIncrease: CGFloat = 1

    static func system(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design _: Font.Design = .default
    ) -> Font {
        Font.system(size: size + sizeIncrease, weight: weight, design: .default)
    }

    static func custom(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        Font.system(size: size + sizeIncrease, weight: weight, design: .default)
    }

    static func nsFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: size + sizeIncrease, weight: weight)
    }
}

enum SIPLTheme: String, CaseIterable, Identifiable {
    case system = "Как в системе"
    case light = "Светлая"
    case dark = "Тёмная"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum SIPLPalette {
    static let accent = Color(red: 0.69, green: 0.94, blue: 0.16)
    static let accentDeep = Color(red: 0.40, green: 0.59, blue: 0.04)
    static let success = Color(red: 0.56, green: 1.0, blue: 0.04)
    static let teal = Color(red: 0.0, green: 1.0, blue: 0.82)
    static let orange = Color(red: 1.0, green: 0.45, blue: 0.01)
    static let historyMissed = Color(red: 0.90, green: 0.04, blue: 0.12)
    static let danger = Color(red: 1.0, green: 0.30, blue: 0.34)
    static let dangerDeep = Color(red: 0.68, green: 0.13, blue: 0.17)
    static let warning = Color(red: 1.0, green: 0.68, blue: 0.20)
    static let ink = Color(red: 0.055, green: 0.06, blue: 0.065)
    static let warmLight = Color(red: 0.965, green: 0.956, blue: 0.925)
    static let darkBackground = Color(red: 0.032, green: 0.035, blue: 0.038)
    static let darkSurface = Color(red: 0.070, green: 0.075, blue: 0.078)
    static let darkElevated = Color(red: 0.105, green: 0.112, blue: 0.118)
}

struct CallHistoryDirectionIcon: View {
    let call: CallRecord

    private var isUnsuccessful: Bool {
        [.missed, .noAnswer, .rejected, .cancelled, .failed].contains(call.result)
    }

    private var color: Color {
        if call.direction == .incoming {
            return isUnsuccessful ? SIPLPalette.historyMissed : SIPLPalette.success
        }
        return isUnsuccessful ? SIPLPalette.orange : SIPLPalette.teal
    }

    private var symbol: String {
        call.direction == .incoming ? "arrow.turn.down.left" : "arrow.turn.up.right"
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: symbol)
                .font(SIPLFont.system(size: 16, weight: .black))
                .foregroundStyle(color)
            if call.direction == .incoming, isUnsuccessful {
                Image(systemName: "xmark.circle.fill")
                    .font(SIPLFont.system(size: 9, weight: .black))
                    .foregroundStyle(SIPLPalette.historyMissed)
                    .background(SIPLPalette.ink, in: Circle())
                    .offset(x: 4, y: -5)
            }
        }
        .frame(width: 20, height: 22)
        .accessibilityHidden(true)
    }
}

struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            scheme == .dark ? SIPLPalette.darkBackground : SIPLPalette.warmLight
            LinearGradient(
                colors: [SIPLPalette.accent.opacity(scheme == .dark ? 0.11 : 0.09), .clear],
                startPoint: .topTrailing,
                endPoint: .center
            )
            if scheme == .dark {
                LinearGradient(
                    colors: [Color.white.opacity(0.035), .clear],
                    startPoint: .topLeading,
                    endPoint: .center
                )
            }
        }
        .ignoresSafeArea()
    }
}

struct SurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = 24
    var elevated = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(scheme == .dark ? SIPLPalette.darkSurface : Color.white.opacity(0.84))
                    .shadow(color: Color.black.opacity(elevated ? (scheme == .dark ? 0.28 : 0.09) : 0), radius: 24, y: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07), lineWidth: 1)
            )
    }
}

extension View {
    func siplSurface(radius: CGFloat = 24, elevated: Bool = false) -> some View {
        modifier(SurfaceModifier(radius: radius, elevated: elevated))
    }
}

struct CapsuleButtonStyle: ButtonStyle {
    var color: Color
    var foreground: Color = SIPLPalette.ink

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SIPLFont.system(size: 14, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 18)
            .frame(height: 44)
            .background(
                Capsule().fill(color.opacity(configuration.isPressed ? 0.72 : 1))
            )
            .siplButtonFeedback(isPressed: configuration.isPressed)
    }
}

struct IconButtonStyle: ButtonStyle {
    var tint: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SIPLFont.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 40, height: 40)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.13 : 0.07)))
            .siplButtonFeedback(isPressed: configuration.isPressed)
    }
}

struct SIPLHoverButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .siplButtonFeedback(isPressed: configuration.isPressed)
    }
}

private struct SIPLButtonFeedback: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    let isPressed: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.10 : 0.07) : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.16 : 0.12) : 0), lineWidth: 1)
            )
            .brightness(isHovered ? (colorScheme == .dark ? 0.055 : -0.035) : 0)
            .opacity(isPressed ? 0.80 : 1)
            .scaleEffect(isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.10), value: isHovered)
            .animation(.easeOut(duration: 0.07), value: isPressed)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func siplButtonFeedback(isPressed: Bool) -> some View {
        modifier(SIPLButtonFeedback(isPressed: isPressed))
    }
}

/// Метка линии из номера АТС («Sales-380…» → «SALES»). Только показ.
struct PhoneLineLabel: View {
    let phone: String
    var color: Color = SIPLPalette.accent

    var body: some View {
        if let label = phoneLabel(phone) {
            Text(label.uppercased())
                .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(color.opacity(0.6), lineWidth: 1))
        }
    }
}
