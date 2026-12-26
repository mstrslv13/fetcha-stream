//
//  EngineInstaller.swift
//
//  Downloads official releases, checks them against the publisher's SHA-256 list, proves
//  they run, and only then makes them available.
//

import Foundation
import CryptoKit

struct EngineRelease: Equatable, Sendable {
    let tool: EngineTool
    let version: String
    let archiveURL: URL
    let checksumURL: URL
    let notesURL: URL
}

enum EngineError: LocalizedError {
    case unexpectedResponse(String)
    case missingChecksum(String)
    case checksumMismatch(String)
    case unpackFailed(String)
    case doesNotRun(String)
    case homebrew(String)
    case homebrewMissing(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedResponse(let detail): return "The download server gave an unexpected answer (\(detail))."
        case .missingChecksum(let file): return "The publisher's checksum list does not mention \(file), so it was not installed."
        case .checksumMismatch(let file): return "\(file) did not match the publisher's checksum, so it was discarded."
        case .unpackFailed(let detail): return "The download could not be unpacked. \(detail)"
        case .doesNotRun(let name): return "The new \(name) would not start, so the previous copy is still in use."
        case .homebrew(let detail): return "Homebrew reported a problem. \(detail)"
        case .homebrewMissing(let name): return "Fetcha installs \(name) through Homebrew, which is not on this Mac. Get Homebrew from brew.sh, or choose a copy of \(name) in Preferences > Engine. Fetcha works without it, at lower quality on some sites."
        }
    }
}

enum EngineInstaller {

    // MARK: - Looking up releases

    /// The latest release from the tool's own GitHub repository, or nil when Fetcha does not
    /// distribute the tool itself. GitHub redirects /releases/latest to /releases/tag/<tag>,
    /// which gives the version without spending the anonymous API allowance.
    static func latestRelease(of tool: EngineTool) async throws -> EngineRelease? {
        let repository: String
        switch tool {
        case .ytdlp: repository = "https://github.com/yt-dlp/yt-dlp"
        case .deno: repository = "https://github.com/denoland/deno"
        case .ffmpeg: return nil
        }

        var request = URLRequest(url: URL(string: "\(repository)/releases/latest")!)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response)
        guard let notesURL = response.url,
              notesURL.deletingLastPathComponent().lastPathComponent == "tag" else {
            throw EngineError.unexpectedResponse("no release tag")
        }

        let tag = notesURL.lastPathComponent
        let base = "\(repository)/releases/download/\(tag)"
        let archive: String, checksum: String
        switch tool {
        case .deno:
            #if arch(arm64)
            archive = "deno-aarch64-apple-darwin.zip"
            #else
            archive = "deno-x86_64-apple-darwin.zip"
            #endif
            checksum = "\(archive).sha256sum"
        default:
            // The unpacked build starts faster than the single-file one, which has to
            // extract itself on every launch.
            archive = "yt-dlp_macos.zip"
            checksum = "SHA2-256SUMS"
        }

