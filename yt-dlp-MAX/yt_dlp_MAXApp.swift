//
//  yt_dlp_MAXApp.swift
//  yt-dlp-MAX
//
//  Created by mstrslv on 8/22/25.
//

import SwiftUI
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        DockMenuService.shared.getDockMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = DockMenuService.shared
        Task { @MainActor in
            await EngineManager.shared.start()
            if OnboardingCoordinator.shared.isNeeded { OnboardingCoordinator.shared.show() }
            if AppPreferences.shared.autoUpdateCheck { await UpdateChecker.shared.checkForUpdates() }
        }
    }
}

@main
struct yt_dlp_MAXApp: App {
    @StateObject private var preferences = AppPreferences.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var showingBugReport = false

    private static let repository = "https://github.com/\(AppConstants.githubRepo)"

    var body: some Scene {
        WindowGroup(preferences.privateMode ? "Fetcha (Private)" : "Fetcha") {
            ContentView()
                .sheet(isPresented: $showingBugReport) {
                    BugReportView().frame(width: 600, height: 500)
                }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 560)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Fetcha") { NSApplication.showAboutWindow() }
                Button("Check for Updates…") {
                    PreferencesWindow.show(section: "engine")
                    Task {
                        await EngineManager.shared.checkForUpdates()
                        await UpdateChecker.shared.checkForUpdates()
                    }
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Preferences…") { PreferencesWindow.show() }
                    .keyboardShortcut(",", modifiers: .command)
            }

            // One window only: each would have its own queue and clipboard watcher.
            CommandGroup(replacing: .newItem) {
                Button("Add Copied Link") { FetchaCommand.paste.send() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Divider()
                Button("Import Links from File…") { FetchaCommand.importFile.send() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Import from RSS Feed…") { FetchaCommand.importFeed.send() }
                Divider()
                Button("Open Downloads Folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: preferences.resolvedDownloadPath))
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }

            CommandGroup(before: .sidebar) {
                Button("History") { FetchaCommand.toggleHistory.send() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Details") { FetchaCommand.toggleDetails.send() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Dev Tools") { FetchaCommand.toggleDevTools.send() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
            }

            CommandGroup(replacing: .help) {
                Button("Fetcha Help") { open("\(Self.repository)#readme") }
                Button("Setup Assistant…") { OnboardingCoordinator.shared.show() }
                Divider()
                Button("Report a Bug…") { showingBugReport = true }
                Button("Export Debug Logs…", action: exportDebugLogs)
                Button("View on GitHub") { open(Self.repository) }
            }
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func exportDebugLogs() {
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = "fetcha-debug-\(Int(Date().timeIntervalSince1970)).log"
        savePanel.allowedContentTypes = [.log]
        savePanel.begin { result in
            if result == .OK, let url = savePanel.url {
                try? PersistentDebugLogger.shared.getFormattedLogs().write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}
