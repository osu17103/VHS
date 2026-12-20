import AVFoundation
import CoreMedia
import Foundation
import MediaToolbox
import Observation
import os

// MARK: - 10-Band Audio Equalizer Models

struct BuiltInAudioEQPreset: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let preamp: Double
    /// Gains in dB (-12 ... +12) for the 10 ISO octave bands:
    /// 31.25, 62.5, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz.
    let bands: [Double]

    nonisolated static let frequencies: [Double] = [
        31.25, 62.5, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0
    ]

    nonisolated static let shortLabels: [String] = [
        "31", "63", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"
    ]

    nonisolated static let presets: [BuiltInAudioEQPreset] = [
        BuiltInAudioEQPreset(name: "Flat", preamp: 0, bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        BuiltInAudioEQPreset(name: "Bass Boost", preamp: -1.5, bands: [6.5, 5.5, 4.0, 2.0, 0.5, 0, 0, 0, 0.5, 1.0]),
        BuiltInAudioEQPreset(name: "Vocal Clarity", preamp: 0, bands: [-2.5, -2.0, -1.0, 1.5, 3.5, 4.5, 4.0, 2.0, 0.5, -0.5]),
        BuiltInAudioEQPreset(name: "Cinema", preamp: -1.0, bands: [5.0, 4.5, 2.5, 0.0, -0.5, 1.0, 2.5, 3.5, 4.0, 3.5]),
        BuiltInAudioEQPreset(name: "Treble Boost", preamp: -1.0, bands: [0, 0, 0, 0, 0.5, 1.5, 3.5, 5.0, 6.0, 6.5]),
        BuiltInAudioEQPreset(name: "Late Night", preamp: 1.5, bands: [-4.5, -3.5, -1.5, 1.5, 3.0, 3.5, 2.5, 1.0, -1.0, -2.0]),
        BuiltInAudioEQPreset(name: "Headphones", preamp: -1.0, bands: [3.5, 4.5, 2.5, -1.0, -1.5, 0.5, 2.5, 4.0, 5.0, 4.0]),
        BuiltInAudioEQPreset(name: "Rock", preamp: -1.5, bands: [4.5, 3.5, -2.0, -3.0, -1.0, 2.0, 4.0, 5.0, 5.0, 4.5]),
        BuiltInAudioEQPreset(name: "Classical", preamp: 0, bands: [0, 0, 0, 0, 0, 0, -2.0, -2.0, -2.0, -3.5])
    ]
}

struct CustomAudioEQPreset: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var preamp: Double
    var bands: [Double]
}

nonisolated struct AudioEqualizerConfiguration: Codable, Equatable, Hashable, Sendable {
    var isEnabled: Bool = false
    var presetName: String = "Flat"
    var preamp: Double = 0.0
    var bandGains: [Double] = Array(repeating: 0.0, count: 10)

    nonisolated var isEffectivelyActive: Bool {
        guard isEnabled else { return false }
        if preamp.isFinite && abs(preamp) > 0.05 { return true }
        return bandGains.contains { $0.isFinite && abs($0) > 0.05 }
    }

    mutating func applyBuiltIn(_ preset: BuiltInAudioEQPreset) {
        presetName = preset.name
        preamp = preset.preamp
        bandGains = preset.bands
        isEnabled = preset.name != "Flat" || isEnabled
    }

    mutating func applyCustom(_ preset: CustomAudioEQPreset) {
        presetName = preset.name
        preamp = preset.preamp
        bandGains = preset.bands.count == 10 ? preset.bands : Array(repeating: 0.0, count: 10)
        isEnabled = true
    }

    mutating func reset() {
        isEnabled = false
        presetName = "Flat"
        preamp = 0.0
        bandGains = Array(repeating: 0.0, count: 10)
    }
}

// MARK: - Persistent Per-File & Per-Folder Profiles

enum MediaWatchStatus: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case unwatched = "Unwatched"
    case inProgress = "In Progress"
    case watched = "Watched"

    var id: String { rawValue }
}

struct PerFileMediaProfile: Codable, Equatable, Sendable {
    var urlKey: String
    var lastPosition: Double = 0
    var duration: Double = 0
    var isCompleted: Bool = false
    var watchCount: Int = 0
    var playbackSpeed: Double?
    var selectedAudioTrackTitle: String?
    var selectedSubtitleTrackTitle: String?
    var subtitlesExplicitlyOff: Bool = false
    var subtitleDelay: Double?
    var equalizer: AudioEqualizerConfiguration?
    var bookmarks: [ChapterMarker] = []
    var updatedAt: Date = .now

