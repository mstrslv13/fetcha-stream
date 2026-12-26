//  Exercises the engine code on a real Mac without the app around it: version and link
//  logic, a verified install of yt-dlp and Deno, and one complete download.
//  Usage: engine-check <url-of-a-media-file> <expected-sha256>

import Foundation

var failures = 0
func check(_ condition: Bool, _ what: String) {
    print(condition ? "ok   \(what)" : "FAIL \(what)")
    if !condition { failures += 1 }
}

check(EngineVersion.isNewer("2026.12.12", than: "2025.08.22"), "newer date wins")
check(EngineVersion.isNewer("2.10.0", than: "2.9.10"), "2.10 is newer than 2.9")
check(!EngineVersion.isNewer("8.0", than: "8.0.0"), "8.0 equals 8.0.0")
check(EngineTool.deno.parseVersion("deno 2.9.10 (stable, release, aarch64-apple-darwin)") == "2.9.10", "deno version")
check(EngineTool.ffmpeg.parseVersion("ffmpeg version 8.0 Copyright (c) 2000-2025") == "8.0", "ffmpeg version")

let hash = String(repeating: "a", count: 64)
check(EngineInstaller.checksum(for: "yt-dlp_macos", in: "\(hash)  yt-dlp_macos.zip") == nil, "checksum needs the exact name")
check(EngineInstaller.checksum(for: "yt-dlp_macos.zip", in: "\(hash)  yt-dlp_macos.zip\n") == hash, "checksum found")
check(EngineInstaller.parseHomebrewOutdated(#"{"formulae":[{"name":"ffmpeg","current_version":"9.0"}],"casks":[]}"#) == ["ffmpeg": "9.0"], "Homebrew report")

check(LinkFinder.links(in: "see https://a.example/x;y and youtu.be/abc https://a.example/x;y").count == 2, "links found once each")
check(LinkFinder.links(in: "nothing here").isEmpty, "plain text has no links")

for tool in [EngineTool.ytdlp, .deno] {
    guard let release = try await EngineInstaller.latestRelease(of: tool) else { fatalError("no release") }
    let installed = try await EngineInstaller.install(release) { _ in }
    check(installed.version == release.version, "\(tool.name) \(release.version) installed and runs")
    let best = EngineLocator.best(tool)
    check(best.map { !EngineVersion.isNewer(release.version, than: $0.version) } ?? false, "\(tool.name) in use: \(best?.version ?? "none") from \(best?.origin.rawValue ?? "-")")
}

if EngineInstaller.brewPath != nil {
    let update = try EngineInstaller.homebrewUpdate(for: .ffmpeg)
    print("     Homebrew ffmpeg update: \(update ?? "none")")
}

let ytdlp = EngineLocator.best(.ytdlp)!, deno = EngineLocator.best(.deno)!
let environment = EngineLocator.environment(prepending: [(deno.path as NSString).deletingLastPathComponent])
let verbose = try EngineLocator.run(ytdlp.path, ["--verbose"], timeout: 120, environment: environment)
let runtimes = verbose.error.split(separator: "\n").first { $0.contains("JS runtimes") } ?? "no JS runtimes line"
check(runtimes.contains("deno"), "yt-dlp sees Deno: \(runtimes)")

let arguments = CommandLine.arguments
if arguments.count == 3 {
    for quality in ["best", "1080p", "worst"] {
        for canMerge in [true, false] {
            let selector = QualitySelector.selector(quality: quality, canMerge: canMerge)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file = folder.appendingPathComponent("out.mp4")
            let result = try EngineLocator.run(ytdlp.path, ["-f", selector, "-o", file.path, arguments[1]], timeout: 120, environment: environment)
            let digest = try? EngineInstaller.sha256(of: file)
            check(result.status == 0 && digest == arguments[2], "download with \(selector)\(result.status == 0 ? "" : "\n\(result.error)")")
        }
    }
}

print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
