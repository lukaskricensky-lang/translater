#if os(macOS)
import AppKit
import TranslaterCore

enum PrivacyPane: String {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"

    var url: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!
    }
}

@MainActor
enum Permissions {
    static func current() -> PermissionStatus {
        HybridCaptureCoordinator.permissionStatus()
    }

    /// Shows the system Accessibility prompt (`AXIsProcessTrustedWithOptions`) and opens the pane.
    static func requestAccessibility() {
        if !AccessibilityCapture.isTrusted(prompt: true) {
            open(.accessibility)
        }
    }

    /// Triggers `CGRequestScreenCaptureAccess` and opens the pane when access is still missing.
    static func requestScreenRecording() {
        if !ScreenCaptureService.requestPermission() {
            open(.screenRecording)
        }
    }

    static func open(_ pane: PrivacyPane) {
        NSWorkspace.shared.open(pane.url)
    }

    static func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.5 && /usr/bin/open \"$1\"", "_", bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}
#endif