    init(
        urlKey: String,
        lastPosition: Double = 0,
        duration: Double = 0,
        isCompleted: Bool = false,
        watchCount: Int = 0,
        playbackSpeed: Double? = nil,
        selectedAudioTrackTitle: String? = nil,
        selectedSubtitleTrackTitle: String? = nil,
        subtitlesExplicitlyOff: Bool = false,
        subtitleDelay: Double? = nil,
        equalizer: AudioEqualizerConfiguration? = nil,
        bookmarks: [ChapterMarker] = [],
        updatedAt: Date = .now
    ) {
        self.urlKey = urlKey
        self.lastPosition = lastPosition
        self.duration = duration
        self.isCompleted = isCompleted
        self.watchCount = watchCount
        self.playbackSpeed = playbackSpeed
        self.selectedAudioTrackTitle = selectedAudioTrackTitle
        self.selectedSubtitleTrackTitle = selectedSubtitleTrackTitle
        self.subtitlesExplicitlyOff = subtitlesExplicitlyOff
        self.subtitleDelay = subtitleDelay
        self.equalizer = equalizer
        self.bookmarks = bookmarks
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.urlKey = try c.decode(String.self, forKey: .urlKey)
        let rawPos = try c.decodeIfPresent(Double.self, forKey: .lastPosition) ?? 0
        self.lastPosition = rawPos.isFinite ? max(0, rawPos) : 0
        let rawDur = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        self.duration = rawDur.isFinite ? max(0, rawDur) : 0
        self.isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.watchCount = try c.decodeIfPresent(Int.self, forKey: .watchCount) ?? 0
        if let rawSpeed = try c.decodeIfPresent(Double.self, forKey: .playbackSpeed), rawSpeed.isFinite {
            self.playbackSpeed = rawSpeed
        }
        self.selectedAudioTrackTitle = try c.decodeIfPresent(String.self, forKey: .selectedAudioTrackTitle)
        self.selectedSubtitleTrackTitle = try c.decodeIfPresent(String.self, forKey: .selectedSubtitleTrackTitle)
        self.subtitlesExplicitlyOff = try c.decodeIfPresent(Bool.self, forKey: .subtitlesExplicitlyOff) ?? false
        if let rawDelay = try c.decodeIfPresent(Double.self, forKey: .subtitleDelay), rawDelay.isFinite {
            self.subtitleDelay = rawDelay
        }
        self.equalizer = try c.decodeIfPresent(AudioEqualizerConfiguration.self, forKey: .equalizer)
        self.bookmarks = try c.decodeIfPresent([ChapterMarker].self, forKey: .bookmarks) ?? []
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
    }

    nonisolated var watchStatus: MediaWatchStatus {
        let safePos = lastPosition.isFinite ? lastPosition : 0
        let safeDur = duration.isFinite ? duration : 0
        if isCompleted || (safeDur > 20 && safePos >= safeDur - 10) {
            return .watched
        }
        if safePos > 5 {
            return .inProgress
        }
        if watchCount > 0 && safeDur > 0 && safeDur <= 20 {
            return .watched
        }
        return .unwatched
    }

    nonisolated var progressFraction: Double {
        if isCompleted { return 1.0 }
        guard duration.isFinite, duration > 0, lastPosition.isFinite else { return 0 }
        return min(max(lastPosition / duration, 0), 1)
    }
}

struct FolderMediaProfile: Codable, Equatable, Sendable {
    var folderPath: String
    var playbackSpeed: Double?
    var subtitleDelay: Double?
    var equalizer: AudioEqualizerConfiguration?
    var updatedAt: Date = .now
}

private struct MediaProfileDatabase: Codable {
    var fileProfiles: [String: PerFileMediaProfile] = [:]
    var folderProfiles: [String: FolderMediaProfile] = [:]
    var customEQPresets: [CustomAudioEQPreset] = []
    var globalEqualizer: AudioEqualizerConfiguration = AudioEqualizerConfiguration()

