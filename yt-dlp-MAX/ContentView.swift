import SwiftUI

/// The main window: one place to put links, one list of what is happening to them.
/// History and details open beside it when wanted.
struct ContentView: View {
    @StateObject private var downloadQueue: DownloadQueue
    @StateObject private var intake: LinkIntake
    @StateObject private var preferences = AppPreferences.shared
    @ObservedObject private var themeManager = ThemeManager.shared

    @State private var urlString = ""
    @State private var selectedQueueItem: QueueDownloadTask?
    @State private var selectedHistoryItem: DownloadHistory.DownloadRecord?
    @AppStorage("showHistoryPanel") private var showHistory = false
    @AppStorage("showDetailsPanel") private var showDetails = false
    @State private var showDevTools = false
    @State private var showNotifications = false
    @State private var isDropTarget = false

    @State private var batchImport: BatchImportService.ImportResult?
    @State private var showingRSSImport = false
    @State private var rssURL = ""
    @State private var rssFeed: RSSFeedParser.RSSFeed?
    @State private var importMessage: String?

    private let historyWidth: CGFloat = 300
    private let detailsWidth: CGFloat = 350

    init() {
        let queue = DownloadQueue()
        _downloadQueue = StateObject(wrappedValue: queue)
        _intake = StateObject(wrappedValue: LinkIntake(queue: queue))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showHistory {
                    FileHistoryPanel(selectedItem: $selectedHistoryItem).frame(width: historyWidth)
                    Divider()
                }

                VStack(spacing: 0) {
                    if preferences.privateMode && preferences.privateModeShowIndicator { privateBanner }
                    linkBar
                    Divider()
                    if downloadQueue.items.isEmpty {
                        emptyState
                    } else {
                        EnhancedQueueView(queue: downloadQueue, selectedItem: $selectedQueueItem)
                    }
                }
                .frame(minWidth: 450)

                if showDetails {
                    Divider()
                    VideoDetailsPanel(item: selectedQueueItem, historyItem: selectedHistoryItem)
                        .id("\(selectedQueueItem?.id.uuidString ?? "")-\(selectedHistoryItem?.videoId ?? "")")
                        .frame(width: detailsWidth)
                }
            }

