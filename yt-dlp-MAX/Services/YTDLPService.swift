import Foundation
import Combine
import SwiftUI

class YTDLPService {
    private let preferences = AppPreferences.shared

    // MARK: - Tools

    private static var hasReportedMissingFFmpeg = false
    private static var hasWarnedAboutMissingJSRuntime = false

    private func getYTDLPPath() throws -> String {
        guard let tool = EngineRegistry.shared.current(.ytdlp) else { throw YTDLPError.ytdlpNotFound }
        return tool.path
    }

    private func findFFmpeg() -> String? {
        EngineRegistry.shared.current(.ffmpeg)?.path
    }

    /// Arguments that let yt-dlp use the browser session the user selected.
    private func cookieArguments() -> [String] {
        switch preferences.cookieSource {
        case "safari", "chrome", "brave", "firefox", "edge":
            return ["--cookies-from-browser", preferences.cookieSource]
        case "file":
            if let path = UserDefaults.standard.string(forKey: "cookieFilePath"),
               let validated = InputValidator.validateCookiePath(path) {
                return ["--cookies", validated]
            }
            PersistentDebugLogger.shared.log("Cookie file validation failed", level: .warning)
            return []
        default:
            return []
        }
    }

    /// Logs yt-dlp's warnings and tells the user once when no JavaScript runtime was found.
    private func reportYTDLPWarnings(_ stderrText: String) {
        for line in stderrText.split(whereSeparator: \.isNewline) where line.contains("WARNING") {
            PersistentDebugLogger.shared.log("yt-dlp warning", level: .warning, details: String(line))
        }

        if stderrText.contains("No supported JavaScript runtime could be found"),
           !Self.hasWarnedAboutMissingJSRuntime {
            Self.hasWarnedAboutMissingJSRuntime = true
            Task { @MainActor in
                AppNotificationCenter.shared.addNotification(
                    type: .dependency,
                    title: "Deno is needed for YouTube",
                    message: "yt-dlp could not find a JavaScript runtime, so most YouTube formats are unavailable. " +
                        "Open Preferences > Engine to install it."
                )
            }
        }
    }

    /// Builds a -f selector that tries the exact format the user picked first, then falls
    /// back to the closest equivalent instead of failing.
    ///
    /// Format IDs come from an earlier metadata request and are not guaranteed to exist when
    /// the download starts: YouTube offers different formats to different clients and
    /// sessions. A bare format ID therefore failed with "Requested format is not available"
    /// whenever the ID had disappeared.
    static func formatSelector(for format: VideoFormat) -> String {
        let id = format.format_id
        let hasVideo = format.vcodec != nil && format.vcodec != "none"
        let hasAudio = format.acodec != nil && format.acodec != "none"

        var choices: [String] = format.needsAudioMerge ? ["\(id)+bestaudio", id] : [id]

        if let height = format.height, height > 0 {
            choices += ["bestvideo*[height<=\(height)]+bestaudio", "best[height<=\(height)]"]
        } else if hasAudio && !hasVideo {
            choices.append("bestaudio")
        }

        choices += ["bestvideo*+bestaudio", "best"]
        return choices.joined(separator: "/")
    }

    // MARK: - Looking up links

    enum LookupResult {
        case video(VideoInfo)
        case playlist(PlaylistConfirmationView.PlaylistInfo)
    }

    /// Finds out what a link points at with a single yt-dlp call. A video comes back with its
    /// full details, a playlist with a flat list of its entries.
    func lookUp(_ urlString: String, includePlaylist: Bool, limit: Int) async throws -> LookupResult {
        let url = sanitizeURL(urlString)
        guard !url.isEmpty else { throw YTDLPError.processFailed("That is not a valid link.") }

        var arguments = ["--dump-single-json", "--flat-playlist"]
        arguments += includePlaylist
            ? ["--yes-playlist", "--playlist-items", "1-\(max(1, limit))"]
            : ["--no-playlist", "--playlist-items", "1"]
        arguments += cookieArguments() + [url]

        PersistentDebugLogger.shared.log("Looking up link", level: .info, details: "URL: \(url)")
        let data = try await runYTDLP(arguments, timeout: 90)
        return try Self.parseLookup(data)
    }

    /// Full details for one video. A playlist link yields its first entry.
    func fetchMetadata(for urlString: String) async throws -> VideoInfo {
        switch try await lookUp(urlString, includePlaylist: false, limit: 1) {
        case .video(let info):
            return info
        case .playlist(let list):
            guard let first = list.videos.first else { throw YTDLPError.processFailed("This playlist is empty.") }
            return first
        }
    }

