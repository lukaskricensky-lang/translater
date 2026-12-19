#if os(macOS)
import AppKit
import SwiftUI
import TranslaterCore

/// Calm monochrome palette: obsidian on alabaster in Light mode, chalk on obsidian in Dark mode.
/// Colour is reserved for semantic status (success / warning / danger).
enum Brand {
    /// Primary accent: Obsidian #18181B (light) / Alabaster #F4F4F5 (dark).
    static let accent = adaptive(light: 0x18181B, dark: 0xF4F4F5)
    /// Stronger accent for emphasis: #09090B (light) / #FFFFFF (dark).
    static let accentStrong = adaptive(light: 0x09090B, dark: 0xFFFFFF)
    /// Foreground on an accent fill: white (light) / deep obsidian #111113 (dark).
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x111113)
    /// Soft accent tint surfaces.
    static let tint = adaptive(light: 0x18181B, lightAlpha: 0.07, dark: 0xF4F4F5, darkAlpha: 0.11)
    static let tintStrong = adaptive(light: 0x18181B, lightAlpha: 0.13, dark: 0xF4F4F5, darkAlpha: 0.19)
    /// Hairline borders.
    static let hairline = adaptive(light: 0x18181B, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.10)

    /// Semantic status colours, muted so they sit quietly on the monochrome board.
    static let success = adaptive(light: 0x3F7D5C, dark: 0x8FC4A4)
    static let warning = adaptive(light: 0xA86A12, dark: 0xE0B060)
    static let danger = adaptive(light: 0xC2413B, dark: 0xF08A84)

    private static let sheenTop = adaptive(light: 0xFFFFFF, dark: 0x27272A)
    private static let sheenBottom = adaptive(light: 0xF4F4F5, dark: 0x18181B)
    private static let buttonTop = adaptive(light: 0x27272A, dark: 0xFFFFFF)
    private static let buttonBottom = adaptive(light: 0x111113, dark: 0xE4E4E7)

    /// Frosted monochrome sheen for hero surfaces (alabaster → stone / graphite → obsidian).
    static let subtleGradient = LinearGradient(
        colors: [sheenTop, sheenBottom],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Prominent CTA fill: #27272A → #111113 (light) / #FFFFFF → #E4E4E7 (dark).
    static let buttonGradient = LinearGradient(
        colors: [buttonTop, buttonBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    static func adaptive(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            return isDark ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
        })
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// Small uppercase section label ("WORD FOR WORD", "IN THIS CONTEXT").
struct SectionLabel: View {
    let title: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            }
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
        }
        .foregroundStyle(.secondary)
    }
}

struct Pill: View {
    let text: String
    var symbol: String?
    var tint: Color = .secondary
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(filled ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
        .background(
            Capsule().fill(filled ? tint.opacity(0.14) : Color.primary.opacity(0.06))
        )
        .overlay(Capsule().strokeBorder(Color.primary.opacity(filled ? 0 : 0.06), lineWidth: 0.5))
    }
}

struct BoardIconButton: View {
    let symbol: String
    let help: String
    var isActive = false
    let action: () -> Void

    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(isActive ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? Brand.tintStrong : Color.primary.opacity(hovering ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .accessibilityLabel(help)
    }
}

/// Rounded "card" surface used for the result blocks.
struct CardSurface: ViewModifier {
    var tint: Color?
    var padding: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.map { $0.opacity(0.10) } ?? Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.map { $0.opacity(0.22) } ?? Brand.hairline, lineWidth: 0.5)
            )
    }
}

/// Hero surface: a frosted monochrome sheen with a hairline border and a whisper of depth.
struct HeroSurface: ViewModifier {
    var padding: CGFloat = 13

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Brand.subtleGradient)
                    .shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Brand.hairline, lineWidth: 0.5)
            )
    }
}

extension View {
    func card(tint: Color? = nil, padding: CGFloat = 12) -> some View {
        modifier(CardSurface(tint: tint, padding: padding))
    }

    func heroCard(padding: CGFloat = 13) -> some View {
        modifier(HeroSurface(padding: padding))
    }
}

/// Primary/secondary action used in banners, editors and the footer. Prominent buttons use the
/// monochrome gradient with `Brand.onAccent`, so contrast stays razor-sharp in both appearances.
struct BoardButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, prominent: prominent)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            configuration.label
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(prominent ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.primary))
                .background {
                    if prominent {
                        shape.fill(Brand.buttonGradient)
                            .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 1)
                    } else {
                        shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.07))
                    }
                }
                .overlay(shape.strokeBorder(prominent ? Color.clear : Brand.hairline, lineWidth: 0.5))
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
                .contentShape(Rectangle())
        }
    }
}

/// Wrapping horizontal layout for the tappable context-sentence words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews: subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, width maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > maxWidth, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// Blinking caret shown while the explanation is still streaming in.
struct StreamingCaret: View {
    @ViewState private var visible = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Brand.accent)
            .frame(width: 2, height: 13)
            .opacity(visible ? 1 : 0.15)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { visible = false }
            }
            .accessibilityHidden(true)
    }
}

struct StatusDot: View {
    let ok: Bool
    var body: some View {
        Circle()
            .fill(ok ? Brand.success : Brand.warning)
            .frame(width: 7, height: 7)
    }
}
#endif
