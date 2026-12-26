//
//  EngineView.swift
//
//  Shows the tools Fetcha relies on. Used by Preferences, setup and the status bar.
//

import SwiftUI

struct EngineToolRow: View {
    let tool: EngineTool
    @ObservedObject private var manager = EngineManager.shared

    private var status: EngineManager.Status { manager.status[tool] ?? .init() }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon.name)
                .foregroundColor(icon.color)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(tool.name).fontWeight(.semibold)
                    if let version = status.installation?.version {
                        Text(version).foregroundColor(.secondary)
                    }
                    if let version = status.newVersion {
                        Text("\(version) available").foregroundColor(.orange)
                    }
                }
                Text(tool.purpose).font(.caption).foregroundColor(.secondary)

                if let installation = status.installation {
                    Text("\(installation.origin.label) · \(installation.path)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(installation.path)
                } else if manager.hasLoaded {
                    Text("Not installed").font(.caption2).foregroundColor(.orange)
                }

                if case .downloading(let fraction) = status.phase {
                    ProgressView(value: min(max(fraction, 0), 1))
                }
                if let progress = manager.progressText(for: tool) {
                    Text(progress)
                        .font(.caption)
                        .foregroundColor(status.phase.isBusy ? .secondary : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if status.phase.isBusy {
                ProgressView().controlSize(.small)
            } else if manager.hasLoaded && status.installation == nil {
                Button("Install") { Task { await manager.update(tool) } }
            } else if status.newVersion != nil {
                Button("Update") { Task { await manager.update(tool) } }
            }

            Menu {
                if let installation = status.installation {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: installation.path)])
                    }
                }
                if let notes = status.notesURL {
                    Button("Release Notes") { NSWorkspace.shared.open(notes) }
                }
                if EngineRegistry.canChoose(tool) {
                    Divider()
                    Button("Use a Specific File…", action: chooseFile)
                    if status.installation?.origin == .chosen {
                        Button("Choose Automatically") { Task { await manager.choose(nil, for: tool) } }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More options for \(tool.name)")
        }
        .padding(.vertical, 6)
    }

    private var icon: (name: String, color: Color) {
        if case .failed = status.phase { return ("exclamationmark.triangle.fill", .red) }
        if !manager.hasLoaded { return ("circle.dotted", .secondary) }
        if status.installation == nil { return ("xmark.circle.fill", .orange) }
        if status.newVersion != nil { return ("arrow.up.circle.fill", .orange) }
        return ("checkmark.circle.fill", .green)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose the \(tool.name) program Fetcha should use"
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await manager.choose(url.path, for: tool) }
        }
    }
}

struct EngineToolList: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(EngineTool.allCases) { tool in
                if tool != EngineTool.allCases.first { Divider() }
                EngineToolRow(tool: tool)
            }
        }
    }
}

struct EnginePreferencesView: View {
    @ObservedObject private var manager = EngineManager.shared
    @ObservedObject private var appUpdates = UpdateChecker.shared
    @ObservedObject private var preferences = AppPreferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Engine").font(.title).fontWeight(.bold)

            Text("Sites change often, so downloads only keep working while these tools are current. Fetcha uses the newest working copy on this Mac. It keeps its own copies separate and never changes ones you installed yourself unless you press Update.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox { EngineToolList().padding(8) }

            HStack {
                Button("Check Now") {
                    Task {
                        await manager.checkForUpdates()
                        await appUpdates.checkForUpdates()
                    }
                }
                .disabled(manager.isBusy)
                if manager.status.values.contains(where: { $0.newVersion != nil }) {
                    Button("Update All") { Task { await manager.updateEverything() } }
                        .disabled(manager.isBusy)
                }
                Spacer()
                Text(manager.lastChecked.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never checked")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Check for updates every day", isOn: $preferences.autoUpdateCheck)
                Toggle("Install yt-dlp and Deno updates automatically", isOn: $preferences.autoInstallUpdates)
                    .disabled(!preferences.autoUpdateCheck)
                Toggle("Notify me when something changes", isOn: $preferences.notifyUpdates)
            }

            HStack {
                Text("Fetcha \(AppConstants.appVersion)")
                if appUpdates.updateAvailable, let version = appUpdates.latestVersion {
                    Text("\(version) is available").foregroundColor(.orange)
                    Button("Download") { appUpdates.openDownloadPage() }
                }
            }

            if !manager.activity.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent activity").font(.headline)
                    ForEach(manager.activity.prefix(10)) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .foregroundColor(.secondary)
                                .frame(width: 150, alignment: .leading)
                            Text(entry.text).textSelection(.enabled)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
