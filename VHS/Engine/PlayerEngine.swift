import Foundation
import AVFoundation
import AppKit
import IOKit.pwr_mgt
import MediaPlayer
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum BulkAddTarget: Equatable {
    case newSavedPlaylist
    case existingSavedPlaylist(UUID)
}

enum ActiveSheet: String, Identifiable {
    case openURL
    case goToTime
    case export
    case addChapter
    case editChapter
    case savePlaylist
    case editSavedPlaylist
    case bulkAddToPlaylist
    case quickRename
    case batchRename
    case addBookmark
    case keyboardShortcuts

    var id: String { rawValue }
}

/// Central playback controller: owns the `AVPlayer`, playlist, tracks, subtitles, filters and exports.
@Observable
final class PlayerEngine {
    // MARK: - Core objects

    @ObservationIgnored let player = AVPlayer()
    private(set) var asset: AVURLAsset?
    @ObservationIgnored private var playerItem: AVPlayerItem?

    /// libVLC fallback used for formats AVFoundation can't play (MKV, AVI, FLV, WMV, ...).
    @ObservationIgnored let vlcBackend = VLCBackend()
    /// True while the current media is being played by libVLC instead of `AVPlayer`.
    private(set) var useVLC = false
    @ObservationIgnored private var vlcEndHandled = false
    @ObservationIgnored private var vlcTickCount = 0
    // MARK: - Playlist

    var playlist: [PlaylistItem] = []
    var currentItemID: UUID?
    var shuffleEnabled = false
    var loopMode: LoopMode = .off
    let savedPlaylistStore = SavedPlaylistStore.shared
    var activeSavedPlaylistID: UUID?
    var pendingItemsForSavedPlaylist: [PlaylistItem]?
    var editingSavedPlaylistID: UUID?
    var bulkAddTarget: BulkAddTarget = .newSavedPlaylist
    /// The item whose media is actually loaded in the player (differs from `currentItemID` while loading).
    @ObservationIgnored private var loadedItem: PlaylistItem?

    var currentIndex: Int? {
        playlist.firstIndex { $0.id == currentItemID }
    }

    var currentPlaylistItem: PlaylistItem? {
        currentIndex.map { playlist[$0] }
    }

    var hasMedia: Bool {
        currentPlaylistItem != nil
    }

    var hasNextTrack: Bool {
        guard let index = currentIndex else { return false }
        if playlist.count <= 1 { return loopMode == .all }
        return shuffleEnabled || loopMode == .all || index + 1 < playlist.count
    }

    var hasPreviousTrack: Bool {
        guard let index = currentIndex else { return false }
        if playlist.count <= 1 { return loopMode == .all }
        return loopMode == .all || index > 0
    }

    var isAudioOnly: Bool {
        guard hasMedia, !isLoading else { return false }
        if useVLC {
            return !vlcBackend.hasVideoOut && technicalInfo.naturalSize == .zero && technicalInfo.videoCodec == "—"
        }
        return technicalInfo.naturalSize == .zero && technicalInfo.videoCodec == "—"
    }

    // MARK: - Transport state

    var isPlaying = false {
        didSet {
            if oldValue != isPlaying {
                updateSleepAssertion()
                updateNowPlayingInfo()
            }
        }
    }
    var currentTime: Double = 0
    var duration: Double = 0
    var bufferedFraction: Double = 0
    var isScrubbing = false
    var isLoading = false
    var isBuffering = false
    var loadError: String?
    var volume: Double = 1.0
    var isMuted = false
    var speed: Double = 1.0
    var pitchMode: PitchCorrectionMode = .spectral
    var abLoop = ABLoopState()
    var timeDisplayMode: TimeDisplayMode = .remaining

