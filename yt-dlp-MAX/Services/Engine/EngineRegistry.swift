//
//  EngineRegistry.swift
//
//  The one answer to "which copy of this tool are we using?", shared by downloads, settings
//  and setup so they can never disagree.
//

import Foundation

final class EngineRegistry: @unchecked Sendable {
    static let shared = EngineRegistry()

    private let lock = NSLock()
    private var found: [EngineTool: EngineInstallation] = [:]

    private init() {}

    /// Runs the tool the first time it is asked for, so call it off the main thread.
    func current(_ tool: EngineTool) -> EngineInstallation? {
        lock.lock()
        defer { lock.unlock() }
        if let known = found[tool], FileManager.default.isExecutableFile(atPath: known.path) { return known }
        found[tool] = EngineLocator.best(tool, chosenPath: Self.chosenPath(for: tool))
        return found[tool]
    }

    /// Forgets what is known, so the next lookup sees newly installed copies.
    func invalidate() {
        lock.lock()
        found.removeAll()
        lock.unlock()
    }

    /// Environment in which yt-dlp finds the selected Deno.
    func environment() -> [String: String] {
        let deno = current(.deno).map { ($0.path as NSString).deletingLastPathComponent }
        return EngineLocator.environment(prepending: deno.map { [$0] } ?? [])
    }

    // MARK: - The user's explicit choices

    private static func defaultsKey(for tool: EngineTool) -> String? {
        switch tool {
        case .ytdlp: return "ManualYtdlpPath"
        case .ffmpeg: return "ffmpegPath"
        case .deno: return nil
        }
    }

    static func canChoose(_ tool: EngineTool) -> Bool { defaultsKey(for: tool) != nil }

    static func chosenPath(for tool: EngineTool) -> String? {
        defaultsKey(for: tool).flatMap { UserDefaults.standard.string(forKey: $0) }
    }

    func choose(_ path: String?, for tool: EngineTool) {
        guard let key = Self.defaultsKey(for: tool) else { return }
        UserDefaults.standard.set(path ?? "", forKey: key)
        invalidate()
    }
}
