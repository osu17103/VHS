import Foundation
import AVFoundation
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum ActiveSheet: String, Identifiable {
    case openURL
    case goToTime
    case export

    var id: String { rawValue }
}

/// Central playback controller: owns the `AVPlayer`, playlist, tracks, subtitles, filters and exports.
@Observable
final class PlayerEngine {
    // MARK: - Core objects

    @ObservationIgnored let player = AVPlayer()
    private(set) var asset: AVURLAsset?
    @ObservationIgnored private var playerItem: AVPlayerItem?

    // MARK: - Playlist

    var playlist: [PlaylistItem] = []
    var currentItemID: UUID?
    var shuffleEnabled = false
    var loopMode: LoopMode = .off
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

    // MARK: - Transport state

    var isPlaying = false
    var currentTime: Double = 0
    var duration: Double = 0
    var isScrubbing = false
    var isLoading = false
    var loadError: String?
    var volume: Double = 1.0
    var isMuted = false
    var speed: Double = 1.0
    var pitchMode: PitchCorrectionMode = .spectral
    var abLoop = ABLoopState()
    var timeDisplayMode: TimeDisplayMode = .remaining

    static let speedSteps: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0, 4.0]

    // MARK: - Chapters & bookmarks

    var chapters: [ChapterMarker] = []
    var userBookmarks: [ChapterMarker] = []

    func chapter(at time: Double) -> ChapterMarker? {
        chapters.last { $0.startTime <= time + 0.01 }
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

    var currentSubtitleText: String? {
        SubtitleParser.activeCueText(in: externalCues, at: currentTime, delayOffset: subtitleDelay)
    }

    // MARK: - Video

    var adjustments = VideoAdjustments()
    var technicalInfo = MediaTechnicalInfo()

    // MARK: - UI state

    var showSidebar = false
    var sidebarSection: SidebarSection = .playlist
    var osd: OSDMessage?
    var activeSheet: ActiveSheet?
    var alertMessage: String?
    var isAlwaysOnTop = false
    var sleepTimerEndsAt: Date?
    var isExporting = false
    var exportMessage = ""

    // MARK: - Recents

    var recents: [RecentMediaEntry] = []
    private static let recentsKey = "recentMediaEntries"

    // MARK: - Private tasks

    @ObservationIgnored private var timeTask: Task<Void, Never>?
    @ObservationIgnored private var endTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var osdTask: Task<Void, Never>?
    @ObservationIgnored private var compositionTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var lastPositionSave = Date()

    static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "flv", "wmv", "mpg", "mpeg", "ts", "m2ts", "mts",
        "3gp", "ogv", "mp3", "m4a", "aac", "wav", "flac", "aiff", "alac", "opus", "ogg"
    ]
    static let subtitleExtensions: Set<String> = ["srt", "vtt"]

    // MARK: - Init

    init() {
        loadRecents()
        startTimeLoop()
    }

    // MARK: - Opening media

    func presentOpenPanel(append: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choose video or audio files (or a folder) to play"
        let extra = ["mkv", "avi", "webm", "flv", "wmv", "ts", "m2ts", "opus", "ogg"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = [.movie, .audiovisualContent, .audio] + extra
        guard panel.runModal() == .OK else { return }
        openFiles(panel.urls, append: append)
    }

    func openURLString(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let url: URL
        if let parsed = URL(string: trimmed), let scheme = parsed.scheme, ["http", "https", "file"].contains(scheme.lowercased()) {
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
        currentItemID = items.first?.id
        loadCurrent(autoplay: true)
        if let subtitle = subtitleURLs.first {
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                loadExternalSubtitle(url: subtitle)
            }
        }
    }

    private func expandMediaURLs(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if url.isFileURL,
               FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
               isDirectory.boolValue {
                _ = url.startAccessingSecurityScopedResource()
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
            } else {
                result.append(url)
            }
        }
        return result
    }

    func openRecent(_ entry: RecentMediaEntry) {
        var resolved: URL?
        if let data = entry.bookmarkData {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                _ = url.startAccessingSecurityScopedResource()
                resolved = url
            }
        }
        guard let url = resolved ?? entry.url else { return }
        openFiles([url])
    }

    // MARK: - Loading

    func play(index: Int) {
        guard playlist.indices.contains(index) else { return }
        currentItemID = playlist[index].id
        loadCurrent(autoplay: true)
    }

    private func loadCurrent(autoplay: Bool) {
        loadTask?.cancel()
        loadTask = Task { await performLoad(autoplay: autoplay) }
    }

    private func resetPlaybackState() {
        isPlaying = false
        currentTime = 0
        duration = 0
        chapters = []
        userBookmarks = []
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
    }

    private func performLoad(autoplay: Bool) async {
        guard let item = currentPlaylistItem else { return }
        saveCurrentPosition()
        loadGeneration += 1
        let generation = loadGeneration

        resetPlaybackState()
        loadedItem = nil
        isLoading = true
        loadError = nil

        let newAsset = AVURLAsset(url: item.url)
        let newItem = AVPlayerItem(asset: newAsset)
        newItem.audioTimePitchAlgorithm = pitchMode.avAlgorithm
        asset = newAsset
        playerItem = newItem
        player.replaceCurrentItem(with: newItem)
        observeEnd(of: newItem)

        do {
            let (loadedDuration, playable) = try await newAsset.load(.duration, .isPlayable)
            guard generation == loadGeneration else { return }

            guard playable else {
                player.replaceCurrentItem(with: nil)
                loadError = "\u{201C}\(item.url.lastPathComponent)\u{201D} can\u{2019}t be played. macOS natively supports MP4, MOV, M4V, MP3, M4A, WAV, AIFF and HLS streams. Formats like MKV, AVI, WebM and FLV need a different playback engine."
                isLoading = false
                return
            }

            loadedItem = item
            duration = (loadedDuration.isNumeric && loadedDuration.seconds > 0) ? loadedDuration.seconds : 0
            updatePlaylistDuration(id: item.id, seconds: duration)

            await loadChapters(from: newAsset, generation: generation)
            await loadMediaSelections(from: newAsset, item: newItem, generation: generation)
            let info = await MediaExporter.inspectAsset(newAsset, url: item.url)
            guard generation == loadGeneration else { return }
            technicalInfo = info
            loadSidecarSubtitle(for: item.url)

            if adjustments.hasColorFilterChanges {
                refreshVideoComposition()
            }

            applyVolume()

            // Resume where the user left off
            if let saved = recents.first(where: { $0.urlString == item.url.absoluteString }),
               saved.lastPosition > 5, duration > 0, saved.lastPosition < duration - 10 {
                _ = await player.seek(to: CMTime(seconds: saved.lastPosition, preferredTimescale: 600))
                guard generation == loadGeneration else { return }
                currentTime = saved.lastPosition
                showOSD(icon: "arrow.counterclockwise", title: "Resumed at \(TimeFormatter.string(from: saved.lastPosition))")
            }

            if autoplay {
                startPlayback()
            }
            isLoading = false
            registerRecent(item)
        } catch {
            guard generation == loadGeneration else { return }
            isLoading = false
            loadError = "Couldn\u{2019}t open \(item.url.lastPathComponent): \(error.localizedDescription)"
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
        chapters = result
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
            seek(to: 0)
            startPlayback()
        case .all, .off:
            if let next = nextIndex(wrap: loopMode == .all) {
                if next == currentIndex {
                    seek(to: 0)
                    startPlayback()
                } else {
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
                try? await Task.sleep(for: .milliseconds(100))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let item = playerItem else { return }
        let playing = player.timeControlStatus != .paused
        if isPlaying != playing {
            isPlaying = playing
        }

        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        if !isScrubbing {
            currentTime = seconds
        }

        if duration <= 0, item.duration.isNumeric, item.duration.seconds > 0 {
            duration = item.duration.seconds
        }

        if !isScrubbing, let a = abLoop.pointA, let b = abLoop.pointB, b > a, seconds >= b {
            seek(to: a)
            return
        }

        if Date().timeIntervalSince(lastPositionSave) > 5 {
            lastPositionSave = Date()
            saveCurrentPosition()
        }
    }

    // MARK: - Transport

    func startPlayback() {
        player.defaultRate = Float(speed)
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlayPause() {
        guard playerItem != nil else {
            presentOpenPanel()
            return
        }
        if player.timeControlStatus == .paused {
            if duration > 0, currentTime >= duration - 0.2 {
                seek(to: 0)
            }
            startPlayback()
            showOSD(icon: "play.fill", title: "Play")
        } else {
            pause()
            showOSD(icon: "pause.fill", title: "Pause")
        }
    }

    func stop() {
        saveCurrentPosition()
        loadTask?.cancel()
        loadGeneration += 1
        player.replaceCurrentItem(with: nil)
        playerItem = nil
        asset = nil
        loadedItem = nil
        currentItemID = nil
        isLoading = false
        loadError = nil
        resetPlaybackState()
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        let target = min(max(0, seconds), upper)
        currentTime = target
        let time = CMTime(seconds: target, preferredTimescale: 600)
        let tolerance: CMTime = precise ? .zero : .positiveInfinity
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
        let sign = delta >= 0 ? "+" : "\u{2212}"
        showOSD(
            icon: delta >= 0 ? "goforward" : "gobackward",
            title: "\(sign)\(Int(abs(delta)))s",
            detail: TimeFormatter.string(from: currentTime)
        )
    }

    func stepFrame(by count: Int) {
        pause()
        playerItem?.step(byCount: count)
        showOSD(icon: count > 0 ? "forward.frame.fill" : "backward.frame.fill", title: count > 0 ? "Next Frame" : "Previous Frame")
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
        let current = chapter(at: currentTime)
        if let current, currentTime - current.startTime > 3 {
            seek(to: current.startTime)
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
        playlist.removeAll { ids.contains($0.id) }
        guard removingCurrent else { return }
        if playlist.isEmpty {
            stop()
        } else {
            play(index: min(oldIndex ?? 0, playlist.count - 1))
        }
    }

    func clearPlaylist() {
        playlist.removeAll()
        stop()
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
        } else if abLoop.pointB == nil {
            if currentTime > (abLoop.pointA ?? 0) + 0.2 {
                abLoop.pointB = currentTime
                showOSD(icon: "b.circle", title: "A\u{2013}B loop on", detail: TimeFormatter.string(from: currentTime, includeMilliseconds: true))
            }
        } else {
            clearABLoop()
        }
    }

    func clearABLoop() {
        abLoop = ABLoopState()
        showOSD(icon: "repeat", title: "A\u{2013}B loop cleared")
    }

    func addBookmark() {
        guard hasMedia else { return }
        let bookmark = ChapterMarker(
            title: "Bookmark at \(TimeFormatter.string(from: currentTime))",
            startTime: currentTime,
            isUserBookmark: true
        )
        userBookmarks.append(bookmark)
        userBookmarks.sort { $0.startTime < $1.startTime }
        showOSD(icon: "bookmark.fill", title: "Bookmark added", detail: TimeFormatter.string(from: currentTime))
    }

    // MARK: - Audio

    func applyVolume() {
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
        player.defaultRate = Float(speed)
        if player.rate != 0 {
            player.rate = Float(speed)
        }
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

    func selectAudio(_ index: Int) {
        guard let group = audioGroup, let item = playerItem, group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        selectedAudioIndex = index
        showOSD(icon: "waveform", title: group.options[index].displayName)
    }

    func cycleAudioTrack() {
        guard audioOptions.count > 1 else {
            showOSD(icon: "waveform", title: "No other audio tracks")
            return
        }
        selectAudio(((selectedAudioIndex ?? -1) + 1) % audioOptions.count)
    }

    // MARK: - Subtitles

    func selectSubtitle(_ index: Int?) {
        externalCues = []
        externalSubtitleName = nil
        guard let group = subtitleGroup, let item = playerItem else {
            selectedSubtitleIndex = nil
            return
        }
        if let index, group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
            selectedSubtitleIndex = index
            showOSD(icon: "captions.bubble", title: group.options[index].displayName)
        } else {
            item.select(nil, in: group)
            selectedSubtitleIndex = nil
            showOSD(icon: "captions.bubble", title: "Subtitles Off")
        }
    }

    func cycleSubtitles() {
        let total = subtitleOptions.count
        guard total > 0 else {
            showOSD(icon: "captions.bubble", title: "No embedded subtitles")
            return
        }
        if let current = selectedSubtitleIndex {
            selectSubtitle(current + 1 < total ? current + 1 : nil)
        } else {
            selectSubtitle(0)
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
            if let group = subtitleGroup {
                playerItem?.select(nil, in: group)
            }
            selectedSubtitleIndex = nil
            externalCues = cues
            externalSubtitleName = url.lastPathComponent
            showOSD(icon: "captions.bubble.fill", title: "Loaded \(url.lastPathComponent)")
        } catch {
            alertMessage = "Couldn\u{2019}t load subtitles: \(error.localizedDescription)"
        }
    }

    private func loadSidecarSubtitle(for mediaURL: URL) {
        guard mediaURL.isFileURL else { return }
        for ext in Self.subtitleExtensions.sorted() {
            let candidate = mediaURL.deletingPathExtension().appendingPathExtension(ext)
            if let cues = try? SubtitleParser.load(from: candidate), !cues.isEmpty {
                externalCues = cues
                externalSubtitleName = candidate.lastPathComponent
                return
            }
        }
    }

    func adjustSubtitleDelay(by delta: Double) {
        subtitleDelay = (subtitleDelay + delta).rounded(toPlaces: 2)
        showOSD(icon: "captions.bubble", title: String(format: "Subtitle delay %+.1fs", subtitleDelay))
    }

    // MARK: - Video filters

    func refreshVideoComposition() {
        compositionTask?.cancel()
        compositionTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let asset, let item = playerItem else { return }
            let composition = try? await VideoFilterPipeline.buildComposition(for: asset, adjustments: adjustments)
            guard !Task.isCancelled else { return }
            item.videoComposition = composition
        }
    }

    func rotate(by degrees: Int) {
        adjustments.rotationDegrees = ((adjustments.rotationDegrees + degrees) % 360 + 360) % 360
    }

    // MARK: - Screenshots

    func saveScreenshot() async {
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

    // MARK: - Export

    func exportCurrent(quality: ExportQualityOption, trimToABLoop: Bool, applyFilters: Bool) async {
        guard let asset, let item = currentPlaylistItem, item.url.isFileURL else {
            alertMessage = "Export is only available for local files."
            return
        }
        let suffix = trimToABLoop ? "clip" : "export"
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: quality.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = "\(item.title) (\(suffix)).\(quality.fileExtension)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        var range: CMTimeRange?
        if trimToABLoop, let a = abLoop.pointA, let b = abLoop.pointB, b > a {
            range = CMTimeRange(
                start: CMTime(seconds: a, preferredTimescale: 600),
                end: CMTime(seconds: b, preferredTimescale: 600)
            )
        }

        isExporting = true
        exportMessage = "Exporting \(item.title)\u{2026}"
        defer { isExporting = false }
        do {
            try await MediaExporter.exportMedia(
                asset: asset,
                to: destination,
                quality: quality,
                timeRange: range,
                adjustments: applyFilters ? adjustments : nil
            )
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

    // MARK: - Window helpers

    private var mainWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
    }

    func toggleFullScreen() {
        mainWindow?.toggleFullScreen(nil)
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        mainWindow?.level = isAlwaysOnTop ? .floating : .normal
        showOSD(icon: "pin.fill", title: isAlwaysOnTop ? "Always on Top" : "Normal Window Level")
    }

    func resizeWindow(scale: CGFloat) {
        guard let window = mainWindow, technicalInfo.naturalSize.width > 0 else { return }
        let sidebarWidth: CGFloat = showSidebar ? 340 : 0
        let size = NSSize(
            width: technicalInfo.naturalSize.width * scale + sidebarWidth,
            height: technicalInfo.naturalSize.height * scale
        )
        window.setContentSize(size)
        window.center()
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
        guard let item = loadedItem, duration > 0,
              let index = recents.firstIndex(where: { $0.urlString == item.url.absoluteString }) else { return }
        recents[index].lastPosition = currentTime > duration - 8 ? 0 : currentTime
        recents[index].duration = duration
        persistRecents()
    }

    private func clearResumePosition() {
        guard let item = loadedItem,
              let index = recents.firstIndex(where: { $0.urlString == item.url.absoluteString }) else { return }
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
