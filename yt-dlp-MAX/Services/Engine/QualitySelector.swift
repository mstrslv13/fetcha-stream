//
//  QualitySelector.swift
//
//  Turns the quality setting into yt-dlp's -f argument.
//

import Foundation

enum QualitySelector {
    /// - Parameters:
    ///   - quality: "best", "worst" or a height such as "1080p".
    ///   - canMerge: whether ffmpeg is available. Without it, separate video and audio
    ///     streams cannot be joined, so a single file that has both is preferred.
    ///
    /// Every selector ends in a plain fallback, so a site that offers nothing at the
    /// requested quality still yields a file instead of an error.
    static func selector(quality: String, canMerge: Bool) -> String {
        if quality == "worst" {
            return canMerge ? "worstvideo*+worstaudio/worst/best" : "worst/best"
        }
        let height = Int(quality.replacingOccurrences(of: "p", with: ""))
        let limit = height.map { "[height<=\($0)]" } ?? ""
        let single = height == nil ? ["best"] : ["best\(limit)", "best"]
        let merged = height == nil ? ["bestvideo*+bestaudio"] : ["bestvideo*\(limit)+bestaudio"]
        let choices = canMerge ? merged + [single[0], "bestvideo*+bestaudio", "best"] : single + ["bestvideo*+bestaudio"]
        var seen = Set<String>()
        return choices.filter { seen.insert($0).inserted }.joined(separator: "/")
    }
}
