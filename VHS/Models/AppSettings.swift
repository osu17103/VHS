import Foundation
import Observation
import SwiftUI

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case dark = "Dark"
    case light = "Light"
    case system = "System"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            return nil
        }
    }
}

enum AppAccentTheme: String, CaseIterable, Identifiable {
    case system = "System Default"
    case vhsSunset = "VHS Sunset Orange"
    case neonCyan = "Neon Cyan"
    case synthPurple = "Synthwave Purple"
    case retroAmber = "Retro Amber"
    case crimson = "Cinema Red"
    case mintGreen = "Mint Green"

    var id: String { rawValue }

    var color: Color? {
        switch self {
        case .system:
            return nil
        case .vhsSunset:
            return Color(red: 1.0, green: 0.45, blue: 0.20)
        case .neonCyan:
            return Color(red: 0.15, green: 0.85, blue: 0.98)
        case .synthPurple:
            return Color(red: 0.72, green: 0.40, blue: 1.0)
        case .retroAmber:
            return Color(red: 1.0, green: 0.76, blue: 0.18)
        case .crimson:
            return Color(red: 0.96, green: 0.26, blue: 0.36)
        case .mintGreen:
            return Color(red: 0.25, green: 0.90, blue: 0.62)
        }
    }

    var swatchColor: Color {
        color ?? .accentColor
    }
}

enum DoubleClickVideoAction: String, CaseIterable, Identifiable {
    case fullScreen = "Toggle Full Screen"
    case playPause = "Play / Pause"
    case none = "Do Nothing"

    var id: String { rawValue }
}

/// Every optional button or cluster on the bottom playback control bar (`ControlsView`).
/// Play / Pause and the timeline SeekBar always stay visible so basic playback is always accessible.
enum PlaybackControlButton: String, CaseIterable, Identifiable, Codable, Sendable {
    case previousNext
    case rewindFastForward
    case skipInterval
    case volume
    case speed
    case abLoop
    case loopMode
    case shuffle
    case finderTags
    case screenshot
    case subtitles
    case aiSubtitles
    case trash
    case savedPlaylists
    case moreMenu
    case sidebar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .previousNext:
            return "Previous & Next Video"
        case .rewindFastForward:
            return "Rewind & Fast-Forward"
        case .skipInterval:
            return "Jump Back & Forward"
        case .volume:
            return "Volume & Mute Slider"
        case .speed:
            return "Playback Speed"
        case .abLoop:
            return "A–B Section Loop"
        case .loopMode:
            return "Repeat / Loop Mode"
        case .shuffle:
            return "Shuffle Playlist"
        case .finderTags:
            return "Quick Finder Tags"
        case .screenshot:
            return "Save Frame Screenshot"
        case .subtitles:
            return "Subtitles Toggle"
        case .aiSubtitles:
            return "AI Auto-Subtitles"
        case .trash:
            return "Move Video to Trash"
        case .savedPlaylists:
            return "Saved Playlists Menu"
        case .moreMenu:
            return "More Actions Menu (⋯)"
        case .sidebar:
            return "Sidebar Toggle"
        }
    }

    var subtitle: String {
        switch self {
        case .previousNext:
            return "Skip to previous or next item in the active playlist"
        case .rewindFastForward:
            return "Dedicated rewind & fast-forward buttons (default 5s, custom seconds)"
        case .skipInterval:
            return "Secondary jump back/forward buttons matching J / L keys"
        case .volume:
            return "Mute button and inline volume slider"
        case .speed:
            return "Current playback speed badge and speed picker"
        case .abLoop:
            return "Loop between custom A and B timestamps"
        case .loopMode:
            return "Cycle Off, Repeat One, or Repeat All"
        case .shuffle:
            return "Randomize playlist playback order"
        case .finderTags:
            return "Assign macOS color & custom Finder tags in-player"
        case .screenshot:
            return "Capture the current video frame to disk"
        case .subtitles:
            return "Cycle embedded or external subtitle tracks"
        case .aiSubtitles:
            return "Generate or load on-device AI subtitles"
        case .trash:
            return "Move the current video file to Trash and play next"
        case .savedPlaylists:
            return "1-click access to saved playlists"
        case .moreMenu:
            return "Rename, remux, chapters, PiP, window sizing, and tools"
        case .sidebar:
            return "Open or close playlist, library, chapters, and filters"
        }
    }

    var iconName: String {
        switch self {
        case .previousNext:
            return "backward.end.fill"
        case .rewindFastForward:
            return "backward.fill"
        case .skipInterval:
            return "gobackward.10"
        case .volume:
            return "speaker.wave.2.fill"
        case .speed:
            return "gauge.with.dots.needle.67percent"
        case .abLoop:
            return "repeat.circle"
        case .loopMode:
            return "repeat"
        case .shuffle:
            return "shuffle"
        case .finderTags:
            return "tag"
        case .screenshot:
            return "camera"
        case .subtitles:
            return "captions.bubble"
        case .aiSubtitles:
            return "sparkles"
        case .trash:
            return "trash"
        case .savedPlaylists:
            return "play.square.stack"
        case .moreMenu:
            return "ellipsis.circle"
        case .sidebar:
            return "sidebar.right"
        }
    }

    static let minimalPreset: Set<PlaybackControlButton> = [
        .rewindFastForward,
        .volume,
        .moreMenu,
        .sidebar
    ]
}

