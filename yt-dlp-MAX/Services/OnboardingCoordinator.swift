import SwiftUI

/// Decides when setup is needed and hosts its window.
@MainActor
final class OnboardingCoordinator {
    static let shared = OnboardingCoordinator()

    private var window: NSWindow?

    private init() {}

    /// Setup appears on first launch and whenever yt-dlp has gone missing.
    var isNeeded: Bool {
        !UserDefaults.standard.bool(forKey: "HasCompletedOnboarding")
            || EngineManager.shared.missingTools.contains(.ytdlp)
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView()))
        window.title = "Welcome to Fetcha"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func finish() {
        UserDefaults.standard.set(true, forKey: "HasCompletedOnboarding")
        window?.close()
        window = nil
    }
}
