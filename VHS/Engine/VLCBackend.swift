import Foundation
import AppKit
import SwiftUI
import VLCKitSPM

/// Fallback playback engine built on libVLC (via VLCKit).
///
/// `PlayerEngine` plays everything it can with `AVPlayer` first. Containers and codecs that
/// AVFoundation can't handle (MKV, AVI, FLV, WMV, WebM/VP9, Ogg, ...) are routed here instead.
final class VLCBackend {
    /// A selectable audio or subtitle track as reported by libVLC.
    struct Track: Hashable {
        let vlcIndex: Int
        let name: String
    }

    let player = VLCMediaPlayer()
    /// The surface libVLC renders video into.
    let videoView: NSView = {
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.postsFrameChangedNotifications = true
        return view
    }()

    private(set) var audioTracks: [Track] = []
    private(set) var subtitleTracks: [Track] = []
    private var currentAspectMode: VideoAspectMode = .fit
    private var restartTask: Task<Void, Never>?
    private var frameObserver: NSObjectProtocol?

    init() {
        player.drawable = videoView
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: videoView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentAspectMode == .fill || self.currentAspectMode == .stretch {
                    self.apply(aspectMode: self.currentAspectMode)
                }
            }
        }
    }

    deinit {
        restartTask?.cancel()
        if let frameObserver {
            NotificationCenter.default.removeObserver(frameObserver)
        }
    }

    // MARK: - State

    var state: VLCMediaPlayerState { player.state }

    var isActivelyPlaying: Bool {
        switch player.state {
        case .playing, .buffering, .opening, .esAdded:
            return true
        default:
            return false
        }
    }

    var hasEnded: Bool { player.state == .ended }
    var hasFailed: Bool { player.state == .error }
    var isBuffering: Bool { player.state == .buffering }

    var currentSeconds: Double {
        let ms = player.time.intValue
        return ms > 0 ? Double(ms) / 1000.0 : 0
    }

    var durationSeconds: Double {
        guard let length = player.media?.length else { return 0 }
        let milliseconds = length.intValue
        return milliseconds > 0 ? Double(milliseconds) / 1000.0 : 0
    }

    var hasVideoOut: Bool { player.hasVideoOut }

    var videoSize: CGSize {
        player.hasVideoOut ? player.videoSize : .zero
    }

    var isSeekable: Bool { player.isSeekable }

    // MARK: - Opening

    /// Starts playback of `url` and waits until libVLC is actually playing (or has failed).
    /// - Parameter startMuted: Mutes output while opening so a paused load doesn't blip audio.
    func open(url: URL, startMuted: Bool) async -> Bool {
        restartTask?.cancel()
        restartTask = nil
        player.stop()
        audioTracks = []
        subtitleTracks = []

        let media = VLCMedia(url: url)
        // The app renders sidecar .srt/.vtt itself; keep libVLC from drawing a second copy.
        media.addOption(":no-sub-autodetect-file")
        // Enable Apple Silicon VideoToolbox hardware decoding and smooth buffering for 4K HDR / HEVC / MKV / AV1.
        media.addOption(":codec=videotoolbox,all")
        media.addOption(":file-caching=1000")
        media.addOption(":network-caching=1500")
        player.media = media
        player.drawable = videoView
        if startMuted {
            player.audio?.isMuted = true
        }
        player.play()

        let timeout = url.isFileURL ? 12.0 : 25.0
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            switch player.state {
            case .error:
                return false
            case .playing:
                // Give libVLC a moment to publish duration and track lists.
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return false }
                return true
            case .ended:
                if durationSeconds > 0 {
                    return true
                }
                if Date().timeIntervalSince(start) > 1.5 { return false }
            case .stopped:
                // Stopped before ever playing means the input couldn't be opened.
                if Date().timeIntervalSince(start) > 1.5 { return false }
            default:
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return false
    }

    // MARK: - Transport

    func play() { player.play() }

    func pause() {
        if player.isPlaying || isActivelyPlaying || player.canPause {
            player.pause()
        }
    }

    func stop() {
        restartTask?.cancel()
        restartTask = nil
        player.stop()
        player.media = nil
        audioTracks = []
        subtitleTracks = []
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        restartTask?.cancel()
        restartTask = nil
        let clamped = max(0, seconds)
        let milliseconds = Int32(clamping: Int64((clamped * 1000.0).rounded()))
        player.time = VLCTime(int: milliseconds)
    }

    func nextFrame() {
        player.gotoNextFrame()
    }

    /// Restarts a finished stream, optionally jumping to `seconds` once it is running again.
    func restart(at seconds: Double, onComplete: (@MainActor () -> Void)? = nil) {
        restartTask?.cancel()
        player.stop()
        player.play()
        let target = seconds.isFinite ? max(0, seconds) : 0
        restartTask = Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                guard !Task.isCancelled, let self else { return }
                let st = self.player.state
                if st == .playing {
                    if target > 0.01 {
                        let ms = Int32(clamping: Int64((target * 1000.0).rounded()))
                        self.player.time = VLCTime(int: ms)
                    }
                    onComplete?()
                    return
                }
                if st == .error || st == .ended {
                    return
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    // MARK: - Audio

    func apply(volume: Double, muted: Bool) {
        let clamped = volume.isFinite ? min(max(volume, 0), 1) : 1.0
        player.audio?.volume = Int32((clamped * 100).rounded())
        player.audio?.isMuted = muted
    }

    func apply(rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        player.rate = Float(rate)
    }

    func apply(equalizer config: AudioEqualizerConfiguration) {
        guard config.isEffectivelyActive else {
            player.equalizer = nil
            return
        }
        let eq = VLCAudioEqualizer()
        let safePreamp = config.preamp.isFinite ? config.preamp : 0
        eq.preAmplification = Float(min(max(safePreamp, -20.0), 20.0))
        let bands = eq.bands
        for index in 0..<min(bands.count, config.bandGains.count) {
            let safeBand = config.bandGains[index].isFinite ? config.bandGains[index] : 0
            bands[index].amplification = Float(min(max(safeBand, -20.0), 20.0))
        }
        player.equalizer = eq
    }

    // MARK: - Tracks

    /// Re-reads the audio/subtitle track lists. Returns true if anything changed.
    @discardableResult
    func refreshTracks() -> Bool {
        let newAudio = Self.makeTracks(names: player.audioTrackNames, indexes: player.audioTrackIndexes)
        let newSubtitles = Self.makeTracks(names: player.videoSubTitlesNames, indexes: player.videoSubTitlesIndexes)
        let changed = newAudio != audioTracks || newSubtitles != subtitleTracks
        audioTracks = newAudio
        subtitleTracks = newSubtitles
        return changed
    }

    /// Builds track entries, dropping libVLC's "Disable" pseudo-track (index < 0).
    private static func makeTracks(names: [Any], indexes: [Any]) -> [Track] {
        var result: [Track] = []
        for (position, rawIndex) in indexes.enumerated() {
            guard let index = (rawIndex as? NSNumber)?.intValue, index >= 0 else { continue }
            let name = position < names.count ? (names[position] as? String) ?? "Track \(index)" : "Track \(index)"
            result.append(Track(vlcIndex: index, name: name))
        }
        return result
    }

    var selectedAudioPosition: Int? {
        let current = Int(player.currentAudioTrackIndex)
        return audioTracks.firstIndex { $0.vlcIndex == current }
    }

    var selectedSubtitlePosition: Int? {
        let current = Int(player.currentVideoSubTitleIndex)
        return subtitleTracks.firstIndex { $0.vlcIndex == current }
    }

    func selectAudio(position: Int) {
        guard audioTracks.indices.contains(position) else { return }
        player.currentAudioTrackIndex = Int32(audioTracks[position].vlcIndex)
    }

    /// Passing nil turns embedded subtitles off.
    func selectSubtitle(position: Int?) {
        if let position, subtitleTracks.indices.contains(position) {
            player.currentVideoSubTitleIndex = Int32(subtitleTracks[position].vlcIndex)
        } else {
            player.currentVideoSubTitleIndex = -1
        }
    }

    /// Positive values show embedded subtitles later.
    func setSubtitleDelay(seconds: Double) {
        guard seconds.isFinite else { return }
        player.currentVideoSubTitleDelay = Int(seconds * 1_000_000)
    }

    // MARK: - Chapters

    func chapters() -> [ChapterMarker] {
        let descriptions = player.chapterDescriptions(ofTitle: -1)
        var result: [ChapterMarker] = []
        for case let entry as [String: Any] in descriptions {
            let name = entry[VLCChapterDescriptionName] as? String
            let offset = (entry[VLCChapterDescriptionTimeOffset] as? NSNumber)?.doubleValue ?? 0
            let length = (entry[VLCChapterDescriptionDuration] as? NSNumber)?.doubleValue ?? 0
            let title = (name?.isEmpty == false ? name : nil) ?? "Chapter \(result.count + 1)"
            result.append(ChapterMarker(title: title, startTime: max(0, offset / 1000.0), duration: max(0, length / 1000.0)))
        }
        // A single "chapter" covering the whole file isn't useful.
        return result.count > 1 ? result : []
    }

    // MARK: - Video adjustments

    /// Maps the app's color adjustments onto libVLC's adjust filter.
    func apply(adjustments: VideoAdjustments) {
        let filter = player.adjustFilter
        guard adjustments.hasColorFilterChanges else {
            if filter.isEnabled {
                _ = filter.resetParametersIfNeeded()
                filter.isEnabled = false
            }
            return
        }

        // Preset tweaks are layered on top of the manual sliders.
        var brightness = adjustments.brightness
        var contrast = adjustments.contrast
        var saturation = adjustments.saturation
        var hue = adjustments.hueDegrees
        switch adjustments.preset {
        case .none:
            break
        case .cinemaWarm:
            saturation *= 1.05
            contrast *= 1.05
        case .coolNoir:
            saturation *= 0.35
            contrast *= 1.12
        case .vividHDR:
            saturation *= 1.4
            contrast *= 1.1
        case .monoContrast:
            saturation = 0
            contrast *= 1.2
        case .nightComfort:
            brightness -= 0.05
            saturation *= 0.9
            hue += 8
        }
        // Exposure has no direct libVLC equivalent; fold it into brightness.
        brightness += adjustments.exposureEV * 0.15

        filter.isEnabled = true
        filter.brightness.value = NSNumber(value: Float(min(max(1 + brightness * 2, 0), 2)))
        filter.contrast.value = NSNumber(value: Float(min(max(contrast, 0), 2)))
        filter.saturation.value = NSNumber(value: Float(min(max(saturation, 0), 3)))
        filter.hue.value = NSNumber(value: Float(min(max(hue, -180), 180)))
        filter.gamma.value = NSNumber(value: Float(min(max(adjustments.gamma, 0.01), 10)))
    }

    /// Applies aspect ratio / crop geometry to libVLC so Video panel aspect modes work on MKV/AVI/WebM.
    func apply(aspectMode: VideoAspectMode) {
        currentAspectMode = aspectMode
        switch aspectMode {
        case .fit:
            player.videoAspectRatio = nil
            player.videoCropGeometry = nil
        case .stretch:
            player.videoCropGeometry = nil
            let bounds = videoView.bounds.size
            if bounds.width > 0, bounds.height > 0 {
                let ratio = "\(Int(bounds.width.rounded())):\(Int(bounds.height.rounded()))"
                ratio.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
            } else {
                player.videoAspectRatio = nil
            }
        case .fill:
            player.videoAspectRatio = nil
            let bounds = videoView.bounds.size
            if bounds.width > 0, bounds.height > 0 {
                let ratio = "\(Int(bounds.width.rounded())):\(Int(bounds.height.rounded()))"
                ratio.withCString { player.videoCropGeometry = UnsafeMutablePointer(mutating: $0) }
            } else {
                player.videoCropGeometry = nil
            }
        case .widescreen16x9:
            player.videoCropGeometry = nil
            "16:9".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case .standard4x3:
            player.videoCropGeometry = nil
            "4:3".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case .ultrawide21x9:
            player.videoCropGeometry = nil
            "21:9".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case .square1x1:
            player.videoCropGeometry = nil
            "1:1".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case .vertical9x16:
            player.videoCropGeometry = nil
            "9:16".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        }
    }

    // MARK: - Snapshots

    /// Saves the current frame as a PNG at `url`. Returns true once the file has finished writing.
    func saveSnapshot(to url: URL) async -> Bool {
        let filePath = url.path(percentEncoded: false)
        try? FileManager.default.removeItem(at: url)
        player.saveVideoSnapshot(at: filePath, withWidth: 0, andHeight: 0)
        var previousSize: Int = -1
        for _ in 0..<35 {
            try? await Task.sleep(for: .milliseconds(100))
            if let size = (try? FileManager.default.attributesOfItem(atPath: filePath))?[.size] as? Int, size > 0 {
                if size == previousSize {
                    return true
                }
                previousSize = size
            }
        }
        return previousSize > 0
    }

    // MARK: - Technical info

    func technicalInfo(for url: URL) -> MediaTechnicalInfo {
        var info = MediaTechnicalInfo()
        info.fileName = url.lastPathComponent
        info.formatContainer = url.pathExtension.isEmpty ? "—" : url.pathExtension.uppercased()
        if url.isFileURL,
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.size] as? Int64 {
            info.fileSizeDescription = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        let seconds = durationSeconds
        if seconds > 0 {
            info.durationDescription = TimeFormatter.string(from: seconds)
        }
        let size = videoSize
        if size.width > 0, size.height > 0 {
            info.naturalSize = size
            info.resolutionDescription = "\(Int(size.width)) × \(Int(size.height))"
        }

        let tracks = (player.media?.tracksInformation as? [[String: Any]]) ?? []
        for track in tracks {
            let type = track[VLCMediaTracksInformationType] as? String
            let codec = Self.codecName(track[VLCMediaTracksInformationCodec])
            if type == VLCMediaTracksInformationTypeVideo, info.videoCodec == "—" {
                info.videoCodec = codec
                if let rate = (track[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue,
                   let den = (track[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue, den > 0 {
                    info.nominalFPS = rate / den
                }
                if let bitrate = (track[VLCMediaTracksInformationBitrate] as? NSNumber)?.doubleValue, bitrate > 0 {
                    info.videoBitrateDescription = String(format: "%.1f Mbps", bitrate / 1_000_000)
                }
            } else if type == VLCMediaTracksInformationTypeAudio, info.audioCodec == "—" {
                info.audioCodec = codec
                if let channels = (track[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue, channels > 0 {
                    info.audioChannelsDescription = channels == 1 ? "Mono" : (channels == 2 ? "Stereo" : "\(channels) channels")
                }
                if let rate = (track[VLCMediaTracksInformationAudioRate] as? NSNumber)?.doubleValue, rate > 0 {
                    info.audioSampleRateDescription = String(format: "%.1f kHz", rate / 1000)
                }
            }
        }
        return info
    }

    /// Converts libVLC's FourCC codec value to readable text (e.g. `avc1`, `hev1`).
    private static func codecName(_ value: Any?) -> String {
        guard let number = value as? NSNumber else { return "—" }
        let code = number.uint32Value
        let bytes = [
            UInt8(code & 0xFF), UInt8((code >> 8) & 0xFF),
            UInt8((code >> 16) & 0xFF), UInt8((code >> 24) & 0xFF)
        ]
        let text = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        let printable = !text.isEmpty && bytes.allSatisfy { $0 >= 32 && $0 < 127 }
        return printable ? text : "—"
    }
}

/// Hosts libVLC's render surface inside SwiftUI.
struct VLCVideoView: NSViewRepresentable {
    let videoView: NSView

    func makeNSView(context: Context) -> NSView {
        videoView
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
