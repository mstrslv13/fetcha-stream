import SwiftUI

/// Setup on a single page: what will be installed, from where, and one optional question.
struct OnboardingView: View {
    @ObservedObject private var engine = EngineManager.shared
    @ObservedObject private var preferences = AppPreferences.shared
    @State private var cookieSource = UserDefaults.standard.string(forKey: "cookieSource") ?? "none"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Fetcha").font(.title).fontWeight(.bold)
                    Text("Copy a link, get the file.").foregroundColor(.secondary)
                }
            }

            Text("Fetcha relies on three free tools. It downloads yt-dlp and Deno from their official releases and ffmpeg from Martin Riedl's signed Mac builds, checks them, and keeps them in its own folder. No administrator password is needed.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox { EngineToolList().padding(8) }

            Picker("Use my sign-ins from", selection: $cookieSource) {
                ForEach(["none", "safari", "chrome", "firefox", "brave", "edge"], id: \.self) { key in
                    Text(key == "none" ? "No browser" : preferences.cookieSourceOptions[key] ?? key).tag(key)
                }
            }
            .frame(maxWidth: 320)
            Text("Optional, for videos that need an account. yt-dlp reads the browser's cookies on this Mac and sends them only to the site you are downloading from, as the browser would. macOS may ask for permission.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack {
                Button("Later") { finish() }
                Spacer()
                if !engine.missingTools.isEmpty {
                    Button("Install What's Missing") { Task { await engine.updateEverything() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(engine.isBusy)
                } else {
                    Button("Start Using Fetcha") { finish() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!engine.hasLoaded || engine.isBusy)
                }
            }
        }
        .padding(28)
        .frame(width: 600, height: 560)
    }

    private func finish() {
        preferences.cookieSource = cookieSource
        OnboardingCoordinator.shared.finish()
    }
}
