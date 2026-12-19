#if os(macOS)
import SwiftUI
import TranslaterCore

/// Root of the side board: onboarding on first run, otherwise the translation board.
struct BoardRootView: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.settings == nil {
                BackendGateView(model: model)
            } else if model.showsOnboarding {
                OnboardingView(model: model)
            } else {
                TranslationBoardView(model: model)
            }
        }
        .tint(Brand.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.35))
        .overlay(
            RoundedRectangle(cornerRadius: SideBoardMetrics.cornerRadius, style: .continuous)
                .strokeBorder(Brand.hairline, lineWidth: 0.5)
        )
    }
}

/// Shown until settings load: the backend is starting, offline, or the port is taken.
private struct BackendGateView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            AppMark(size: 44)
            switch model.launcher.status {
            case .unknown, .checking, .starting:
                ProgressView().controlSize(.small)
                Text(model.launcher.status == .starting ? "Starting the local backend…" : "Connecting to the backend…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            default:
                BackendOfflineCard(model: model)
                    .padding(.horizontal, 16)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            BoardIconButton(symbol: "xmark", help: "Close") { model.presenter?.hideBoard() }
                .padding(10)
        }
    }
}

/// Monochrome soft-mesh squircle with a minimalist helper-bot visor and two softly glowing eyes.
struct AppMark: View {
    var size: CGFloat = 18

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let squircle = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        let visorShape = Capsule(style: .continuous)
        let eye = size * 0.12

        ZStack {
            // Soft mesh: a diagonal base plus two blurred light pools.
            squircle.fill(
                LinearGradient(
                    colors: isDark
                        ? [Color(white: 0.96), Color(white: 0.80)]
                        : [Color(white: 0.20), Color(white: 0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            Circle()
                .fill(Color.white.opacity(isDark ? 0.55 : 0.16))
                .frame(width: size * 0.9)
                .blur(radius: size * 0.22)
                .offset(x: -size * 0.28, y: -size * 0.32)
            Circle()
                .fill(Color.black.opacity(isDark ? 0.10 : 0.35))
                .frame(width: size * 0.8)
                .blur(radius: size * 0.22)
                .offset(x: size * 0.32, y: size * 0.34)

            // Visor.
            visorShape
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(white: 0.10), Color(white: 0.02)]
                            : [Color(white: 0.02), Color.black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(visorShape.strokeBorder(Color.white.opacity(isDark ? 0.10 : 0.22), lineWidth: max(size * 0.02, 0.5)))
                .frame(width: size * 0.66, height: size * 0.30)
                .offset(y: size * 0.02)

            // Eyes.
            HStack(spacing: size * 0.14) {
                ForEach(0..<2, id: \.self) { _ in
                    Capsule(style: .continuous)
                        .fill(Color.white)
                        .frame(width: eye, height: eye * 1.25)
                        .shadow(color: Color.white.opacity(0.85), radius: size * 0.06)
                }
            }
            .offset(y: size * 0.02)
        }
        .frame(width: size, height: size)
        .clipShape(squircle)
        .overlay(squircle.strokeBorder(Brand.hairline, lineWidth: 0.5))
        .compositingGroup()
        .accessibilityHidden(true)
    }
}
#endif
