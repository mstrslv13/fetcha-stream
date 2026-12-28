//
//  EngineTool.swift
//
//  The command-line tools Fetcha depends on, and what is known about each copy.
//  EngineTool, EngineLocator and EngineInstaller use system frameworks only and nothing
//  else from the app, so CI can compile and exercise it on its own (see ci/EngineCheck).
//

import Foundation

enum EngineTool: String, CaseIterable, Identifiable, Codable, Sendable {
    case ytdlp = "yt-dlp"
    case deno
    case ffmpeg

    var id: String { rawValue }

    /// Name of the executable.
    var name: String { rawValue }

    var purpose: String {
        switch self {
        case .ytdlp: return "Finds and downloads the media"
        case .deno: return "Solves YouTube's JavaScript challenges for yt-dlp"
        case .ffmpeg: return "Merges video with audio and converts files"
        }
    }

    var versionArgument: String {
        self == .ffmpeg ? "-version" : "--version"
    }

    /// Extracts the version from the first line the tool prints.
    /// yt-dlp: "2026.12.12"; deno: "deno 2.9.10 (stable, ...)"; ffmpeg: "ffmpeg version 8.0 Copyright ..."
    func parseVersion(_ firstLine: String) -> String? {
        let words = firstLine.split(separator: " ").map(String.init)
        switch self {
        case .ytdlp: return words.first
        case .deno: return words.count > 1 && words[0] == "deno" ? words[1] : nil
        case .ffmpeg:
            guard words.count > 2, words[1] == "version" else { return nil }
            // Builders append their name, as in "9.1-https://www.martin-riedl.de"
            return words[2].first?.isNumber == true ? String(words[2].prefix { $0 != "-" }) : words[2]
        }
    }
}

/// Where a copy of a tool came from, which decides who is responsible for updating it.
enum EngineOrigin: String, Codable, Sendable {
    case chosen      // the user picked this exact file
    case managed     // downloaded, verified and updated by Fetcha
    case homebrew    // installed by Homebrew
    case system      // found elsewhere on the search path (MacPorts, pip, ...)
    case bundled     // shipped inside the app; cannot be updated separately

    var label: String {
        switch self {
        case .chosen: return "Chosen by you"
        case .managed: return "Kept up to date by Fetcha"
        case .homebrew: return "Installed by Homebrew"
        case .system: return "Installed on this Mac"
        case .bundled: return "Bundled with the app"
        }
    }
}

struct EngineInstallation: Equatable, Sendable {
    let tool: EngineTool
    let path: String
    let version: String
    let origin: EngineOrigin
}

enum EngineVersion {
    /// Compares dotted versions number by number, so 2.10 is newer than 2.9. A suffix such
    /// as "_1" (a Homebrew revision) counts as a further number.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = numbers(candidate), b = numbers(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int] {
        version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
}