    init(
        fileProfiles: [String: PerFileMediaProfile] = [:],
        folderProfiles: [String: FolderMediaProfile] = [:],
        customEQPresets: [CustomAudioEQPreset] = [],
        globalEqualizer: AudioEqualizerConfiguration = AudioEqualizerConfiguration()
    ) {
        self.fileProfiles = fileProfiles
        self.folderProfiles = folderProfiles
        self.customEQPresets = customEQPresets
        self.globalEqualizer = globalEqualizer
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fileProfiles = try c.decodeIfPresent([String: PerFileMediaProfile].self, forKey: .fileProfiles) ?? [:]
        self.folderProfiles = try c.decodeIfPresent([String: FolderMediaProfile].self, forKey: .folderProfiles) ?? [:]
        self.customEQPresets = try c.decodeIfPresent([CustomAudioEQPreset].self, forKey: .customEQPresets) ?? []
        self.globalEqualizer = try c.decodeIfPresent(AudioEqualizerConfiguration.self, forKey: .globalEqualizer) ?? AudioEqualizerConfiguration()
    }
}

/// Lightweight local JSON database storing per-file watch progress, labeled timestamp bookmarks,
/// playback speed, track selections, custom EQ presets, and per-file / per-folder Audio EQ profiles.
@Observable
final class MediaProfileStore {
    static let shared = MediaProfileStore()