    static let speedSteps: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0, 4.0]

    // MARK: - Chapters & bookmarks

    var chapters: [ChapterMarker] = [] {
        didSet { syncCurrentChapter() }
    }
    private(set) var currentChapter: ChapterMarker?
    var userBookmarks: [ChapterMarker] = []
    var hasUnsavedChapters = false
    var isSavingChapters = false
    var editingChapter: ChapterMarker?

    func chapter(at time: Double) -> ChapterMarker? {
        guard !chapters.isEmpty else { return nil }
        return chapters.last { $0.startTime <= time + 0.01 }
    }

    private func syncCurrentChapter() {
        let matched = chapter(at: currentTime)
        if matched?.id != currentChapter?.id || matched?.title != currentChapter?.title {
            currentChapter = matched
        }
    }

    var canEditChapters: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    var canEmbedChaptersDirectly: Bool {
        guard let url = currentPlaylistItem?.url else { return false }
        return MediaExporter.supportsInPlaceChapterEmbedding(for: url)
    }

    // MARK: - Audio & subtitle tracks

    var audioOptions: [SelectableTrackOption] = []
    var selectedAudioIndex: Int?
    var subtitleOptions: [SelectableTrackOption] = []
    var selectedSubtitleIndex: Int?
    @ObservationIgnored private var audioGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var subtitleGroup: AVMediaSelectionGroup?

    var externalCues: [SubtitleCue] = []
    var externalSubtitleName: String?
    var subtitleDelay: Double = 0
    var subtitleAppearance = SubtitleAppearance()
    var isUsingAISubtitles = false
    var isGeneratingAISubtitles = false
    var aiSubtitleProgress: Double = 0
    var aiSubtitleStatusMessage = ""

    var currentSubtitleText: String? {
        guard !externalCues.isEmpty else { return nil }
        return SubtitleParser.activeCueText(in: externalCues, at: currentTime, delayOffset: subtitleDelay)
    }

    // MARK: - Settings & Stores

    let settings: AppSettings
    let libraryStore = MediaLibraryStore.shared
    let fileHubStore = FileHubStore.shared
    let profileStore = MediaProfileStore.shared
    let thumbnailService = TimelineThumbnailService()
    let pipBridge = PiPControllerBridge()
    @ObservationIgnored private let audioEQProcessor = RealtimeAudioEQProcessor()

    // MARK: - Audio Equalizer & Finder Tags

    var equalizer = AudioEqualizerConfiguration()
    var currentFinderTags: [String] = []
    var showQuickTagPopover = false

    // MARK: - Video

    var adjustments = VideoAdjustments()
    var technicalInfo = MediaTechnicalInfo()

    // MARK: - UI state

    var showFileHub = false
    var showSidebar = false
    var sidebarSection: SidebarSection = .playlist
    var osd: OSDMessage?
    var activeSheet: ActiveSheet?
    var alertMessage: String?
    var pendingTrashConfirmation = false
    var isAlwaysOnTop = false
    var isChromelessFloating = false
    var isFullScreen = false
    @ObservationIgnored private weak var hostWindow: NSWindow?
    @ObservationIgnored private var windowObserverTask: Task<Void, Never>?
    @ObservationIgnored private var savedFrameBeforeChromeless: NSRect?
    @ObservationIgnored private var savedSidebarBeforeChromeless = false
    @ObservationIgnored private var savedAlwaysOnTopBeforeChromeless = false
    @ObservationIgnored private var pendingSubtitleURL: URL?
    @ObservationIgnored nonisolated(unsafe) private var sleepAssertionID: IOPMAssertionID = 0
    @ObservationIgnored nonisolated(unsafe) private var hasSleepAssertion = false
    @ObservationIgnored private var lastNowPlayingUpdate = Date.distantPast
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var nowPlayingArtworkItemID: UUID?
    @ObservationIgnored nonisolated(unsafe) private var nowPlayingArtworkTask: Task<Void, Never>?
    @ObservationIgnored private var bufferingSince: Date?
    @ObservationIgnored nonisolated(unsafe) private var willTerminateObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var workspaceSleepObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var screensSleepObserver: NSObjectProtocol?
    @ObservationIgnored private var lastABLoopSeekDate = Date.distantPast
    @ObservationIgnored private var isTrashing = false
    var batchRenameTargetURLs: [URL] = []
    var editingBookmark: ChapterMarker?
    var sleepTimerEndsAt: Date?
    var isExporting = false
    var exportMessage = ""

    // MARK: - Recents

    var recents: [RecentMediaEntry] = []
    private static let recentsKey = "recentMediaEntries"

    // MARK: - Private tasks

    @ObservationIgnored nonisolated(unsafe) private var timeTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var endTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var osdTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var compositionTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var sleepTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var aiSubtitleTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var lastPositionSave = Date()
    @ObservationIgnored private var isAVSeekInProgress = false
    @ObservationIgnored private var pendingAVChaseTarget: (seconds: Double, precise: Bool)?
    @ObservationIgnored private var lastVLCScrubSeekDate = Date.distantPast

    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mkv", "mk3d", "avi", "webm", "flv", "f4v", "wmv", "asf",
        "mpg", "mpeg", "mpe", "m1v", "m2v", "mp2v", "vob", "ts", "m2ts", "mts", "tp", "trp",
        "3gp", "3g2", "3gpp", "ogv", "ogm", "divx", "xvid", "rm", "rmvb", "dv", "mxf", "mj2", "hevc", "h264", "264", "h265", "265"
    ]
    static let audioExtensions: Set<String> = [
        "mp3", "mp2", "m4a", "m4b", "m4r", "aac", "adts", "ac3", "eac3", "ec3", "wav", "wave", "bwf", "caf",
        "flac", "aif", "aiff", "aifc", "alac", "opus", "ogg", "oga", "spx", "wma", "amr", "au", "snd",
        "mka", "ape", "wv", "mpa", "dts"
    ]
    static let mediaExtensions: Set<String> = videoExtensions.union(audioExtensions)
    static let subtitleExtensions: Set<String> = ["srt", "vtt"]

    // MARK: - Init

    init(settings: AppSettings = .shared) {
        self.settings = settings
        applySettingsDefaults()
        loadRecents()
        setupRemoteCommands()
        observeApplicationTermination()
        startTimeLoop()
    }

    deinit {
        if let observer = willTerminateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let observer = workspaceSleepObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = screensSleepObserver {
            workspaceCenter.removeObserver(observer)
        }
        timeTask?.cancel()
        endTask?.cancel()
        loadTask?.cancel()
        osdTask?.cancel()
        compositionTask?.cancel()
        sleepTask?.cancel()
        aiSubtitleTask?.cancel()
        nowPlayingArtworkTask?.cancel()
        if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
        }
    }

    private func observeApplicationTermination() {
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prepareForTermination()
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemSleep()
            }
        }
        screensSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemSleep()
            }
        }
    }

    private func handleSystemSleep() {
        guard hasMedia else { return }
        if isPlaying {
            pause()
        }
        saveCurrentPosition()
    }

    func prepareForTermination() {
        if let observer = willTerminateObserver {
            NotificationCenter.default.removeObserver(observer)
            willTerminateObserver = nil
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let observer = workspaceSleepObserver {
            workspaceCenter.removeObserver(observer)
            workspaceSleepObserver = nil
        }
        if let observer = screensSleepObserver {
            workspaceCenter.removeObserver(observer)
            screensSleepObserver = nil
        }
        saveCurrentPosition()
        profileStore.persistNow()
        fileHubStore.persistNow()
        libraryStore.persistNow()
        savedPlaylistStore.persistNow()
        timeTask?.cancel()
        endTask?.cancel()
        loadTask?.cancel()
        osdTask?.cancel()
        compositionTask?.cancel()
        sleepTask?.cancel()
        aiSubtitleTask?.cancel()
        nowPlayingArtworkTask?.cancel()
        windowObserverTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if useVLC {
            vlcBackend.stop()
            useVLC = false
        }
        releaseSleepAssertion()
        clearNowPlayingInfo()
    }

    // MARK: - Display Sleep Prevention & Media Keys (Now Playing)

    private func updateSleepAssertion() {
        let shouldPreventSleep = isPlaying && hasMedia
        if shouldPreventSleep && !hasSleepAssertion {
            var assertionID: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "VHS media playback" as CFString,
                &assertionID
            )
            if result == kIOReturnSuccess {
                sleepAssertionID = assertionID
                hasSleepAssertion = true
            }
        } else if !shouldPreventSleep && hasSleepAssertion {
            releaseSleepAssertion()
        }
    }

    private func releaseSleepAssertion() {
        guard hasSleepAssertion else { return }
        IOPMAssertionRelease(sleepAssertionID)
        sleepAssertionID = 0
        hasSleepAssertion = false
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.startPlayback()
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pause()
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.togglePlayPause()
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.nextTrack()
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.previousTrack()
            }
            return .success
        }

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.skip(by: interval ?? Double(self.settings.skipInterval))
            }
            return .success
        }

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.skip(by: -(interval ?? Double(self.settings.skipInterval)))
            }
            return .success
        }

        syncRemoteSkipIntervals()

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor [weak self] in
                guard let self, self.hasMedia else { return }
                self.seek(to: targetTime)
            }
            return .success
        }
    }

    func syncRemoteSkipIntervals() {
        let center = MPRemoteCommandCenter.shared()
        let interval = NSNumber(value: max(1, settings.skipInterval))
        center.skipForwardCommand.preferredIntervals = [interval]
        center.skipBackwardCommand.preferredIntervals = [interval]
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard let item = currentPlaylistItem else {
            clearNowPlayingInfo()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: max(0, duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, currentTime),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
            MPNowPlayingInfoPropertyMediaType: isAudioOnly
                ? MPNowPlayingInfoMediaType.audio.rawValue
                : MPNowPlayingInfoMediaType.video.rawValue
        ]
        if item.url.isFileURL {
            let folderName = item.url.deletingLastPathComponent().lastPathComponent
            if !folderName.isEmpty && folderName != "/" {
                info[MPMediaItemPropertyAlbumTitle] = folderName
            }
        }
        if let index = currentIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = playlist.count
        }
        if nowPlayingArtworkItemID == item.id, let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else if nowPlayingArtworkItemID != item.id {
            loadNowPlayingArtwork(for: item)
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        lastNowPlayingUpdate = Date()
    }

    private func loadNowPlayingArtwork(for item: PlaylistItem) {
        nowPlayingArtworkTask?.cancel()
        nowPlayingArtworkItemID = item.id
        nowPlayingArtwork = nil

        guard item.url.isFileURL else { return }
        let url = item.url
        let itemID = item.id
        let mediaDuration = duration
        let audioOnly = isAudioOnly
        let currentAsset = asset

        nowPlayingArtworkTask = Task { [weak self] in
            let image: NSImage? = await Task.detached(priority: .utility) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let avAsset = currentAsset ?? AVURLAsset(url: url)

                // Check embedded artwork first (great for MP3/M4A/FLAC and tagged MP4/MOV).
                if let commonMetadata = try? await avAsset.load(.commonMetadata) {
                    for meta in commonMetadata where meta.commonKey == .commonKeyArtwork {
                        if let data = try? await meta.load(.dataValue),
                           let img = NSImage(data: data) {
                            return img
                        }
                    }
                }

                guard !audioOnly else { return nil }
                let generator = AVAssetImageGenerator(asset: avAsset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 512, height: 512)
                let probeSeconds = mediaDuration > 8 ? min(mediaDuration * 0.12, 30) : max(0.5, mediaDuration * 0.25)
                let time = CMTime(seconds: probeSeconds, preferredTimescale: 600)
                if let cgImage = try? await generator.image(at: time).image {
                    return NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    )
                }
                return nil
            }.value

            guard !Task.isCancelled, let self, self.nowPlayingArtworkItemID == itemID else { return }
            guard let image else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlayingInfo()
        }
    }

    private func clearNowPlayingInfo() {
        nowPlayingArtworkTask?.cancel()
        nowPlayingArtworkTask = nil
        nowPlayingArtwork = nil
        nowPlayingArtworkItemID = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    func applySettingsDefaults() {
        speed = settings.defaultSpeed
        pitchMode = settings.defaultPitchMode
        loopMode = settings.defaultLoopMode
        subtitleAppearance = settings.currentSubtitleAppearance
        equalizer = profileStore.globalEqualizer
        audioEQProcessor.update(configuration: equalizer)
        syncRemoteSkipIntervals()
    }

    // MARK: - Opening media

    func presentOpenPanel(append: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choose video or audio files (or a folder) to play"
        // Allow every known media extension so containers like MKV/AVI/WebM stay selectable.
        let extra = Self.mediaExtensions.sorted()
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = [.movie, .audiovisualContent, .audio] + extra
        guard panel.runModal() == .OK else { return }
        openFiles(panel.urls, append: append)
    }

    func openURLString(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let supportedSchemes: Set<String> = ["http", "https", "file", "rtsp", "rtmp", "udp", "smb", "ftp"]
        let parsed = URL(string: trimmed)
            ?? URL(string: trimmed.replacingOccurrences(of: " ", with: "%20"))
        let url: URL
        if let parsed, let scheme = parsed.scheme, supportedSchemes.contains(scheme.lowercased()) {
            url = parsed
        } else {
            url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        }
        openFiles([url])
    }

    func openFiles(_ urls: [URL], append: Bool = false) {
        var subtitleURLs: [URL] = []
        var mediaURLs: [URL] = []
        for url in urls {
            if url.isFileURL, Self.subtitleExtensions.contains(url.pathExtension.lowercased()) {
                subtitleURLs.append(url)
            } else {
                mediaURLs.append(url)
            }
        }

        if mediaURLs.isEmpty, let subtitle = subtitleURLs.first {
            loadExternalSubtitle(url: subtitle)
            return
        }

        let expanded = expandMediaURLs(mediaURLs)
        guard !expanded.isEmpty else {
            alertMessage = "No playable media files were found."
            return
        }
        let items = expanded.map { PlaylistItem(url: $0) }

        if append, hasMedia {
            playlist.append(contentsOf: items)
            showOSD(icon: "text.badge.plus", title: "Added \(items.count) to playlist")
            return
        }

        playlist = items
        activeSavedPlaylistID = nil
        currentItemID = items.first?.id
        pendingSubtitleURL = subtitleURLs.first
        loadCurrent(autoplay: settings.autoPlayOnOpen)
    }

    private func expandMediaURLs(_ urls: [URL]) -> [URL] {
        DiskAccessService.shared.registerEditableFolders(for: urls)
        var result: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if url.isFileURL,
               FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
               isDirectory.boolValue {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
                var found: [URL] = []
                while let next = enumerator?.nextObject() as? URL {
                    if Self.mediaExtensions.contains(next.pathExtension.lowercased()) {
                        found.append(next)
                    }
                }
                found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                result.append(contentsOf: found)
            } else if !url.isFileURL || Self.mediaExtensions.contains(url.pathExtension.lowercased()) {
                result.append(url)
            }
        }
        return result
    }

    func openRecent(_ entry: RecentMediaEntry) {
        var resolved: URL?
        var accessed = false
        if let data = entry.bookmarkData {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                accessed = url.startAccessingSecurityScopedResource()
                resolved = url
                if stale, let idx = recents.firstIndex(where: { $0.id == entry.id }) {
                    let refreshed = try? url.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    recents[idx] = RecentMediaEntry(
                        urlString: url.absoluteString,
                        title: url.deletingPathExtension().lastPathComponent,
                        lastPosition: recents[idx].lastPosition,
                        duration: recents[idx].duration,
                        lastPlayedAt: recents[idx].lastPlayedAt,
                        bookmarkData: refreshed ?? recents[idx].bookmarkData
                    )
                    persistRecents()
                }
            }
        }
        guard let url = resolved ?? entry.url else {
            if accessed, let resolved {
                resolved.stopAccessingSecurityScopedResource()
            }
            removeRecent(entry)
            alertMessage = "“\(entry.title)” has an invalid URL and was removed from Recents."
            return
        }
        if url.isFileURL && !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            if accessed, let resolved {
                resolved.stopAccessingSecurityScopedResource()
            }
            removeRecent(entry)
            alertMessage = "“\(entry.title)” could no longer be found on disk and was removed from Recents."
            return
        }
        openFiles([url])
    }

    func removeRecent(_ entry: RecentMediaEntry) {
        recents.removeAll { $0.id == entry.id }
        persistRecents()
    }

    // MARK: - Loading

    func play(index: Int) {
        guard playlist.indices.contains(index) else { return }
        currentItemID = playlist[index].id
        loadCurrent(autoplay: true)
    }

    private func loadCurrent(autoplay: Bool) {
        showFileHub = false
        loadTask?.cancel()
        loadTask = Task { await performLoad(autoplay: autoplay) }
    }

    private func resetPlaybackState() {
        aiSubtitleTask?.cancel()
        aiSubtitleTask = nil
        isGeneratingAISubtitles = false
        aiSubtitleProgress = 0
        aiSubtitleStatusMessage = ""
        isUsingAISubtitles = false
        isPlaying = false
        isBuffering = false
        bufferingSince = nil
        currentTime = 0
        duration = 0
        bufferedFraction = 0
        chapters = []
        userBookmarks = []
        hasUnsavedChapters = false
        editingChapter = nil
        audioOptions = []
        subtitleOptions = []
        selectedAudioIndex = nil
        selectedSubtitleIndex = nil
        audioGroup = nil
        subtitleGroup = nil
        externalCues = []
        externalSubtitleName = nil
        subtitleDelay = 0
        abLoop = ABLoopState()
        technicalInfo = MediaTechnicalInfo()
        currentFinderTags = []
        isAVSeekInProgress = false
        pendingAVChaseTarget = nil
        currentChapter = nil
        thumbnailService.reset()
    }

    private func performLoad(autoplay: Bool, suppressResumeSeek: Bool = false) async {
        guard let item = currentPlaylistItem else { return }
        saveCurrentPosition()
        loadGeneration += 1
        let generation = loadGeneration

        compositionTask?.cancel()
        endTask?.cancel()
        resetPlaybackState()
        loadedItem = nil
        isLoading = true
        loadError = nil

        if useVLC {
            vlcBackend.stop()
            useVLC = false
        }
        vlcEndHandled = false
        vlcTickCount = 0

        // Load Finder tags and per-file / per-folder persistent profile
        currentFinderTags = FinderTagService.readTags(for: item.url)
        let resolvedProfile = profileStore.resolvedSettings(for: item.url, defaultSpeed: settings.defaultSpeed)
        userBookmarks = resolvedProfile.bookmarks
        if settings.rememberPerFilePlaybackSettings {
            speed = resolvedProfile.speed
            equalizer = resolvedProfile.equalizer
            subtitleDelay = resolvedProfile.subtitleDelay
        } else {
            speed = settings.defaultSpeed
        }
        audioEQProcessor.update(configuration: equalizer)

        let newAsset = AVURLAsset(url: item.url)
        let newItem = AVPlayerItem(asset: newAsset)
        newItem.audioTimePitchAlgorithm = pitchMode.avAlgorithm
        asset = newAsset
        playerItem = newItem
        player.pause()
        player.replaceCurrentItem(with: newItem)
        observeEnd(of: newItem)

        do {
            let (loadedDuration, playable) = try await newAsset.load(.duration, .isPlayable)
            guard generation == loadGeneration else { return }

            // AVFoundation may report the container as playable while none of its tracks are
            // (e.g. AVI with an unsupported codec), so check the tracks too.
            var avPlayable = playable
            var loadedTracks: [AVAssetTrack] = []
            if playable, let tracks = try? await newAsset.load(.tracks), !tracks.isEmpty {
                loadedTracks = tracks
                var anyTrackPlayable = false
                for track in tracks {
                    if (try? await track.load(.isPlayable)) == true {
                        anyTrackPlayable = true
                        break
                    }
                }
                avPlayable = anyTrackPlayable
            }
            guard generation == loadGeneration else { return }

            guard avPlayable else {
                await loadWithVLC(
                    item: item,
                    generation: generation,
                    autoplay: autoplay,
                    suppressResumeSeek: suppressResumeSeek
                )
                return
            }

            loadedItem = item
            duration = (loadedDuration.isNumeric && loadedDuration.seconds > 0) ? loadedDuration.seconds : 0
            updatePlaylistDuration(id: item.id, seconds: duration)

            // Attach real-time 10-band Audio EQ processing tap for AVPlayer audio tracks
            let audioTracks = loadedTracks.filter { $0.mediaType == .audio }
            if !audioTracks.isEmpty, let mix = audioEQProcessor.buildAudioMix(for: audioTracks) {
                newItem.audioMix = mix
            }

            thumbnailService.configure(asset: newAsset, mediaURL: item.url)

            await loadChapters(from: newAsset, generation: generation)
            await loadMediaSelections(from: newAsset, item: newItem, generation: generation)
            let info = await MediaExporter.inspectAsset(newAsset, url: item.url)
            guard generation == loadGeneration else { return }
            technicalInfo = info
            loadInitialSubtitles(for: item.url)
            restoreSavedTrackSelections(from: resolvedProfile)
            if let pending = pendingSubtitleURL {
                pendingSubtitleURL = nil
                loadExternalSubtitle(url: pending)
            }

            if adjustments.hasColorFilterChanges {
                refreshVideoComposition()
            }

            applyVolume()
            applySpeed()

            // Resume where the user left off (checking both MediaProfileStore and recents)
            let recentPos = recents.first(where: { $0.urlString == item.url.absoluteString })?.lastPosition ?? 0
            let resumeTarget = max(resolvedProfile.lastPosition, recentPos)
            if !suppressResumeSeek,
               settings.resumePlaybackPosition,
               resumeTarget > 5, duration > 0, resumeTarget < duration - 10 {
                _ = await player.seek(to: CMTime(seconds: resumeTarget, preferredTimescale: 600))
                guard generation == loadGeneration else { return }
                currentTime = resumeTarget
                showOSD(icon: "arrow.counterclockwise", title: "Resumed at \(TimeFormatter.string(from: resumeTarget))")
            }

            if autoplay {
                startPlayback()
            }
            isLoading = false
            syncWindowRepresentedURL()
            registerRecent(item)
            profileStore.updatePlaybackProgress(for: item.url, position: currentTime, duration: duration)
            updateNowPlayingInfo()
        } catch {
            guard generation == loadGeneration else { return }
            // AVFoundation couldn't even open the file; let libVLC have a try before giving up.
            await loadWithVLC(
                item: item,
                generation: generation,
                autoplay: autoplay,
                suppressResumeSeek: suppressResumeSeek,
                avError: error
            )
        }
    }

    /// Plays `item` with libVLC. Called when AVFoundation can't open or decode the media.
    private func loadWithVLC(
        item: PlaylistItem,
        generation: Int,
        autoplay: Bool,
        suppressResumeSeek: Bool = false,
        avError: Error? = nil
    ) async {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        asset = nil
        endTask?.cancel()
        compositionTask?.cancel()
        pipBridge.stopPiPIfActive()

        let resolvedProfile = profileStore.resolvedSettings(for: item.url, defaultSpeed: settings.defaultSpeed)

        useVLC = true
        vlcEndHandled = false
        vlcTickCount = 0
        vlcBackend.apply(volume: volume, muted: isMuted)
        vlcBackend.apply(rate: speed)
        vlcBackend.apply(equalizer: equalizer)

        let opened = await vlcBackend.open(url: item.url, startMuted: !autoplay)
        guard generation == loadGeneration else {
            return
        }

        guard opened else {
            pendingSubtitleURL = nil
            vlcBackend.stop()
            useVLC = false
            isLoading = false
            let reason = avError.map { " (\($0.localizedDescription))" } ?? ""
            loadError = "\u{201C}\(item.url.lastPathComponent)\u{201D} couldn\u{2019}t be opened by either the system player or the built-in VLC engine\(reason). The file may be damaged or use an unsupported codec."
            return
        }

        loadedItem = item
        duration = vlcBackend.durationSeconds
        updatePlaylistDuration(id: item.id, seconds: duration)
        thumbnailService.configure(asset: nil, mediaURL: item.url)
        syncVLCTracks()
        let embeddedVLCChapters = vlcBackend.chapters()
        if !embeddedVLCChapters.isEmpty {
            chapters = embeddedVLCChapters
        } else if let savedFallback = SidecarChapterStore.shared.loadChapters(for: item.url) {
            chapters = savedFallback
        } else {
            chapters = []
        }
        technicalInfo = vlcBackend.technicalInfo(for: item.url)
        loadInitialSubtitles(for: item.url)
        restoreSavedTrackSelections(from: resolvedProfile)
        if let pending = pendingSubtitleURL {
            pendingSubtitleURL = nil
            loadExternalSubtitle(url: pending)
        }
        if subtitleDelay != 0 {
            vlcBackend.setSubtitleDelay(seconds: subtitleDelay)
        }
        applySpeed()
        vlcBackend.apply(equalizer: equalizer)
        vlcBackend.apply(adjustments: adjustments)
        vlcBackend.apply(aspectMode: adjustments.aspectMode)

        // Resume where the user left off
        let recentPos = recents.first(where: { $0.urlString == item.url.absoluteString })?.lastPosition ?? 0
        let resumeTarget = max(resolvedProfile.lastPosition, recentPos)
        if !suppressResumeSeek,
           settings.resumePlaybackPosition,
           resumeTarget > 5, duration > 0, resumeTarget < duration - 10, vlcBackend.isSeekable {
            vlcBackend.seek(to: resumeTarget)
            currentTime = resumeTarget
            showOSD(icon: "arrow.counterclockwise", title: "Resumed at \(TimeFormatter.string(from: resumeTarget))")
        }

        if autoplay {
            applyVolume()
            isPlaying = true
        } else {
            vlcBackend.pause()
            isPlaying = false
            applyVolume()
        }
        isLoading = false
        syncWindowRepresentedURL()
        registerRecent(item)
        profileStore.updatePlaybackProgress(for: item.url, position: currentTime, duration: duration)
        updateNowPlayingInfo()
    }

    private func restoreSavedTrackSelections(
        from resolved: (
            speed: Double,
            equalizer: AudioEqualizerConfiguration,
            subtitleDelay: Double,
            bookmarks: [ChapterMarker],
            lastPosition: Double,
            audioTrackTitle: String?,
            subtitleTrackTitle: String?,
            subtitlesExplicitlyOff: Bool
        )
    ) {
        guard settings.rememberPerFilePlaybackSettings else { return }

        if let wantedAudio = resolved.audioTrackTitle,
           let match = audioOptions.first(where: { $0.title == wantedAudio }) {
            selectAudio(match.id, showNotification: false)
        }

        if resolved.subtitlesExplicitlyOff {
            if !externalCues.isEmpty {
                externalCues = []
                externalSubtitleName = nil
                isUsingAISubtitles = false
            }
            deselectEmbeddedSubtitles()
        } else if let wantedSub = resolved.subtitleTrackTitle,
                  externalCues.isEmpty,
                  let match = subtitleOptions.first(where: { $0.title == wantedSub }) {
            selectSubtitle(match.id, showNotification: false)
        }
    }

    /// Copies libVLC's audio/subtitle track lists into the observable engine state.
    private func syncVLCTracks() {
        vlcBackend.refreshTracks()
        audioOptions = vlcBackend.audioTracks.enumerated().map {
            SelectableTrackOption(id: $0.offset, title: $0.element.name, languageCode: nil)
        }
        subtitleOptions = vlcBackend.subtitleTracks.enumerated().map {
            SelectableTrackOption(id: $0.offset, title: $0.element.name, languageCode: nil)
        }
        selectedAudioIndex = vlcBackend.selectedAudioPosition
        if !externalCues.isEmpty {
            vlcBackend.selectSubtitle(position: nil)
            selectedSubtitleIndex = nil
        } else {
            selectedSubtitleIndex = vlcBackend.selectedSubtitlePosition
        }
    }

    private func updatePlaylistDuration(id: UUID, seconds: Double) {
        guard seconds > 0, let index = playlist.firstIndex(where: { $0.id == id }) else { return }
        playlist[index].duration = seconds
    }

    private func loadChapters(from asset: AVURLAsset, generation: Int) async {
        var result: [ChapterMarker] = []
        if let locales = try? await asset.load(.availableChapterLocales), !locales.isEmpty,
           let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages) {
            for (index, group) in groups.enumerated() {
                var title = "Chapter \(index + 1)"
                if let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first,
                   let string = try? await titleItem.load(.stringValue), !string.isEmpty {
                    title = string
                }
                result.append(
                    ChapterMarker(
                        title: title,
                        startTime: group.timeRange.start.seconds,
                        duration: group.timeRange.duration.seconds
                    )
                )
            }
        }
        guard generation == loadGeneration else { return }
        if !result.isEmpty {
            chapters = result
        } else if let fallback = SidecarChapterStore.shared.loadChapters(for: asset.url) {
            chapters = fallback
        } else {
            chapters = []
        }
    }

    private func loadMediaSelections(from asset: AVURLAsset, item: AVPlayerItem, generation: Int) async {
        let audio = try? await asset.loadMediaSelectionGroup(for: .audible)
        let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard generation == loadGeneration else { return }

        audioGroup = audio
        subtitleGroup = legible

        if let audio {
            audioOptions = audio.options.enumerated().map { index, option in
                SelectableTrackOption(id: index, title: option.displayName, languageCode: option.locale?.identifier)
            }
            if let selected = item.currentMediaSelection.selectedMediaOption(in: audio) {
                selectedAudioIndex = audio.options.firstIndex(of: selected)
            }
        }
        if let legible {
            subtitleOptions = legible.options.enumerated().map { index, option in
                SelectableTrackOption(id: index, title: option.displayName, languageCode: option.locale?.identifier)
            }
            if let selected = item.currentMediaSelection.selectedMediaOption(in: legible) {
                selectedSubtitleIndex = legible.options.firstIndex(of: selected)
            }
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        endTask?.cancel()
        endTask = Task { [weak self] in
            let notifications = NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification,
                object: item
            )
            for await _ in notifications {
                self?.handlePlaybackEnded()
            }
        }
    }

    private func handlePlaybackEnded() {
        switch loopMode {
        case .one:
            if useVLC {
                vlcEndHandled = false
                currentTime = 0
                vlcBackend.restart(at: 0)
                isPlaying = true
            } else {
                seek(to: 0)
                startPlayback()
            }
        case .all, .off:
            if let next = nextIndex(wrap: loopMode == .all) {
                if next == currentIndex {
                    if useVLC {
                        vlcEndHandled = false
                        currentTime = 0
                        vlcBackend.restart(at: 0)
                        isPlaying = true
                    } else {
                        seek(to: 0)
                        startPlayback()
                    }
                } else {
                    clearResumePosition()
                    loadedItem = nil
                    play(index: next)
                }
            } else {
                isPlaying = false
                currentTime = duration
                clearResumePosition()
            }
        }
    }

    // MARK: - Time loop

    private func startTimeLoop() {
        timeTask?.cancel()
        timeTask = Task { [weak self] in
            while !Task.isCancelled {
                let intervalMs: Int
                if let self, self.hasMedia, self.isPlaying, !self.isLoading {
                    intervalMs = 33
                } else {
                    intervalMs = 180
                }
                try? await Task.sleep(for: .milliseconds(intervalMs))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard !isLoading else { return }
        if useVLC {
            tickVLC()
            return
        }
        guard let item = playerItem else { return }
        let playing = player.timeControlStatus != .paused
        if isPlaying != playing {
            isPlaying = playing
        }
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && !isScrubbing && !isAVSeekInProgress
        updateBufferingState(currentlyWaiting: waiting)

        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        if !isScrubbing && !isAVSeekInProgress && abs(currentTime - seconds) > 0.001 {
            currentTime = seconds
            syncCurrentChapter()
        }

        if duration <= 0, item.duration.isNumeric, item.duration.seconds > 0 {
            duration = item.duration.seconds
        }

        if duration > 0, let range = item.loadedTimeRanges.last?.timeRangeValue {
            let end = (range.start + range.duration).seconds
            if end.isFinite {
                let nextBuffered = min(max(end / duration, 0), 1)
                if abs(bufferedFraction - nextBuffered) > 0.002 {
                    bufferedFraction = nextBuffered
                }
            }
        }

        let now = Date()
        if isPlaying, !isScrubbing,
           let a = abLoop.pointA, let b = abLoop.pointB, b > a, seconds >= b,
           now.timeIntervalSince(lastABLoopSeekDate) > 0.35 {
            lastABLoopSeekDate = now
            seek(to: a)
            return
        }

        if now.timeIntervalSince(lastNowPlayingUpdate) > 1.0 {
            updateNowPlayingInfo()
        }

        if now.timeIntervalSince(lastPositionSave) > 5 {
            lastPositionSave = now
            saveCurrentPosition()
        }
    }

    // MARK: - Transport

    /// libVLC counterpart of `tick()`: mirrors player state into the observable engine properties.
    private func tickVLC() {
        guard !isLoading else { return }
        vlcTickCount += 1

        let playing = vlcBackend.isActivelyPlaying
        if isPlaying != playing, !vlcEndHandled {
            isPlaying = playing
        }
        let waiting = vlcBackend.isBuffering && !isScrubbing && !vlcEndHandled
        updateBufferingState(currentlyWaiting: waiting)

        let seconds = vlcBackend.currentSeconds
        if !isScrubbing && abs(currentTime - seconds) > 0.001 {
            currentTime = seconds
            syncCurrentChapter()
        }

        if duration <= 0 {
            let length = vlcBackend.durationSeconds
            if length > 0 {
                duration = length
                if let id = currentItemID { updatePlaylistDuration(id: id, seconds: length) }
            }
        }

        // Video size and track lists can appear a little after playback starts.
        if technicalInfo.naturalSize == .zero, vlcBackend.videoSize.width > 0, let url = currentPlaylistItem?.url {
            technicalInfo = vlcBackend.technicalInfo(for: url)
        }
        if vlcTickCount % 15 == 0, vlcBackend.refreshTracks() {
            syncVLCTracks()
        }
        if chapters.isEmpty, !hasUnsavedChapters, vlcTickCount <= 600, vlcTickCount % 60 == 0 {
            chapters = vlcBackend.chapters()
        }

        if vlcBackend.hasEnded {
            if !vlcEndHandled {
                vlcEndHandled = true
                handlePlaybackEnded()
            }
            return
        }

        let now = Date()
        if isPlaying, !isScrubbing,
           let a = abLoop.pointA, let b = abLoop.pointB, b > a, seconds >= b,
           now.timeIntervalSince(lastABLoopSeekDate) > 0.35 {
            lastABLoopSeekDate = now
            seek(to: a)
            return
        }

        if now.timeIntervalSince(lastNowPlayingUpdate) > 1.0 {
            updateNowPlayingInfo()
        }

        if now.timeIntervalSince(lastPositionSave) > 5 {
            lastPositionSave = now
            saveCurrentPosition()
        }
    }

    func startPlayback() {
        if useVLC {
            if vlcBackend.hasEnded {
                // libVLC needs a fresh start after the stream ended.
                vlcEndHandled = false
                vlcBackend.restart(at: 0)
            } else {
                vlcBackend.play()
            }
            isPlaying = true
            return
        }
        if duration > 0, currentTime >= duration - 0.2 {
            seek(to: 0)
        }
        player.defaultRate = Float(speed)
        player.play()
        isPlaying = true
    }

    private func updateBufferingState(currentlyWaiting: Bool) {
        if currentlyWaiting {
            let now = Date()
            if let since = bufferingSince {
                if !isBuffering && now.timeIntervalSince(since) >= 0.4 {
                    isBuffering = true
                }
            } else {
                bufferingSince = now
            }
        } else {
            bufferingSince = nil
            if isBuffering {
                isBuffering = false
            }
        }
    }

    func pause() {
        updateBufferingState(currentlyWaiting: false)
        if useVLC {
            vlcBackend.pause()
            isPlaying = false
            return
        }
        player.pause()
        isPlaying = false
    }

    func togglePlayPause() {
        guard !isLoading, loadError == nil else { return }
        guard playerItem != nil || useVLC else {
            presentOpenPanel()
            return
        }
        let currentlyPlaying = useVLC ? vlcBackend.isActivelyPlaying : (player.timeControlStatus != .paused)
        if !currentlyPlaying {
            if useVLC && vlcBackend.hasEnded {
                vlcEndHandled = false
                currentTime = 0
                vlcBackend.restart(at: 0)
                isPlaying = true
            } else {
                if duration > 0, currentTime >= duration - 0.2 {
                    seek(to: 0)
                }
                startPlayback()
            }
            showOSD(icon: "play.fill", title: "Play")
        } else {
            pause()
            showOSD(icon: "pause.fill", title: "Pause")
        }
    }

    func stop() {
        saveCurrentPosition()
        loadTask?.cancel()
        endTask?.cancel()
        compositionTask?.cancel()
        loadGeneration += 1
        pendingSubtitleURL = nil
        pipBridge.stopPiPIfActive()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if useVLC {
            vlcBackend.stop()
            useVLC = false
        }
        playerItem = nil
        asset = nil
        loadedItem = nil
        currentItemID = nil
        isLoading = false
        loadError = nil
        resetPlaybackState()
        syncWindowRepresentedURL()
        releaseSleepAssertion()
        clearNowPlayingInfo()
    }

    func returnToHome() {
        showFileHub = false
        if isChromelessFloating {
            toggleChromelessFloatingMode()
        }
        pipBridge.stopPiPIfActive()
        stop()
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        let target = min(max(0, seconds), upper)
        currentTime = target
        syncCurrentChapter()
        if useVLC {
            if vlcBackend.hasEnded {
                vlcEndHandled = false
                vlcBackend.restart(at: target)
                isPlaying = true
                updateNowPlayingInfo()
            } else if precise {
                vlcBackend.seek(to: target)
                lastVLCScrubSeekDate = Date()
                updateNowPlayingInfo()
            } else {
                let now = Date()
                if now.timeIntervalSince(lastVLCScrubSeekDate) >= 0.055 {
                    lastVLCScrubSeekDate = now
                    vlcBackend.seek(to: target)
                }
            }
            return
        }

        // Smooth chase-to-time seeking: avoids cancelling in-flight frame decodes while scrubbing.
        pendingAVChaseTarget = (seconds: target, precise: precise)
        if !isAVSeekInProgress {
            dispatchNextAVSeek()
        }
        if !isScrubbing && precise {
            updateNowPlayingInfo()
        }
    }

    private func dispatchNextAVSeek() {
        guard let next = pendingAVChaseTarget else {
            isAVSeekInProgress = false
            return
        }
        pendingAVChaseTarget = nil
        isAVSeekInProgress = true

        let generation = loadGeneration
        let time = CMTime(seconds: next.seconds, preferredTimescale: 600)
        let tolerance: CMTime = next.precise ? .zero : CMTime(seconds: 0.2, preferredTimescale: 600)

        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                if self.pendingAVChaseTarget != nil {
                    self.dispatchNextAVSeek()
                } else {
                    self.isAVSeekInProgress = false
                    if !self.isScrubbing {
                        self.updateNowPlayingInfo()
                    }
                }
            }
        }
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
        let sign = delta >= 0 ? "+" : "\u{2212}"
        showOSD(
            icon: delta >= 0 ? "goforward" : "gobackward",
            title: "\(sign)\(AppSettings.formatSeconds(abs(delta)))",
            detail: TimeFormatter.string(from: currentTime)
        )
    }

    func stepFrame(by count: Int) {
        pause()
        if useVLC {
            if count > 0 {
                for _ in 0..<count { vlcBackend.nextFrame() }
            } else {
                // libVLC can't step backwards; approximate with a ~1 frame (40 ms) seek.
                seek(to: currentTime + Double(count) * 0.04)
            }
        } else {
            playerItem?.step(byCount: count)
        }
        showOSD(
            icon: count > 0 ? "forward.frame.fill" : "backward.frame.fill",
            title: count > 0 ? "Next Frame" : "Previous Frame",
            detail: TimeFormatter.string(from: currentTime)
        )
    }

    // MARK: - Playlist navigation

    private func nextIndex(wrap: Bool) -> Int? {
        guard let index = currentIndex, !playlist.isEmpty else { return nil }
        if shuffleEnabled, playlist.count > 1 {
            return playlist.indices.filter { $0 != index }.randomElement()
        }
        if index + 1 < playlist.count { return index + 1 }
        return wrap ? 0 : nil
    }

    func nextTrack() {
        if let next = nextIndex(wrap: loopMode == .all) {
            play(index: next)
        } else {
            showOSD(icon: "forward.end.fill", title: "End of playlist")
        }
    }

    func previousTrack() {
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        guard let index = currentIndex else { return }
        if index > 0 {
            play(index: index - 1)
        } else if loopMode == .all, let last = playlist.indices.last {
            play(index: last)
        } else {
            seek(to: 0)
        }
    }

    func nextChapter() {
        if let next = chapters.first(where: { $0.startTime > currentTime + 0.5 }) {
            seek(to: next.startTime)
            showOSD(icon: "list.bullet.rectangle", title: next.title)
        } else {
            nextTrack()
        }
    }

    func previousChapter() {
        if chapters.isEmpty {
            previousTrack()
            return
        }
        let current = chapter(at: currentTime)
        if let current, currentTime - current.startTime > 3 {
            seek(to: current.startTime)
            showOSD(icon: "list.bullet.rectangle", title: current.title)
        } else if let previous = chapters.last(where: { $0.startTime < (current?.startTime ?? currentTime) - 0.5 }) {
            seek(to: previous.startTime)
            showOSD(icon: "list.bullet.rectangle", title: previous.title)
        } else {
            seek(to: 0)
        }
    }

    func removeFromPlaylist(ids: Set<UUID>) {
        let removingCurrent = currentItemID.map { ids.contains($0) } ?? false
        let oldIndex = currentIndex
        let removedBefore = oldIndex.map { idx in
            playlist.prefix(idx).filter { ids.contains($0.id) }.count
        } ?? 0
        playlist.removeAll { ids.contains($0.id) }
        guard removingCurrent else { return }
        if playlist.isEmpty {
            stop()
        } else {
            let target = min(max(0, (oldIndex ?? 0) - removedBefore), playlist.count - 1)
            play(index: target)
        }
    }

    func clearPlaylist() {
        playlist.removeAll()
        activeSavedPlaylistID = nil
        stop()
    }

    // MARK: - Saved Video Playlists (Up to 10, Single-Click Play)

    /// Loads and immediately starts playing a saved playlist with a single click.
    func playSavedPlaylist(_ saved: SavedPlaylist) {
        let items = savedPlaylistStore.resolvePlaylistItems(for: saved)
        guard !items.isEmpty else {
            alertMessage = "None of the video files in “\(saved.name)” could be found on disk."
            return
        }
        playlist = items
        activeSavedPlaylistID = saved.id
        currentItemID = items.first?.id
        loadCurrent(autoplay: true)
        showOSD(
            icon: "play.square.stack.fill",
            title: "Playing \(saved.name)",
            detail: "\(items.count) \(items.count == 1 ? "video" : "videos")"
        )
    }

    func appendSavedPlaylist(_ saved: SavedPlaylist) {
        let items = savedPlaylistStore.resolvePlaylistItems(for: saved)
        guard !items.isEmpty else {
            alertMessage = "None of the video files in “\(saved.name)” could be found on disk."
            return
        }
        if !hasMedia {
            playSavedPlaylist(saved)
            return
        }
        playlist.append(contentsOf: items)
        showOSD(
            icon: "text.badge.plus",
            title: "Added \(saved.name)",
            detail: "\(items.count) \(items.count == 1 ? "video" : "videos")"
        )
    }

    func presentSaveCurrentPlaylistSheet() {
        if playlist.isEmpty {
            createSavedPlaylistFromOpenPanel()
            return
        }
        pendingItemsForSavedPlaylist = nil
        activeSheet = .savePlaylist
    }

    func createSavedPlaylistFromOpenPanel() {
        bulkAddTarget = .newSavedPlaylist
        activeSheet = .bulkAddToPlaylist
    }

    func pickMediaItemsFromOpenPanel(message: String) -> [PlaylistItem] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "\(message) (Hold ⌘ or ⇧ to select multiple)"
        let extra = Self.mediaExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = [.movie, .audiovisualContent, .audio] + extra
        guard panel.runModal() == .OK else { return [] }

        let items = expandMediaURLsToItems(panel.urls)
        if items.isEmpty {
            alertMessage = "No playable media files were found."
        }
        return items
    }

    func pickFolderFromOpenPanel(startingAt directory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = directory
        panel.message = "Choose a folder to browse videos"
        panel.prompt = "Open Folder"
        guard panel.runModal() == .OK else { return nil }
        if let url = panel.url {
            DiskAccessService.shared.registerEditableFolders(for: [url])
        }
        return panel.url
    }

    func pickFoldersFromOpenPanel(startingAt directory: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = directory
        panel.message = "Choose a folder to browse, or ⌘/⇧-select multiple folders"
        panel.prompt = "Select"
        guard panel.runModal() == .OK else { return [] }
        DiskAccessService.shared.registerEditableFolders(for: panel.urls)
        return panel.urls
    }

    func expandMediaURLsToItems(_ urls: [URL]) -> [PlaylistItem] {
        expandMediaURLs(urls).map { PlaylistItem(url: $0) }
    }

    func presentEditSavedPlaylistSheet(_ saved: SavedPlaylist) {
        editingSavedPlaylistID = saved.id
        activeSheet = .editSavedPlaylist
    }

    func bulkAddFilesToSavedPlaylist(_ saved: SavedPlaylist) {
        bulkAddTarget = .existingSavedPlaylist(saved.id)
        activeSheet = .bulkAddToPlaylist
    }

    @discardableResult
    func commitBulkAddToSavedPlaylist(id: UUID, items: [PlaylistItem]) -> Int {
        guard !items.isEmpty,
              let saved = savedPlaylistStore.playlists.first(where: { $0.id == id }) else {
            return 0
        }
        let result = savedPlaylistStore.appendItems(items, to: id, skipDuplicates: true)
        if result.addedCount > 0 {
            let skipped = items.count - result.addedCount
            let detail = skipped > 0
                ? "\(result.updated?.trackCount ?? 0) total • \(skipped) duplicate\(skipped == 1 ? "" : "s") skipped"
                : "\(result.updated?.trackCount ?? 0) videos total"
            showOSD(
                icon: "text.badge.plus",
                title: "Added \(result.addedCount) to “\(saved.name)”",
                detail: detail
            )
        } else {
            showOSD(
                icon: "checkmark.circle",
                title: "Already in “\(saved.name)”",
                detail: "All selected videos were already included"
            )
        }
        return result.addedCount
    }

    @discardableResult
    func commitBulkNewSavedPlaylist(name: String, items: [PlaylistItem], replacingID: UUID? = nil) -> SavedPlaylist? {
        guard !items.isEmpty else { return nil }
        do {
            if let replacingID {
                if let updated = try savedPlaylistStore.updatePlaylist(id: replacingID, name: name, items: items) {
                    showOSD(
                        icon: "checkmark.circle.fill",
                        title: "Updated “\(updated.name)”",
                        detail: "\(updated.trackCount) \(updated.trackCount == 1 ? "video" : "videos")"
                    )
                    return updated
                }
            } else {
                let created = try savedPlaylistStore.saveNewPlaylist(name: name, items: items)
                showOSD(
                    icon: "star.square.on.square.fill",
                    title: "Saved “\(created.name)”",
                    detail: "\(created.trackCount) \(created.trackCount == 1 ? "video" : "videos") • Slot \(savedPlaylistStore.playlists.count) of \(SavedPlaylistStore.maxPlaylists)"
                )
                return created
            }
        } catch {
            alertMessage = error.localizedDescription
        }
        return nil
    }

    func saveEditedPlaylist(id: UUID, name: String, tracks: [SavedPlaylistTrack]) {
        do {
            if let updated = try savedPlaylistStore.updateSavedPlaylist(id: id, name: name, tracks: tracks) {
                showOSD(
                    icon: "checkmark.circle.fill",
                    title: "Updated “\(updated.name)”",
                    detail: "\(updated.trackCount) \(updated.trackCount == 1 ? "video" : "videos")"
                )
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func commitSavedPlaylist(name: String, replacingID: UUID? = nil) {
        let itemsToSave = pendingItemsForSavedPlaylist ?? playlist
        defer { pendingItemsForSavedPlaylist = nil }
        guard !itemsToSave.isEmpty else { return }

        do {
            if let replacingID {
                if let updated = try savedPlaylistStore.updatePlaylist(id: replacingID, name: name, items: itemsToSave) {
                    if playlist == itemsToSave {
                        activeSavedPlaylistID = updated.id
                    }
                    showOSD(
                        icon: "checkmark.circle.fill",
                        title: "Updated “\(updated.name)”",
                        detail: "\(updated.trackCount) \(updated.trackCount == 1 ? "video" : "videos")"
                    )
                }
            } else {
                let created = try savedPlaylistStore.saveNewPlaylist(name: name, items: itemsToSave)
                if playlist == itemsToSave {
                    activeSavedPlaylistID = created.id
                }
                showOSD(
                    icon: "star.square.on.square.fill",
                    title: "Saved “\(created.name)”",
                    detail: "Slot \(savedPlaylistStore.playlists.count) of \(SavedPlaylistStore.maxPlaylists)"
                )
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func updateSavedPlaylistWithCurrentQueue(_ saved: SavedPlaylist) {
        guard !playlist.isEmpty else { return }
        do {
            if let updated = try savedPlaylistStore.updatePlaylist(id: saved.id, items: playlist) {
                activeSavedPlaylistID = updated.id
                showOSD(
                    icon: "checkmark.circle.fill",
                    title: "Updated “\(updated.name)”",
                    detail: "\(updated.trackCount) \(updated.trackCount == 1 ? "video" : "videos")"
                )
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func deleteSavedPlaylist(_ saved: SavedPlaylist) {
        savedPlaylistStore.deletePlaylist(id: saved.id)
        if activeSavedPlaylistID == saved.id {
            activeSavedPlaylistID = nil
        }
        showOSD(icon: "trash", title: "Deleted “\(saved.name)”")
    }

    // MARK: - Move to Trash & Auto-Advance

    var canTrashCurrentMedia: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    func requestTrashCurrentVideo() {
        guard canTrashCurrentMedia else { return }
        if settings.confirmBeforeTrash {
            pendingTrashConfirmation = true
        } else {
            Task { await trashCurrentVideoAndAdvance() }
        }
    }

    func trashCurrentVideoAndAdvance() async {
        guard !isTrashing else { return }
        guard let index = currentIndex else { return }
        let item = playlist[index]
        guard item.url.isFileURL else { return }

        isTrashing = true
        defer { isTrashing = false }

        // Cancel background tasks and release open media handles before moving the file to Trash.
        loadTask?.cancel()
        aiSubtitleTask?.cancel()
        aiSubtitleTask = nil
        endTask?.cancel()
        compositionTask?.cancel()
        loadGeneration += 1

        player.pause()
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        asset = nil
        if useVLC {
            vlcBackend.stop()
            useVLC = false
        }
        loadedItem = nil
        isPlaying = false

        DiskAccessService.shared.activateGrantedAccessForParent(of: item.url)
        let accessed = item.url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                item.url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try await moveFileToTrash(item.url)
        } catch {
            loadCurrent(autoplay: false)
            alertMessage = "Couldn’t move “\(item.url.lastPathComponent)” to Trash: \(error.localizedDescription)"
            return
        }

        recents.removeAll { $0.urlString == item.url.absoluteString }
        persistRecents()
        playlist.removeAll { $0.id == item.id }
        libraryStore.handleDeletedFile(url: item.url)
        fileHubStore.handleDeletedFile(url: item.url)
        savedPlaylistStore.handleDeletedFile(url: item.url)
        profileStore.handleDeletedFile(url: item.url)
        SidecarChapterStore.shared.handleDeletedFile(url: item.url)

        if playlist.isEmpty {
            stop()
            showOSD(icon: "trash.fill", title: "Moved to Trash", detail: item.title)
        } else {
            let targetIndex: Int
            if shuffleEnabled {
                targetIndex = playlist.indices.randomElement() ?? 0
            } else if index < playlist.count {
                targetIndex = index
            } else {
                targetIndex = 0
            }
            let nextItem = playlist[targetIndex]
            currentItemID = nextItem.id
            loadCurrent(autoplay: true)
            showOSD(icon: "trash.fill", title: "Moved to Trash", detail: "Next: \(nextItem.title)")
        }
    }

    func trashPlaylistItem(_ item: PlaylistItem) async {
        if item.id == currentItemID {
            await trashCurrentVideoAndAdvance()
            return
        }
        guard item.url.isFileURL else { return }

        DiskAccessService.shared.activateGrantedAccessForParent(of: item.url)
        let accessed = item.url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                item.url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try await moveFileToTrash(item.url)
            recents.removeAll { $0.urlString == item.url.absoluteString }
            persistRecents()
            playlist.removeAll { $0.id == item.id }
            libraryStore.handleDeletedFile(url: item.url)
            fileHubStore.handleDeletedFile(url: item.url)
            savedPlaylistStore.handleDeletedFile(url: item.url)
            profileStore.handleDeletedFile(url: item.url)
            SidecarChapterStore.shared.handleDeletedFile(url: item.url)
            showOSD(icon: "trash.fill", title: "Moved to Trash", detail: item.title)
        } catch {
            alertMessage = "Couldn’t move “\(item.url.lastPathComponent)” to Trash: \(error.localizedDescription)"
        }
    }

    private func moveFileToTrash(_ url: URL) async throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            _ = try await NSWorkspace.shared.recycle([url])
        }
    }

    func movePlaylist(from source: IndexSet, to destination: Int) {
        playlist.move(fromOffsets: source, toOffset: destination)
    }

    func cycleLoopMode() {
        loopMode.cycle()
        showOSD(icon: loopMode.iconName, title: loopMode.rawValue)
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        showOSD(icon: "shuffle", title: shuffleEnabled ? "Shuffle On" : "Shuffle Off")
    }

    // MARK: - A-B loop & bookmarks

    func cycleABLoop() {
        if abLoop.pointA == nil {
            abLoop.pointA = currentTime
            showOSD(icon: "a.circle", title: "Loop start", detail: TimeFormatter.string(from: currentTime, includeMilliseconds: true))
        } else if abLoop.pointB == nil, let a = abLoop.pointA {
            if currentTime > a + 0.2 {
                abLoop.pointB = currentTime
                showOSD(icon: "b.circle", title: "A\u{2013}B loop on", detail: TimeFormatter.string(from: currentTime, includeMilliseconds: true))
            } else if currentTime < a - 0.2 {
                abLoop.pointA = currentTime
                abLoop.pointB = a
                showOSD(
                    icon: "b.circle",
                    title: "A\u{2013}B loop on",
                    detail: "\(TimeFormatter.string(from: currentTime)) – \(TimeFormatter.string(from: a))"
                )
            } else {
                showOSD(icon: "b.circle", title: "Move further before setting B")
            }
        } else {
            clearABLoop()
        }
    }

    func clearABLoop() {
        abLoop = ABLoopState()
        showOSD(icon: "repeat", title: "A\u{2013}B loop cleared")
    }

    func addBookmark(label: String? = nil) {
        guard hasMedia else { return }
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = trimmed.isEmpty
            ? "Bookmark at \(TimeFormatter.string(from: currentTime))"
            : trimmed
        let bookmark = ChapterMarker(
            title: title,
            startTime: currentTime,
            isUserBookmark: true
        )
        userBookmarks.append(bookmark)
        userBookmarks.sort { $0.startTime < $1.startTime }
        if let url = currentPlaylistItem?.url {
            profileStore.saveBookmarks(userBookmarks, for: url)
        }
        showOSD(icon: "bookmark.fill", title: title, detail: TimeFormatter.string(from: currentTime))
    }

    func presentAddLabeledBookmarkSheet() {
        guard hasMedia else { return }
        editingBookmark = nil
        activeSheet = .addBookmark
    }

    func presentEditBookmarkSheet(_ bookmark: ChapterMarker) {
        guard hasMedia else { return }
        editingBookmark = bookmark
        activeSheet = .addBookmark
    }

    func saveBookmark(id: UUID?, title: String, time: Double) {
        guard hasMedia else { return }
        let clamped = clampChapterTime(time)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? "Bookmark at \(TimeFormatter.string(from: clamped))" : trimmed

        if let id, let idx = userBookmarks.firstIndex(where: { $0.id == id }) {
            userBookmarks[idx].title = finalTitle
            userBookmarks[idx].startTime = clamped
        } else {
            userBookmarks.append(
                ChapterMarker(
                    title: finalTitle,
                    startTime: clamped,
                    isUserBookmark: true
                )
            )
        }
        userBookmarks.sort { $0.startTime < $1.startTime }
        if let url = currentPlaylistItem?.url {
            profileStore.saveBookmarks(userBookmarks, for: url)
        }
        showOSD(icon: "bookmark.fill", title: "Saved “\(finalTitle)”", detail: TimeFormatter.string(from: clamped))
    }

    func deleteBookmark(id: UUID) {
        let removed = userBookmarks.first(where: { $0.id == id })?.title
        userBookmarks.removeAll { $0.id == id }
        if let url = currentPlaylistItem?.url {
            profileStore.saveBookmarks(userBookmarks, for: url)
        }
        showOSD(icon: "bookmark.slash", title: "Removed bookmark", detail: removed)
    }

    // MARK: - Chapter Editing & Saving Directly to Video File

    func presentAddChapterSheet() {
        guard canEditChapters else {
            alertMessage = "Chapters can only be added and saved on local video files."
            return
        }
        editingChapter = nil
        activeSheet = .addChapter
    }

    func presentEditChapterSheet(_ chapter: ChapterMarker) {
        guard canEditChapters else { return }
        editingChapter = chapter
        activeSheet = .editChapter
    }

    func addChapter(title: String, at time: Double, saveImmediately: Bool = false) async {
        guard canEditChapters else { return }
        let clampedTime = clampChapterTime(time)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? "Chapter \(chapters.count + 1)" : trimmed

        chapters.append(
            ChapterMarker(
                title: finalTitle,
                startTime: clampedTime,
                isUserBookmark: false
            )
        )
        chapters = Self.normalizedChapters(chapters, totalDuration: duration)
        hasUnsavedChapters = true

        if saveImmediately {
            await saveChaptersToCurrentFile()
        } else {
            showOSD(icon: "flag.fill", title: "Added “\(finalTitle)”", detail: TimeFormatter.string(from: clampedTime))
        }
    }

    func updateChapter(id: UUID, title: String, startTime: Double, saveImmediately: Bool = false) async {
        guard let index = chapters.firstIndex(where: { $0.id == id }) else { return }
        let clampedTime = clampChapterTime(startTime)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        chapters[index].title = trimmed.isEmpty ? "Chapter \(index + 1)" : trimmed
        chapters[index].startTime = clampedTime
        chapters = Self.normalizedChapters(chapters, totalDuration: duration)
        hasUnsavedChapters = true

        if saveImmediately {
            await saveChaptersToCurrentFile()
        } else {
            showOSD(icon: "flag.fill", title: "Updated chapter", detail: chapters.first(where: { $0.id == id })?.title)
        }
    }

    func deleteChapter(id: UUID, saveImmediately: Bool = false) async {
        let removedTitle = chapters.first(where: { $0.id == id })?.title
        chapters.removeAll { $0.id == id }
        chapters = Self.normalizedChapters(chapters, totalDuration: duration)
        hasUnsavedChapters = true

        if saveImmediately {
            await saveChaptersToCurrentFile()
        } else {
            showOSD(icon: "trash", title: "Removed chapter", detail: removedTitle)
        }
    }

    func promoteBookmarkToChapter(_ bookmark: ChapterMarker, saveImmediately: Bool = false) async {
        guard canEditChapters else { return }
        userBookmarks.removeAll { $0.id == bookmark.id }
        if let url = currentPlaylistItem?.url {
            profileStore.saveBookmarks(userBookmarks, for: url)
        }
        let cleanTitle = bookmark.title.hasPrefix("Bookmark at ")
            ? "Chapter \(chapters.count + 1)"
            : bookmark.title
        await addChapter(title: cleanTitle, at: bookmark.startTime, saveImmediately: saveImmediately)
    }

    func convertBookmarksToChapters(saveImmediately: Bool = false) async {
        guard canEditChapters, !userBookmarks.isEmpty else { return }
        for (offset, bookmark) in userBookmarks.enumerated() {
            let cleanTitle = bookmark.title.hasPrefix("Bookmark at ")
                ? "Chapter \(chapters.count + offset + 1)"
                : bookmark.title
            chapters.append(
                ChapterMarker(
                    title: cleanTitle,
                    startTime: clampChapterTime(bookmark.startTime),
                    isUserBookmark: false
                )
            )
        }
        userBookmarks.removeAll()
        if let url = currentPlaylistItem?.url {
            profileStore.saveBookmarks(userBookmarks, for: url)
        }
        chapters = Self.normalizedChapters(chapters, totalDuration: duration)
        hasUnsavedChapters = true

        if saveImmediately {
            await saveChaptersToCurrentFile()
        } else {
            showOSD(icon: "flag.2.crossed.fill", title: "Converted bookmarks to chapters")
        }
    }

    /// Saves `chapters` directly into the currently open video file (lossless QuickTime/ISO chapter track
    /// for MP4/M4V/MOV/3GP, with sidecar fallback for containers like MKV/AVI/WebM) and resumes at the same spot.
    func saveChaptersToCurrentFile() async {
        guard let item = currentPlaylistItem, item.url.isFileURL else {
            alertMessage = "Chapters can only be saved to local video files."
            return
        }
        guard !isSavingChapters else { return }

        let resumeTime = currentTime
        let wasPlaying = isPlaying
        let savedBookmarks = userBookmarks
        let savedCues = externalCues
        let savedSubName = externalSubtitleName
        let savedUsingAI = isUsingAISubtitles
        let savedABLoop = abLoop
        let normalized = Self.normalizedChapters(chapters, totalDuration: duration)
        chapters = normalized

        isSavingChapters = true
        defer { isSavingChapters = false }

        DiskAccessService.shared.activateGrantedAccessForParent(of: item.url)

        if MediaExporter.supportsInPlaceChapterEmbedding(for: item.url) {
            // Release open media file handles before replacing the file on disk.
            loadTask?.cancel()
            endTask?.cancel()
            compositionTask?.cancel()
            loadGeneration += 1

            player.pause()
            player.replaceCurrentItem(with: nil)
            playerItem = nil
            asset = nil
            if useVLC {
                vlcBackend.stop()
                useVLC = false
            }
            loadedItem = nil
            isPlaying = false

            let accessed = item.url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    item.url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                try await MediaExporter.writeChapters(normalized, into: item.url)
                SidecarChapterStore.shared.clearFallback(for: item.url)

                await reloadCurrentAfterChapterSave(
                    resumeTime: resumeTime,
                    wasPlaying: wasPlaying,
                    bookmarks: savedBookmarks,
                    externalCues: savedCues,
                    externalSubtitleName: savedSubName,
                    isUsingAISubtitles: savedUsingAI,
                    abLoop: savedABLoop
                )
                hasUnsavedChapters = false

                let summary = normalized.isEmpty
                    ? "Cleared chapters from file"
                    : "Saved \(normalized.count) \(normalized.count == 1 ? "chapter" : "chapters") to file"
                showOSD(icon: "checkmark.circle.fill", title: summary, detail: item.url.lastPathComponent)
            } catch {
                await reloadCurrentAfterChapterSave(
                    resumeTime: resumeTime,
                    wasPlaying: false,
                    bookmarks: savedBookmarks,
                    externalCues: savedCues,
                    externalSubtitleName: savedSubName,
                    isUsingAISubtitles: savedUsingAI,
                    abLoop: savedABLoop
                )
                chapters = normalized
                hasUnsavedChapters = true
                alertMessage = "Couldn’t save chapters into “\(item.url.lastPathComponent)”: \(error.localizedDescription)"
            }
        } else {
            do {
                try SidecarChapterStore.shared.saveChapters(normalized, for: item.url)
                hasUnsavedChapters = false
                let summary = normalized.isEmpty
                    ? "Cleared saved chapters"
                    : "Saved \(normalized.count) \(normalized.count == 1 ? "chapter" : "chapters")"
                showOSD(icon: "checkmark.circle.fill", title: summary, detail: item.url.lastPathComponent)
            } catch {
                alertMessage = "Couldn’t save chapters: \(error.localizedDescription)"
            }
        }
    }

    private func reloadCurrentAfterChapterSave(
        resumeTime: Double,
        wasPlaying: Bool,
        bookmarks: [ChapterMarker],
        externalCues savedCues: [SubtitleCue],
        externalSubtitleName savedName: String?,
        isUsingAISubtitles savedAI: Bool,
        abLoop savedABLoop: ABLoopState
    ) async {
        await performLoad(autoplay: false, suppressResumeSeek: true)
        userBookmarks = bookmarks
        abLoop = savedABLoop
        if !savedCues.isEmpty, externalCues.isEmpty {
            deselectEmbeddedSubtitles()
            externalCues = savedCues
            externalSubtitleName = savedName
            isUsingAISubtitles = savedAI
        }
        if resumeTime > 0.05 {
            if useVLC {
                vlcBackend.seek(to: resumeTime)
                currentTime = resumeTime
            } else {
                let target = CMTime(seconds: resumeTime, preferredTimescale: 600)
                _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                currentTime = resumeTime
            }
        }
        if wasPlaying {
            startPlayback()
        }
    }

    private func clampChapterTime(_ seconds: Double) -> Double {
        let upper = duration > 0.1 ? max(0, duration - 0.05) : .greatestFiniteMagnitude
        return min(max(0, seconds), upper)
    }

    private static func normalizedChapters(_ input: [ChapterMarker], totalDuration: Double) -> [ChapterMarker] {
        guard !input.isEmpty else { return [] }
        var sorted = input.sorted { $0.startTime < $1.startTime }
        var minStart = 0.0
        for index in sorted.indices {
            let clamped = max(minStart, max(0, sorted[index].startTime))
            sorted[index].startTime = clamped
            sorted[index].isUserBookmark = false
            minStart = clamped + 0.05
        }
        let effectiveTotal = max(totalDuration, (sorted.last?.startTime ?? 0) + 1.0)
        for index in sorted.indices {
            let nextStart = (index + 1 < sorted.count) ? sorted[index + 1].startTime : effectiveTotal
            sorted[index].duration = max(0.05, nextStart - sorted[index].startTime)
        }
        return sorted
    }

    // MARK: - Audio

    func applyVolume() {
        if useVLC {
            vlcBackend.apply(volume: volume, muted: isMuted)
            return
        }
        player.volume = Float(volume)
        player.isMuted = isMuted
    }

    func adjustVolume(by delta: Double) {
        volume = min(max(volume + delta, 0), 1)
        isMuted = false
        applyVolume()
        showOSD(icon: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", title: "Volume \(Int((volume * 100).rounded()))%", level: volume)
    }

    func toggleMute() {
        isMuted.toggle()
        applyVolume()
        showOSD(icon: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", title: isMuted ? "Muted" : "Unmuted")
    }

    func applySpeed() {
        if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
            profileStore.savePerFilePreferences(for: url, speed: speed)
        }
        if useVLC {
            vlcBackend.apply(rate: speed)
            updateNowPlayingInfo()
            return
        }
        player.defaultRate = Float(speed)
        if player.rate != 0 {
            player.rate = Float(speed)
        }
        updateNowPlayingInfo()
    }

    func changeSpeed(by delta: Double) {
        let newSpeed = min(max((speed + delta).rounded(toPlaces: 2), 0.25), 4.0)
        speed = newSpeed
        applySpeed()
        showOSD(icon: "speedometer", title: String(format: "Speed %.2f\u{00D7}", newSpeed))
    }

    func resetSpeed() {
        speed = 1.0
        applySpeed()
        showOSD(icon: "speedometer", title: "Speed 1.00\u{00D7}")
    }

    func applyPitchMode() {
        playerItem?.audioTimePitchAlgorithm = pitchMode.avAlgorithm
    }

    func selectAudio(_ index: Int, showNotification: Bool = true) {
        if useVLC {
            guard vlcBackend.audioTracks.indices.contains(index) else { return }
            vlcBackend.selectAudio(position: index)
            selectedAudioIndex = index
            let trackName = vlcBackend.audioTracks[index].name
            if showNotification {
                if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                    profileStore.savePerFilePreferences(for: url, audioTrackTitle: .some(trackName))
                }
                showOSD(icon: "waveform", title: trackName)
            }
            return
        }
        guard let group = audioGroup, let item = playerItem, group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        selectedAudioIndex = index
        let trackName = group.options[index].displayName
        if showNotification {
            if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                profileStore.savePerFilePreferences(for: url, audioTrackTitle: .some(trackName))
            }
            showOSD(icon: "waveform", title: trackName)
        }
    }

    func cycleAudioTrack() {
        guard audioOptions.count > 1 else {
            showOSD(icon: "waveform", title: "No other audio tracks")
            return
        }
        selectAudio(((selectedAudioIndex ?? -1) + 1) % audioOptions.count)
    }

    // MARK: - 10-Band Audio Equalizer & Folder Defaults

    func applyEqualizer() {
        audioEQProcessor.update(configuration: equalizer)
        if useVLC {
            vlcBackend.apply(equalizer: equalizer)
        }
        guard !isLoading else { return }
        if settings.rememberPerFilePlaybackSettings {
            if let url = loadedItem?.url {
                profileStore.savePerFilePreferences(for: url, equalizer: equalizer)
            } else if !hasMedia {
                profileStore.globalEqualizer = equalizer
                profileStore.persistNow()
            }
        } else {
            profileStore.globalEqualizer = equalizer
            profileStore.persistNow()
        }
    }

    func selectBuiltInEQPreset(_ preset: BuiltInAudioEQPreset) {
        equalizer.applyBuiltIn(preset)
        applyEqualizer()
        showOSD(icon: "slider.vertical.3", title: "EQ: \(preset.name)")
    }

    func selectCustomEQPreset(_ preset: CustomAudioEQPreset) {
        equalizer.applyCustom(preset)
        applyEqualizer()
        showOSD(icon: "slider.vertical.3", title: "EQ: \(preset.name)")
    }

    func resetEqualizer() {
        equalizer.reset()
        applyEqualizer()
        showOSD(icon: "slider.vertical.3", title: "Audio EQ Off")
    }

    func saveCustomEQPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        equalizer.presetName = trimmed
        equalizer.isEnabled = true
        profileStore.saveCustomEQPreset(name: trimmed, config: equalizer)
        applyEqualizer()
        showOSD(icon: "checkmark.circle.fill", title: "Saved EQ Preset “\(trimmed)”")
    }

    func deleteCustomEQPreset(_ preset: CustomAudioEQPreset) {
        profileStore.deleteCustomEQPreset(id: preset.id)
        showOSD(icon: "trash", title: "Deleted EQ Preset “\(preset.name)”")
    }

    var hasFolderDefaultForCurrentMedia: Bool {
        guard let url = currentPlaylistItem?.url, url.isFileURL else { return false }
        return profileStore.hasFolderProfile(for: url)
    }

    func saveCurrentProfileAsFolderDefault() {
        guard let url = currentPlaylistItem?.url, url.isFileURL else { return }
        profileStore.saveFolderDefaults(
            for: url,
            speed: speed,
            subtitleDelay: subtitleDelay,
            equalizer: equalizer
        )
        let folderName = url.deletingLastPathComponent().lastPathComponent
        showOSD(icon: "folder.fill.badge.gearshape", title: "Saved Folder Defaults", detail: folderName)
    }

    func clearCurrentFolderDefault() {
        guard let url = currentPlaylistItem?.url, url.isFileURL else { return }
        profileStore.clearFolderDefaults(for: url)
        let folderName = url.deletingLastPathComponent().lastPathComponent
        showOSD(icon: "folder", title: "Cleared Folder Defaults", detail: folderName)
    }

    // MARK: - Subtitles

    var canGenerateAISubtitles: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    var hasSavedAISubtitlesForCurrentMedia: Bool {
        guard let url = currentPlaylistItem?.url else { return false }
        return AISubtitleStore.shared.hasSavedSubtitles(for: url)
    }

    private func deselectEmbeddedSubtitles() {
        if let group = subtitleGroup {
            playerItem?.select(nil, in: group)
        }
        if useVLC {
            vlcBackend.selectSubtitle(position: nil)
        }
        selectedSubtitleIndex = nil
    }

    func selectSubtitle(_ index: Int?, showNotification: Bool = true) {
        externalCues = []
        externalSubtitleName = nil
        isUsingAISubtitles = false
        if useVLC {
            vlcBackend.selectSubtitle(position: index)
            if let index, vlcBackend.subtitleTracks.indices.contains(index) {
                selectedSubtitleIndex = index
                let name = vlcBackend.subtitleTracks[index].name
                if showNotification {
                    if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                        profileStore.savePerFilePreferences(
                            for: url,
                            subtitleTrackTitle: .some(name),
                            subtitlesExplicitlyOff: false
                        )
                    }
                    showOSD(icon: "captions.bubble", title: name)
                }
            } else {
                selectedSubtitleIndex = nil
                if showNotification {
                    if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                        profileStore.savePerFilePreferences(
                            for: url,
                            subtitleTrackTitle: .some(nil),
                            subtitlesExplicitlyOff: true
                        )
                    }
                    showOSD(icon: "captions.bubble", title: "Subtitles Off")
                }
            }
            return
        }
        if index == nil {
            if let group = subtitleGroup, let item = playerItem {
                item.select(nil, in: group)
            }
            selectedSubtitleIndex = nil
            if showNotification {
                if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                    profileStore.savePerFilePreferences(
                        for: url,
                        subtitleTrackTitle: .some(nil),
                        subtitlesExplicitlyOff: true
                    )
                }
                showOSD(icon: "captions.bubble", title: "Subtitles Off")
            }
            return
        }
        guard let group = subtitleGroup, let item = playerItem else {
            selectedSubtitleIndex = nil
            return
        }
        if let index, group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
            selectedSubtitleIndex = index
            let name = group.options[index].displayName
            if showNotification {
                if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                    profileStore.savePerFilePreferences(
                        for: url,
                        subtitleTrackTitle: .some(name),
                        subtitlesExplicitlyOff: false
                    )
                }
                showOSD(icon: "captions.bubble", title: name)
            }
        } else {
            item.select(nil, in: group)
            selectedSubtitleIndex = nil
            if showNotification {
                if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
                    profileStore.savePerFilePreferences(
                        for: url,
                        subtitleTrackTitle: .some(nil),
                        subtitlesExplicitlyOff: true
                    )
                }
                showOSD(icon: "captions.bubble", title: "Subtitles Off")
            }
        }
    }

    func clearExternalSubtitles() {
        externalCues = []
        externalSubtitleName = nil
        isUsingAISubtitles = false
        if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
            profileStore.savePerFilePreferences(
                for: url,
                subtitleTrackTitle: .some(nil),
                subtitlesExplicitlyOff: true
            )
        }
        showOSD(icon: "captions.bubble", title: "Subtitles Off")
    }

    @discardableResult
    func loadSavedAISubtitlesIfAvailable() -> Bool {
        guard let url = currentPlaylistItem?.url,
              let saved = AISubtitleStore.shared.loadSavedSubtitles(for: url) else {
            return false
        }
        deselectEmbeddedSubtitles()
        externalCues = saved.cues
        externalSubtitleName = saved.displayName
        isUsingAISubtitles = true
        if settings.rememberPerFilePlaybackSettings, let loadedURL = loadedItem?.url {
            profileStore.savePerFilePreferences(for: loadedURL, subtitlesExplicitlyOff: false)
        }
        showOSD(icon: "sparkles", title: "AI Subtitles On", detail: "\(saved.cues.count) cues")
        return true
    }

    func cycleSubtitles() {
        if !externalCues.isEmpty {
            clearExternalSubtitles()
            return
        }

        let total = subtitleOptions.count
        if let current = selectedSubtitleIndex {
            if current + 1 < total {
                selectSubtitle(current + 1)
            } else if !loadSavedAISubtitlesIfAvailable() {
                if let url = currentPlaylistItem?.url, loadSidecarSubtitleIfPresent(for: url) {
                    if settings.rememberPerFilePlaybackSettings, let loadedURL = loadedItem?.url {
                        profileStore.savePerFilePreferences(for: loadedURL, subtitlesExplicitlyOff: false)
                    }
                    showOSD(icon: "captions.bubble.fill", title: externalSubtitleName ?? "Subtitles On")
                } else {
                    selectSubtitle(nil)
                }
            }
            return
        }

        if total > 0 {
            selectSubtitle(0)
        } else if !loadSavedAISubtitlesIfAvailable() {
            if let url = currentPlaylistItem?.url, loadSidecarSubtitleIfPresent(for: url) {
                if settings.rememberPerFilePlaybackSettings, let loadedURL = loadedItem?.url {
                    profileStore.savePerFilePreferences(for: loadedURL, subtitlesExplicitlyOff: false)
                }
                showOSD(icon: "captions.bubble.fill", title: externalSubtitleName ?? "Subtitles On")
            } else {
                showOSD(icon: "captions.bubble", title: "No subtitles — click ✨ for AI Subtitles")
            }
        }
    }

    func chooseSubtitleFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a subtitle file (.srt or .vtt)"
        panel.allowedContentTypes = ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadExternalSubtitle(url: url)
    }

    func loadExternalSubtitle(url: URL) {
        do {
            let cues = try SubtitleParser.load(from: url)
            guard !cues.isEmpty else {
                alertMessage = "No subtitle cues were found in \(url.lastPathComponent)."
                return
            }
            aiSubtitleTask?.cancel()
            aiSubtitleTask = nil
            isGeneratingAISubtitles = false
            aiSubtitleProgress = 0
            aiSubtitleStatusMessage = ""
            deselectEmbeddedSubtitles()
            externalCues = cues
            externalSubtitleName = url.lastPathComponent
            isUsingAISubtitles = false
            if settings.rememberPerFilePlaybackSettings, let loadedURL = loadedItem?.url {
                profileStore.savePerFilePreferences(for: loadedURL, subtitlesExplicitlyOff: false)
            }
            showOSD(icon: "captions.bubble.fill", title: "Loaded \(url.lastPathComponent)")
        } catch {
            alertMessage = "Couldn\u{2019}t load subtitles: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func loadSidecarSubtitleIfPresent(for mediaURL: URL) -> Bool {
        guard mediaURL.isFileURL else { return false }
        let accessed = mediaURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                mediaURL.stopAccessingSecurityScopedResource()
            }
        }
        for ext in Self.subtitleExtensions.sorted() {
            let candidate = mediaURL.deletingPathExtension().appendingPathExtension(ext)
            if let cues = try? SubtitleParser.load(from: candidate), !cues.isEmpty {
                deselectEmbeddedSubtitles()
                externalCues = cues
                externalSubtitleName = candidate.lastPathComponent
                isUsingAISubtitles = false
                return true
            }
        }
        return false
    }

    private func loadInitialSubtitles(for mediaURL: URL) {
        guard mediaURL.isFileURL else { return }

        if settings.autoLoadSavedAISubtitles,
           let saved = AISubtitleStore.shared.loadSavedSubtitles(for: mediaURL) {
            deselectEmbeddedSubtitles()
            externalCues = saved.cues
            externalSubtitleName = saved.displayName
            isUsingAISubtitles = true
            showOSD(icon: "sparkles", title: "Loaded saved AI subtitles", detail: "\(saved.cues.count) cues")
            return
        }

        if loadSidecarSubtitleIfPresent(for: mediaURL) {
            return
        }

        if settings.autoGenerateAISubtitlesOnOpen, subtitleOptions.isEmpty {
            generateAISubtitles()
        }
    }

    // MARK: - AI Auto-Subtitles

    func generateAISubtitles() {
        guard let item = currentPlaylistItem, item.url.isFileURL else {
            alertMessage = AISubtitleError.localFilesOnly.localizedDescription
            return
        }

        aiSubtitleTask?.cancel()

        let targetItemID = item.id
        let targetURL = item.url
        let locale = settings.resolvedLocale
        let enhance = settings.aiEnhanceWithFoundationModels
        let writeSidecar = settings.saveSidecarSRTWhenPossible
        let knownDuration = duration

        isGeneratingAISubtitles = true
        aiSubtitleProgress = 0.02
        aiSubtitleStatusMessage = "Preparing AI subtitles…"
        showOSD(icon: "sparkles", title: "Generating AI Subtitles…")

        aiSubtitleTask = Task { [weak self] in
            guard let self else { return }
            do {
                let finalCues = try await AISubtitleService.generateSubtitles(
                    for: targetURL,
                    locale: locale,
                    knownDuration: knownDuration,
                    enhanceWithLLM: enhance
                ) { [weak self] progress, status, partialCues in
                    guard let self, self.currentItemID == targetItemID else { return }
                    self.aiSubtitleProgress = progress
                    self.aiSubtitleStatusMessage = status
                    if !partialCues.isEmpty {
                        self.deselectEmbeddedSubtitles()
                        self.externalCues = partialCues
                        self.externalSubtitleName = "AI Subtitles (Generating…)"
                        self.isUsingAISubtitles = true
                    }
                }

                try Task.checkCancellation()
                guard self.currentItemID == targetItemID else { return }

                try AISubtitleStore.shared.saveSubtitles(
                    cues: finalCues,
                    for: targetURL,
                    alsoWriteSidecar: writeSidecar
                )

                self.deselectEmbeddedSubtitles()
                self.externalCues = finalCues
                self.externalSubtitleName = "AI Subtitles (Saved)"
                self.isUsingAISubtitles = true
                if self.settings.rememberPerFilePlaybackSettings, let loadedURL = self.loadedItem?.url {
                    self.profileStore.savePerFilePreferences(for: loadedURL, subtitlesExplicitlyOff: false)
                }
                self.isGeneratingAISubtitles = false
                self.aiSubtitleProgress = 1.0
                self.aiSubtitleStatusMessage = ""
                self.showOSD(
                    icon: "sparkles",
                    title: "AI Subtitles Saved",
                    detail: "\(finalCues.count) cues saved for next time"
                )
            } catch is CancellationError {
                guard self.currentItemID == targetItemID else { return }
                self.isGeneratingAISubtitles = false
                self.aiSubtitleProgress = 0
                self.aiSubtitleStatusMessage = ""
            } catch {
                guard !Task.isCancelled, self.currentItemID == targetItemID else { return }
                self.isGeneratingAISubtitles = false
                self.aiSubtitleProgress = 0
                self.aiSubtitleStatusMessage = ""
                self.alertMessage = "Couldn’t generate AI subtitles: \(error.localizedDescription)"
            }
        }
    }

    func cancelAISubtitles() {
        aiSubtitleTask?.cancel()
        aiSubtitleTask = nil
        isGeneratingAISubtitles = false
        aiSubtitleProgress = 0
        aiSubtitleStatusMessage = ""
        showOSD(icon: "xmark.circle", title: "AI Subtitles Cancelled")
    }

    func exportCurrentSubtitlesAsSRT() {
        guard !externalCues.isEmpty, let item = currentPlaylistItem else { return }
        let panel = NSSavePanel()
        if let srtType = UTType(filenameExtension: "srt") {
            panel.allowedContentTypes = [srtType]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        panel.nameFieldStringValue = "\(item.title).srt"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let srtText = SubtitleParser.serializeSRT(cues: externalCues)
            try srtText.write(to: destination, atomically: true, encoding: .utf8)
            showOSD(icon: "square.and.arrow.down", title: "Subtitles Saved", detail: destination.lastPathComponent)
        } catch {
            alertMessage = "Couldn’t export subtitles: \(error.localizedDescription)"
        }
    }

    func adjustSubtitleDelay(by delta: Double) {
        var updated = (subtitleDelay + delta).rounded(toPlaces: 2)
        if abs(updated) < 0.001 {
            updated = 0
        }
        subtitleDelay = updated
        if useVLC {
            vlcBackend.setSubtitleDelay(seconds: subtitleDelay)
        }
        if settings.rememberPerFilePlaybackSettings, let url = loadedItem?.url {
            profileStore.savePerFilePreferences(for: url, subtitleDelay: subtitleDelay)
        }
        showOSD(icon: "captions.bubble", title: String(format: "Subtitle delay %+.1fs", subtitleDelay))
    }

    // MARK: - Video filters

    func refreshVideoComposition() {
        if useVLC {
            vlcBackend.apply(adjustments: adjustments)
            return
        }
        compositionTask?.cancel()
        compositionTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let asset, let item = playerItem else { return }
            let composition = try? await VideoFilterPipeline.buildComposition(for: asset, adjustments: adjustments)
            guard !Task.isCancelled else { return }
            item.videoComposition = composition
        }
    }

    func applyAspectMode() {
        if useVLC {
            vlcBackend.apply(aspectMode: adjustments.aspectMode)
        }
    }

    func rotate(by degrees: Int) {
        adjustments.rotationDegrees = ((adjustments.rotationDegrees + degrees) % 360 + 360) % 360
        showOSD(
            icon: degrees >= 0 ? "rotate.right" : "rotate.left",
            title: "Rotation \(adjustments.rotationDegrees)°"
        )
    }

    func resetVideoGeometry() {
        adjustments.resetGeometry()
        applyAspectMode()
        showOSD(icon: "arrow.counterclockwise", title: "Video Geometry Reset")
    }

    func revealCurrentInFinder() {
        guard let url = currentPlaylistItem?.url, url.isFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Screenshots

    func saveScreenshot() async {
        if useVLC, let item = currentPlaylistItem {
            let capturedTime = currentTime
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("vhs-frame-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: temp) }
            guard await vlcBackend.saveSnapshot(to: temp) else {
                alertMessage = "Couldn\u{2019}t capture the frame."
                return
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "\(item.title) \(TimeFormatter.string(from: capturedTime).replacingOccurrences(of: ":", with: ".")).png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: temp)
                try data.write(to: url, options: .atomic)
                showOSD(icon: "camera.fill", title: "Frame saved", detail: url.lastPathComponent)
            } catch {
                alertMessage = "Couldn\u{2019}t save the frame: \(error.localizedDescription)"
            }
            return
        }
        guard let asset, let item = currentPlaylistItem else { return }
        do {
            let image = try await MediaExporter.captureFrameImage(from: asset, at: currentTime, adjustments: adjustments)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "\(item.title) \(TimeFormatter.string(from: currentTime).replacingOccurrences(of: ":", with: ".")).png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try MediaExporter.writePNG(image: image, to: url)
            showOSD(icon: "camera.fill", title: "Frame saved", detail: url.lastPathComponent)
        } catch {
            alertMessage = "Couldn\u{2019}t capture the frame: \(error.localizedDescription)"
        }
    }

    func copyScreenshot() async {
        if useVLC {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("vhs-frame-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: temp) }
            if await vlcBackend.saveSnapshot(to: temp), let image = NSImage(contentsOf: temp) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
                showOSD(icon: "doc.on.clipboard", title: "Frame copied")
            } else {
                alertMessage = "Couldn\u{2019}t capture the frame."
            }
            return
        }
        guard let asset else { return }
        do {
            let image = try await MediaExporter.captureFrameImage(from: asset, at: currentTime, adjustments: adjustments)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            showOSD(icon: "doc.on.clipboard", title: "Frame copied")
        } catch {
            alertMessage = "Couldn\u{2019}t capture the frame: \(error.localizedDescription)"
        }
    }

    // MARK: - Instant In-Player Finder Tagging

    var canTagCurrentMedia: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    func toggleFinderTag(_ tag: String) {
        guard let url = currentPlaylistItem?.url, url.isFileURL else {
            alertMessage = FinderTagError.notLocalFile.localizedDescription
            return
        }
        do {
            let outcome = try FinderTagService.toggleTag(tag, on: url)
            currentFinderTags = outcome.tags
            libraryStore.updateItemTags(for: url, tags: outcome.tags)
            showOSD(
                icon: outcome.added ? "tag.fill" : "tag.slash",
                title: outcome.added ? "Tagged “\(tag)”" : "Removed “\(tag)”",
                detail: url.lastPathComponent
            )
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func toggleFinderColorDigit(_ digit: Int) {
        guard let colorTag = FinderColorTag.forDigit(digit) else { return }
        toggleFinderTag(colorTag.rawValue)
    }

    func addCustomFinderTag(_ rawTag: String) {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = currentPlaylistItem?.url, url.isFileURL else {
            alertMessage = FinderTagError.notLocalFile.localizedDescription
            return
        }
        do {
            let updated = try FinderTagService.addTag(trimmed, to: url)
            currentFinderTags = updated
            libraryStore.updateItemTags(for: url, tags: updated)
            showOSD(icon: "tag.fill", title: "Tagged “\(trimmed)”", detail: url.lastPathComponent)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func toggleFinderTag(_ tag: String, on url: URL) {
        guard url.isFileURL else { return }
        do {
            let outcome = try FinderTagService.toggleTag(tag, on: url)
            libraryStore.updateItemTags(for: url, tags: outcome.tags)
            if currentPlaylistItem?.url.standardizedFileURL == url.standardizedFileURL {
                currentFinderTags = outcome.tags
            }
            showOSD(
                icon: outcome.added ? "tag.fill" : "tag.slash",
                title: outcome.added ? "Tagged “\(tag)”" : "Removed “\(tag)”",
                detail: url.lastPathComponent
            )
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    // MARK: - Smart Folder Library Navigation

    func presentAddWatchedFolderPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Choose local video folders for VHS to watch and index"
        panel.prompt = "Watch Folder"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            libraryStore.addWatchedFolder(url)
        }
        showSidebar = true
        sidebarSection = .library
        showOSD(icon: "folder.badge.plus", title: "Added watched folder")
    }

    func playLibraryItem(_ item: LibraryVideoItem) {
        let filtered = libraryStore.filteredItems(profileStore: profileStore)
        let queueItems: [PlaylistItem]
        let targetIndex: Int
        if let idx = filtered.firstIndex(where: { $0.canonicalPath == item.canonicalPath }) {
            queueItems = filtered.map {
                PlaylistItem(url: $0.url, title: $0.title, duration: $0.duration > 0 ? $0.duration : nil)
            }
            targetIndex = idx
        } else {
            queueItems = [PlaylistItem(url: item.url, title: item.title, duration: item.duration > 0 ? item.duration : nil)]
            targetIndex = 0
        }
        playlist = queueItems
        activeSavedPlaylistID = nil
        currentItemID = queueItems[targetIndex].id
        loadCurrent(autoplay: true)
    }

    func appendLibraryItem(_ item: LibraryVideoItem) {
        let playlistItem = PlaylistItem(
            url: item.url,
            title: item.title,
            duration: item.duration > 0 ? item.duration : nil
        )
        if !hasMedia {
            playlist = [playlistItem]
            activeSavedPlaylistID = nil
            currentItemID = playlistItem.id
            loadCurrent(autoplay: settings.autoPlayOnOpen)
            return
        }
        playlist.append(playlistItem)
        showOSD(icon: "text.badge.plus", title: "Added to playlist", detail: item.title)
    }

    // MARK: - File Hub Navigation & Playback

    func openFileHub(selection: HubSidebarSelection? = nil) {
        if isChromelessFloating {
            toggleChromelessFloatingMode()
        }
        if isPlaying {
            pause()
        }
        if let selection {
            fileHubStore.selectedSidebar = selection
        }
        showFileHub = true
    }

    func closeFileHub() {
        showFileHub = false
    }

    func toggleFileHub() {
        if showFileHub {
            closeFileHub()
        } else {
            openFileHub()
        }
    }

    @discardableResult
    func addURLsToFileHub(_ urls: [URL]) -> Int {
        let expanded = expandMediaURLsToItems(urls)
        guard !expanded.isEmpty else { return 0 }
        let added = fileHubStore.addPlaylistItems(expanded)
        if added > 0 {
            showOSD(
                icon: "square.grid.2x2.fill",
                title: "Added \(added) \(added == 1 ? "video" : "videos") to File Hub"
            )
        }
        return added
    }

    func playHubEntries(_ entries: [HubVideoEntry]) {
        let queue = fileHubStore.toPlaylistItems(entries)
        guard !queue.isEmpty else {
            alertMessage = "None of the selected video files could be found on disk."
            return
        }
        playlist = queue
        activeSavedPlaylistID = nil
        currentItemID = queue.first?.id
        loadCurrent(autoplay: true)
    }

    func playHubEntry(_ entry: HubVideoEntry, within contextEntries: [HubVideoEntry]) {
        let resolvedContext = fileHubStore.toPlaylistItems(contextEntries)
        let targetSingle = fileHubStore.toPlaylistItems([entry]).first
        guard let targetSingle else {
            alertMessage = "“\(entry.displayTitle)” could not be found on disk."
            return
        }

        let targetCanonical = targetSingle.url.isFileURL
            ? targetSingle.url.standardizedFileURL.path(percentEncoded: false)
            : targetSingle.url.absoluteString

        if let idx = resolvedContext.firstIndex(where: {
            let candidate = $0.url.isFileURL
                ? $0.url.standardizedFileURL.path(percentEncoded: false)
                : $0.url.absoluteString
            return candidate == targetCanonical
        }) {
            playlist = resolvedContext
            activeSavedPlaylistID = nil
            currentItemID = resolvedContext[idx].id
            loadCurrent(autoplay: true)
        } else {
            playlist = [targetSingle]
            activeSavedPlaylistID = nil
            currentItemID = targetSingle.id
            loadCurrent(autoplay: true)
        }
    }

    // MARK: - In-App Quick Rename & Batch Renaming

    var canRenameCurrentMedia: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    func presentQuickRenameSheet() {
        guard canRenameCurrentMedia else {
            alertMessage = "Only local video files can be renamed."
            return
        }
        activeSheet = .quickRename
    }

    func renameCurrentMedia(to rawNewStem: String) async {
        guard let index = currentIndex else { return }
        let item = playlist[index]
        guard item.url.isFileURL else { return }

        let sanitized = MediaLibraryStore.sanitizeFileNameComponent(rawNewStem)
        guard !sanitized.isEmpty else { return }

        let oldURL = item.url
        let ext = oldURL.pathExtension
        let newFileName = ext.isEmpty ? sanitized : "\(sanitized).\(ext)"
        let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(newFileName)

        let oldPath = oldURL.standardizedFileURL.path(percentEncoded: false)
        let newPath = newURL.standardizedFileURL.path(percentEncoded: false)
        guard oldPath != newPath else { return }

        let isCaseOnlyRename = oldPath.caseInsensitiveCompare(newPath) == .orderedSame
        if !isCaseOnlyRename && FileManager.default.fileExists(atPath: newPath) {
            alertMessage = "A file named “\(newFileName)” already exists in that folder."
            return
        }

        let resumeTime = currentTime
        let wasPlaying = isPlaying
        let savedBookmarks = userBookmarks
        let savedCues = externalCues
        let savedSubName = externalSubtitleName
        let savedUsingAI = isUsingAISubtitles
        let savedABLoop = abLoop

        // Release active handles briefly so macOS & APFS rename cleanly
        loadTask?.cancel()
        endTask?.cancel()
        compositionTask?.cancel()
        loadGeneration += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        asset = nil
        if useVLC {
            vlcBackend.stop()
            useVLC = false
        }
        loadedItem = nil
        isPlaying = false

        DiskAccessService.shared.activateGrantedAccessForParent(of: oldURL)
        let parentURL = oldURL.deletingLastPathComponent()
        let accessed = oldURL.startAccessingSecurityScopedResource()
        let parentAccessed = parentURL.startAccessingSecurityScopedResource()
        defer {
            if parentAccessed {
                parentURL.stopAccessingSecurityScopedResource()
            }
            if accessed {
                oldURL.stopAccessingSecurityScopedResource()
            }
        }

        func performMoveAndSidecars() throws {
            try Self.moveFileHandlingCaseOnlyRename(from: oldURL, to: newURL)
            // Also rename matching sidecar .srt / .vtt if present alongside the video
            for subExt in Self.subtitleExtensions {
                let oldSub = oldURL.deletingPathExtension().appendingPathExtension(subExt)
                let newSub = newURL.deletingPathExtension().appendingPathExtension(subExt)
                let oldSubPath = oldSub.standardizedFileURL.path(percentEncoded: false)
                let newSubPath = newSub.standardizedFileURL.path(percentEncoded: false)
                guard oldSubPath != newSubPath, FileManager.default.fileExists(atPath: oldSubPath) else { continue }
                let subCaseOnly = oldSubPath.caseInsensitiveCompare(newSubPath) == .orderedSame
                if subCaseOnly || !FileManager.default.fileExists(atPath: newSubPath) {
                    try? Self.moveFileHandlingCaseOnlyRename(from: oldSub, to: newSub)
                }
            }
        }

        do {
            try performMoveAndSidecars()
        } catch {
            var resolvedAfterPrompt = false
            if DiskAccessService.isPermissionError(error) {
                if DiskAccessService.shared.grantFolderEditAccessViaPanel(
                    startingAt: parentURL,
                    promptMessage: "Grant VHS edit permission for “\(parentURL.lastPathComponent)” so it can rename videos in this folder."
                ) != nil {
                    DiskAccessService.shared.activateGrantedAccessForParent(of: oldURL)
                    do {
                        try performMoveAndSidecars()
                        resolvedAfterPrompt = true
                    } catch {
                        loadCurrent(autoplay: false)
                        alertMessage = "Couldn’t rename “\(oldURL.lastPathComponent)”: \(error.localizedDescription)"
                        return
                    }
                }
            }
            if !resolvedAfterPrompt {
                loadCurrent(autoplay: false)
                alertMessage = "Couldn’t rename “\(oldURL.lastPathComponent)”: \(error.localizedDescription)"
                return
            }
        }

        DiskAccessService.shared.registerEditableFolders(for: [newURL])

        migrateRenamedURLReferences(from: oldURL, to: newURL)

        for idx in playlist.indices where playlist[idx].url.standardizedFileURL == oldURL.standardizedFileURL {
            let existing = playlist[idx]
            playlist[idx] = PlaylistItem(
                id: existing.id,
                url: newURL,
                title: sanitized,
                duration: existing.duration
            )
        }
        currentItemID = item.id

        await reloadCurrentAfterChapterSave(
            resumeTime: resumeTime,
            wasPlaying: wasPlaying,
            bookmarks: savedBookmarks,
            externalCues: savedCues,
            externalSubtitleName: savedSubName,
            isUsingAISubtitles: savedUsingAI,
            abLoop: savedABLoop
        )
        showOSD(icon: "pencil.line", title: "Renamed to “\(sanitized)”")
    }

    private static func moveFileHandlingCaseOnlyRename(from oldURL: URL, to newURL: URL) throws {
        let oldPath = oldURL.standardizedFileURL.path(percentEncoded: false)
        let newPath = newURL.standardizedFileURL.path(percentEncoded: false)
        guard oldPath != newPath else { return }
        if oldPath.caseInsensitiveCompare(newPath) == .orderedSame {
            let tempURL = oldURL.deletingLastPathComponent()
                .appendingPathComponent(".vhs-rename-\(UUID().uuidString)-\(newURL.lastPathComponent)")
            try FileManager.default.moveItem(at: oldURL, to: tempURL)
            do {
                try FileManager.default.moveItem(at: tempURL, to: newURL)
            } catch {
                try? FileManager.default.moveItem(at: tempURL, to: oldURL)
                throw error
            }
        } else {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
        }
    }

    func presentBatchRenameForLibrary() {
        let targets = libraryStore.filteredItems(profileStore: profileStore).map(\.url)
        guard !targets.isEmpty else {
            if !playlist.isEmpty {
                presentBatchRenameForPlaylist()
            } else {
                alertMessage = "Add a watched folder in the Library tab or open files in the Playlist to batch rename."
            }
            return
        }
        batchRenameTargetURLs = targets
        activeSheet = .batchRename
    }

    func presentBatchRenameForPlaylist() {
        let targets = playlist.map(\.url).filter(\.isFileURL)
        guard !targets.isEmpty else {
            alertMessage = "There are no local files in the current playlist to batch rename."
            return
        }
        batchRenameTargetURLs = targets
        activeSheet = .batchRename
    }

    @discardableResult
    func applyBatchRename(_ previews: [BatchRenamePreviewItem]) async -> Int {
        let actionable = previews.filter(\.willRename)
        guard !actionable.isEmpty else { return 0 }

        let currentOldStandardized = currentPlaylistItem?.url.standardizedFileURL
        let currentIsBeingRenamed = actionable.contains {
            $0.sourceURL.standardizedFileURL == currentOldStandardized
        }

        let resumeTime = currentTime
        let wasPlaying = isPlaying
        let savedBookmarks = userBookmarks
        let savedCues = externalCues
        let savedSubName = externalSubtitleName
        let savedUsingAI = isUsingAISubtitles
        let savedABLoop = abLoop

        if currentIsBeingRenamed {
            loadTask?.cancel()
            endTask?.cancel()
            compositionTask?.cancel()
            loadGeneration += 1
            player.pause()
            player.replaceCurrentItem(with: nil)
            playerItem = nil
            asset = nil
            if useVLC {
                vlcBackend.stop()
                useVLC = false
            }
            loadedItem = nil
            isPlaying = false
        }

        var renamedCount = 0
        var lastError: String?
        var promptedFolderPaths = Set<String>()

        for entry in actionable {
            DiskAccessService.shared.activateGrantedAccessForParent(of: entry.sourceURL)
            let parentURL = entry.sourceURL.deletingLastPathComponent()
            let accessed = entry.sourceURL.startAccessingSecurityScopedResource()
            let parentAccessed = parentURL.startAccessingSecurityScopedResource()
            defer {
                if parentAccessed {
                    parentURL.stopAccessingSecurityScopedResource()
                }
                if accessed {
                    entry.sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            func moveBatchEntry() throws {
                try Self.moveFileHandlingCaseOnlyRename(from: entry.sourceURL, to: entry.targetURL)
                for subExt in Self.subtitleExtensions {
                    let oldSub = entry.sourceURL.deletingPathExtension().appendingPathExtension(subExt)
                    let newSub = entry.targetURL.deletingPathExtension().appendingPathExtension(subExt)
                    let oldSubPath = oldSub.standardizedFileURL.path(percentEncoded: false)
                    let newSubPath = newSub.standardizedFileURL.path(percentEncoded: false)
                    guard oldSubPath != newSubPath, FileManager.default.fileExists(atPath: oldSubPath) else { continue }
                    let subCaseOnly = oldSubPath.caseInsensitiveCompare(newSubPath) == .orderedSame
                    if subCaseOnly || !FileManager.default.fileExists(atPath: newSubPath) {
                        try? Self.moveFileHandlingCaseOnlyRename(from: oldSub, to: newSub)
                    }
                }
            }

            do {
                do {
                    try moveBatchEntry()
                } catch {
                    let parentKey = parentURL.standardizedFileURL.path(percentEncoded: false)
                    if DiskAccessService.isPermissionError(error),
                       promptedFolderPaths.insert(parentKey).inserted,
                       DiskAccessService.shared.grantFolderEditAccessViaPanel(
                           startingAt: parentURL,
                           promptMessage: "Grant VHS edit permission for “\(parentURL.lastPathComponent)” to batch rename files in this folder."
                       ) != nil {
                        DiskAccessService.shared.activateGrantedAccessForParent(of: entry.sourceURL)
                        try moveBatchEntry()
                    } else {
                        throw error
                    }
                }

                migrateRenamedURLReferences(from: entry.sourceURL, to: entry.targetURL)

                let newTitle = entry.targetURL.deletingPathExtension().lastPathComponent
                for idx in playlist.indices where playlist[idx].url.standardizedFileURL == entry.sourceURL.standardizedFileURL {
                    let existing = playlist[idx]
                    playlist[idx] = PlaylistItem(
                        id: existing.id,
                        url: entry.targetURL,
                        title: newTitle,
                        duration: existing.duration
                    )
                }
                renamedCount += 1
            } catch {
                lastError = error.localizedDescription
            }
        }

        libraryStore.refreshLibrary()

        if currentIsBeingRenamed {
            await reloadCurrentAfterChapterSave(
                resumeTime: resumeTime,
                wasPlaying: wasPlaying,
                bookmarks: savedBookmarks,
                externalCues: savedCues,
                externalSubtitleName: savedSubName,
                isUsingAISubtitles: savedUsingAI,
                abLoop: savedABLoop
            )
        }

        if renamedCount > 0 {
            showOSD(
                icon: "checkmark.circle.fill",
                title: "Renamed \(renamedCount) \(renamedCount == 1 ? "file" : "files")"
            )
        }
        let failedCount = actionable.count - renamedCount
        if failedCount > 0, let lastError {
            if renamedCount == 0 {
                alertMessage = "Batch rename failed: \(lastError)"
            } else {
                alertMessage = "Renamed \(renamedCount) of \(actionable.count) files. \(failedCount) failed: \(lastError)"
            }
        }
        return renamedCount
    }

    private func migrateRenamedURLReferences(from oldURL: URL, to newURL: URL) {
        profileStore.migrateFile(from: oldURL, to: newURL)
        savedPlaylistStore.migrateFile(from: oldURL, to: newURL)
        fileHubStore.migrateFile(from: oldURL, to: newURL)
        libraryStore.handleRenamedFile(from: oldURL, to: newURL)
        AISubtitleStore.shared.migrateFile(from: oldURL, to: newURL)
        SidecarChapterStore.shared.migrateFile(from: oldURL, to: newURL)

        let oldKey = oldURL.absoluteString
        if let idx = recents.firstIndex(where: { $0.urlString == oldKey }) {
            let oldEntry = recents[idx]
            let newBookmark = try? newURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            recents[idx] = RecentMediaEntry(
                urlString: newURL.absoluteString,
                title: newURL.deletingPathExtension().lastPathComponent,
                lastPosition: oldEntry.lastPosition,
                duration: oldEntry.duration,
                lastPlayedAt: oldEntry.lastPlayedAt,
                bookmarkData: newBookmark ?? oldEntry.bookmarkData
            )
            persistRecents()
        }
    }

    // MARK: - Export, One-Click Lossless MP4 Remux & Quick Clips / GIFs

    var canRemuxCurrentToMP4: Bool {
        currentPlaylistItem?.url.isFileURL == true
    }

    var isCurrentNonMP4LocalVideo: Bool {
        guard let url = currentPlaylistItem?.url, url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        return ext != "mp4" && Self.videoExtensions.contains(ext)
    }

    func oneClickRemuxCurrentToMP4() async {
        guard let item = currentPlaylistItem, item.url.isFileURL else {
            alertMessage = "Only local video files can be remuxed to MP4."
            return
        }
        await remuxFileToMP4(item.url, defaultRange: abLoop.isActive ? (abLoop.pointA ?? 0, abLoop.pointB ?? duration) : nil)
    }

    func remuxFileToMP4(_ sourceURL: URL, defaultRange: (start: Double, end: Double)? = nil) async {
        guard sourceURL.isFileURL else { return }
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let isSameContainer = sourceURL.pathExtension.lowercased() == "mp4"
        let suffix = defaultRange != nil ? " (clip)" : (isSameContainer ? " (remux)" : "")

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = sourceURL.deletingLastPathComponent()
        panel.nameFieldStringValue = "\(stem)\(suffix).mp4"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        var cmRange: CMTimeRange?
        if let defaultRange, defaultRange.end > defaultRange.start + 0.1 {
            cmRange = CMTimeRange(
                start: CMTime(seconds: max(0, defaultRange.start), preferredTimescale: 600),
                end: CMTime(seconds: defaultRange.end, preferredTimescale: 600)
            )
        }

        isExporting = true
        exportMessage = "Losslessly remuxing \(sourceURL.lastPathComponent) to MP4…"
        defer { isExporting = false }

        do {
            try await RemuxAndClipService.remuxToMP4(
                sourceURL: sourceURL,
                destinationURL: destination,
                timeRange: cmRange,
                customFFmpegPath: settings.customFFmpegPath
            )
            libraryStore.refreshLibrary()
            showOSD(icon: "bolt.horizontal.circle.fill", title: "Remuxed to MP4", detail: destination.lastPathComponent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func exportCurrent(
        quality: ExportQualityOption,
        trimToABLoop: Bool = false,
        customRange: (start: Double, end: Double)? = nil,
        gifFPS: Int = 12,
        gifMaxWidth: Int = 540,
        applyFilters: Bool = false
    ) async {
        guard let item = currentPlaylistItem, item.url.isFileURL else {
            alertMessage = "Export is only available for local files."
            return
        }

        if useVLC && !quality.worksWithVLCOnlyContainers {
            alertMessage = "For \(item.url.pathExtension.uppercased()) containers, choose “Lossless MP4 Remux” or “Animated GIF Clip”."
            return
        }

        var resolvedBounds: (start: Double, end: Double)?
        if let customRange, customRange.end > customRange.start + 0.1 {
            resolvedBounds = (max(0, customRange.start), customRange.end)
        } else if trimToABLoop, let a = abLoop.pointA, let b = abLoop.pointB, b > a + 0.1 {
            resolvedBounds = (a, b)
        }

        let suffix: String
        if quality == .losslessMP4Remux {
            let isMP4 = item.url.pathExtension.lowercased() == "mp4"
            suffix = resolvedBounds != nil ? " (clip)" : (isMP4 ? " (remux)" : "")
        } else {
            suffix = resolvedBounds != nil ? " (clip)" : " (export)"
        }

        let panel = NSSavePanel()
        if quality == .animatedGIF {
            panel.allowedContentTypes = [.gif]
        } else if let type = UTType(filenameExtension: quality.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.directoryURL = item.url.deletingLastPathComponent()
        panel.nameFieldStringValue = "\(item.title)\(suffix).\(quality.fileExtension)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        var cmRange: CMTimeRange?
        if let resolvedBounds {
            cmRange = CMTimeRange(
                start: CMTime(seconds: resolvedBounds.start, preferredTimescale: 600),
                end: CMTime(seconds: resolvedBounds.end, preferredTimescale: 600)
            )
        }

        isExporting = true
        switch quality {
        case .losslessMP4Remux:
            exportMessage = "Losslessly remuxing \(item.title) to MP4…"
        case .animatedGIF:
            exportMessage = "Creating animated GIF from \(item.title)…"
        default:
            exportMessage = "Exporting \(item.title)…"
        }
        defer { isExporting = false }

        do {
            switch quality {
            case .losslessMP4Remux:
                try await RemuxAndClipService.remuxToMP4(
                    sourceURL: item.url,
                    destinationURL: destination,
                    timeRange: cmRange,
                    customFFmpegPath: settings.customFFmpegPath
                )
            case .animatedGIF:
                let start = resolvedBounds?.start ?? currentTime
                let fallbackEnd = duration > 0 ? min(duration, start + 6.0) : (start + 5.0)
                let end = resolvedBounds?.end ?? fallbackEnd
                try await RemuxAndClipService.exportAnimatedGIF(
                    sourceURL: item.url,
                    asset: asset,
                    destinationURL: destination,
                    startTime: start,
                    endTime: max(start + 0.3, end),
                    fps: gifFPS,
                    maxWidth: gifMaxWidth,
                    customFFmpegPath: settings.customFFmpegPath
                )
            default:
                guard let asset else {
                    alertMessage = "This export preset requires a native QuickTime/MP4 container. Remux to MP4 first."
                    return
                }
                try await MediaExporter.exportMedia(
                    asset: asset,
                    to: destination,
                    quality: quality,
                    timeRange: cmRange,
                    adjustments: applyFilters ? adjustments : nil
                )
            }
            libraryStore.refreshLibrary()
            showOSD(icon: "checkmark.circle.fill", title: "Export complete", detail: destination.lastPathComponent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            alertMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    func mergePlaylist() async {
        let urls = playlist.map(\.url).filter(\.isFileURL)
        guard urls.count >= 2 else {
            alertMessage = MediaExportError.emptyPlaylistForMerge.localizedDescription
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = "Merged Movie.mov"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isExporting = true
        exportMessage = "Merging \(urls.count) clips\u{2026}"
        defer { isExporting = false }
        do {
            try await MediaExporter.mergeClips(urls: urls, to: destination)
            showOSD(icon: "checkmark.circle.fill", title: "Merge complete", detail: destination.lastPathComponent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            alertMessage = "Merge failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Window helpers, Picture-in-Picture & Chromeless Floating Mode

    func attachHostWindow(_ window: NSWindow) {
        guard hostWindow !== window else { return }
        hostWindow = window
        isFullScreen = window.styleMask.contains(.fullScreen)

        // Cinema-grade native macOS window chrome: dark backing avoids resize flashes,
        // no stray window tabs, and a seamless transparent titlebar.
        window.backgroundColor = .black
        window.tabbingMode = .disallowed
        window.titlebarAppearsTransparent = true
        syncWindowRepresentedURL()

        windowObserverTask?.cancel()
        windowObserverTask = Task { [weak self, weak window] in
            guard let window else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self, weak window] in
                    for await _ in NotificationCenter.default.notifications(
                        named: NSWindow.willEnterFullScreenNotification,
                        object: window
                    ) {
                        self?.isFullScreen = true
                    }
                }
                group.addTask { @MainActor [weak self, weak window] in
                    for await _ in NotificationCenter.default.notifications(
                        named: NSWindow.didEnterFullScreenNotification,
                        object: window
                    ) {
                        self?.isFullScreen = true
                    }
                }
                group.addTask { @MainActor [weak self, weak window] in
                    for await _ in NotificationCenter.default.notifications(
                        named: NSWindow.willExitFullScreenNotification,
                        object: window
                    ) {
                        self?.isFullScreen = false
                    }
                }
                group.addTask { @MainActor [weak self, weak window] in
                    for await _ in NotificationCenter.default.notifications(
                        named: NSWindow.didExitFullScreenNotification,
                        object: window
                    ) {
                        self?.isFullScreen = false
                        self?.setTrafficLightsVisible(true, animated: false)
                    }
                }
                group.addTask { @MainActor [weak self, weak window] in
                    for await _ in NotificationCenter.default.notifications(
                        named: NSWindow.willCloseNotification,
                        object: window
                    ) {
                        guard let self else { break }
                        if self.isPlaying {
                            self.pause()
                        }
                        self.saveCurrentPosition()
                        if self.hostWindow === window {
                            self.hostWindow = nil
                        }
                        self.windowObserverTask?.cancel()
                        break
                    }
                }
            }
        }
    }

    /// Smoothly fades the macOS window traffic lights in/out alongside playback controls
    /// during windowed cinema playback so they never distract over dark video.
    func setTrafficLightsVisible(_ visible: Bool, animated: Bool = true) {
        guard let window = hostWindow ?? mainWindow,
              !isChromelessFloating,
              !window.styleMask.contains(.fullScreen) else { return }
        let buttons: [NSButton] = [.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        guard !buttons.isEmpty else { return }
        let targetAlpha: CGFloat = visible ? 1.0 : 0.0
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = visible ? 0.18 : 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                for button in buttons {
                    button.animator().alphaValue = targetAlpha
                }
            }
        } else {
            for button in buttons {
                button.alphaValue = targetAlpha
            }
        }
    }

    var mainWindow: NSWindow? {
        if let hostWindow { return hostWindow }
        return NSApp.windows.first { $0.isVisible && $0.canBecomeMain } ?? NSApp.mainWindow ?? NSApp.keyWindow
    }

    /// Associates the native macOS window's document proxy URL with the active local media file.
    private func syncWindowRepresentedURL() {
        guard let window = hostWindow ?? mainWindow else { return }
        if let url = loadedItem?.url, url.isFileURL {
            window.representedURL = url
        } else {
            window.representedURL = nil
        }
    }

    /// Mirrors macOS's native titlebar double-click preference (`AppleActionOnDoubleClick`: Maximize / Minimize / None).
    func performNativeTitlebarDoubleClick() {
        guard let window = mainWindow, !isChromelessFloating else { return }
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "Minimize":
            window.miniaturize(nil)
        case "None":
            break
        default:
            window.performZoom(nil)
        }
    }

    var canUsePictureInPicture: Bool {
        hasMedia && !useVLC && pipBridge.isPiPPossible
    }

    func togglePictureInPicture() {
        if useVLC {
            showOSD(
                icon: "pip",
                title: "Using Chromeless Floating Mode",
                detail: "Native PiP requires MP4/MOV — click Remux MP4 or use Floating Mode"
            )
            if !isChromelessFloating {
                toggleChromelessFloatingMode()
            }
            return
        }
        guard pipBridge.isPiPPossible || pipBridge.isPiPActive else {
            showOSD(icon: "pip", title: "Picture in Picture Unavailable")
            return
        }
        pipBridge.togglePiP()
    }

    func toggleChromelessFloatingMode() {
        guard let window = mainWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }

        isChromelessFloating.toggle()

        if isChromelessFloating {
            savedFrameBeforeChromeless = window.frame
            savedSidebarBeforeChromeless = showSidebar
            savedAlwaysOnTopBeforeChromeless = isAlwaysOnTop
            showSidebar = false
            isAlwaysOnTop = true

            window.level = .floating
            window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true

            // Shrink to a sleek compact 16:9 (or natural aspect) floating mini-player if window is large
            let ratio: CGFloat
            if technicalInfo.naturalSize.width > 0 && technicalInfo.naturalSize.height > 0 {
                ratio = technicalInfo.naturalSize.width / technicalInfo.naturalSize.height
            } else {
                ratio = 16.0 / 9.0
            }
            let targetWidth: CGFloat = min(560, max(360, window.frame.width * 0.58))
            let targetHeight: CGFloat = max(210, targetWidth / max(0.5, min(2.6, ratio)))
            var newFrame = NSRect(
                x: window.frame.maxX - targetWidth,
                y: window.frame.minY,
                width: targetWidth,
                height: targetHeight
            )
            if let visible = window.screen?.visibleFrame {
                newFrame.origin.x = min(max(visible.minX + 16, newFrame.origin.x), visible.maxX - targetWidth - 16)
                newFrame.origin.y = min(max(visible.minY + 16, newFrame.origin.y), visible.maxY - targetHeight - 16)
            }
            window.setFrame(newFrame, display: true, animate: true)
            showOSD(icon: "macwindow.on.rectangle", title: "Chromeless Floating Mode", detail: "Pinned on top • Press ⌥⌘F to exit")
        } else {
            isAlwaysOnTop = savedAlwaysOnTopBeforeChromeless
            window.level = isAlwaysOnTop ? .floating : .normal
            window.isMovableByWindowBackground = false
            window.collectionBehavior.remove([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.standardWindowButton(.closeButton)?.isHidden = false
            window.standardWindowButton(.miniaturizeButton)?.isHidden = false
            window.standardWindowButton(.zoomButton)?.isHidden = false
            window.standardWindowButton(.closeButton)?.alphaValue = 1.0
            window.standardWindowButton(.miniaturizeButton)?.alphaValue = 1.0
            window.standardWindowButton(.zoomButton)?.alphaValue = 1.0
            if let savedFrame = savedFrameBeforeChromeless {
                window.setFrame(savedFrame, display: true, animate: true)
            }
            showSidebar = savedSidebarBeforeChromeless
            savedFrameBeforeChromeless = nil
            showOSD(icon: "macwindow", title: "Standard Window Mode")
        }
    }

    func toggleFullScreen() {
        if isChromelessFloating {
            toggleChromelessFloatingMode()
        }
        mainWindow?.toggleFullScreen(nil)
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        mainWindow?.level = isAlwaysOnTop ? .floating : .normal
        showOSD(icon: isAlwaysOnTop ? "pin.fill" : "pin.slash", title: isAlwaysOnTop ? "Always on Top" : "Normal Window Level")
    }

    func resizeWindow(scale: CGFloat) {
        guard let window = mainWindow, technicalInfo.naturalSize.width > 0, technicalInfo.naturalSize.height > 0 else { return }
        if isChromelessFloating {
            toggleChromelessFloatingMode()
        }
        let sidebarWidth: CGFloat = showSidebar ? 340 : 0
        var videoWidth = technicalInfo.naturalSize.width * scale
        var videoHeight = technicalInfo.naturalSize.height * scale

        if let visible = window.screen?.visibleFrame {
            let maxVideoWidth = max(380, visible.width - sidebarWidth - 40)
            let maxVideoHeight = max(240, visible.height - 40)
            let downscale = min(1.0, min(maxVideoWidth / videoWidth, maxVideoHeight / videoHeight))
            videoWidth *= downscale
            videoHeight *= downscale
        }

        let size = NSSize(
            width: max(720, videoWidth + sidebarWidth),
            height: max(440, videoHeight)
        )
        let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        let targetOrigin: NSPoint
        if let visible = window.screen?.visibleFrame {
            targetOrigin = NSPoint(
                x: visible.midX - frameSize.width / 2,
                y: visible.midY - frameSize.height / 2
            )
        } else {
            targetOrigin = NSPoint(
                x: window.frame.midX - frameSize.width / 2,
                y: window.frame.midY - frameSize.height / 2
            )
        }
        window.setFrame(NSRect(origin: targetOrigin, size: frameSize), display: true, animate: true)

        let label: String
        if scale <= 0.51 {
            label = "Half Size"
        } else if scale <= 1.01 {
            label = "Actual Size"
        } else {
            label = "Double Size"
        }
        showOSD(icon: "aspectratio", title: label)
    }

    func setSleepTimer(minutes: Int?) {
        sleepTask?.cancel()
        guard let minutes else {
            sleepTimerEndsAt = nil
            showOSD(icon: "moon.zzz", title: "Sleep timer off")
            return
        }
        sleepTimerEndsAt = Date().addingTimeInterval(Double(minutes) * 60)
        showOSD(icon: "moon.zzz.fill", title: "Sleep in \(minutes) min")
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            pause()
            sleepTimerEndsAt = nil
            showOSD(icon: "moon.zzz.fill", title: "Sleep timer \u{2014} paused")
        }
    }

    // MARK: - On-screen display

    func showOSD(icon: String, title: String, detail: String? = nil, level: Double? = nil) {
        guard settings.showOSD else { return }
        osd = OSDMessage(icon: icon, title: title, detail: detail, level: level)
        osdTask?.cancel()
        osdTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            osd = nil
        }
    }

    // MARK: - Recents

    private func loadRecents() {
        guard let data = UserDefaults.standard.data(forKey: Self.recentsKey),
              let decoded = try? JSONDecoder().decode([RecentMediaEntry].self, from: data) else { return }
        recents = decoded
    }

    private func persistRecents() {
        if let data = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(data, forKey: Self.recentsKey)
        }
    }

    func clearRecents() {
        recents = []
        persistRecents()
    }

    private func registerRecent(_ item: PlaylistItem) {
        let key = item.url.absoluteString
        let existing = recents.first { $0.urlString == key }
        var bookmark = existing?.bookmarkData
        if item.url.isFileURL, bookmark == nil {
            bookmark = try? item.url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        let entry = RecentMediaEntry(
            urlString: key,
            title: item.title,
            lastPosition: existing?.lastPosition ?? 0,
            duration: duration,
            lastPlayedAt: .now,
            bookmarkData: bookmark
        )
        recents.removeAll { $0.urlString == key }
        recents.insert(entry, at: 0)
        if recents.count > 20 {
            recents = Array(recents.prefix(20))
        }
        persistRecents()
    }

    func saveCurrentPosition() {
        guard let item = loadedItem, duration > 0 else { return }
        profileStore.updatePlaybackProgress(for: item.url, position: currentTime, duration: duration)
        guard let index = recents.firstIndex(where: { $0.urlString == item.url.absoluteString }) else { return }
        recents[index].lastPosition = currentTime > duration - 8 ? 0 : currentTime
        recents[index].duration = duration
        persistRecents()
    }

    private func clearResumePosition() {
        guard let item = loadedItem else { return }
        profileStore.updatePlaybackProgress(for: item.url, position: duration, duration: duration, completed: true)
        guard let index = recents.firstIndex(where: { $0.urlString == item.url.absoluteString }) else { return }
        recents[index].lastPosition = 0
        persistRecents()
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}
