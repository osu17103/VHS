import Foundation
import SwiftUI
import AVFoundation

// MARK: - Playlist & History Models

struct PlaylistItem: Identifiable, Hashable, Codable {
    let id: UUID
    let url: URL
    var title: String
    var duration: Double?
    var isNetworkStream: Bool
    var dateAdded: Date

    init(
        id: UUID = UUID(),
        url: URL,
        title: String? = nil,
        duration: Double? = nil,
        isNetworkStream: Bool? = nil,
        dateAdded: Date = .now
    ) {
        self.id = id
        self.url = url
        let fallbackTitle: String
        if url.isFileURL {
            fallbackTitle = url.deletingPathExtension().lastPathComponent
        } else {
            let last = url.lastPathComponent
            if !last.isEmpty && last != "/" {
                fallbackTitle = last
            } else if let host = url.host(), !host.isEmpty {
                fallbackTitle = host
            } else {
                fallbackTitle = url.absoluteString
            }
        }
        self.title = title ?? fallbackTitle
        self.duration = duration
        self.isNetworkStream = isNetworkStream ?? (!url.isFileURL)
        self.dateAdded = dateAdded
    }
}

struct RecentMediaEntry: Identifiable, Codable, Hashable {
    var id: String { urlString }
    let urlString: String
    var title: String
    var lastPosition: Double
    var duration: Double
    var lastPlayedAt: Date
    var bookmarkData: Data?

    var url: URL? {
        URL(string: urlString)
    }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(lastPosition / duration, 0), 1)
    }
}

// MARK: - Chapters & Bookmarks

struct ChapterMarker: Identifiable, Hashable, Codable {
    let id: UUID
    var title: String
    var startTime: Double
    var duration: Double
    var isUserBookmark: Bool

    init(
        id: UUID = UUID(),
        title: String,
        startTime: Double,
        duration: Double = 0,
        isUserBookmark: Bool = false
    ) {
        self.id = id
        self.title = title
        self.startTime = startTime
        self.duration = duration
        self.isUserBookmark = isUserBookmark
    }
}

// MARK: - Playback Modes

enum LoopMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case one = "Loop Track"
    case all = "Loop Playlist"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .off:
            return "repeat"
        case .one:
            return "repeat.1"
        case .all:
            return "repeat"
        }
    }

    mutating func cycle() {
        switch self {
        case .off:
            self = .one
        case .one:
            self = .all
        case .all:
            self = .off
        }
    }
}

struct ABLoopState: Equatable {
    var pointA: Double?
    var pointB: Double?

    var isActive: Bool {
        if let a = pointA, let b = pointB {
            return b > a
        }
        return false
    }

    var hasPartialA: Bool {
        pointA != nil && pointB == nil
    }
}

enum TimeDisplayMode: CaseIterable {
    case remaining
    case totalDuration
    case frameNumber

    mutating func cycle() {
        switch self {
        case .remaining:
            self = .totalDuration
        case .totalDuration:
            self = .frameNumber
        case .frameNumber:
            self = .remaining
        }
    }
}

// MARK: - Video Adjustments, Filters & Geometry

enum VideoAspectMode: String, CaseIterable, Identifiable, Sendable {
    case fit = "Fit"
    case fill = "Fill / Crop"
    case stretch = "Stretch"
    case widescreen16x9 = "16:9"
    case standard4x3 = "4:3"
    case ultrawide21x9 = "21:9"
    case square1x1 = "1:1"
    case vertical9x16 = "9:16"

    var id: String { rawValue }

    var targetRatio: CGFloat? {
        switch self {
        case .fit, .fill, .stretch:
            return nil
        case .widescreen16x9:
            return 16.0 / 9.0
        case .standard4x3:
            return 4.0 / 3.0
        case .ultrawide21x9:
            return 21.0 / 9.0
        case .square1x1:
            return 1.0
        case .vertical9x16:
            return 9.0 / 16.0
        }
    }
}

enum VideoFilterPreset: String, CaseIterable, Identifiable, Sendable {
    case none = "Original"
    case cinemaWarm = "Cinema Warm"
    case coolNoir = "Silver Noir"
    case vividHDR = "Vivid Boost"
    case monoContrast = "Classic Mono"
    case nightComfort = "Night Warmth"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .none:
            return "circle.slash"
        case .cinemaWarm:
            return "film"
        case .coolNoir:
            return "moon.stars"
        case .vividHDR:
            return "sparkles"
        case .monoContrast:
            return "circle.lefthalf.filled"
        case .nightComfort:
            return "sunset"
        }
    }
}

