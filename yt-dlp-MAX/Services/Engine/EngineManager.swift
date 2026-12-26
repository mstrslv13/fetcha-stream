//
//  EngineManager.swift
//
//  Keeps the tools current and records everything it does, so the user can always see what
//  is installed, where it came from, and what changed.
//

import Foundation
import Combine

@MainActor
final class EngineManager: ObservableObject {
    static let shared = EngineManager()

    enum Phase: Equatable {
        case idle
        case checking
        case downloading(Double)
        case verifying
        case testing
        case homebrew
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .idle, .failed: return false
            default: return true
            }
        }
    }

    struct Status {
        var installation: EngineInstallation?
        /// A newer version than the one in use, if there is one.
        var newVersion: String?
        var notesURL: URL?
        var phase: Phase = .idle
    }

    struct Activity: Codable, Identifiable {
        var id = UUID()
        let date: Date
        let text: String
    }

    @Published private(set) var status: [EngineTool: Status] =
        Dictionary(uniqueKeysWithValues: EngineTool.allCases.map { ($0, Status()) })
    @Published private(set) var lastChecked: Date?
    @Published private(set) var activity: [Activity] = []
    /// False until the first look at what is installed has finished.
    @Published private(set) var hasLoaded = false

    private var releases: [EngineTool: EngineRelease] = [:]
    private var timer: Timer?
    private let preferences = AppPreferences.shared
    private let checkInterval: TimeInterval = 24 * 60 * 60

    private init() {
        lastChecked = UserDefaults.standard.object(forKey: "engineLastChecked") as? Date
        if let data = UserDefaults.standard.data(forKey: "engineActivity"),
           let saved = try? JSONDecoder().decode([Activity].self, from: data) {
            activity = saved
        }
    }

    // MARK: - Summary

    var isBusy: Bool { status.values.contains { $0.phase.isBusy } }

    var missingTools: [EngineTool] {
        hasLoaded ? EngineTool.allCases.filter { status[$0]?.installation == nil } : []
    }

    var needsAttention: Bool {
        !missingTools.isEmpty || status.values.contains {
            if case .failed = $0.phase { return true }
            return $0.newVersion != nil
        }
    }

    /// One line for the status bar.
    var headline: String {
        for tool in EngineTool.allCases {
            if let text = progressText(for: tool) { return "\(tool.name): \(text)" }
        }
        guard hasLoaded else { return "Checking tools…" }
        if !missingTools.isEmpty {
            return "Missing: " + missingTools.map(\.name).joined(separator: ", ")
        }
        let updates = EngineTool.allCases.filter { status[$0]?.newVersion != nil }
        if !updates.isEmpty { return "Update available: " + updates.map(\.name).joined(separator: ", ") }
        return "yt-dlp \(status[.ytdlp]?.installation?.version ?? "")"
    }

    func progressText(for tool: EngineTool) -> String? {
        switch status[tool]?.phase ?? .idle {
        case .idle: return nil
        case .checking: return "checking for updates…"
        case .downloading(let fraction): return "downloading, \(Int(fraction * 100))%"
        case .verifying: return "verifying the download…"
        case .testing: return "making sure it runs…"
        case .homebrew: return "Homebrew is working…"
        case .failed(let reason): return reason
        }
    }

    // MARK: - Schedule

    /// Called once at launch, before any download can have started.
    func start() async {
        await Task.detached(priority: .utility) { EngineInstaller.removeOldVersions() }.value
        await refresh()
        await runScheduledCheck()
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in await EngineManager.shared.runScheduledCheck() }
        }
    }

    private func runScheduledCheck() async {
        guard preferences.autoUpdateCheck, UserDefaults.standard.bool(forKey: "HasCompletedOnboarding") else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < checkInterval { return }
        await checkForUpdates()

        for tool in EngineTool.allCases where canInstallAutomatically(tool) {
            if preferences.autoInstallUpdates {
                await update(tool)
            } else if let version = status[tool]?.newVersion {
                notify("\(tool.name) \(version) is available", "Open Preferences > Engine to install it.")
            }
        }
    }

    /// Fetcha acts alone only on tools it distributes itself, and never overrides a copy the
    /// user picked. Homebrew's packages belong to the user.
    private func canInstallAutomatically(_ tool: EngineTool) -> Bool {
        guard releases[tool] != nil, let status = status[tool], !status.phase.isBusy else { return false }
        if status.installation?.origin == .chosen { return false }
        return status.installation == nil || status.newVersion != nil
    }

    // MARK: - Looking

    /// Finds the copies in use. Does not touch the network.
    func refresh() async {
        EngineRegistry.shared.invalidate()
        for tool in EngineTool.allCases {
            let installation = await Task.detached(priority: .userInitiated) {
                EngineRegistry.shared.current(tool)
            }.value
            status[tool]?.installation = installation
            updateNewVersion(for: tool)
        }
        hasLoaded = true
    }

    func checkForUpdates() async {
        var failures: [String] = []
        for tool in EngineTool.allCases where !(status[tool]?.phase.isBusy ?? false) {
            status[tool]?.phase = .checking
            do {
                if let release = try await EngineInstaller.latestRelease(of: tool) {
                    releases[tool] = release
                    status[tool]?.notesURL = release.notesURL
                    updateNewVersion(for: tool)
                } else if status[tool]?.installation?.origin == .homebrew {
                    status[tool]?.newVersion = try await Task.detached {
                        try EngineInstaller.homebrewUpdate(for: tool)
                    }.value
                }
                status[tool]?.phase = .idle
            } catch {
                status[tool]?.phase = .failed(error.localizedDescription)
                failures.append(tool.name)
            }
        }

        guard failures.isEmpty else {
            // lastChecked stays as it was, so the hourly timer tries again.
            record("Could not check \(failures.joined(separator: ", ")) for updates")
            return
        }
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: "engineLastChecked")
        let updates = EngineTool.allCases.compactMap { tool in
            status[tool]?.newVersion.map { "\(tool.name) \($0)" }
        }
        record(updates.isEmpty ? "Checked for updates: everything is current"
                               : "Checked for updates: found \(updates.joined(separator: ", "))")
    }

    private func updateNewVersion(for tool: EngineTool) {
        guard let release = releases[tool] else { return }
        let isNewer = status[tool]?.installation.map { EngineVersion.isNewer(release.version, than: $0.version) } ?? false
        status[tool]?.newVersion = isNewer ? release.version : nil
    }

    // MARK: - Installing

    /// Installs or updates one tool. Returns whether it is usable afterwards.
    @discardableResult
    func update(_ tool: EngineTool) async -> Bool {
        guard let before = status[tool], !before.phase.isBusy else { return false }
        // Busy from the first moment, so progress is shown and a second click does nothing
        status[tool]?.phase = .checking
        do {
            if releases[tool] == nil {
                releases[tool] = try await EngineInstaller.latestRelease(of: tool)
            }
            if let release = releases[tool] {
                _ = try await EngineInstaller.install(release) { step in
                    Task { @MainActor in EngineManager.shared.show(step, for: tool) }
                }
            } else {
                status[tool]?.phase = .homebrew
                let upgrade = before.installation?.origin == .homebrew
                try await Task.detached { try EngineInstaller.homebrewInstall(tool, upgrade: upgrade) }.value
            }
        } catch {
            status[tool]?.phase = .failed(error.localizedDescription)
            record("\(tool.name) was not updated: \(error.localizedDescription)")
            if preferences.notifyUpdates {
                notify("\(tool.name) could not be updated", error.localizedDescription)
            }
            return false
        }

        status[tool]?.phase = .idle
        status[tool]?.newVersion = nil
        await refresh()

        guard let now = status[tool]?.installation else { return false }
        let change = before.installation.map { "updated from \($0.version) to \(now.version)" } ?? "\(now.version) installed"
        record("\(tool.name) \(change)")
        if preferences.notifyUpdates {
            notify("\(tool.name) \(change)", "\(now.origin.label): \(now.path)")
        }
        return true
    }

    /// Progress reports can arrive after the installation they describe has ended.
    private func show(_ step: EngineInstaller.Step, for tool: EngineTool) {
        guard status[tool]?.phase.isBusy == true else { return }
        switch step {
        case .downloading(let fraction): status[tool]?.phase = .downloading(fraction)
        case .verifying: status[tool]?.phase = .verifying
        case .testing: status[tool]?.phase = .testing
        }
    }

    func updateEverything() async {
        for tool in EngineTool.allCases where status[tool]?.installation == nil || status[tool]?.newVersion != nil {
            await update(tool)
        }
    }

    /// Uses exactly this file, or goes back to choosing automatically when nil.
    func choose(_ path: String?, for tool: EngineTool) async {
        EngineRegistry.shared.choose(path, for: tool)
        await refresh()
        record(path.map { "\(tool.name) set to \($0)" } ?? "\(tool.name) set back to automatic")
    }

    // MARK: - Record

    private func record(_ text: String) {
        activity = Array(([Activity(date: Date(), text: text)] + activity).prefix(30))
        UserDefaults.standard.set(try? JSONEncoder().encode(activity), forKey: "engineActivity")
        PersistentDebugLogger.shared.log(text, level: .info)
    }

    private func notify(_ title: String, _ message: String) {
        AppNotificationCenter.shared.addNotification(type: .update, title: title, message: message)
    }

    /// Plain-text summary for bug reports.
    var report: String {
        EngineTool.allCases.map { tool in
            guard let found = status[tool]?.installation else { return "- \(tool.name): not installed" }
            return "- \(tool.name): \(found.version) (\(found.origin.label.lowercased()))"
        }.joined(separator: "\n")
    }
}