    private(set) var fileProfiles: [String: PerFileMediaProfile] = [:]
    private(set) var folderProfiles: [String: FolderMediaProfile] = [:]
    private(set) var customEQPresets: [CustomAudioEQPreset] = []
    var globalEqualizer = AudioEqualizerConfiguration()

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "com.vhs.mediaprofilestore.io", qos: .utility)
    @ObservationIgnored private let latestWriteGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VHS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("media_profiles.json")
        load()
    }

    nonisolated static func canonicalKey(for url: URL) -> String {
        if url.isFileURL {
            return url.standardizedFileURL.path(percentEncoded: false)
        }
        return url.absoluteString
    }

    nonisolated static func folderKey(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        return url.standardizedFileURL.deletingLastPathComponent().path(percentEncoded: false)
    }

    func profile(for url: URL) -> PerFileMediaProfile? {
        fileProfiles[Self.canonicalKey(for: url)]
    }

    func folderProfile(for url: URL) -> FolderMediaProfile? {
        guard let key = Self.folderKey(for: url) else { return nil }
        return folderProfiles[key]
    }

    func watchStatus(for url: URL) -> MediaWatchStatus {
        profile(for: url)?.watchStatus ?? .unwatched
    }

    func hasFolderProfile(for url: URL) -> Bool {
        folderProfile(for: url) != nil
    }

    /// Resolves effective settings on media open: Per-File profile > Per-Folder profile > Global defaults.
    func resolvedSettings(
        for url: URL,
        defaultSpeed: Double
    ) -> (
        speed: Double,
        equalizer: AudioEqualizerConfiguration,
        subtitleDelay: Double,
        bookmarks: [ChapterMarker],
        lastPosition: Double,
        audioTrackTitle: String?,
        subtitleTrackTitle: String?,
        subtitlesExplicitlyOff: Bool
    ) {
        let fileProf = profile(for: url)
        let folderProf = folderProfile(for: url)

        let speed = fileProf?.playbackSpeed ?? folderProf?.playbackSpeed ?? defaultSpeed
        let eq = fileProf?.equalizer ?? folderProf?.equalizer ?? globalEqualizer
        let delay = fileProf?.subtitleDelay ?? folderProf?.subtitleDelay ?? 0
        let bookmarks = fileProf?.bookmarks ?? []
        let lastPos = fileProf?.lastPosition ?? 0

        return (
            speed: speed,
            equalizer: eq,
            subtitleDelay: delay,
            bookmarks: bookmarks,
            lastPosition: lastPos,
            audioTrackTitle: fileProf?.selectedAudioTrackTitle,
            subtitleTrackTitle: fileProf?.selectedSubtitleTrackTitle,
            subtitlesExplicitlyOff: fileProf?.subtitlesExplicitlyOff ?? false
        )
    }

    func updatePlaybackProgress(for url: URL, position: Double, duration: Double, completed: Bool = false) {
        let key = Self.canonicalKey(for: url)
        var entry = fileProfiles[key] ?? PerFileMediaProfile(urlKey: key)

        let safePosition = position.isFinite ? max(0, position) : 0
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        if safeDuration > 0 {
            entry.duration = safeDuration
        }
        let effectiveDuration = entry.duration.isFinite ? entry.duration : 0

        if completed {
            entry.isCompleted = true
            entry.watchCount += 1
            entry.lastPosition = 0
        } else if effectiveDuration > 20 && safePosition >= effectiveDuration - 8 {
            entry.isCompleted = true
            entry.lastPosition = 0
        } else if effectiveDuration > 0 && effectiveDuration <= 20 && safePosition > 0.5 && safePosition / effectiveDuration >= 0.92 {
            entry.isCompleted = true
            entry.lastPosition = 0
        } else {
            entry.lastPosition = safePosition
            if effectiveDuration > 20 && safePosition > 10 && safePosition / effectiveDuration > 0.92 {
                entry.isCompleted = true
            } else if entry.isCompleted && effectiveDuration > 20 && safePosition > 5 && safePosition < effectiveDuration - 15 {
                entry.isCompleted = false
            }
        }
        entry.updatedAt = .now
        fileProfiles[key] = entry
        schedulePersist()
    }

    func markWatched(_ watched: Bool, for url: URL) {
        let key = Self.canonicalKey(for: url)
        var entry = fileProfiles[key] ?? PerFileMediaProfile(urlKey: key)
        entry.isCompleted = watched
        if watched {
            entry.watchCount = max(1, entry.watchCount)
            entry.lastPosition = 0
        } else {
            entry.watchCount = 0
            entry.lastPosition = 0
        }
        entry.updatedAt = .now
        fileProfiles[key] = entry
        persistNow()
    }

    func saveBookmarks(_ bookmarks: [ChapterMarker], for url: URL) {
        let key = Self.canonicalKey(for: url)
        var entry = fileProfiles[key] ?? PerFileMediaProfile(urlKey: key)
        entry.bookmarks = bookmarks.sorted { $0.startTime < $1.startTime }
        entry.updatedAt = .now
        fileProfiles[key] = entry
        persistNow()
    }

    func savePerFilePreferences(
        for url: URL,
        speed: Double? = nil,
        audioTrackTitle: String?? = nil,
        subtitleTrackTitle: String?? = nil,
        subtitlesExplicitlyOff: Bool? = nil,
        subtitleDelay: Double? = nil,
        equalizer: AudioEqualizerConfiguration? = nil
    ) {
        let key = Self.canonicalKey(for: url)
        var entry = fileProfiles[key] ?? PerFileMediaProfile(urlKey: key)
        if let speed, speed.isFinite { entry.playbackSpeed = speed }
        if let audioTrackTitle { entry.selectedAudioTrackTitle = audioTrackTitle }
        if let subtitleTrackTitle { entry.selectedSubtitleTrackTitle = subtitleTrackTitle }
        if let subtitlesExplicitlyOff { entry.subtitlesExplicitlyOff = subtitlesExplicitlyOff }
        if let subtitleDelay, subtitleDelay.isFinite { entry.subtitleDelay = subtitleDelay }
        if let equalizer { entry.equalizer = equalizer }
        entry.updatedAt = .now
        fileProfiles[key] = entry
        schedulePersist()
    }

    func saveFolderDefaults(
        for mediaURL: URL,
        speed: Double,
        subtitleDelay: Double,
        equalizer: AudioEqualizerConfiguration
    ) {
        guard let folderKey = Self.folderKey(for: mediaURL) else { return }
        folderProfiles[folderKey] = FolderMediaProfile(
            folderPath: folderKey,
            playbackSpeed: speed.isFinite ? speed : 1.0,
            subtitleDelay: subtitleDelay.isFinite ? subtitleDelay : 0.0,
            equalizer: equalizer,
            updatedAt: .now
        )
        persistNow()
    }

    func clearFolderDefaults(for mediaURL: URL) {
        guard let folderKey = Self.folderKey(for: mediaURL) else { return }
        folderProfiles.removeValue(forKey: folderKey)
        persistNow()
    }

    func saveCustomEQPreset(name: String, config: AudioEqualizerConfiguration) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = customEQPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            customEQPresets[index].preamp = config.preamp
            customEQPresets[index].bands = config.bandGains
        } else {
            customEQPresets.append(
                CustomAudioEQPreset(
                    name: trimmed,
                    preamp: config.preamp,
                    bands: config.bandGains
                )
            )
        }
        persistNow()
    }

    func deleteCustomEQPreset(id: UUID) {
        customEQPresets.removeAll { $0.id == id }
        persistNow()
    }

    func migrateFile(from oldURL: URL, to newURL: URL) {
        let oldKey = Self.canonicalKey(for: oldURL)
        let newKey = Self.canonicalKey(for: newURL)
        guard oldKey != newKey, var profile = fileProfiles.removeValue(forKey: oldKey) else { return }
        profile.urlKey = newKey
        profile.updatedAt = .now
        fileProfiles[newKey] = profile
        persistNow()
    }

    func handleDeletedFile(url: URL) {
        let key = Self.canonicalKey(for: url)
        if fileProfiles.removeValue(forKey: key) != nil {
            schedulePersist()
        }
    }

    private func schedulePersist() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.persistInBackground()
        }
    }

    private func makeEncodedSnapshot() -> Data? {
        let db = MediaProfileDatabase(
            fileProfiles: fileProfiles,
            folderProfiles: folderProfiles,
            customEQPresets: customEQPresets,
            globalEqualizer: globalEqualizer
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(db)
    }

    /// Writes debounced profile updates on a serial utility queue so atomic disk flushes
    /// never stall the main thread during video playback.
    private func persistInBackground() {
        guard let data = makeEncodedSnapshot() else { return }
        let generation = latestWriteGeneration.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let destination = storageURL
        let lock = latestWriteGeneration
        ioQueue.async {
            let current = lock.withLock { $0 }
            guard current == generation else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    /// Synchronous flush reserved for app termination and explicit destructive mutations.
    func persistNow() {
        pendingSaveTask?.cancel()
        guard let data = makeEncodedSnapshot() else { return }
        let generation = latestWriteGeneration.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let destination = storageURL
        let lock = latestWriteGeneration
        ioQueue.sync {
            let current = lock.withLock { $0 }
            guard current == generation else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let db = try? decoder.decode(MediaProfileDatabase.self, from: data) else {
            let stamp = Int(Date.now.timeIntervalSince1970)
            let backupURL = storageURL
                .deletingLastPathComponent()
                .appendingPathComponent("media_profiles.corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: storageURL, to: backupURL)
            return
        }
        self.fileProfiles = db.fileProfiles
        self.folderProfiles = db.folderProfiles
        self.customEQPresets = db.customEQPresets
        self.globalEqualizer = db.globalEqualizer
    }
}

// MARK: - Real-Time 10-Band Peaking Biquad Audio Equalizer Tap for AVPlayer

nonisolated private struct BiquadCoeffs: Sendable {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0

    static func peakingEQ(frequency: Double, sampleRate: Double, gainDB: Double, q: Double = 1.41) -> BiquadCoeffs {
        guard gainDB.isFinite, abs(gainDB) > 0.02, sampleRate > 0, frequency < sampleRate * 0.49 else {
            return BiquadCoeffs()
        }
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 / (2.0 * q)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cosW0
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cosW0
        let a2 = 1.0 - alpha / a

        return BiquadCoeffs(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0)
        )
    }
}

/// Inline fixed-size 10-element container so the real-time audio render thread performs zero heap allocations.
nonisolated private struct Fixed10<Element: Sendable>: Sendable {
    var v0: Element
    var v1: Element
    var v2: Element
    var v3: Element
    var v4: Element
    var v5: Element
    var v6: Element
    var v7: Element
    var v8: Element
    var v9: Element

    init(repeating value: Element) {
        self.v0 = value
        self.v1 = value
        self.v2 = value
        self.v3 = value
        self.v4 = value
        self.v5 = value
        self.v6 = value
        self.v7 = value
        self.v8 = value
        self.v9 = value
    }

    subscript(index: Int) -> Element {
        get {
            switch index {
            case 0: return v0
            case 1: return v1
            case 2: return v2
            case 3: return v3
            case 4: return v4
            case 5: return v5
            case 6: return v6
            case 7: return v7
            case 8: return v8
            default: return v9
            }
        }
        set {
            switch index {
            case 0: v0 = newValue
            case 1: v1 = newValue
            case 2: v2 = newValue
            case 3: v3 = newValue
            case 4: v4 = newValue
            case 5: v5 = newValue
            case 6: v6 = newValue
            case 7: v7 = newValue
            case 8: v8 = newValue
            default: v9 = newValue
            }
        }
    }
}

/// Per-track DSP state owned by each `MTAudioProcessingTap` so multi-track audio files stay isolated and race-free.
nonisolated private final class EQTapContext: @unchecked Sendable {
    private let processor: RealtimeAudioEQProcessor
    private let maxChannels = 8
    private let bandCount = 10
    private var z1: [Float]
    private var z2: [Float]
    private var isSupportedFloat32 = false
    private var isNonInterleaved = true
    private var sampleRate: Double = 48_000

    // Audio-thread local cache (zero allocations per render callback)
    private var cachedVersion: UInt64 = 0
    private var cachedSampleRate: Double = 0
    private var cachedEnabled: Bool = false
    private var cachedPreamp: Float = 1.0
    private var cachedCoeffs = Fixed10<BiquadCoeffs>(repeating: BiquadCoeffs())

    init(processor: RealtimeAudioEQProcessor) {
        self.processor = processor
        self.z1 = Array(repeating: 0, count: 8 * 10)
        self.z2 = Array(repeating: 0, count: 8 * 10)
    }

    func prepare(asbd: AudioStreamBasicDescription) {
        let formatFlags = asbd.mFormatFlags
        let isLinearPCM = asbd.mFormatID == kAudioFormatLinearPCM
        let isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0
        let is32Bit = asbd.mBitsPerChannel == 32
        isSupportedFloat32 = isLinearPCM && isFloat && is32Bit
        isNonInterleaved = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
        cachedVersion = 0
        cachedSampleRate = 0
        resetHistory()
    }

    func resetHistory() {
        for i in z1.indices {
            z1[i] = 0
            z2[i] = 0
        }
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, startOfStream: Bool) {
        guard frameCount > 0, isSupportedFloat32 else { return }
        if startOfStream {
            resetHistory()
        }

        if let snapshot = processor.trySnapshot() {
            if snapshot.version != cachedVersion || abs(sampleRate - cachedSampleRate) > 1.0 {
                cachedVersion = snapshot.version
                cachedSampleRate = sampleRate
                cachedEnabled = snapshot.isEnabled
                cachedPreamp = snapshot.preampLinear
                if snapshot.isEnabled {
                    for idx in 0..<bandCount {
                        cachedCoeffs[idx] = BiquadCoeffs.peakingEQ(
                            frequency: BuiltInAudioEQPreset.frequencies[idx],
                            sampleRate: sampleRate,
                            gainDB: snapshot.bandGainsDB[idx]
                        )
                    }
                }
            }
        }

        guard cachedEnabled else { return }

        let preamp = cachedPreamp
        let coeffs = cachedCoeffs
        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        let bytesPerSample = MemoryLayout<Float>.size

        if isNonInterleaved {
            let activeBuffers = min(abl.count, maxChannels)
            let requiredBytes = frameCount * bytesPerSample
            for ch in 0..<activeBuffers {
                guard let raw = abl[ch].mData, Int(abl[ch].mDataByteSize) >= requiredBytes else { continue }
                let samples = raw.assumingMemoryBound(to: Float.self)
                let baseOffset = ch * bandCount
                for frame in 0..<frameCount {
                    var x = samples[frame] * preamp
                    for band in 0..<bandCount {
                        let c = coeffs[band]
                        let idx = baseOffset + band
                        let y = c.b0 * x + z1[idx]
                        z1[idx] = c.b1 * x - c.a1 * y + z2[idx]
                        z2[idx] = c.b2 * x - c.a2 * y
                        x = y
                    }
                    samples[frame] = min(max(x, -1.0), 1.0)
                }
            }
        } else if let first = abl.first, let raw = first.mData {
            let totalChannels = max(1, Int(first.mNumberChannels))
            let requiredBytes = frameCount * totalChannels * bytesPerSample
            guard Int(first.mDataByteSize) >= requiredBytes else { return }
            let channels = min(totalChannels, maxChannels)
            let samples = raw.assumingMemoryBound(to: Float.self)
            for frame in 0..<frameCount {
                let frameBase = frame * totalChannels
                for ch in 0..<channels {
                    var x = samples[frameBase + ch] * preamp
                    let baseOffset = ch * bandCount
                    for band in 0..<bandCount {
                        let c = coeffs[band]
                        let idx = baseOffset + band
                        let y = c.b0 * x + z1[idx]
                        z1[idx] = c.b1 * x - c.a1 * y + z2[idx]
                        z2[idx] = c.b2 * x - c.a2 * y
                        x = y
                    }
                    samples[frameBase + ch] = min(max(x, -1.0), 1.0)
                }
            }
        }
    }
}

/// Thread-safe real-time 10-band biquad EQ state shared with `MTAudioProcessingTap` without audio-thread allocations.
nonisolated final class RealtimeAudioEQProcessor: @unchecked Sendable {
    fileprivate struct FilterSnapshot: Sendable {
        var isEnabled: Bool = false
        var preampLinear: Float = 1.0
        var bandGainsDB = Fixed10<Double>(repeating: 0.0)
        var version: UInt64 = 1
    }

    private let lock = OSAllocatedUnfairLock(initialState: FilterSnapshot())

    init(configuration: AudioEqualizerConfiguration = AudioEqualizerConfiguration()) {
        update(configuration: configuration)
    }

    func update(configuration: AudioEqualizerConfiguration) {
        lock.withLock { state in
            state.isEnabled = configuration.isEffectivelyActive
            let safePreamp = configuration.preamp.isFinite ? configuration.preamp : 0.0
            state.preampLinear = Float(pow(10.0, safePreamp / 20.0))
            var gains = Fixed10<Double>(repeating: 0.0)
            if configuration.bandGains.count == 10 {
                for idx in 0..<10 {
                    let g = configuration.bandGains[idx]
                    gains[idx] = g.isFinite ? g : 0.0
                }
            }
            state.bandGainsDB = gains
            state.version &+= 1
            if state.version == 0 {
                state.version = 1
            }
        }
    }

    fileprivate func trySnapshot() -> FilterSnapshot? {
        lock.withLockIfAvailable { $0 }
    }

    func buildAudioMix(for tracks: [AVAssetTrack]) -> AVAudioMix? {
        guard !tracks.isEmpty else { return nil }
        var inputParameters: [AVMutableAudioMixInputParameters] = []

        for track in tracks {
            let context = EQTapContext(processor: self)
            let retained = Unmanaged.passRetained(context)
            var callbacks = MTAudioProcessingTapCallbacks(
                version: kMTAudioProcessingTapCallbacksVersion_0,
                clientInfo: UnsafeMutableRawPointer(retained.toOpaque()),
                init: eqTapInit,
                finalize: eqTapFinalize,
                prepare: eqTapPrepare,
                unprepare: eqTapUnprepare,
                process: eqTapProcess
            )

            var tap: MTAudioProcessingTap?
            let status = MTAudioProcessingTapCreate(
                kCFAllocatorDefault,
                &callbacks,
                kMTAudioProcessingTapCreationFlag_PostEffects,
                &tap
            )
            guard status == noErr, let tap else {
                retained.release()
                continue
            }

            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            inputParameters.append(params)
        }

        guard !inputParameters.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputParameters
        return mix
    }
}

nonisolated private let eqTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

nonisolated private let eqTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    let storage = MTAudioProcessingTapGetStorage(tap)
    Unmanaged<EQTapContext>.fromOpaque(storage).release()
}

nonisolated private let eqTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
    let storage = MTAudioProcessingTapGetStorage(tap)
    let context = Unmanaged<EQTapContext>.fromOpaque(storage).takeUnretainedValue()
    context.prepare(asbd: processingFormat.pointee)
}

nonisolated private let eqTapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    let storage = MTAudioProcessingTapGetStorage(tap)
    let context = Unmanaged<EQTapContext>.fromOpaque(storage).takeUnretainedValue()
    context.resetHistory()
}

nonisolated private let eqTapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, flags, bufferListInOut, numberFramesOut, flagsOut in
    var sourceFlags: MTAudioProcessingTapFlags = 0
    var actualFrames: CMItemCount = 0
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        &sourceFlags,
        nil,
        &actualFrames
    )
    guard status == noErr else {
        numberFramesOut.pointee = 0
        return
    }
    numberFramesOut.pointee = actualFrames
    flagsOut.pointee = sourceFlags

    let storage = MTAudioProcessingTapGetStorage(tap)
    let context = Unmanaged<EQTapContext>.fromOpaque(storage).takeUnretainedValue()
    let isStart = (flags & kMTAudioProcessingTapFlag_StartOfStream) != 0 ||
        (sourceFlags & kMTAudioProcessingTapFlag_StartOfStream) != 0
    context.process(bufferList: bufferListInOut, frameCount: Int(actualFrames), startOfStream: isStart)
}