nonisolated struct VideoAdjustments: Equatable, Sendable {
    var brightness: Double = 0.0      // -0.5 ... 0.5
    var contrast: Double = 1.0        // 0.25 ... 2.0
    var saturation: Double = 1.0      // 0.0 ... 2.0
    var gamma: Double = 1.0           // 0.4 ... 2.2
    var exposureEV: Double = 0.0      // -2.0 ... 2.0
    var hueDegrees: Double = 0.0      // -180 ... 180
    var sharpness: Double = 0.0       // 0.0 ... 2.0
    var preset: VideoFilterPreset = .none

    var rotationDegrees: Int = 0      // 0, 90, 180, 270
    var flipHorizontal: Bool = false
    var flipVertical: Bool = false
    var aspectMode: VideoAspectMode = .fit
    var zoomScale: CGFloat = 1.0      // 0.5 ... 4.0
    var panOffset: CGSize = .zero

    var hasColorFilterChanges: Bool {
        abs(brightness) > 0.001 ||
        abs(contrast - 1.0) > 0.001 ||
        abs(saturation - 1.0) > 0.001 ||
        abs(gamma - 1.0) > 0.001 ||
        abs(exposureEV) > 0.001 ||
        abs(hueDegrees) > 0.1 ||
        sharpness > 0.001 ||
        preset != .none
    }

    var hasGeometryChanges: Bool {
        rotationDegrees != 0 ||
        flipHorizontal ||
        flipVertical ||
        aspectMode != .fit ||
        abs(zoomScale - 1.0) > 0.001 ||
        panOffset != .zero
    }

    mutating func resetColorFilters() {
        brightness = 0.0
        contrast = 1.0
        saturation = 1.0
        gamma = 1.0
        exposureEV = 0.0
        hueDegrees = 0.0
        sharpness = 0.0
        preset = .none
    }

    mutating func resetGeometry() {
        rotationDegrees = 0
        flipHorizontal = false
        flipVertical = false
        aspectMode = .fit
        zoomScale = 1.0
        panOffset = .zero
    }
}

// MARK: - Audio & Subtitle Options

enum PitchCorrectionMode: String, CaseIterable, Identifiable {
    case spectral = "Studio Pitch (Spectral)"
    case timeDomain = "Natural Speech (Time Domain)"
    case varispeed = "Analog Tape / Vinyl (Pitch Shifts)"

    var id: String { rawValue }

    var avAlgorithm: AVAudioTimePitchAlgorithm {
        switch self {
        case .spectral:
            return .spectral
        case .timeDomain:
            return .timeDomain
        case .varispeed:
            return .varispeed
        }
    }
}

enum SubtitleColorOption: String, CaseIterable, Identifiable {
    case white = "White"
    case cinemaYellow = "Cinema Yellow"
    case cyan = "Cyan"
    case softGreen = "Mint"

    var id: String { rawValue }

    var swiftUIColor: Color {
        switch self {
        case .white:
            return .white
        case .cinemaYellow:
            return Color(red: 1.0, green: 0.92, blue: 0.25)
        case .cyan:
            return Color(red: 0.45, green: 0.95, blue: 1.0)
        case .softGreen:
            return Color(red: 0.55, green: 1.0, blue: 0.72)
        }
    }
}

struct SubtitleAppearance: Equatable {
    var fontSize: CGFloat = 24
    var colorOption: SubtitleColorOption = .white
    var backgroundOpacity: Double = 0.55
    var bottomOffset: CGFloat = 88
    var boldText: Bool = true
}

struct SelectableTrackOption: Identifiable, Hashable {
    let id: Int
    let title: String
    let languageCode: String?
}

// MARK: - QuickTime Technical Media Inspector Info

struct MediaTechnicalInfo: Equatable {
    var fileName: String = "—"
    var formatContainer: String = "—"
    var fileSizeDescription: String = "—"
    var durationDescription: String = "—"
    var resolutionDescription: String = "—"
    var naturalSize: CGSize = .zero
    var videoCodec: String = "—"
    var nominalFPS: Double = 0
    var videoBitrateDescription: String = "—"
    var colorProfileDescription: String = "—"
    var isHDR: Bool = false
    var audioCodec: String = "—"
    var audioChannelsDescription: String = "—"
    var audioSampleRateDescription: String = "—"
}

// MARK: - QuickTime Export Presets

enum ExportQualityOption: String, CaseIterable, Identifiable {
    case losslessMP4Remux = "Lossless MP4 Remux (No Re-encode)"
    case losslessPassthrough = "Lossless MOV Passthrough"
    case animatedGIF = "Animated GIF Clip (.gif)"
    case uhd4KHEVC = "4K UHD (HEVC)"
    case hd1080p = "1080p Full HD"
    case hd720p = "720p HD"
    case sd480p = "480p SD"
    case audioOnlyM4A = "Audio Only (.m4a)"

