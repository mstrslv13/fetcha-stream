//
//  EngineInstaller.swift
//
//  Downloads official releases, checks them against the publisher's SHA-256 list, proves
//  they run, and only then makes them available.
//

import Foundation
import CryptoKit
import Security

struct EngineRelease: Equatable, Sendable {
    let tool: EngineTool
    let version: String
    let archives: [Archive]
    let notesURL: URL
    /// The Apple developer team that must have signed the programs, where that is checked.
    var signingTeam: String?

    struct Archive: Equatable, Sendable {
        let url: URL
        let checksumURL: URL
    }
}

enum EngineError: LocalizedError {
    case unexpectedResponse(String)
    case missingChecksum(String)
    case checksumMismatch(String)
    case unpackFailed(String)
    case doesNotRun(String)
    case wrongSignature(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedResponse(let detail): return "The download server gave an unexpected answer (\(detail))."
        case .missingChecksum(let file): return "The publisher's checksum list does not mention \(file), so it was not installed."
        case .checksumMismatch(let file): return "\(file) did not match the publisher's checksum, so it was discarded."
        case .unpackFailed(let detail): return "The download could not be unpacked. \(detail)"
        case .doesNotRun(let name): return "The new \(name) would not start, so the previous copy is still in use."
        case .wrongSignature(let name): return "\(name) is not signed by its usual publisher, so it was discarded."
        }
    }
}

enum EngineInstaller {

    // MARK: - Looking up releases

    static func latestRelease(of tool: EngineTool) async throws -> EngineRelease {
        switch tool {
        case .ytdlp:
            // The unpacked build starts faster than the single-file one, which has to
            // extract itself on every launch.
            return try await gitHubRelease(of: tool, repository: "https://github.com/yt-dlp/yt-dlp",
                                           archive: "yt-dlp_macos.zip", checksums: "SHA2-256SUMS")
        case .deno:
            #if arch(arm64)
            let archive = "deno-aarch64-apple-darwin.zip"
            #else
            let archive = "deno-x86_64-apple-darwin.zip"
            #endif
            return try await gitHubRelease(of: tool, repository: "https://github.com/denoland/deno",
                                           archive: archive, checksums: "\(archive).sha256sum")
        case .ffmpeg:
            return try await ffmpegRelease()
        }
    }

    /// GitHub redirects /releases/latest to /releases/tag/<tag>, which gives the version
    /// without spending the anonymous API allowance.
    private static func gitHubRelease(of tool: EngineTool, repository: String,
                                      archive: String, checksums: String) async throws -> EngineRelease {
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
        return EngineRelease(
            tool: tool,
            version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
            archives: [.init(url: URL(string: "\(base)/\(archive)")!, checksumURL: URL(string: "\(base)/\(checksums)")!)],
            notesURL: notesURL
        )
    }

    /// The ffmpeg project publishes source code only. These static builds by Martin Riedl
    /// are native on both processors, signed, and offered at addresses meant for scripts
    /// (see "Scripting URLs" at https://ffmpeg.martin-riedl.de).
    private static func ffmpegRelease() async throws -> EngineRelease {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "amd64"
        #endif
        var request = URLRequest(url: URL(string:
            "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(architecture)/release/ffmpeg.zip")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Only the address is wanted here, not the 30 MB file behind it.
        let (_, response) = try await URLSession.shared.data(for: request, delegate: RedirectStopper())
        guard let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let address = URL(string: location, relativeTo: request.url)?.absoluteURL,
              address.scheme == "https", address.host == request.url?.host,
              let version = ffmpegVersion(inBuild: address.deletingLastPathComponent().lastPathComponent) else {
            throw EngineError.unexpectedResponse("no ffmpeg release")
        }

        let directory = address.deletingLastPathComponent()
        return EngineRelease(
            tool: .ffmpeg,
            version: version,
            // yt-dlp also needs ffprobe, which is packaged separately.
            archives: ["ffmpeg.zip", "ffprobe.zip"].map {
                .init(url: directory.appendingPathComponent($0),
                      checksumURL: directory.appendingPathComponent("\($0).sha256"))
            },
            notesURL: URL(string: "https://ffmpeg.org/index.html#news")!,
            signingTeam: "KU3N25YGLU"
        )
    }

    /// Build directories are named "<time>_<version>", for example "1795207104_9.1".
    static func ffmpegVersion(inBuild name: String) -> String? {
        let parts = name.split(separator: "_")
        guard parts.count == 2, parts[1].first?.isNumber == true,
              parts[1].allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return String(parts[1])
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
        let root = EngineLocator.managedDirectory.appendingPathComponent(release.tool.name, isDirectory: true)
        // Hidden until proven to work; EngineLocator ignores names that begin with a dot.
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }

        for (index, archive) in release.archives.enumerated() {
            let count = Double(release.archives.count)
            let archiveName = archive.url.lastPathComponent
            onStep(.downloading(Double(index) / count))

            let (checksumData, checksumResponse) = try await URLSession.shared.data(from: archive.checksumURL)
            try requireSuccess(checksumResponse)
            guard let expected = checksum(for: archiveName, in: String(decoding: checksumData, as: UTF8.self)) else {
                throw EngineError.missingChecksum(archiveName)
            }

            let observer = DownloadObserver { onStep(.downloading((Double(index) + $0) / count)) }
            let (temporary, response) = try await URLSession.shared.download(from: archive.url, delegate: observer)
            defer { try? files.removeItem(at: temporary) }
            try requireSuccess(response)

            onStep(.verifying)
            guard try sha256(of: temporary) == expected else {
                throw EngineError.checksumMismatch(archiveName)
            }
            let unpack = try EngineLocator.run("/usr/bin/ditto", ["-x", "-k", temporary.path, staging.path], timeout: 300)
            guard unpack.status == 0 else { throw EngineError.unpackFailed(unpack.error) }
        }

        // A checksum from the same server only proves the download is intact. The signature
        // proves who built it.
        if let team = release.signingTeam {
            for archive in release.archives {
                let program = archive.url.deletingPathExtension().lastPathComponent
                guard isSigned(staging.appendingPathComponent(program), byTeam: team) else {
                    throw EngineError.wrongSignature(program)
                }
            }
        }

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

    // MARK: - Signatures

    /// Whether the file is intact and signed with this team's Developer ID certificate.
    static func isSigned(_ file: URL, byTeam team: String) -> Bool {
        // The two field numbers are Apple's markers for Developer ID certificates.
        let rule = "anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(team)\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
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
}

/// Hands back a redirect instead of following it.
private final class RedirectStopper: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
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