            DevToolsPanel(isExpanded: $showDevTools)
            StatusBar(
                showHistory: $showHistory,
                showDetails: $showDetails,
                showDevTools: $showDevTools,
                showNotifications: $showNotifications
            )
        }
        .background(themeManager.colors.background)
        .frame(
            minWidth: 450 + (showHistory ? historyWidth : 0) + (showDetails ? detailsWidth : 0),
            minHeight: 480
        )
        .overlay {
            if isDropTarget {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if showNotifications {
                NotificationsPanel(isShowing: $showNotifications)
                    .frame(width: 400, height: 420)
                    .background(themeManager.colors.background)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .shadow(radius: 10, y: 5)
                    .offset(x: 12, y: -40)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            intake.add(urls.map(\.absoluteString).joined(separator: "\n"))
        } isTargeted: { isDropTarget = $0 }
        .onAppear { intake.watchClipboard(preferences.autoAddToQueue) }
        .onDisappear { intake.watchClipboard(false) }
        .onChange(of: preferences.autoAddToQueue) { _, enabled in intake.watchClipboard(enabled) }
        .onChange(of: selectedQueueItem) { _, item in if item != nil { selectedHistoryItem = nil } }
        .onChange(of: selectedHistoryItem) { _, item in if item != nil { selectedQueueItem = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .fetchaCommand)) { notification in
            if let command = notification.object as? FetchaCommand { perform(command) }
        }
        .sheet(isPresented: Binding(get: { intake.playlist != nil }, set: { if !$0 { intake.playlist = nil } })) {
            if let list = intake.playlist {
                PlaylistConfirmationView(
                    playlistInfo: list,
                    onConfirm: { intake.resolvePlaylist(list, action: $0) },
                    onCancel: { intake.resolvePlaylist(list, action: .cancel) }
                )
            }
        }
        .sheet(isPresented: Binding(get: { batchImport != nil }, set: { if !$0 { batchImport = nil } })) {
            if let result = batchImport {
                BatchImportResultView(
                    result: result,
                    onConfirm: {
                        batchImport = nil
                        intake.addImported(result.validURLs)
                    },
                    onCancel: { batchImport = nil }
                )
            }
        }
        .sheet(isPresented: $showingRSSImport) {
            RSSImportDialog(
                rssURL: $rssURL,
                onImport: { url in
                    showingRSSImport = false
                    Task { await loadFeed(url) }
                },
                onCancel: {
                    showingRSSImport = false
                    rssURL = ""
                }
            )
        }
        .sheet(isPresented: Binding(get: { rssFeed != nil }, set: { if !$0 { rssFeed = nil } })) {
            if let feed = rssFeed {
                RSSImportPreviewView(
                    feed: feed,
                    onImport: { urls in
                        rssFeed = nil
                        intake.addImported(urls)
                    },
                    onCancel: { rssFeed = nil }
                )
            }
        }
    }

    // MARK: - Pieces

    private var linkBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Paste one or more links", text: $urlString)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)

                Button(action: intake.pasteFromClipboard) {
                    Label("Paste", systemImage: "doc.on.clipboard.fill")
                }
                .buttonStyle(.borderedProminent)
                .help("Add the copied link to the queue")

                qualityMenu

                if !downloadQueue.items.isEmpty {
                    Button(action: downloadQueue.togglePause) {
                        Image(systemName: downloadQueue.isPaused ? "play.fill" : "pause.fill")
                    }
                    .help(downloadQueue.isPaused ? "Resume the queue" : "Pause the queue")
                    .accessibilityLabel(downloadQueue.isPaused ? "Resume Queue" : "Pause Queue")
                }
            }

            if downloadQueue.items.contains(where: { $0.status == .downloading }) {
                EnhancedProgressBar(queue: downloadQueue).frame(height: 24).padding(.vertical, 4)
            }

            HStack(spacing: 6) {
                if intake.lookupsInProgress > 0 { ProgressView().controlSize(.small) }
                Text(statusMessage)
                    .font(.caption)
                    .foregroundColor(downloadQueue.isPaused ? .orange : .secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                Spacer()
            }
        }
        .padding()
    }

    /// The two choices people actually change between downloads, in one menu.
    private var qualityMenu: some View {
        Menu {
            Picker("Quality", selection: Binding(
                get: { preferences.downloadAudio ? "audio" : preferences.defaultVideoQuality },
                set: { choice in
                    preferences.downloadAudio = choice == "audio"
                    if choice != "audio" { preferences.defaultVideoQuality = choice }
                }
            )) {
                ForEach(["best", "2160p", "1440p", "1080p", "720p", "480p", "360p", "worst"], id: \.self) { key in
                    Text(preferences.qualityOptions[key] ?? key).tag(key)
                }
                Text("Audio Only").tag("audio")
            }
            .pickerStyle(.inline)
        } label: {
            Text(preferences.downloadAudio ? "Audio Only"
                 : preferences.qualityOptions[preferences.defaultVideoQuality] ?? preferences.defaultVideoQuality)
        }
        .fixedSize()
        .help("Applies to downloads that start from now on")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text(preferences.autoAddToQueue ? "Copy a link. That's it." : "Paste a link to begin.")
                .font(.title2)
            Text(preferences.autoAddToQueue
                 ? "Fetcha notices links you copy and downloads them. You can also paste, or drop a link here."
                 : "You can also drop a link here.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Toggle("Download links as soon as I copy them", isOn: $preferences.autoAddToQueue)
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var privateBanner: some View {
        Label("Private Mode: history is not saved", systemImage: "lock.shield.fill")
            .font(.caption)
            .foregroundColor(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.1))
    }

    private var statusMessage: String {
        if downloadQueue.isPaused { return "The queue is paused" }
        if let importMessage { return importMessage }
        return intake.message
    }

    // MARK: - Actions

    private func submit() {
        importMessage = nil
        if intake.add(urlString) { urlString = "" }
    }

    private func perform(_ command: FetchaCommand) {
        switch command {
        case .paste: intake.pasteFromClipboard()
        case .toggleHistory: showHistory.toggle()
        case .toggleDetails: showDetails.toggle()
        case .toggleDevTools: showDevTools.toggle()
        case .importFile: Task { await importFile() }
        case .importFeed: showingRSSImport = true
        }
    }

    private func importFile() async {
        importMessage = nil
        guard let file = await BatchImportService.shared.showImportDialog() else { return }
        do {
            batchImport = try BatchImportService.shared.importURLs(from: file)
        } catch {
            importMessage = "Could not read that file: \(error.localizedDescription)"
        }
    }

    private func loadFeed(_ url: String) async {
        importMessage = "Loading the feed…"
        do {
            rssFeed = try await RSSFeedParser.parseFeed(from: url)
            importMessage = nil
        } catch {
            importMessage = "Could not load that feed: \(error.localizedDescription)"
        }
    }
}