        return EngineRelease(
            tool: tool,
            version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
            archiveURL: URL(string: "\(base)/\(archive)")!,
            checksumURL: URL(string: "\(base)/\(checksum)")!,
            notesURL: notesURL
        )
    }

    // MARK: - Installing

    enum Step: Equatable, Sendable {
        case downloading(Double)
        case verifying
        case testing
    }

    /// Each version gets its own directory and nothing is overwritten, so a download that is
    /// running keeps the copy it started with and a failed update leaves the old one in use.
    static func install(_ release: EngineRelease,
                        onStep: @escaping @Sendable (Step) -> Void) async throws -> EngineInstallation {
        let files = FileManager.default
        let archiveName = release.archiveURL.lastPathComponent

        onStep(.downloading(0))
        let (checksumData, checksumResponse) = try await URLSession.shared.data(from: release.checksumURL)
        try requireSuccess(checksumResponse)
        guard let expected = checksum(for: archiveName, in: String(decoding: checksumData, as: UTF8.self)) else {
            throw EngineError.missingChecksum(archiveName)
        }

        let observer = DownloadObserver { onStep(.downloading($0)) }
        let (temporary, response) = try await URLSession.shared.download(from: release.archiveURL, delegate: observer)
        defer { try? files.removeItem(at: temporary) }
        try requireSuccess(response)

        onStep(.verifying)
        guard try sha256(of: temporary) == expected else {
            throw EngineError.checksumMismatch(archiveName)
        }

        let root = EngineLocator.managedDirectory.appendingPathComponent(release.tool.name, isDirectory: true)
        // Hidden until proven to work; EngineLocator ignores names that begin with a dot.
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        let unpack = try EngineLocator.run("/usr/bin/ditto", ["-x", "-k", temporary.path, staging.path], timeout: 300)
        guard unpack.status == 0 else { throw EngineError.unpackFailed(unpack.error) }

        onStep(.testing)
        guard let name = EngineLocator.executableNames(release.tool)
                .first(where: { files.fileExists(atPath: staging.appendingPathComponent($0).path) }) else {
            throw EngineError.unpackFailed("\(release.tool.name) was not in the archive.")
        }
        let staged = staging.appendingPathComponent(name)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        guard let working = EngineLocator.probe(release.tool, path: staged.path, origin: .managed) else {
            throw EngineError.doesNotRun(release.tool.name)
        }

        let destination = root.appendingPathComponent(release.version, isDirectory: true)
        try? files.removeItem(at: destination)
        try files.moveItem(at: staging, to: destination)

        return EngineInstallation(
            tool: release.tool,
            path: destination.appendingPathComponent(name).path,
            version: working.version,
            origin: .managed
        )
    }

    /// Deletes superseded copies, keeping the newest two. Call only while nothing is running.
    static func removeOldVersions() {
        for tool in EngineTool.allCases {
            for old in EngineLocator.managedExecutables(tool).dropFirst(2) {
                try? FileManager.default.removeItem(at: old.deletingLastPathComponent())
            }
        }
    }

    // MARK: - Homebrew

    /// Fetcha never changes Homebrew's packages by itself; these run only when asked.
    static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile)
    }

    /// The version Homebrew would upgrade the tool to, or nil if it is current.
    ///
    /// `brew outdated <formula>` exits with status 1 when the formula IS outdated, so the
    /// exit status cannot be used to detect failure; the JSON is the answer.
    static func homebrewUpdate(for tool: EngineTool) throws -> String? {
        guard let brewPath else { return nil }
        let result = try EngineLocator.run(brewPath, ["outdated", "--json=v2", "--formula", tool.name], timeout: 300)
        guard let outdated = parseHomebrewOutdated(result.output) else {
            throw EngineError.homebrew(lastLine(of: result.error))
        }
        return outdated[tool.name]
    }

    static func parseHomebrewOutdated(_ json: String) -> [String: String]? {
        struct Report: Decodable {
            struct Formula: Decodable { let name: String; let current_version: String }
            let formulae: [Formula]
        }
        guard let report = try? JSONDecoder().decode(Report.self, from: Data(json.utf8)) else { return nil }
        return Dictionary(report.formulae.map { ($0.name, $0.current_version) }, uniquingKeysWith: { first, _ in first })
    }

    /// Runs `brew upgrade` or `brew install`, whichever applies.
    static func homebrewInstall(_ tool: EngineTool, upgrade: Bool) throws {
        guard let brewPath else { throw EngineError.homebrewMissing(tool.name) }
        let result = try EngineLocator.run(brewPath, [upgrade ? "upgrade" : "install", tool.name], timeout: 1800)
        guard result.status == 0 else { throw EngineError.homebrew(lastLine(of: result.error)) }
    }

    // MARK: - Helpers

    /// Finds a file's hash in GNU-style "hash  name" lines.
    static func checksum(for file: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 2, fields[0].count == 64 else { continue }
            let name = fields[1].hasPrefix("*") ? fields[1].dropFirst() : fields[1]
            if name == file { return fields[0].lowercased() }
        }
        return nil
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw EngineError.unexpectedResponse("status \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
    }

    private static func lastLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "No details were given."
    }
}

/// Reports download progress for the async URLSession API.
private final class DownloadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [onProgress] progress, _ in
            onProgress(progress.fractionCompleted)
        }
    }
}
