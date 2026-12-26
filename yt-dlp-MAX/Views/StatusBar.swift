//
//  StatusBar.swift
//  yt-dlp-MAX
//
//  Bottom bar: panel toggles on the left, the state of the tools on the right.
//

import SwiftUI

struct StatusBar: View {
    @Binding var showHistory: Bool
    @Binding var showDetails: Bool
    @Binding var showDevTools: Bool
    @Binding var showNotifications: Bool
    @ObservedObject private var notificationCenter = AppNotificationCenter.shared
    @ObservedObject private var engine = EngineManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var showEngine = false

    var body: some View {
        HStack(spacing: 14) {
            iconButton("gearshape", "Preferences (⌘,)", isOn: false) { PreferencesWindow.show() }
            iconButton("clock.arrow.circlepath", "History (⇧⌘H)", isOn: showHistory) { showHistory.toggle() }
            iconButton("bell", "Notifications (\(notificationCenter.unreadCount) unread)", isOn: showNotifications) {
                showNotifications.toggle()
            }
            .overlay(alignment: .topTrailing) {
                if notificationCenter.unreadCount > 0 {
                    Circle().fill(Color.red).frame(width: 6, height: 6).offset(x: 3, y: -2)
                }
            }

            Spacer()

            Button { showEngine.toggle() } label: {
                HStack(spacing: 5) {
                    if engine.isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle()
                            .fill(!engine.hasLoaded ? Color.secondary : engine.needsAttention ? .orange : .green)
                            .frame(width: 7, height: 7)
                    }
                    Text(engine.headline).lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Tools Fetcha uses, and their updates")
            .popover(isPresented: $showEngine, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    EngineToolList()
                    HStack {
                        Button("Check Now") { Task { await engine.checkForUpdates() } }.disabled(engine.isBusy)
                        Spacer()
                        Button("More…") {
                            showEngine = false
                            PreferencesWindow.show(section: "engine")
                        }
                    }
                }
                .padding()
                .frame(width: 440)
            }

            iconButton("wrench", "Dev Tools (⌥⌘I)", isOn: showDevTools) { showDevTools.toggle() }
            iconButton("sidebar.right", "Details (⇧⌘I)", isOn: showDetails) { showDetails.toggle() }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(themeManager.colors.background)
        .overlay(alignment: .top) { Divider() }
    }

    private func iconButton(_ icon: String, _ help: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(isOn ? .accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The one preferences window, whoever asks for it.
@MainActor
enum PreferencesWindow {
    private static var window: NSWindow?

    static func show(section: String = "general") {
        let content = NSHostingController(rootView: PreferencesView(section: section).id(section))
        if let window, window.isVisible {
            if section != "general" { window.contentViewController = content }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentViewController: content)
        window.title = "Preferences"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}
