import SwiftUI

@main
struct TranslaterIOSApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
        }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Group {
            if !app.hasAttemptedConnection {
                ProgressView("Connecting to your Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if app.needsOnboarding {
                OnboardingView()
                    .transition(.opacity)
            } else {
                MainTabView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth, value: app.needsOnboarding)
        .animation(.smooth, value: app.hasAttemptedConnection)
        .task { await app.bootstrap() }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { app.errorMessage != nil },
                set: { if !$0 { app.errorMessage = nil } }
            ),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(app.errorMessage ?? "") }
        )
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            Tab("Translate", systemImage: "character.bubble") {
                TranslateReaderView()
            }
            Tab("Library", systemImage: "books.vertical") {
                HistoryAndSavedView()
            }
            Tab("Settings", systemImage: "gearshape") {
                SettingsView()
            }
        }
    }
}