/// Menu commands the main window carries out.
enum FetchaCommand {
    case paste, toggleHistory, toggleDetails, toggleDevTools, importFile, importFeed

    func send() { NotificationCenter.default.post(name: .fetchaCommand, object: self) }
}

extension Notification.Name {
    static let fetchaCommand = Notification.Name("FetchaCommand")
}

// RSS Import Dialog
struct RSSImportDialog: View {
    @Binding var rssURL: String
    let onImport: (String) -> Void
    let onCancel: () -> Void
    
    @State private var isValidURL = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundColor(.orange)
                
                Text("Import from RSS Feed")
                    .font(.title2)
                    .fontWeight(.semibold)
                
                Spacer()
            }
            
            Text("Enter the URL of an RSS feed containing video links")
                .font(.caption)
                .foregroundColor(.secondary)
            
            Divider()
            
            VStack(alignment: .leading, spacing: 8) {
                Text("RSS Feed URL:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                TextField("https://example.com/feed.rss", text: $rssURL)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .onChange(of: rssURL) { oldValue, newValue in
                        isValidURL = newValue.hasPrefix("http://") || newValue.hasPrefix("https://")
                    }
            }
            
            Text("Supported: YouTube channels, podcast feeds, video blogs with Media RSS")
                .font(.caption)
                .foregroundColor(.secondary)
            
            Divider()
            
            HStack {
                Spacer()
                
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.escape)
                
                Button("Load Feed") {
                    onImport(rssURL)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isValidURL)
                .keyboardShortcut(.return)
            }
        }
        .padding()
        .frame(width: 450)
    }
}

// Enhanced Progress Bar with better animation
struct EnhancedProgressBar: View {
    @ObservedObject var queue: DownloadQueue
    @ObservedObject private var themeManager = ThemeManager.shared

    var completedCount: Int {
        queue.items.filter { $0.status == .completed }.count
    }
    
    var totalCount: Int {
        queue.items.count
    }
    
    var downloadingCount: Int {
        queue.items.filter { $0.status == .downloading }.count
    }
    
    var overallProgress: Double {
        guard totalCount > 0 else { return 0 }
        
        var totalProgress = Double(completedCount * 100)
        
        // Add partial progress from downloading items
        for item in queue.items where item.status == .downloading {
            totalProgress += item.progress
        }
        
        return totalProgress / Double(totalCount)
    }
    
    var body: some View {
        VStack(spacing: 4) {
            // Large progress bar
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Background
                    RoundedRectangle(cornerRadius: 6)
                        .fill(themeManager.colors.surface)
                    
                    // Progress fill with animation
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.accentColor,
                                    Color.accentColor.opacity(0.8)
                                ]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: geometry.size.width * CGFloat(overallProgress) / 100)
                        // PERFORMANCE FIX: Simpler animation for progress updates
                        .animation(.linear(duration: 0.2), value: overallProgress)
                    
                    // Shimmer effect for active downloads
                    if downloadingCount > 0 {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.white.opacity(0),
                                        Color.white.opacity(0.3),
                                        Color.white.opacity(0)
                                    ]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: geometry.size.width * CGFloat(overallProgress) / 100)
                            .offset(x: geometry.size.width * CGFloat(overallProgress) / 100 - 50)
                            // PERFORMANCE FIX: Remove shimmer animation that runs constantly
                            .opacity(0)
                    }
                }
            }
            
            // Stats text
            HStack(spacing: 12) {
                if downloadingCount > 0 {
                    Label("\(downloadingCount) downloading", systemImage: "arrow.down.circle.fill")
                        .foregroundColor(.accentColor)
                        .font(.caption)
                }
                
                Label("\(completedCount) of \(totalCount)", systemImage: "checkmark.circle")
                    .foregroundColor(completedCount == totalCount ? .green : .secondary)
                    .font(.caption)
                
                Spacer()
                
                Text("\(Int(overallProgress))%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
    }
}