    var id: String { rawValue }

    var avPresetName: String {
        switch self {
        case .losslessMP4Remux, .losslessPassthrough:
            return AVAssetExportPresetPassthrough
        case .animatedGIF:
            return AVAssetExportPresetMediumQuality
        case .uhd4KHEVC:
            return AVAssetExportPresetHEVC3840x2160
        case .hd1080p:
            return AVAssetExportPreset1920x1080
        case .hd720p:
            return AVAssetExportPreset1280x720
        case .sd480p:
            return AVAssetExportPreset640x480
        case .audioOnlyM4A:
            return AVAssetExportPresetAppleM4A
        }
    }

    var preferredFileType: AVFileType {
        switch self {
        case .audioOnlyM4A:
            return .m4a
        case .losslessPassthrough, .uhd4KHEVC:
            return .mov
        case .losslessMP4Remux, .animatedGIF, .hd1080p, .hd720p, .sd480p:
            return .mp4
        }
    }

    var fileExtension: String {
        switch self {
        case .losslessMP4Remux, .hd1080p, .hd720p, .sd480p:
            return "mp4"
        case .animatedGIF:
            return "gif"
        case .audioOnlyM4A:
            return "m4a"
        case .losslessPassthrough, .uhd4KHEVC:
            return "mov"
        }
    }

    var worksWithVLCOnlyContainers: Bool {
        switch self {
        case .losslessMP4Remux, .animatedGIF:
            return true
        default:
            return false
        }
    }
}

// MARK: - Sidebar & HUD

enum SidebarSection: String, CaseIterable, Identifiable {
    case library = "Library"
    case playlist = "Playlist"
    case chapters = "Chapters"
    case video = "Video"
    case audioSubtitles = "Audio & Sub"
    case inspector = "Inspector"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .library:
            return "folder.badge.gearshape"
        case .playlist:
            return "music.note.list"
        case .chapters:
            return "list.bullet.rectangle"
        case .video:
            return "slider.horizontal.3"
        case .audioSubtitles:
            return "captions.bubble"
        case .inspector:
            return "info.circle"
        }
    }
}

struct OSDMessage: Identifiable, Equatable {
    let id = UUID()
    let icon: String
    let title: String
    let detail: String?
    let level: Double? // Optional 0.0 ... 1.0 bar (e.g., volume)
}

// MARK: - Time Formatting Helper

enum TimeFormatter {
    private static let maxFormattableSeconds = Double(Int.max / 2)

    static func string(from seconds: Double, includeMilliseconds: Bool = false) -> String {
        guard seconds.isFinite else { return "00:00" }
        let isNegative = seconds < 0
        let absSeconds = min(abs(seconds), maxFormattableSeconds)
        let totalSecs = Int(absSeconds)
        let hours = totalSecs / 3600
        let mins = (totalSecs % 3600) / 60
        let secs = totalSecs % 60
        let millis = min(max(Int((absSeconds - Double(totalSecs)) * 100), 0), 99)

        let prefix = isNegative ? "-" : ""
        if includeMilliseconds {
            if hours > 0 {
                return String(format: "%@%d:%02d:%02d.%02d", prefix, hours, mins, secs, millis)
            } else {
                return String(format: "%@%02d:%02d.%02d", prefix, mins, secs, millis)
            }
        } else {
            if hours > 0 {
                return String(format: "%@%d:%02d:%02d", prefix, hours, mins, secs)
            } else {
                return String(format: "%@%02d:%02d", prefix, mins, secs)
            }
        }
    }

    static func parseTimecode(_ input: String) -> Double? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !trimmed.contains(":") {
            guard let plainSeconds = Double(trimmed),
                  plainSeconds.isFinite,
                  plainSeconds >= 0 else {
                return nil
            }
            return plainSeconds
        }

        let rawParts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard rawParts.count == 2 || rawParts.count == 3 else { return nil }
        var values: [Double] = []
        values.reserveCapacity(rawParts.count)
        for part in rawParts {
            let token = part.trimmingCharacters(in: .whitespaces)
            guard !token.isEmpty,
                  let val = Double(token),
                  val.isFinite,
                  val >= 0 else {
                return nil
            }
            values.append(val)
        }

        switch values.count {
        case 2:
            guard values[1] < 60 else { return nil }
            let total = values[0] * 60 + values[1]
            return total.isFinite ? total : nil
        case 3:
            guard values[1] < 60, values[2] < 60 else { return nil }
            let total = values[0] * 3600 + values[1] * 60 + values[2]
            return total.isFinite ? total : nil
        default:
            return nil
        }
    }
}