    static func parseLookup(_ data: Data) throws -> LookupResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YTDLPError.invalidJSON("yt-dlp did not return JSON")
        }
        guard json["_type"] as? String == "playlist" else {
            do {
                return .video(try JSONDecoder().decode(VideoInfo.self, from: data))
            } catch {
                PersistentDebugLogger.shared.log("Failed to decode metadata", level: .error, details: "\(error)")
                throw YTDLPError.invalidJSON("\(error)")
            }
        }

        let videos = (json["entries"] as? [[String: Any]] ?? []).compactMap { entry -> VideoInfo? in
            // Private and deleted entries have no title.
            guard let title = entry["title"] as? String,
                  let url = entry["url"] as? String ?? entry["webpage_url"] as? String else { return nil }
            return VideoInfo(
                title: title,
                uploader: entry["uploader"] as? String ?? entry["channel"] as? String,
                duration: entry["duration"] as? Double,
                webpage_url: url,
                thumbnail: entry["thumbnail"] as? String
                    ?? (entry["thumbnails"] as? [[String: Any]])?.last?["url"] as? String,
                formats: nil,
                description: entry["description"] as? String,
                upload_date: entry["upload_date"] as? String,
                timestamp: entry["timestamp"] as? Double,
                view_count: entry["view_count"] as? Int,
                like_count: entry["like_count"] as? Int,
                channel_id: entry["channel_id"] as? String,
                uploader_id: entry["uploader_id"] as? String,
                uploader_url: entry["uploader_url"] as? String
            )
        }
        return .playlist(PlaylistConfirmationView.PlaylistInfo(
            title: json["title"] as? String ?? "Untitled Playlist",
            uploader: json["uploader"] as? String ?? json["channel"] as? String,
            videoCount: videos.count,
            videos: videos,
            playlistId: json["id"] as? String
        ))
    }

    /// Runs yt-dlp to completion off the calling thread and returns its standard output.
    private func runYTDLP(_ arguments: [String], timeout: TimeInterval) async throws -> Data {
        let result = try await Task.detached(priority: .userInitiated) { [self] in
            try EngineLocator.run(getYTDLPPath(), arguments, timeout: timeout,
                                  environment: EngineRegistry.shared.environment())
        }.value
        reportYTDLPWarnings(result.error)
        guard result.status == 0 else {
            PersistentDebugLogger.shared.log("yt-dlp failed", level: .error, details: "Exit code: \(result.status)\n\(result.error)")
            throw YTDLPError.processFailed(result.error)
        }
        return Data(result.output.utf8)
    }

    // MARK: - Downloading

    func downloadVideo(url: String, format: VideoFormat?, outputPath: String, downloadTask: QueueDownloadTask) async throws {
        let ytdlpPath = try getYTDLPPath()
        
        PersistentDebugLogger.shared.log("Queue download starting", level: .info, details: "URL: \(url)")
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ytdlpPath)
        
        // Build arguments properly
        var arguments: [String] = []
        
        // CRITICAL: Never download playlists, only single videos
        arguments.append("--no-playlist")
        
        // Merging, embedding and converting all need ffmpeg. Asking for them without it makes
        // yt-dlp report failure after the file has already been downloaded.
        let hasFFmpeg = findFFmpeg() != nil

        // Handle audio-only downloads
        if preferences.downloadAudio && !hasFFmpeg {
            arguments.append(contentsOf: ["-f", "bestaudio/best"])
        } else if preferences.downloadAudio {
            arguments.append("-x")  // Extract audio
            arguments.append("--audio-format")
            arguments.append(preferences.audioFormat)
            PersistentDebugLogger.shared.log("Audio-only mode", level: .info, details: "Format: \(preferences.audioFormat)")
        } else {
            // Add format selection if specified
            if let format = format {
                // The chosen format first, then the closest equivalent, so a format ID that
                // is no longer offered degrades gracefully instead of failing the download
                let formatArg = Self.formatSelector(for: format)
                PersistentDebugLogger.shared.log("Format selector", level: .info, details: formatArg)
                arguments.append(contentsOf: ["-f", formatArg])
            } else {
                arguments.append(contentsOf: ["-f", QualitySelector.selector(
                    quality: preferences.defaultVideoQuality,
                    canMerge: hasFFmpeg
                )])
            }
        }
        
        // Set output path - outputPath should already be correctly determined by DownloadQueue
        // based on format type and user preferences (separate locations for audio/video)
        let downloadPath = outputPath.isEmpty ? preferences.resolvedDownloadPath : outputPath
        PersistentDebugLogger.shared.log("Download path", level: .info, details: "Using path: \(downloadPath)")
        
        var outputTemplate = downloadPath
        
        // Add subfolder if enabled
        if preferences.createSubfolders && !preferences.subfolderTemplate.isEmpty {
            outputTemplate += "/\(preferences.subfolderTemplate)"
        }
        
        // Add naming template
        outputTemplate += "/\(preferences.namingTemplate)"
        
        // Handle auto-increment for duplicate filenames if enabled
        if preferences.autoIncrementFilenames {
            // First, try to get the actual filename that would be used
            if let actualFilename = await getActualFilename(url: url, template: outputTemplate) {
                let incrementedPath = getIncrementedFilePath(actualFilename)
                
                // If the path changed, we need to use a fixed output path instead of template
                if incrementedPath != actualFilename {
                    // Replace the template with the actual incremented path
                    // Remove the last template argument and add the fixed path
                    if let templateIndex = arguments.lastIndex(of: outputTemplate) {
                        arguments.remove(at: templateIndex)
                        arguments.remove(at: templateIndex - 1) // Remove "-o" as well
                    }
                    arguments.append(contentsOf: ["-o", incrementedPath])
                    PersistentDebugLogger.shared.log(
                        "Auto-increment active", 
                        level: .info, 
                        details: "Using incremented path: \(incrementedPath)"
                    )
                } else {
                    PersistentDebugLogger.shared.log("Output template", level: .info, details: outputTemplate)
                    arguments.append(contentsOf: ["-o", outputTemplate])
                }
            } else {
                // Fallback: couldn't determine filename, use yt-dlp's --no-overwrites
                PersistentDebugLogger.shared.log("Output template", level: .info, details: outputTemplate)
                arguments.append(contentsOf: ["-o", outputTemplate])
                arguments.append("--no-overwrites")
                PersistentDebugLogger.shared.log(
                    "Auto-increment fallback", 
                    level: .info, 
                    details: "Using yt-dlp's --no-overwrites"
                )
            }
        } else {
            PersistentDebugLogger.shared.log("Output template", level: .info, details: outputTemplate)
            arguments.append(contentsOf: ["-o", outputTemplate])
        }
        
        // Apply filename sanitization options
        if preferences.removeSpecialCharacters {
            arguments.append("--restrict-filenames")
            PersistentDebugLogger.shared.log("Using restricted filenames (remove special characters)", level: .info)
        }
        
        if preferences.replaceSpacesWithUnderscores {
            // This is handled by --restrict-filenames when enabled
            // or we can use --replace-in-metadata but that's for metadata not filenames
            // For now, this will be handled by --restrict-filenames which also replaces spaces
            if !preferences.removeSpecialCharacters {
                arguments.append("--restrict-filenames")
                PersistentDebugLogger.shared.log("Replacing spaces with underscores", level: .info)
            }
        }
        
        if preferences.limitFilenameLength {
            // yt-dlp automatically limits filenames to filesystem limits
            // We can add --trim-filenames to enforce a specific limit
            arguments.append(contentsOf: ["--trim-filenames", "200"])
            PersistentDebugLogger.shared.log("Limiting filename length to 200 characters", level: .info)
        }
        
        // Add progress and debugging output
        arguments.append(contentsOf: [
            "--newline",
            "--progress",
            "--verbose",
            "--no-mtime"  // Don't set file modification time (can cause issues)
        ])
        
        // Explicitly set ffmpeg location if found
        if let ffmpegPath = findFFmpeg() {
            arguments.append(contentsOf: ["--ffmpeg-location", ffmpegPath])
        } else {
            PersistentDebugLogger.shared.log("FFmpeg not found - features limited", level: .warning, details: "Thumbnail embedding and format merging will not work")
            PersistentDebugLogger.shared.log("WARNING: ffmpeg not found, video/audio merging and thumbnail embedding will fail", level: .warning)
            
            if !Self.hasReportedMissingFFmpeg {
                Self.hasReportedMissingFFmpeg = true
                Task { @MainActor in
                    AppNotificationCenter.shared.addNotification(
                        type: .dependency,
                        title: "ffmpeg is missing",
                        message: "Downloads continue, but at lower quality on sites that keep video and audio separate. " +
                            "Open Preferences > Engine to install it."
                    )
                }
            }
        }
        
        // Only set merge format for video downloads
        if !preferences.downloadAudio && hasFFmpeg {
            arguments.append(contentsOf: ["--merge-output-format", "mp4"])
        }
        
        // Add rate limit if set
        if preferences.rateLimitKbps > 0 {
            arguments.append(contentsOf: ["-r", "\(preferences.rateLimitKbps)K"])
        }
        
        // Add retry attempts
        if preferences.retryAttempts > 0 {
            arguments.append(contentsOf: ["--retries", "\(preferences.retryAttempts)"])
        }
        
        // Keep original files if requested
        if preferences.keepOriginalFiles {
            arguments.append("-k")
        }
        
        // Handle thumbnails
        if preferences.embedThumbnail && hasFFmpeg {
            // Embed thumbnail in the video file
            arguments.append("--embed-thumbnail")
            // Also write thumbnail separately for history
            arguments.append("--write-thumbnail")
        } else {
            // Still write thumbnail separately for display in history/queue
            arguments.append("--write-thumbnail")
        }
        
        // Add metadata
        if hasFFmpeg { arguments.append("--add-metadata") }
        
        // Embed subtitles if requested
        if preferences.embedSubtitles && hasFFmpeg {
            arguments.append("--embed-subs")
            arguments.append(contentsOf: ["--sub-langs", preferences.subtitleLanguages])
        }
        
        arguments += cookieArguments()
        
        // Validate and add the URL last
        let sanitizedURL = sanitizeURL(url)
        guard !sanitizedURL.isEmpty else {
            Task {
                await MainActor.run {
                    downloadTask.errorMessage = "Invalid URL provided"
                    downloadTask.status = .failed
                }
            }
            throw YTDLPError.processFailed("Invalid URL provided")
        }
        arguments.append(sanitizedURL)
        
        process.arguments = arguments
        
        // Log the full command being executed (with proper escaping)
        let safeArgs: [String] = arguments.map { arg in
            if arg.contains(" ") || arg.contains("'") || arg.contains("\"") || 
               arg.contains(";") || arg.contains("&") || arg.contains("|") || 
               arg.contains("$") || arg.contains("`") {
                return "'\(arg.replacingOccurrences(of: "'", with: "'\\'\''"))'"
            } else {
                return arg
            }
        }
        _ = "\(ytdlpPath) \(safeArgs.joined(separator: " "))"
        PersistentDebugLogger.shared.log("Starting download", level: .info, details: "URL: \(sanitizedURL)")
        
        // Same PATH as every other yt-dlp call (Homebrew, Deno, etc.)
        process.environment = EngineRegistry.shared.environment()
        
        // Set up pipes
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        
        let lastError = LastError()

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            
            if let output = String(data: data, encoding: .utf8) {
                for line in output.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        // Always handle errors and warnings
                        if trimmed.contains("ERROR") {
                            PersistentDebugLogger.shared.log("Download error", level: .error, details: trimmed)
                        } else if trimmed.contains("WARNING") {
                            PersistentDebugLogger.shared.log("Download warning", level: .warning, details: trimmed)
                        }
                        
                        // Capture important file paths
                        if trimmed.contains("[download] Destination:") {
                            if let range = trimmed.range(of: "Destination: ") {
                                let filePath = String(trimmed[range.upperBound...])
                                Task { @MainActor in
                                    downloadTask.actualFilePath = URL(fileURLWithPath: filePath)
                                }
                                PersistentDebugLogger.shared.log("Output file", level: .info, details: filePath)
                            }
                        } else if trimmed.contains("[Merger] Merging formats into") {
                            // Capture merged file path
                            if let range = trimmed.range(of: "into \"") {
                                let afterInto = String(trimmed[range.upperBound...])
                                if let endRange = afterInto.range(of: "\"") {
                                    let filePath = String(afterInto[..<endRange.lowerBound])
                                    Task { @MainActor in
                                        downloadTask.actualFilePath = URL(fileURLWithPath: filePath)
                                    }
                                    PersistentDebugLogger.shared.log("Merged file", level: .info, details: filePath)
                                }
                            }
                            PersistentDebugLogger.shared.log("Merging formats", level: .info, details: "Processing audio/video merge")
                            Task { @MainActor in
                                downloadTask.downloadStatus = "Merging"
                            }
                        }
                        
                        // Handle download progress
                        else if trimmed.contains("[download]") {
                            self.parseProgress(line: trimmed, for: downloadTask)
                            
                            // Only log significant download events
                            if trimmed.contains("100%") || 
                               trimmed.contains("has already been downloaded") ||
                               trimmed.contains("Resuming download") ||
                               trimmed.contains("Downloading") && trimmed.contains("of") {
                                // Log download start (contains total size)
                                if trimmed.contains("Downloading") && trimmed.contains("of") {
                                    PersistentDebugLogger.shared.log("Download started", level: .info, details: trimmed)
                                } else {
                                    PersistentDebugLogger.shared.log("Download status", level: .info, details: trimmed)
                                }
                            }
                            // Skip verbose progress like "23.4% of ~ 21.73MiB at 317.41KiB/s ETA 01:08"
                        }
                        
                        // Handle ffmpeg/merger events (only significant ones)
                        else if trimmed.contains("[ffmpeg]") {
                            if trimmed.contains("Adding metadata") || 
                               trimmed.contains("Deleting original") {
                                PersistentDebugLogger.shared.log("Post-processing", level: .info, details: trimmed)
                            }
                            // Skip frame-by-frame output
                        }
                        
                        // Handle audio extraction
                        else if trimmed.contains("[ExtractAudio]") {
                            PersistentDebugLogger.shared.log("Audio extraction", level: .info, details: trimmed)
                        }
                        
                        // Handle other significant events
                        else if trimmed.contains("Extracting URL") || 
                                trimmed.contains("[youtube]") && trimmed.contains("Downloading") ||
                                trimmed.contains("Writing video metadata") ||
                                trimmed.contains("Writing thumbnail") {
                            PersistentDebugLogger.shared.log("Processing", level: .info, details: trimmed)
                        }
                        
                        // Skip debug output and verbose info
                        else if !trimmed.contains("[debug]") && 
                                !trimmed.contains("frame=") && 
                                !trimmed.contains("size=") &&
                                !trimmed.contains("time=") &&
                                !trimmed.contains("bitrate=") &&
                                !trimmed.contains("speed=") {
                            // Skip other status messages for performance
                        }
                    }
                }
            }
        }
        
        // Read stderr with smart filtering
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            
            if let error = String(data: data, encoding: .utf8) {
                for line in error.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        // Check for cookie extraction messages
                        if trimmed.contains("Extracted") && trimmed.contains("cookies from") {
                            // Parse cookie extraction success
                            if let browserRange = trimmed.range(of: "cookies from "),
                               let countRange = trimmed.range(of: "Extracted ") {
                                let afterFrom = String(trimmed[browserRange.upperBound...])
                                let browser = afterFrom.split(separator: " ").first.map(String.init) ?? "browser"
                                let beforeCookies = String(trimmed[countRange.upperBound..<trimmed.range(of: " cookies")!.lowerBound])
                                let count = Int(beforeCookies)
                                
                                PersistentDebugLogger.shared.log("Cookie extraction success", level: .success, details: trimmed)
                                Task { @MainActor in
                                    AppNotificationCenter.shared.notifyCookieSuccess(browser: browser.capitalized, count: count)
                                }
                            }
                        } else if trimmed.contains("unable to extract cookies") || trimmed.contains("Failed to extract cookies") {
                            // Parse cookie extraction failure
                            var browser = "browser"
                            if trimmed.contains("from ") {
                                if let range = trimmed.range(of: "from ") {
                                    let afterFrom = String(trimmed[range.upperBound...])
                                    browser = afterFrom.split(separator: " ").first.map(String.init) ?? "browser"
                                }
                            }
                            
                            var reason: String? = nil
                            if trimmed.contains("browser is not installed") {
                                reason = "\(browser.capitalized) is not installed on this system"
                            } else if trimmed.contains("could not find") {
                                reason = "\(browser.capitalized) profile not found"
                            } else if trimmed.contains("permission") {
                                reason = "Permission denied accessing \(browser.capitalized) cookies"
                            } else if trimmed.contains("close") || trimmed.contains("running") {
                                reason = "Please close \(browser.capitalized) and try again"
                            }
                            
                            PersistentDebugLogger.shared.log("Cookie extraction failed", level: .error, details: trimmed)
                            Task { @MainActor in
                                AppNotificationCenter.shared.notifyCookieFailure(browser: browser.capitalized, reason: reason)
                            }
                        } else if trimmed.contains("cookie") && trimmed.contains("WARNING") {
                            // Cookie-related warnings
                            var browser = "browser"
                            if trimmed.contains("from ") {
                                if let range = trimmed.range(of: "from ") {
                                    let afterFrom = String(trimmed[range.upperBound...])
                                    browser = afterFrom.split(separator: " ").first.map(String.init) ?? "browser"
                                }
                            }
                            
                            PersistentDebugLogger.shared.log("Cookie warning", level: .warning, details: trimmed)
                            Task { @MainActor in
                                AppNotificationCenter.shared.notifyCookieWarning(browser: browser.capitalized, message: trimmed)
                            }
                        }
                        // Always log errors
                        else if trimmed.contains("ERROR") || trimmed.contains("error:") {
                            PersistentDebugLogger.shared.log("Error", level: .error, details: trimmed)
                            
                            if let range = trimmed.range(of: "ERROR: ") {
                                lastError.text = String(trimmed[range.upperBound...])
                            }
                        }
                        // Always log warnings
                        else if trimmed.contains("WARNING") {
                            PersistentDebugLogger.shared.log("Warning", level: .warning, details: trimmed)
                        }
                        // Filter debug output - only log important debug messages
                        else if trimmed.contains("[debug]") {
                            // Skip all debug output for performance
                        }
                        // Skip ffmpeg frame-by-frame progress
                        else if trimmed.contains("frame=") || 
                                trimmed.contains("size=") || 
                                trimmed.contains("time=") ||
                                trimmed.contains("bitrate=") ||
                                trimmed.contains("speed=") {
                            // Skip verbose ffmpeg output
                        }
                        // Log other potentially important stderr output
                        else if trimmed.contains("ffmpeg") {
                            // Only log significant ffmpeg events
                            if trimmed.contains("Output") || 
                               trimmed.contains("Input") ||
                               trimmed.contains("Stream mapping") {
                                PersistentDebugLogger.shared.log("FFmpeg", level: .info, details: trimmed)
                            }
                        }
                        else if trimmed.contains("http") || trimmed.contains("https") {
                            // Skip verbose HTTP traffic unless it's an error
                            if trimmed.contains("403") || trimmed.contains("404") || trimmed.contains("500") {
                                PersistentDebugLogger.shared.log("HTTP Error", level: .warning, details: trimmed)
                            }
                        }
                        // Skip other output for performance
                    }
                }
            }
        }
        
        // Start the process. Checking for a pause or cancel, launching, and storing the
        // process happen together on the main actor, so a stop is never missed and
        // terminate() is never called on a process that has not been launched.
        do {
            try await MainActor.run {
                guard !downloadTask.stoppedByUser else { throw CancellationError() }
                try process.run()
                downloadTask.downloadTask?.process = process
                downloadTask.downloadStatus = "Downloading"
            }
            PersistentDebugLogger.shared.log("Download process started", level: .success)
        } catch is CancellationError {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            throw CancellationError()
        } catch {
            PersistentDebugLogger.shared.log("Failed to start download", level: .error, details: error.localizedDescription)
            throw error
        }
        
        // Wait for completion without tying up one of Swift's few concurrency threads
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                process.waitUntilExit()
                continuation.resume()
            }
        }
        
        // Clean up handlers
        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil
        
        // Check result
        if process.terminationStatus == 0 {
            PersistentDebugLogger.shared.log("Download completed successfully", level: .success)
            
            // If actualFilePath wasn't captured from output, try to find the downloaded file
            if downloadTask.actualFilePath == nil {
                let outputDir = URL(fileURLWithPath: outputPath)
                let videoTitle = downloadTask.title
                
                PersistentDebugLogger.shared.log("Searching for downloaded file", level: .info, details: "Title: \(videoTitle), Dir: \(outputPath)")
                
                // Try to find the downloaded file in the output directory
                if let contents = try? FileManager.default.contentsOfDirectory(at: outputDir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) {
                    // Sort by creation date to get the most recent file
                    let sortedFiles = contents.filter { !$0.hasDirectoryPath }.sorted { url1, url2 in
                        let date1 = (try? url1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                        let date2 = (try? url2.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                        return date1 > date2
                    }
                    
                    // First try to find a file that contains parts of the video title
                    var downloadedFile: URL? = nil
                    
                    // Clean the title for matching
                    let cleanTitle = videoTitle
                        .replacingOccurrences(of: "[", with: "")
                        .replacingOccurrences(of: "]", with: "")
                        .replacingOccurrences(of: "(", with: "")
                        .replacingOccurrences(of: ")", with: "")
                        .replacingOccurrences(of: "#", with: "")
                    
                    // Try to find by title parts
                    let titleWords = cleanTitle.split(separator: " ").prefix(3).map(String.init)
                    downloadedFile = sortedFiles.first { url in
                        let filename = url.lastPathComponent.lowercased()
                        return !filename.contains(".part") && 
                               titleWords.contains { word in filename.contains(word.lowercased()) }
                    }
                    
                    // If not found, get the most recent video file
                    if downloadedFile == nil {
                        downloadedFile = sortedFiles.first { url in
                            let ext = url.pathExtension.lowercased()
                            return ["mp4", "webm", "mkv", "avi", "mov", "flv", "mp3", "m4a", "opus", "wav", "aac"].contains(ext)
                        }
                    }
                    
                    if let foundFile = downloadedFile {
                        await MainActor.run {
                            downloadTask.actualFilePath = foundFile
                        }
                        PersistentDebugLogger.shared.log("Found downloaded file", level: .info, details: foundFile.path)
                    } else {
                        PersistentDebugLogger.shared.log("Could not find downloaded file", level: .warning, details: "Searched in: \(outputPath)")
                    }
                }
            }
            
            // Apply post-processing if enabled
            if AppPreferences.shared.enablePostProcessing, 
               let filePath = downloadTask.actualFilePath {
                await postProcessFile(filePath, downloadTask: downloadTask)
            }
            
            // Extract audio if enabled (after post-processing if that was enabled)
            if AppPreferences.shared.enableAudioExtraction {
                // Use the post-processed file if available, otherwise the original
                if let actualFile = downloadTask.actualFilePath {
                    extractAudio(from: actualFile, for: downloadTask)
                } else {
                    PersistentDebugLogger.shared.log("Cannot extract audio - file path not found", level: .warning)
                }
                
                // Wait a moment for extraction to complete
                try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds
            }
            
            // Try to find and save thumbnail for history
            if let actualFile = downloadTask.actualFilePath {
                let thumbnailPath = findThumbnailFile(for: actualFile)
                if let thumbnail = thumbnailPath {
                    // Save thumbnail path or convert to base64 for storage
                    await MainActor.run {
                        // Store local thumbnail path instead of URL for reliability
                        downloadTask.videoInfo.thumbnail = thumbnail.path
                    }
                    PersistentDebugLogger.shared.log("Found thumbnail file", level: .info, details: thumbnail.lastPathComponent)
                }
            }
            
            await MainActor.run {
                downloadTask.progress = 1.0
                downloadTask.downloadStatus = "Completed"
                downloadTask.status = .completed
            }
        } else {
            let errorMsg = "Download failed with exit code: \(process.terminationStatus)"
            PersistentDebugLogger.shared.log(errorMsg, level: .error)
            
            // Read any remaining error output
            let finalError = errorPipe.fileHandleForReading.readDataToEndOfFile()
            if let errorStr = String(data: finalError, encoding: .utf8), !errorStr.isEmpty {
                PersistentDebugLogger.shared.log("Final error", level: .error, details: errorStr)
            }
            
            await MainActor.run {
                // DownloadQueue sets the status: only it knows whether the user stopped this
                downloadTask.downloadStatus = "Failed"
            }
            
            throw YTDLPError.processFailed(lastError.text ?? errorMsg)
        }
    }
    
    // Post-process downloaded file with ffmpeg
    private func postProcessFile(_ filePath: URL, downloadTask: QueueDownloadTask) async {
        let preferences = AppPreferences.shared
        let targetContainer = preferences.preferredContainer
        
        // Check if file already has the target extension
        if filePath.pathExtension.lowercased() == targetContainer.lowercased() {
            PersistentDebugLogger.shared.log("File already in target format", level: .info, details: targetContainer)
            return
        }
        
        // Update status
        await MainActor.run {
            downloadTask.downloadStatus = "Converting to \(targetContainer.uppercased())..."
        }
        
        // Generate output filename
        let outputPath = filePath.deletingPathExtension().appendingPathExtension(targetContainer)
        
        PersistentDebugLogger.shared.log(
            "Post-processing file", 
            level: .info, 
            details: "Converting to \(targetContainer): \(filePath.lastPathComponent)"
        )
        
        // Run ffmpeg conversion
        let process = Process()
        process.executableURL = URL(fileURLWithPath: (findFFmpeg() ?? "/usr/bin/false"))
        
        var args = ["-i", filePath.path]
        
        // Add format-specific options
        switch targetContainer {
        case "mp4":
            // Use H.264 for maximum compatibility
            args.append(contentsOf: ["-c:v", "libx264", "-c:a", "aac"])
            args.append(contentsOf: ["-preset", "fast"])
            args.append(contentsOf: ["-movflags", "+faststart"])  // Optimize for streaming
        case "mkv":
            // Copy streams without re-encoding to preserve quality
            args.append(contentsOf: ["-c", "copy"])
        case "mov":
            // Use Apple-compatible codecs
            args.append(contentsOf: ["-c:v", "libx264", "-c:a", "aac"])
            args.append(contentsOf: ["-movflags", "+faststart"])
        case "webm":
            // Use VP9 and Opus for web
            args.append(contentsOf: ["-c:v", "libvpx-vp9", "-c:a", "libopus"])
            args.append(contentsOf: ["-b:v", "0", "-crf", "30"])  // Good quality/size balance
        case "avi":
            // Legacy format
            args.append(contentsOf: ["-c:v", "libxvid", "-c:a", "mp3"])
        case "flv":
            // Flash video
            args.append(contentsOf: ["-c:v", "libx264", "-c:a", "aac"])
        default:
            // Default: copy streams
            args.append(contentsOf: ["-c", "copy"])
        }
        
        // Overwrite output if it exists
        args.append(contentsOf: ["-y", outputPath.path])
        
        process.arguments = args
        
        // Capture output for debugging
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        
        do {
            try process.run()
            process.waitUntilExit()
            
            if process.terminationStatus == 0 {
                PersistentDebugLogger.shared.log(
                    "Post-processing completed", 
                    level: .success, 
                    details: "Output: \(outputPath.lastPathComponent)"
                )
                
                // Update file path to the new file
                await MainActor.run {
                    downloadTask.actualFilePath = outputPath
                }
                
                // Remove original if preference is set
                if !preferences.keepOriginalAfterProcessing {
                    do {
                        try FileManager.default.removeItem(at: filePath)
                        PersistentDebugLogger.shared.log("Original file removed", level: .info)
                    } catch {
                        PersistentDebugLogger.shared.log(
                            "Failed to remove original", 
                            level: .warning, 
                            details: error.localizedDescription
                        )
                    }
                }
            } else {
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errorOutput = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                
                PersistentDebugLogger.shared.log(
                    "Post-processing failed", 
                    level: .error, 
                    details: errorOutput
                )
                
                // Keep original file on failure
                await MainActor.run {
                    downloadTask.downloadStatus = "Conversion failed - keeping original"
                }
            }
        } catch {
            PersistentDebugLogger.shared.log(
                "Failed to start ffmpeg", 
                level: .error, 
                details: error.localizedDescription
            )
            
            await MainActor.run {
                downloadTask.downloadStatus = "Post-processing unavailable"
            }
        }
    }
    
    // Find thumbnail file for a downloaded video
    private func findThumbnailFile(for videoFile: URL) -> URL? {
        let directory = videoFile.deletingLastPathComponent()
        let baseName = videoFile.deletingPathExtension().lastPathComponent
        
        // Common thumbnail extensions
        let thumbnailExtensions = ["jpg", "jpeg", "png", "webp"]
        
        for ext in thumbnailExtensions {
            let thumbnailPath = directory.appendingPathComponent("\(baseName).\(ext)")
            if FileManager.default.fileExists(atPath: thumbnailPath.path) {
                return thumbnailPath
            }
        }
        
        // Also check for .thumbnail suffix (some yt-dlp versions)
        for ext in thumbnailExtensions {
            let thumbnailPath = directory.appendingPathComponent("\(baseName).thumbnail.\(ext)")
            if FileManager.default.fileExists(atPath: thumbnailPath.path) {
                return thumbnailPath
            }
        }
        
        return nil
    }
    
    // Audio extraction using ffmpeg
    func extractAudio(from filePath: URL, for downloadTask: QueueDownloadTask) {
        guard preferences.enableAudioExtraction else { return }
        
        let ffmpegPath = (findFFmpeg() ?? "/usr/bin/false")
        guard FileManager.default.fileExists(atPath: ffmpegPath) else {
            PersistentDebugLogger.shared.log("ffmpeg not found for audio extraction", level: .warning)
            return
        }
        
        Task {
            await MainActor.run {
                downloadTask.downloadStatus = "Extracting audio..."
            }
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        
        // Build output filename with audio extension
        let outputFilename = filePath.deletingPathExtension().lastPathComponent + "." + preferences.audioExtractionFormat
        // Use extracted audio path if configured, otherwise use same directory as video
        let outputDir = preferences.extractedAudioPath.isEmpty ? 
            filePath.deletingLastPathComponent() : 
            URL(fileURLWithPath: preferences.resolvedExtractedAudioPath)
        
        // Ensure directory exists
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        
        let outputPath = outputDir.appendingPathComponent(outputFilename)
        
        var args = ["-i", filePath.path]
        
        // Configure audio extraction based on format
        switch preferences.audioExtractionFormat {
        case "mp3":
            args.append(contentsOf: ["-codec:a", "libmp3lame", "-b:a", preferences.audioExtractionBitrate])
        case "m4a":
            args.append(contentsOf: ["-codec:a", "aac", "-b:a", preferences.audioExtractionBitrate])
        case "wav":
            args.append(contentsOf: ["-codec:a", "pcm_s16le"])
        case "flac":
            args.append(contentsOf: ["-codec:a", "flac"])
        case "ogg":
            args.append(contentsOf: ["-codec:a", "libvorbis", "-b:a", preferences.audioExtractionBitrate])
        case "opus":
            args.append(contentsOf: ["-codec:a", "libopus", "-b:a", preferences.audioExtractionBitrate])
        default:
            args.append(contentsOf: ["-codec:a", "copy"])
        }
        
        // Remove video stream
        args.append(contentsOf: ["-vn"])
        
        // Overwrite output if exists
        args.append(contentsOf: ["-y", outputPath.path])
        
        process.arguments = args
        
        // Capture output
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        
        do {
            try process.run()
            process.waitUntilExit()
            
            if process.terminationStatus == 0 {
                PersistentDebugLogger.shared.log(
                    "Audio extraction completed", 
                    level: .success, 
                    details: "Audio file: \(outputPath.lastPathComponent)"
                )
                
                Task {
                    await MainActor.run {
                        downloadTask.downloadStatus = "Audio extracted successfully"
                        // Store the audio file path for reference
                        downloadTask.extractedAudioPath = outputPath
                    }
                }
                
                // Remove video file if preference is set
                if !preferences.keepVideoAfterExtraction {
                    do {
                        try FileManager.default.removeItem(at: filePath)
                        PersistentDebugLogger.shared.log("Video file removed after extraction", level: .info)
                        
                        // Update the actual file path to point to the audio file
                        Task {
                            await MainActor.run {
                                downloadTask.actualFilePath = outputPath
                            }
                        }
                    } catch {
                        PersistentDebugLogger.shared.log(
                            "Failed to remove video file", 
                            level: .warning, 
                            details: error.localizedDescription
                        )
                    }
                }
            } else {
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errorOutput = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                
                PersistentDebugLogger.shared.log(
                    "Audio extraction failed", 
                    level: .error, 
                    details: errorOutput
                )
                
                Task {
                    await MainActor.run {
                        downloadTask.downloadStatus = "Audio extraction failed"
                    }
                }
            }
        } catch {
            PersistentDebugLogger.shared.log(
                "Failed to start audio extraction", 
                level: .error, 
                details: error.localizedDescription
            )
            
            Task {
                await MainActor.run {
                    downloadTask.downloadStatus = "Audio extraction unavailable"
                }
            }
        }
    }
    
    private func parseProgress(line output: String, for downloadTask: QueueDownloadTask) {
        Task { @MainActor in
            // Parse download percentage
            if let range = output.range(of: #"(\d+\.?\d*)%"#, options: .regularExpression) {
                let percentStr = String(output[range]).dropLast()
                if let percent = Double(percentStr) {
                    downloadTask.progress = percent / 100.0  // Convert to 0-1 range
                }
            }
            
            // Parse speed
            if let range = output.range(of: #"at\s+([\d.]+\w+/s)"#, options: .regularExpression) {
                let speedStr = String(output[range]).replacingOccurrences(of: "at ", with: "")
                downloadTask.speed = speedStr
            }
            
            // Parse ETA
            if let range = output.range(of: #"ETA\s+([\d:]+)"#, options: .regularExpression) {
                let etaStr = String(output[range]).replacingOccurrences(of: "ETA ", with: "")
                downloadTask.eta = etaStr
            }
            
            // Update status based on content
            if output.contains("[download]") && output.contains("Destination:") {
                downloadTask.downloadStatus = "Starting download"
            } else if output.contains("[ffmpeg]") {
                downloadTask.downloadStatus = "Merging"
            } else if output.contains("100%") {
                downloadTask.downloadStatus = "Finalizing"
            } else if downloadTask.progress > 0 {
                downloadTask.downloadStatus = "Downloading"
            }
        }
    }
    
    // MARK: - Auto-increment filename helper
    
    /// Get the actual filename that yt-dlp will use for a given URL and template
    private func getActualFilename(url: String, template: String) async -> String? {
        let ytdlpPath = try? getYTDLPPath()
        guard let ytdlpPath = ytdlpPath else { return nil }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ytdlpPath)
        
        // Use --print to get the filename without downloading
        var args = [
            "--print", "filename",
            "-o", template,
            "--no-playlist"
        ]
        
        args += cookieArguments()
        args.append(url)
        process.arguments = args
        process.environment = EngineRegistry.shared.environment()

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice // Suppress errors without filling an unread pipe

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                if let output = String(data: data, encoding: .utf8) {
                    return output.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        } catch {
            PersistentDebugLogger.shared.log("Failed to get filename", level: .warning, details: error.localizedDescription)
        }
        
        return nil
    }
    
    /// Check if file exists and get an incremented version if needed
    private func getIncrementedFilePath(_ basePath: String) -> String {
        // If the file doesn't exist, return the original path
        if !FileManager.default.fileExists(atPath: basePath) {
            return basePath
        }
        
        // File exists, need to increment
        let url = URL(fileURLWithPath: basePath)
        let directory = url.deletingLastPathComponent()
        let nameWithoutExt = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        
        // Try incremented versions up to maxIncrementAttempts
        for i in 1...preferences.maxIncrementAttempts {
            let newName = "\(nameWithoutExt) (\(i))"
            let newPath = directory
                .appendingPathComponent(newName)
                .appendingPathExtension(ext)
                .path
            
            if !FileManager.default.fileExists(atPath: newPath) {
                PersistentDebugLogger.shared.log(
                    "Auto-increment found available name", 
                    level: .info, 
                    details: "Using: \(newName).\(ext)"
                )
                return newPath
            }
        }
        
        // If we've exhausted all attempts, use timestamp
        let timestamp = Int(Date().timeIntervalSince1970)
        let finalName = "\(nameWithoutExt)_\(timestamp)"
        let finalPath = directory
            .appendingPathComponent(finalName)
            .appendingPathExtension(ext)
            .path
        
        PersistentDebugLogger.shared.log(
            "Auto-increment using timestamp", 
            level: .info, 
            details: "Using: \(finalName).\(ext)"
        )
        
        return finalPath
    }
    
    // MARK: - Security Helper Methods
    
    /// Sanitize file paths to prevent path traversal attacks
    private func sanitizeFilePath(_ path: String) -> String {
        // Use InputValidator for proper validation
        guard let validatedPath = InputValidator.validatePath(path) else {
            PersistentDebugLogger.shared.log("Invalid path rejected: \(path)", level: .warning)
            return ""
        }
        return validatedPath
    }
    
    /// Validate and sanitize URLs to prevent injection attacks
    private func sanitizeURL(_ urlString: String) -> String {
        // Use InputValidator for proper URL validation
        guard let validatedURL = InputValidator.validateURL(urlString) else {
            PersistentDebugLogger.shared.log("Invalid URL rejected: \(urlString)", level: .warning)
            return ""
        }
        return validatedURL
    }
    
    /// Sanitize filename to prevent directory traversal and command injection
    private func sanitizeFilename(_ filename: String) -> String {
        // Use InputValidator for proper filename sanitization
        return InputValidator.validateFilename(filename)
    }
    
}