struct AISubtitleLanguageOption: Identifiable, Hashable {
    let id: String
    let title: String

    static let presets: [AISubtitleLanguageOption] = [
        AISubtitleLanguageOption(id: "auto", title: "Automatic (System Language)"),
        AISubtitleLanguageOption(id: "en-US", title: "English (US)"),
        AISubtitleLanguageOption(id: "en-GB", title: "English (UK)"),
        AISubtitleLanguageOption(id: "es-ES", title: "Spanish"),
        AISubtitleLanguageOption(id: "fr-FR", title: "French"),
        AISubtitleLanguageOption(id: "de-DE", title: "German"),
        AISubtitleLanguageOption(id: "it-IT", title: "Italian"),
        AISubtitleLanguageOption(id: "pt-BR", title: "Portuguese (Brazil)"),
        AISubtitleLanguageOption(id: "ja-JP", title: "Japanese"),
        AISubtitleLanguageOption(id: "ko-KR", title: "Korean"),
        AISubtitleLanguageOption(id: "zh-Hans", title: "Chinese (Simplified)")
    ]
}

/// Persistent user preferences for appearance, playback, skip distances, customizable control bar buttons,
/// trash behavior, subtitles, and AI features.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let defaults = UserDefaults.standard

    // MARK: - General & Appearance

    var appearanceMode: AppAppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }

    var accentTheme: AppAccentTheme {
        didSet { defaults.set(accentTheme.rawValue, forKey: Keys.accentTheme) }
    }

    var showOSD: Bool {
        didSet { defaults.set(showOSD, forKey: Keys.showOSD) }
    }

    /// Delay in seconds before hiding playback controls while playing (`0` disables auto-hide).
    var controlsAutoHideSeconds: Double {
        didSet { defaults.set(controlsAutoHideSeconds, forKey: Keys.controlsAutoHideSeconds) }
    }

    var doubleClickAction: DoubleClickVideoAction {
        didSet { defaults.set(doubleClickAction.rawValue, forKey: Keys.doubleClickAction) }
    }

    var confirmBeforeTrash: Bool {
        didSet { defaults.set(confirmBeforeTrash, forKey: Keys.confirmBeforeTrash) }
    }

    // MARK: - Playback & Custom Skip Distances

    var autoPlayOnOpen: Bool {
        didSet { defaults.set(autoPlayOnOpen, forKey: Keys.autoPlayOnOpen) }
    }

    var resumePlaybackPosition: Bool {
        didSet { defaults.set(resumePlaybackPosition, forKey: Keys.resumePlaybackPosition) }
    }

    var rememberPerFilePlaybackSettings: Bool {
        didSet { defaults.set(rememberPerFilePlaybackSettings, forKey: Keys.rememberPerFilePlaybackSettings) }
    }

    var showTimelineHoverThumbnails: Bool {
        didSet { defaults.set(showTimelineHoverThumbnails, forKey: Keys.showTimelineHoverThumbnails) }
    }

    var customFFmpegPath: String {
        didSet { defaults.set(customFFmpegPath, forKey: Keys.customFFmpegPath) }
    }

    /// Custom seconds for the dedicated Rewind & Fast-Forward buttons (defaults to 5 seconds).
    var rewindFastForwardSeconds: Double {
        didSet {
            let clamped = Self.clampSkipSeconds(rewindFastForwardSeconds)
            if !rewindFastForwardSeconds.isFinite || abs(clamped - rewindFastForwardSeconds) > 0.0001 {
                rewindFastForwardSeconds = clamped
            } else {
                defaults.set(clamped, forKey: Keys.rewindFastForwardSeconds)
            }
        }
    }

    /// Custom skip distance in seconds for the Left / Right arrow keys (`←` / `→`).
    var arrowKeySkipSeconds: Double {
        didSet {
            let clamped = Self.clampSkipSeconds(arrowKeySkipSeconds)
            if !arrowKeySkipSeconds.isFinite || abs(clamped - arrowKeySkipSeconds) > 0.0001 {
                arrowKeySkipSeconds = clamped
            } else {
                defaults.set(clamped, forKey: Keys.arrowKeySkipSeconds)
            }
        }
    }

    /// Custom skip distance in seconds per mouse scroll wheel notch / trackpad step.
    var scrollWheelSkipSeconds: Double {
        didSet {
            let clamped = Self.clampSkipSeconds(scrollWheelSkipSeconds)
            if !scrollWheelSkipSeconds.isFinite || abs(clamped - scrollWheelSkipSeconds) > 0.0001 {
                scrollWheelSkipSeconds = clamped
            } else {
                defaults.set(clamped, forKey: Keys.scrollWheelSkipSeconds)
            }
        }
    }

    var scrollWheelSeekEnabled: Bool {
        didSet { defaults.set(scrollWheelSeekEnabled, forKey: Keys.scrollWheelSeekEnabled) }
    }

    var invertScrollWheelSeek: Bool {
        didSet { defaults.set(invertScrollWheelSeek, forKey: Keys.invertScrollWheelSeek) }
    }

    /// Secondary Jump Back / Jump Forward interval (also used for `J` / `L` keys and Now Playing remote commands).
    var skipInterval: Int {
        didSet {
            let clamped = min(max(skipInterval, 1), 3600)
            if clamped != skipInterval {
                skipInterval = clamped
            } else {
                defaults.set(skipInterval, forKey: Keys.skipInterval)
            }
        }
    }

    /// Which buttons are visible on the bottom playback control bar.
    var visiblePlaybackControls: Set<PlaybackControlButton> {
        didSet {
            let rawList = PlaybackControlButton.allCases
                .filter { visiblePlaybackControls.contains($0) }
                .map(\.rawValue)
            defaults.set(rawList, forKey: Keys.visiblePlaybackControls)
        }
    }

    var defaultSpeed: Double {
        didSet {
            let clamped = defaultSpeed.isFinite ? min(max(defaultSpeed, 0.25), 4.0) : 1.0
            if !defaultSpeed.isFinite || abs(clamped - defaultSpeed) > 0.0001 {
                defaultSpeed = clamped
            } else {
                defaults.set(clamped, forKey: Keys.defaultSpeed)
            }
        }
    }

    var defaultPitchMode: PitchCorrectionMode {
        didSet { defaults.set(defaultPitchMode.rawValue, forKey: Keys.defaultPitchMode) }
    }

    var defaultLoopMode: LoopMode {
        didSet { defaults.set(defaultLoopMode.rawValue, forKey: Keys.defaultLoopMode) }
    }

    // MARK: - Subtitles & AI

    var subtitleFontSize: Double {
        didSet { defaults.set(subtitleFontSize, forKey: Keys.subtitleFontSize) }
    }

    var subtitleColorOption: SubtitleColorOption {
        didSet { defaults.set(subtitleColorOption.rawValue, forKey: Keys.subtitleColorOption) }
    }

    var subtitleBackgroundOpacity: Double {
        didSet { defaults.set(subtitleBackgroundOpacity, forKey: Keys.subtitleBackgroundOpacity) }
    }

    var subtitleBottomOffset: Double {
        didSet { defaults.set(subtitleBottomOffset, forKey: Keys.subtitleBottomOffset) }
    }

    var subtitleBoldText: Bool {
        didSet { defaults.set(subtitleBoldText, forKey: Keys.subtitleBoldText) }
    }

    var aiSubtitleLanguage: String {
        didSet { defaults.set(aiSubtitleLanguage, forKey: Keys.aiSubtitleLanguage) }
    }

    var aiEnhanceWithFoundationModels: Bool {
        didSet { defaults.set(aiEnhanceWithFoundationModels, forKey: Keys.aiEnhanceWithFoundationModels) }
    }

    var autoLoadSavedAISubtitles: Bool {
        didSet { defaults.set(autoLoadSavedAISubtitles, forKey: Keys.autoLoadSavedAISubtitles) }
    }

    var autoGenerateAISubtitlesOnOpen: Bool {
        didSet { defaults.set(autoGenerateAISubtitlesOnOpen, forKey: Keys.autoGenerateAISubtitlesOnOpen) }
    }

    var saveSidecarSRTWhenPossible: Bool {
        didSet { defaults.set(saveSidecarSRTWhenPossible, forKey: Keys.saveSidecarSRTWhenPossible) }
    }

    var resolvedLocale: Locale {
        if aiSubtitleLanguage == "auto" || aiSubtitleLanguage.isEmpty {
            return .current
        }
        return Locale(identifier: aiSubtitleLanguage)
    }

    var currentSubtitleAppearance: SubtitleAppearance {
        SubtitleAppearance(
            fontSize: CGFloat(subtitleFontSize),
            colorOption: subtitleColorOption,
            backgroundOpacity: subtitleBackgroundOpacity,
            bottomOffset: CGFloat(subtitleBottomOffset),
            boldText: subtitleBoldText
        )
    }

    var skipBackwardIconName: String {
        switch skipInterval {
        case 5, 10, 15, 30, 45, 60, 75, 90:
            return "gobackward.\(skipInterval)"
        default:
            return "gobackward"
        }
    }

    var skipForwardIconName: String {
        switch skipInterval {
        case 5, 10, 15, 30, 45, 60, 75, 90:
            return "goforward.\(skipInterval)"
        default:
            return "goforward"
        }
    }

    var formattedRewindFastForwardBadge: String {
        Self.formatSeconds(rewindFastForwardSeconds)
    }

    static func clampSkipSeconds(_ value: Double) -> Double {
        guard value.isFinite else { return 5.0 }
        return min(max(value, 0.25), 3600.0)
    }

    /// Formats a skip duration cleanly (e.g. `5s` for `5.0`, `2.5s` for `2.5`, `0.25s` for `0.25`).
    static func formatSeconds(_ value: Double) -> String {
        let absVal = abs(value)
        if abs(absVal.rounded() - absVal) < 0.005 {
            return "\(Int(absVal.rounded()))s"
        }
        let oneDecimal = (absVal * 10).rounded() / 10
        if abs(oneDecimal - absVal) < 0.005 {
            return String(format: "%.1fs", oneDecimal)
        }
        return String(format: "%.2fs", absVal)
    }

    // MARK: - Playback Control Visibility Helpers

    func isControlVisible(_ button: PlaybackControlButton) -> Bool {
        visiblePlaybackControls.contains(button)
    }

    func setControl(_ button: PlaybackControlButton, visible: Bool) {
        if visible {
            visiblePlaybackControls.insert(button)
        } else {
            visiblePlaybackControls.remove(button)
        }
    }

    func showAllPlaybackControls() {
        visiblePlaybackControls = Set(PlaybackControlButton.allCases)
    }

    func applyMinimalPlaybackControls() {
        visiblePlaybackControls = PlaybackControlButton.minimalPreset
    }

    // MARK: - Init

    init() {
        let d = UserDefaults.standard
        self.appearanceMode = d.string(forKey: Keys.appearanceMode).flatMap(AppAppearanceMode.init(rawValue:)) ?? .dark
        self.accentTheme = d.string(forKey: Keys.accentTheme).flatMap(AppAccentTheme.init(rawValue:)) ?? .system
        self.showOSD = d.object(forKey: Keys.showOSD) as? Bool ?? true
        self.controlsAutoHideSeconds = d.object(forKey: Keys.controlsAutoHideSeconds) as? Double ?? 3.0
        self.doubleClickAction = d.string(forKey: Keys.doubleClickAction).flatMap(DoubleClickVideoAction.init(rawValue:)) ?? .fullScreen
        self.confirmBeforeTrash = d.object(forKey: Keys.confirmBeforeTrash) as? Bool ?? true

        self.autoPlayOnOpen = d.object(forKey: Keys.autoPlayOnOpen) as? Bool ?? true
        self.resumePlaybackPosition = d.object(forKey: Keys.resumePlaybackPosition) as? Bool ?? true
        self.rememberPerFilePlaybackSettings = d.object(forKey: Keys.rememberPerFilePlaybackSettings) as? Bool ?? true
        self.showTimelineHoverThumbnails = d.object(forKey: Keys.showTimelineHoverThumbnails) as? Bool ?? true
        self.customFFmpegPath = d.string(forKey: Keys.customFFmpegPath) ?? ""

        let storedRewindFF = d.object(forKey: Keys.rewindFastForwardSeconds) as? Double ?? 5.0
        self.rewindFastForwardSeconds = Self.clampSkipSeconds(storedRewindFF)

        let storedArrowSkip = d.object(forKey: Keys.arrowKeySkipSeconds) as? Double ?? 5.0
        self.arrowKeySkipSeconds = Self.clampSkipSeconds(storedArrowSkip)

        let storedScrollSkip = d.object(forKey: Keys.scrollWheelSkipSeconds) as? Double ?? 5.0
        self.scrollWheelSkipSeconds = Self.clampSkipSeconds(storedScrollSkip)

        self.scrollWheelSeekEnabled = d.object(forKey: Keys.scrollWheelSeekEnabled) as? Bool ?? true
        self.invertScrollWheelSeek = d.object(forKey: Keys.invertScrollWheelSeek) as? Bool ?? false

        let storedSkip = d.object(forKey: Keys.skipInterval) as? Int ?? 10
        self.skipInterval = min(max(storedSkip, 1), 3600)

        if let storedButtons = d.stringArray(forKey: Keys.visiblePlaybackControls) {
            self.visiblePlaybackControls = Set(storedButtons.compactMap(PlaybackControlButton.init(rawValue:)))
        } else {
            self.visiblePlaybackControls = Set(PlaybackControlButton.allCases)
        }

        let storedSpeed = d.object(forKey: Keys.defaultSpeed) as? Double ?? 1.0
        self.defaultSpeed = storedSpeed.isFinite ? min(max(storedSpeed, 0.25), 4.0) : 1.0
        self.defaultPitchMode = d.string(forKey: Keys.defaultPitchMode).flatMap(PitchCorrectionMode.init(rawValue:)) ?? .spectral
        self.defaultLoopMode = d.string(forKey: Keys.defaultLoopMode).flatMap(LoopMode.init(rawValue:)) ?? .off

        self.subtitleFontSize = d.object(forKey: Keys.subtitleFontSize) as? Double ?? 24.0
        self.subtitleColorOption = d.string(forKey: Keys.subtitleColorOption).flatMap(SubtitleColorOption.init(rawValue:)) ?? .white
        self.subtitleBackgroundOpacity = d.object(forKey: Keys.subtitleBackgroundOpacity) as? Double ?? 0.55
        self.subtitleBottomOffset = d.object(forKey: Keys.subtitleBottomOffset) as? Double ?? 88.0
        self.subtitleBoldText = d.object(forKey: Keys.subtitleBoldText) as? Bool ?? true

        self.aiSubtitleLanguage = d.string(forKey: Keys.aiSubtitleLanguage) ?? "auto"
        self.aiEnhanceWithFoundationModels = d.object(forKey: Keys.aiEnhanceWithFoundationModels) as? Bool ?? true
        self.autoLoadSavedAISubtitles = d.object(forKey: Keys.autoLoadSavedAISubtitles) as? Bool ?? true
        self.autoGenerateAISubtitlesOnOpen = d.object(forKey: Keys.autoGenerateAISubtitlesOnOpen) as? Bool ?? false
        self.saveSidecarSRTWhenPossible = d.object(forKey: Keys.saveSidecarSRTWhenPossible) as? Bool ?? true
    }

    func updateSubtitleAppearance(_ appearance: SubtitleAppearance) {
        if abs(subtitleFontSize - Double(appearance.fontSize)) > 0.01 {
            subtitleFontSize = Double(appearance.fontSize)
        }
        if subtitleColorOption != appearance.colorOption {
            subtitleColorOption = appearance.colorOption
        }
        if abs(subtitleBackgroundOpacity - appearance.backgroundOpacity) > 0.001 {
            subtitleBackgroundOpacity = appearance.backgroundOpacity
        }
        if abs(subtitleBottomOffset - Double(appearance.bottomOffset)) > 0.01 {
            subtitleBottomOffset = Double(appearance.bottomOffset)
        }
        if subtitleBoldText != appearance.boldText {
            subtitleBoldText = appearance.boldText
        }
    }

    func resetToDefaults() {
        appearanceMode = .dark
        accentTheme = .system
        showOSD = true
        controlsAutoHideSeconds = 3.0
        doubleClickAction = .fullScreen
        confirmBeforeTrash = true

        autoPlayOnOpen = true
        resumePlaybackPosition = true
        rememberPerFilePlaybackSettings = true
        showTimelineHoverThumbnails = true
        customFFmpegPath = ""
        rewindFastForwardSeconds = 5.0
        arrowKeySkipSeconds = 5.0
        scrollWheelSkipSeconds = 5.0
        scrollWheelSeekEnabled = true
        invertScrollWheelSeek = false
        skipInterval = 10
        visiblePlaybackControls = Set(PlaybackControlButton.allCases)
        defaultSpeed = 1.0
        defaultPitchMode = .spectral
        defaultLoopMode = .off

        subtitleFontSize = 24.0
        subtitleColorOption = .white
        subtitleBackgroundOpacity = 0.55
        subtitleBottomOffset = 88.0
        subtitleBoldText = true

        aiSubtitleLanguage = "auto"
        aiEnhanceWithFoundationModels = true
        autoLoadSavedAISubtitles = true
        autoGenerateAISubtitlesOnOpen = false
        saveSidecarSRTWhenPossible = true
    }

    private enum Keys {
        static let appearanceMode = "settings.appearanceMode"
        static let accentTheme = "settings.accentTheme"
        static let showOSD = "settings.showOSD"
        static let controlsAutoHideSeconds = "settings.controlsAutoHideSeconds"
        static let doubleClickAction = "settings.doubleClickAction"
        static let confirmBeforeTrash = "settings.confirmBeforeTrash"
        static let autoPlayOnOpen = "settings.autoPlayOnOpen"
        static let resumePlaybackPosition = "settings.resumePlaybackPosition"
        static let rememberPerFilePlaybackSettings = "settings.rememberPerFilePlaybackSettings"
        static let showTimelineHoverThumbnails = "settings.showTimelineHoverThumbnails"
        static let customFFmpegPath = "settings.customFFmpegPath"
        static let rewindFastForwardSeconds = "settings.rewindFastForwardSeconds"
        static let arrowKeySkipSeconds = "settings.arrowKeySkipSeconds"
        static let scrollWheelSkipSeconds = "settings.scrollWheelSkipSeconds"
        static let scrollWheelSeekEnabled = "settings.scrollWheelSeekEnabled"
        static let invertScrollWheelSeek = "settings.invertScrollWheelSeek"
        static let skipInterval = "settings.skipInterval"
        static let visiblePlaybackControls = "settings.visiblePlaybackControls"
        static let defaultSpeed = "settings.defaultSpeed"
        static let defaultPitchMode = "settings.defaultPitchMode"
        static let defaultLoopMode = "settings.defaultLoopMode"
        static let subtitleFontSize = "settings.subtitleFontSize"
        static let subtitleColorOption = "settings.subtitleColorOption"
        static let subtitleBackgroundOpacity = "settings.subtitleBackgroundOpacity"
        static let subtitleBottomOffset = "settings.subtitleBottomOffset"
        static let subtitleBoldText = "settings.subtitleBoldText"
        static let aiSubtitleLanguage = "settings.aiSubtitleLanguage"
        static let aiEnhanceWithFoundationModels = "settings.aiEnhanceWithFoundationModels"
        static let autoLoadSavedAISubtitles = "settings.autoLoadSavedAISubtitles"
        static let autoGenerateAISubtitlesOnOpen = "settings.autoGenerateAISubtitlesOnOpen"
        static let saveSidecarSRTWhenPossible = "settings.saveSidecarSRTWhenPossible"
    }
}
