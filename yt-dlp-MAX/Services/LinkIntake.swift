//
//  LinkIntake.swift
//
//  The single path from "here is some text" to "it is in the queue", whether the text was
//  copied, pasted, typed, dropped or imported.
//

import AppKit
import Combine

@MainActor
final class LinkIntake: ObservableObject {
    @Published private(set) var message = ""
    @Published private(set) var lookupsInProgress = 0
    /// Set when a playlist needs the user's decision.
    @Published var playlist: PlaylistConfirmationView.PlaylistInfo?

    private let queue: DownloadQueue
    private let service = YTDLPService()
    private let preferences = AppPreferences.shared
    private var pending = Set<String>()
    private var clipboardTimer: Timer?
    private var clipboardCount = NSPasteboard.general.changeCount

    init(queue: DownloadQueue) {
        self.queue = queue
    }

    // MARK: - Adding

    /// Adds every link in the text. Returns false when there were none.
    @discardableResult
    func add(_ text: String) -> Bool {
        let links = LinkFinder.links(in: text)
        guard !links.isEmpty else {
            message = "That does not contain a web link"
            return false
        }
        links.forEach(add(link:))
        return true
    }

    /// Adds a list the user has already reviewed, without a lookup per item up front.
    func addImported(_ links: [String]) {
        let fresh = links.filter { !isKnown($0) }
        fresh.forEach { addWithoutLookup($0) }
        let skipped = links.count - fresh.count
        message = "Added \(fresh.count)" + (skipped > 0 ? ", skipped \(skipped) already here" : "")
    }

    private func add(link: String) {
        guard !isInQueue(link) else {
            message = "Already in the queue"
            return
        }
        if preferences.skipMetadataFetch {
            addWithoutLookup(link)
            message = "Added"
            return
        }

        pending.insert(link)
        lookupsInProgress += 1
        message = "Looking up \(URL(string: link)?.host ?? "link")…"
        Task {
            defer {
                pending.remove(link)
                lookupsInProgress -= 1
            }
            do {
                let wantsPlaylist = preferences.playlistHandling != "single"
                switch try await service.lookUp(link, includePlaylist: wantsPlaylist, limit: preferences.playlistLimit) {
                case .video(let info):
                    queue.addToQueue(url: link, format: nil, videoInfo: info)
                    message = "Added \(info.title)"
                case .playlist(let list):
                    receive(list)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func receive(_ list: PlaylistConfirmationView.PlaylistInfo) {
        guard !list.videos.isEmpty else {
            message = "There is nothing to download in \(list.title)"
            return
        }
        switch preferences.playlistHandling {
        case "all": addPlaylist(list, range: nil)
        case "single": addPlaylist(list, range: 1...1)
        default: playlist = list
        }
    }

    func resolvePlaylist(_ list: PlaylistConfirmationView.PlaylistInfo, action: PlaylistConfirmationView.PlaylistAction) {
        playlist = nil
        switch action {
        case .downloadAll: addPlaylist(list, range: nil)
        case .downloadSingle: addPlaylist(list, range: 1...1)
        case .downloadRange(let start, let end):
            let first = max(1, start)
            addPlaylist(list, range: first...max(first, end > 0 ? end : list.videos.count))
        case .cancel: message = "Playlist cancelled"
        }
    }

    private func addPlaylist(_ list: PlaylistConfirmationView.PlaylistInfo, range: ClosedRange<Int>?) {
        var videos = list.videos
        if let range { videos = Array(videos.dropFirst(range.lowerBound - 1).prefix(range.count)) }
        if preferences.reversePlaylist { videos.reverse() }
        let fresh = videos.filter { !isKnown($0.webpage_url) }
        for video in fresh {
            queue.addToQueue(url: video.webpage_url, format: nil, videoInfo: video)
        }
        let skipped = videos.count - fresh.count
        message = "Added \(fresh.count) from \(list.title)" + (skipped > 0 ? ", skipped \(skipped) already here" : "")
    }

    /// Queues at once under the site's name and fills in the details when they arrive.
    private func addWithoutLookup(_ link: String) {
        let placeholder = VideoInfo(
            title: URL(string: link)?.host ?? link, uploader: nil, duration: nil, webpage_url: link,
            thumbnail: nil, formats: nil, description: nil, upload_date: nil, timestamp: nil,
            view_count: nil, like_count: nil, channel_id: nil, uploader_id: nil, uploader_url: nil
        )
        let item = queue.addToQueue(url: link, format: nil, videoInfo: placeholder)
        Task {
            if let info = try? await service.fetchMetadata(for: link) { item.videoInfo = info }
        }
    }

    private func isInQueue(_ link: String) -> Bool {
        pending.contains(link) || queue.items.contains { $0.url == link }
    }

    private func isKnown(_ link: String) -> Bool {
        isInQueue(link) || (preferences.skipDuplicates && DownloadHistory.shared.hasDownloaded(url: link))
    }

    // MARK: - Clipboard

    func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else {
            message = "The clipboard has no text"
            return
        }
        clipboardCount = NSPasteboard.general.changeCount
        add(text)
    }

    /// Watches for newly copied links. What was on the clipboard before watching began is
    /// left alone.
    func watchClipboard(_ enabled: Bool) {
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        guard enabled else { return }
        clipboardCount = NSPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkClipboard() }
        }
    }

    private func checkClipboard() async {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != clipboardCount else { return }
        clipboardCount = pasteboard.changeCount

        // Reading the clipboard can make macOS alert the user. Asking whether it looks like a
        // link does not, so passwords and ordinary text are never read.
        if #available(macOS 15.4, *) {
            let found = try? await pasteboard.detectedPatterns(for: [\.probableWebURL])
            guard found?.isEmpty == false else { return }
        }
        guard let text = pasteboard.string(forType: .string) else { return }
        let links = LinkFinder.links(in: text)
        // Only a clipboard holding nothing but links counts as "copying a link".
        guard !links.isEmpty, links.count == text.split(whereSeparator: \.isWhitespace).count else { return }
        links.forEach(add(link:))
    }
}