// Enum for different errors that can occur
enum YTDLPError: LocalizedError {
    case ytdlpNotFound
    case invalidJSON(String)
    case processFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .ytdlpNotFound:
            return "Download tool not found. Please ensure yt-dlp is installed."
        case .invalidJSON:
            return "Unable to process video information. The video may be unavailable or restricted."
        case .processFailed(let details):
            return Self.readable(details)
        }
    }

    /// yt-dlp's own reason, shortened, with advice only where the cause is unmistakable.
    /// Matching loose words is unsafe: "format" occurs in "information" and "age" in
    /// "webpage", so unrelated failures used to be reported as missing formats or logins.
    static func readable(_ details: String) -> String {
        let errors = details.split(whereSeparator: \.isNewline).filter { $0.contains("ERROR:") }
        var reason = String(errors.last ?? details.split(whereSeparator: \.isNewline).last ?? "")
        if let range = reason.range(of: "ERROR: ") { reason = String(reason[range.upperBound...]) }
        if let range = reason.range(of: "; please report this issue") { reason = String(reason[..<range.lowerBound]) }
        reason = String(reason.trimmingCharacters(in: .whitespaces).prefix(300))

        if reason.contains("Requested format is not available") {
            return "yt-dlp was offered no usable formats. This usually means yt-dlp or Deno is out of date; check Preferences > Engine."
        }
        if reason.contains("Sign in to confirm") || reason.contains("--cookies-from-browser") {
            return "The site wants you to be signed in. Choose your browser under Cookies in Preferences. (\(reason))"
        }
        return reason.isEmpty ? "yt-dlp stopped without giving a reason. See Dev Tools for the log." : reason

    }
}

/// The last error line yt-dlp printed, written from the pipe's reader thread.
private final class LastError: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var text: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
