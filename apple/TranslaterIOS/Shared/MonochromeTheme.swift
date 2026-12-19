import SwiftUI
import UIKit

/// Natural monochrome palette shared by the app and the Share Extension.
///
/// Light: obsidian accent (#18181B) with white text. Dark: chalk accent (#F4F4F5) with obsidian
/// text (#111113), so a prominent fill never carries white-on-white in Dark Mode.
extension Color {
    /// Text and glyphs drawn on top of an accent fill.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x13 / 255, alpha: 1)
            : .white
    })

    /// Top stop of the subtle accent gradient (graphite in light mode, pure white in dark mode).
    static let accentSheenTop = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .white
            : UIColor(red: 0x3F / 255, green: 0x3F / 255, blue: 0x46 / 255, alpha: 1)
    })

    /// Bottom stop of the subtle accent gradient (deep obsidian / soft zinc).
    static let accentSheenBottom = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xE4 / 255, green: 0xE4 / 255, blue: 0xE7 / 255, alpha: 1)
            : UIColor(red: 0x09 / 255, green: 0x09 / 255, blue: 0x0B / 255, alpha: 1)
    })

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [.accentSheenTop, .accentColor, .accentSheenBottom], startPoint: .top, endPoint: .bottom)
    }
}

/// Prominent call-to-action: monochrome gradient fill with adaptive, high-contrast label.
/// Use instead of `.borderedProminent`, whose label colour does not follow a light accent.
struct MonochromeProminentButtonStyle: ButtonStyle {
    enum Shape {
        case capsule
        case rounded(CGFloat)
    }

    var shape: Shape = .rounded(12)

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let fill = resolvedShape
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(Color.onAccent)
            .tint(Color.onAccent) // ProgressView inside the label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(Color.accentGradient, in: fill)
            .overlay(fill.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(fill)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }

    private var resolvedShape: AnyShape {
        switch shape {
        case .capsule: AnyShape(Capsule())
        case .rounded(let radius): AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: 12
        case .large, .extraLarge: 20
        default: 16
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: 6
        case .large, .extraLarge: 12
        default: 8
        }
    }
}

extension ButtonStyle where Self == MonochromeProminentButtonStyle {
    static var monochromeProminent: MonochromeProminentButtonStyle { MonochromeProminentButtonStyle() }

    static func monochromeProminent(_ shape: MonochromeProminentButtonStyle.Shape) -> MonochromeProminentButtonStyle {
        MonochromeProminentButtonStyle(shape: shape)
    }
}
