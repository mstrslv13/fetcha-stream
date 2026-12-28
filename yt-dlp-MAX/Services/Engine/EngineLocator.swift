//
//  EngineLocator.swift
//
//  Finds working copies of the tools and builds the environment they run in.
//

import Foundation

enum EngineLocator {

    // MARK: - Directories

    /// Fetcha's own copies live here, one directory per version:
    /// ~/Library/Application Support/fetcha.stream/engine/yt-dlp/2026.12.12/yt-dlp_macos
    static var managedDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("fetcha.stream/engine", isDirectory: true)
    }

    /// The user's real home directory, even if the app is sandboxed.
    private static var realHomeDirectory: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }

    /// Apps launched from Finder or the Dock do not inherit the shell's PATH, so the usual
    /// install locations are listed explicitly.
    private static var userToolDirectories: [String] {
        let home = realHomeDirectory
        return [
            "/opt/homebrew/bin",      // Homebrew on Apple Silicon
            "/usr/local/bin",         // Homebrew on Intel
            "/opt/local/bin",         // MacPorts
            "\(home)/.deno/bin",      // Deno's own installer
            "\(home)/.local/bin",     // pip / pipx user installs
            "\(home)/bin"
        ]
    }

    // MARK: - Environment

    /// Environment for every yt-dlp invocation. yt-dlp finds Deno through PATH, so every call
    /// must see the same PATH or it will be offered different formats at different steps.
    static func environment(prepending extraDirectories: [String] = []) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let inherited = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let system = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        environment["PATH"] = (extraDirectories + userToolDirectories + system + inherited)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
        return environment
    }

    // MARK: - Finding tools

    /// The copy Fetcha should use: the user's explicit choice if it works, otherwise the
    /// newest working copy, otherwise the bundled one. Preferring the newest means a stale
    /// copy can never shadow a current one, whoever installed it.
    static func best(_ tool: EngineTool, chosenPath: String? = nil) -> EngineInstallation? {
        if let chosenPath, !chosenPath.isEmpty {
            let path = NSString(string: chosenPath).expandingTildeInPath
            if let installation = probe(tool, path: path, origin: .chosen) { return installation }
        }

        var newest: EngineInstallation?
        for (path, origin) in installedCandidates(tool) {
            guard let found = probe(tool, path: path, origin: origin) else { continue }
            if newest == nil || EngineVersion.isNewer(found.version, than: newest!.version) {
                newest = found
            }
        }
        return newest ?? bundledPaths(tool).lazy.compactMap { probe(tool, path: $0, origin: .bundled) }.first
    }

    private static func installedCandidates(_ tool: EngineTool) -> [(String, EngineOrigin)] {
        var candidates: [(String, EngineOrigin)] = managedExecutables(tool).map { ($0.path, .managed) }
        for directory in (environment()["PATH"] ?? "").split(separator: ":") {
            let path = "\(directory)/\(tool.name)"
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            candidates.append((path, resolved.contains("/Cellar/") ? .homebrew : .system))
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.0).inserted }
    }

    private static func bundledPaths(_ tool: EngineTool) -> [String] {
        [Bundle.main.path(forResource: tool.name, ofType: nil),
         Bundle.main.path(forResource: tool.name, ofType: nil, inDirectory: "bin")].compactMap { $0 }
    }

    /// Fetcha's own copies of a tool, newest first.
    static func managedExecutables(_ tool: EngineTool) -> [URL] {
        let root = managedDirectory.appendingPathComponent(tool.name, isDirectory: true)
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return versions
            .filter { !$0.hasPrefix(".") }
            .sorted { EngineVersion.isNewer($0, than: $1) }
            .compactMap { version in
                let directory = root.appendingPathComponent(version, isDirectory: true)
                return executableNames(tool)
                    .map { directory.appendingPathComponent($0) }
                    .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            }
    }

    static func executableNames(_ tool: EngineTool) -> [String] {
        tool == .ytdlp ? ["yt-dlp_macos", "yt-dlp"] : [tool.name]
    }

    /// Runs the tool to read its version. This rejects files that exist but cannot launch,
    /// such as an ffmpeg linked against Homebrew libraries that have since been removed.
    static func probe(_ tool: EngineTool, path: String, origin: EngineOrigin) -> EngineInstallation? {
        guard FileManager.default.isExecutableFile(atPath: path),
              let result = try? run(path, [tool.versionArgument], timeout: 60), result.status == 0,
              let line = result.output.split(whereSeparator: \.isNewline).first,
              let version = tool.parseVersion(String(line)) else { return nil }
        return EngineInstallation(tool: tool, path: path, version: version, origin: origin)
    }

    // MARK: - Running a command

    struct CommandResult: Sendable {
        let status: Int32
        let output: String
        let error: String
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    /// Runs a command to completion and returns its output. Blocks the calling thread, so
    /// call it off the main thread. Both pipes are read concurrently: waiting for exit before
    /// reading can deadlock once a pipe's buffer fills.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval,
                    environment: [String: String]? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment ?? self.environment()
        process.standardInput = FileHandle.nullDevice

        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()

        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }

        let errorBox = Box()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            errorBox.data = error.fileHandleForReading.readDataToEndOfFile()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        return CommandResult(
            status: process.terminationReason == .exit ? process.terminationStatus : -1,
            output: String(decoding: outputData, as: UTF8.self),
            error: String(decoding: errorBox.data, as: UTF8.self)
        )
    }
}
