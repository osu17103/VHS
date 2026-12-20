import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsTab()
            }
            Tab("Playback & Seeking", systemImage: "play.circle") {
                PlaybackSettingsTab()
            }
            Tab("Controls Bar", systemImage: "slider.horizontal.below.rectangle") {
                ControlsBarSettingsTab()
            }
            Tab("Subtitles & AI", systemImage: "sparkles") {
                SubtitlesAISettingsTab()
            }
        }
        .frame(width: 610, height: 580)
        .preferredColorScheme(settings.appearanceMode.colorScheme)
        .tint(settings.accentTheme.color)
    }
}

// MARK: - Reusable Custom Seconds Input Row

private struct CustomSecondsInputRow: View {
    let title: String
    let subtitle: String?
    @Binding var seconds: Double
    let presets: [Double]

    @State private var textDraft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    TextField("Sec", text: $textDraft)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .font(.callout.monospacedDigit())
                        .frame(width: 68)
                        .focused($isFocused)
                        .onSubmit {
                            commitDraft()
                        }
                        .onChange(of: isFocused) { _, focused in
                            if !focused {
                                commitDraft()
                            }
                        }

                    Text("sec")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Stepper {
                        EmptyView()
                    } onIncrement: {
                        let next: Double
                        if seconds < 1.0 {
                            next = (floor(seconds * 4.0) + 1.0) / 4.0
                        } else if seconds < 2.0 {
                            next = (floor(seconds * 2.0) + 1.0) / 2.0
                        } else {
                            next = floor(seconds) + 1.0
                        }
                        seconds = AppSettings.clampSkipSeconds(next)
                        syncDraftFromValue()
                    } onDecrement: {
                        let next: Double
                        if seconds <= 1.0 {
                            next = (ceil(seconds * 4.0) - 1.0) / 4.0
                        } else if seconds <= 2.0 {
                            next = (ceil(seconds * 2.0) - 1.0) / 2.0
                        } else {
                            next = ceil(seconds) - 1.0
                        }
                        seconds = AppSettings.clampSkipSeconds(next)
                        syncDraftFromValue()
                    }
                    .labelsHidden()
                }
            }

            HStack(spacing: 5) {
                Text("Quick:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                ForEach(presets, id: \.self) { preset in
                    let isSelected = abs(seconds - preset) < 0.01
                    Button(AppSettings.formatSeconds(preset)) {
                        seconds = preset
                        syncDraftFromValue()
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? Color.accentColor : nil)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.vertical, 2)
        .onAppear {
            syncDraftFromValue()
        }
        .onDisappear {
            commitDraft()
        }
        .onChange(of: seconds) { _, _ in
            if !isFocused {
                syncDraftFromValue()
            }
        }
    }

    private func syncDraftFromValue() {
        let formatted = AppSettings.formatSeconds(seconds)
        textDraft = formatted.hasSuffix("s") ? String(formatted.dropLast()) : formatted
    }

    private func commitDraft() {
        let cleaned = textDraft
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "s", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: ".")
        if let parsed = Double(cleaned), parsed.isFinite, parsed > 0 {
            seconds = AppSettings.clampSkipSeconds(parsed)
        }
        syncDraftFromValue()
    }
}

// MARK: - General Tab

private struct AccentColorSwatchButton: View {
    let theme: AppAccentTheme
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(theme.swatchColor.gradient)
                    .frame(width: 20, height: 20)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? Color.white : Color.primary.opacity(isHovering ? 0.35 : 0.14),
                                lineWidth: isSelected ? 2 : 1
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(theme.swatchColor.opacity(isSelected ? 0.55 : 0), lineWidth: 3)
                            .padding(-2.5)
                    )

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 1)
                }
            }
            .scaleEffect(isHovering ? 1.12 : 1.0)
            .animation(.snappy(duration: 0.16), value: isHovering)
            .animation(.snappy(duration: 0.18), value: isSelected)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(theme.rawValue)
        .accessibilityLabel("\(theme.rawValue) accent color")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct GeneralSettingsTab: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    private let diskAccess = DiskAccessService.shared

    @State private var confirmResetSettings = false
    @State private var confirmClearHistory = false

    var body: some View {
        @Bindable var settings = settings
        let _ = diskAccess.permissionsRevision

        Form {
            Section("Appearance") {
                Picker("Theme", selection: $settings.appearanceMode) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("Accent Color") {
                    HStack(spacing: 8) {
                        ForEach(AppAccentTheme.allCases) { theme in
                            AccentColorSwatchButton(
                                theme: theme,
                                isSelected: settings.accentTheme == theme
                            ) {
                                withAnimation(.snappy(duration: 0.18)) {
                                    settings.accentTheme = theme
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("File & Folder Edit Permissions (Rename & Organize)") {
                HStack(spacing: 10) {
                    Image(systemName: diskAccess.hasFullDiskAccess ? "checkmark.shield.fill" : "lock.open.desktopcomputer")
                        .font(.title3)
                        .foregroundStyle(diskAccess.hasFullDiskAccess ? .green : Color.accentColor)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(diskAccess.hasFullDiskAccess ? "Full Disk Access Active" : "Folder Edit & Rename Permissions")
                            .font(.callout.weight(.semibold))
                        Text("Folders added to File Hub or granted below have edit access for in-player video renaming, sidecar subtitles, and tags.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(diskAccess.hasFullDiskAccess ? "Privacy Settings…" : "Full Disk Access…") {
                        diskAccess.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button {
                        _ = diskAccess.grantFolderEditAccessViaPanel()
                    } label: {
                        Label("Grant Folder Edit Permission…", systemImage: "folder.badge.plus")
                    }
                    .controlSize(.small)

                    Button {
                        _ = diskAccess.syncFoldersFromHubAndLibrary(
                            hubEntries: engine.fileHubStore.entries,
                            libraryFolders: engine.libraryStore.watchedFolders
                        )
                    } label: {
                        Label("Sync File Hub & Library Folders", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .controlSize(.small)
                    .disabled(engine.fileHubStore.entries.isEmpty && engine.libraryStore.watchedFolders.isEmpty)

                    Spacer()

                    Text("\(diskAccess.editableFolders.count) folder\(diskAccess.editableFolders.count == 1 ? "" : "s")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if !diskAccess.editableFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(diskAccess.editableFolders) { grant in
                            let writable = grant.isWritableNow
                            HStack(spacing: 8) {
                                Image(systemName: writable ? "folder.fill.badge.gearshape" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(writable ? Color.accentColor : .orange)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(grant.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text(grant.path)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                if writable {
                                    Text("Editable")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(Color.green.opacity(0.14))
                                        )
                                } else {
                                    Button {
                                        _ = diskAccess.grantFolderEditAccessViaPanel(
                                            startingAt: URL(fileURLWithPath: grant.path, isDirectory: true)
                                        )
                                    } label: {
                                        Text("Authorize…")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(
                                                Capsule().fill(Color.orange.opacity(0.16))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .help("Grant edit & rename permission for this folder")
                                }

                                Button {
                                    diskAccess.removeEditableFolder(id: grant.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove folder from saved edit permissions")
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Section("Player Controls & Window") {
                Toggle("Show On-Screen Display (OSD) HUD", isOn: $settings.showOSD)

                Picker("Auto-Hide Controls", selection: $settings.controlsAutoHideSeconds) {
                    Text("After 1.5 seconds").tag(1.5)
                    Text("After 3 seconds").tag(3.0)
                    Text("After 5 seconds").tag(5.0)
                    Text("After 10 seconds").tag(10.0)
                    Text("Never").tag(0.0)
                }

                Picker("Double-Click Video", selection: $settings.doubleClickAction) {
                    ForEach(DoubleClickVideoAction.allCases) { action in
                        Text(action.rawValue).tag(action)
                    }
                }
            }

            Section("Trash & History") {
                Toggle("Ask for confirmation before moving video to Trash", isOn: $settings.confirmBeforeTrash)

                Toggle("Remember and resume playback position", isOn: $settings.resumePlaybackPosition)

                Toggle("Remember speed, subtitle track & Audio EQ per file / folder", isOn: $settings.rememberPerFilePlaybackSettings)

                Toggle("Show timeline hover thumbnail previews", isOn: $settings.showTimelineHoverThumbnails)

                LabeledContent("FFmpeg (Optional)") {
                    HStack(spacing: 8) {
                        if let found = RemuxAndClipService.resolveFFmpegBinary(customPath: settings.customFFmpegPath) {
                            Text(found.path(percentEncoded: false))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Built-in CoreMedia remuxer active")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.allowsMultipleSelection = false
                            panel.message = "Optional: Select your local ffmpeg executable for universal remuxing"
                            if panel.runModal() == .OK, let url = panel.url {
                                settings.customFFmpegPath = url.path(percentEncoded: false)
                            }
                        }
                        .controlSize(.small)
                        if !settings.customFFmpegPath.isEmpty {
                            Button("Clear") {
                                settings.customFFmpegPath = ""
                            }
                            .controlSize(.small)
                        }
                    }
                }

                LabeledContent("Recent Videos") {
                    HStack(spacing: 10) {
                        Text("\(engine.recents.count) saved")
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                        Button("Clear History", role: .destructive) {
                            confirmClearHistory = true
                        }
                        .disabled(engine.recents.isEmpty)
                    }
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("Reset All Settings to Defaults", role: .destructive) {
                        confirmResetSettings = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Clear Recent Videos History?",
            isPresented: $confirmClearHistory,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                engine.clearRecents()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes \(engine.recents.count) items from your Recent Videos list. Your video files on disk won’t be touched.")
        }
        .confirmationDialog(
            "Reset All Settings to Defaults?",
            isPresented: $confirmResetSettings,
            titleVisibility: .visible
        ) {
            Button("Reset Settings", role: .destructive) {
                withAnimation(.smooth(duration: 0.22)) {
                    settings.resetToDefaults()
                    engine.applySettingsDefaults()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Appearance, seeking intervals, toolbar customization, and subtitle style settings will return to their factory defaults.")
        }
    }
}

// MARK: - Playback & Seeking Tab

private struct PlaybackSettingsTab: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    @State private var jumpIntervalDraft: String = ""
    @FocusState private var isJumpFieldFocused: Bool

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("Rewind & Fast-Forward Buttons") {
                CustomSecondsInputRow(
                    title: "Rewind / Fast-Forward Distance",
                    subtitle: "Used by the Rewind (⏪) and Fast-Forward (⏩) buttons on the player bar (default 5s — type any custom number of seconds).",
                    seconds: $settings.rewindFastForwardSeconds,
                    presets: [2, 3, 5, 10, 15, 30, 60]
                )
            }

            Section("Arrow Keys & Mouse Scroll Wheel Seeking") {
                CustomSecondsInputRow(
                    title: "Left / Right Arrow Keys (← / →)",
                    subtitle: "Press ← or → to skip by this distance. Hold Shift (⇧← / ⇧→) to skip 6× (\(AppSettings.formatSeconds(settings.arrowKeySkipSeconds * 6))).",
                    seconds: $settings.arrowKeySkipSeconds,
                    presets: [1, 2, 3, 5, 10, 15, 30]
                )

                Toggle("Seek video with mouse scroll wheel / trackpad", isOn: $settings.scrollWheelSeekEnabled)

                if settings.scrollWheelSeekEnabled {
                    CustomSecondsInputRow(
                        title: "Mouse Scroll Wheel Skip Distance",
                        subtitle: "Seconds skipped per scroll wheel notch (or smooth trackpad step) over the video player.",
                        seconds: $settings.scrollWheelSkipSeconds,
                        presets: [0.5, 1, 2, 5, 10, 15, 30]
                    )

                    Toggle("Invert scroll wheel seek direction", isOn: $settings.invertScrollWheelSeek)
                }
            }

            Section("Secondary Jump Buttons (J / L Keys)") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Jump Back / Forward Interval")
                            Text("Used by the circular Jump buttons, J / L keys, and macOS Now Playing controls.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 4) {
                            TextField("Sec", text: $jumpIntervalDraft)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .font(.callout.monospacedDigit())
                                .frame(width: 68)
                                .focused($isJumpFieldFocused)
                                .onSubmit { commitJumpDraft() }
                                .onChange(of: isJumpFieldFocused) { _, focused in
                                    if !focused { commitJumpDraft() }
                                }
                            Text("sec")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Stepper(
                                "",
                                value: Binding(
                                    get: { settings.skipInterval },
                                    set: { newVal in
                                        settings.skipInterval = min(max(newVal, 1), 3600)
                                        jumpIntervalDraft = "\(settings.skipInterval)"
                                    }
                                ),
                                in: 1...3600,
                                step: 1
                            )
                            .labelsHidden()
                        }
                    }

                    HStack(spacing: 5) {
                        Text("Quick:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { preset in
                            Button("\(preset)s") {
                                settings.skipInterval = preset
                                jumpIntervalDraft = "\(preset)"
                            }
                            .buttonStyle(.bordered)
                            .tint(settings.skipInterval == preset ? Color.accentColor : nil)
                            .controlSize(.mini)
                        }
                    }
                }
                .onAppear {
                    jumpIntervalDraft = "\(settings.skipInterval)"
                }
                .onChange(of: settings.skipInterval) { _, newValue in
                    if !isJumpFieldFocused {
                        jumpIntervalDraft = "\(newValue)"
                    }
                }
            }

            Section("Playback Behavior & Speed") {
                Toggle("Auto-play when opening files", isOn: $settings.autoPlayOnOpen)

                Picker("Default Repeat Mode", selection: $settings.defaultLoopMode) {
                    ForEach(LoopMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .onChange(of: settings.defaultLoopMode) { _, newMode in
                    engine.loopMode = newMode
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Default Playback Speed")
                        Spacer()
                        Text("\(settings.defaultSpeed, format: .number.precision(.fractionLength(2)))×")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if abs(settings.defaultSpeed - 1.0) > 0.01 {
                            Button("1×") {
                                settings.defaultSpeed = 1.0
                                engine.speed = 1.0
                            }
                            .controlSize(.mini)
                        }
                    }
                    Slider(value: $settings.defaultSpeed, in: 0.25...4.0, step: 0.25)
                        .onChange(of: settings.defaultSpeed) { _, newSpeed in
                            engine.speed = newSpeed
                        }
                }

                Picker("Default Pitch Correction", selection: $settings.defaultPitchMode) {
                    ForEach(PitchCorrectionMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .onChange(of: settings.defaultPitchMode) { _, newPitch in
                    engine.pitchMode = newPitch
                }
            }
        }
        .formStyle(.grouped)
        .animation(.smooth(duration: 0.2), value: settings.scrollWheelSeekEnabled)
    }

    private func commitJumpDraft() {
        let cleaned = jumpIntervalDraft
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "s", with: "")
        if let parsed = Int(cleaned), parsed > 0 {
            settings.skipInterval = min(max(parsed, 1), 3600)
        }
        jumpIntervalDraft = "\(settings.skipInterval)"
    }
}

// MARK: - Playback Controls Bar Customization Tab

private struct ControlsBarSettingsTab: View {
    @Environment(AppSettings.self) private var settings

    private let transportControls: [PlaybackControlButton] = [
        .previousNext,
        .rewindFastForward,
        .skipInterval
    ]

    private let audioAndModeControls: [PlaybackControlButton] = [
        .volume,
        .speed,
        .abLoop,
        .loopMode,
        .shuffle
    ]

    private let utilityControls: [PlaybackControlButton] = [
        .finderTags,
        .screenshot,
        .subtitles,
        .aiSubtitles,
        .trash,
        .savedPlaylists,
        .moreMenu,
        .sidebar
    ]

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Visible Playback Control Bar Buttons")
                            .font(.callout.weight(.semibold))
                        Text("\(settings.visiblePlaybackControls.count) of \(PlaybackControlButton.allCases.count) optional controls enabled • Play/Pause & Timeline are always shown.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Minimal") {
                        settings.applyMinimalPlaybackControls()
                    }
                    .controlSize(.small)

                    Button("Show All") {
                        settings.showAllPlaybackControls()
                    }
                    .controlSize(.small)
                    .disabled(settings.visiblePlaybackControls.count == PlaybackControlButton.allCases.count)
                }
            }

            Section("Transport & Seeking Buttons") {
                ForEach(transportControls) { button in
                    controlToggleRow(button)
                }
            }

            Section("Volume & Playback Mode Buttons") {
                ForEach(audioAndModeControls) { button in
                    controlToggleRow(button)
                }
            }

            Section("Tools, Subtitles & Organization Buttons") {
                ForEach(utilityControls) { button in
                    controlToggleRow(button)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func controlToggleRow(_ button: PlaybackControlButton) -> some View {
        Toggle(
            isOn: Binding(
                get: { settings.isControlVisible(button) },
                set: { settings.setControl(button, visible: $0) }
            )
        ) {
            HStack(spacing: 10) {
                Image(systemName: iconForRow(button))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(settings.isControlVisible(button) ? Color.accentColor : .secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(button.title)
                        if button == .rewindFastForward {
                            Text(settings.formattedRewindFastForwardBadge)
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        } else if button == .skipInterval {
                            Text("\(settings.skipInterval)s")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.1)))
                        }
                    }
                    Text(button.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func iconForRow(_ button: PlaybackControlButton) -> String {
        if button == .skipInterval {
            return settings.skipBackwardIconName
        }
        return button.iconName
    }
}

// MARK: - Subtitles & AI Tab

private struct SubtitlesAISettingsTab: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    private let subtitleStore = AISubtitleStore.shared

    @State private var confirmClearAISubtitles = false

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("AI Auto-Subtitles") {
                Picker("Spoken Language", selection: $settings.aiSubtitleLanguage) {
                    ForEach(AISubtitleLanguageOption.presets) { option in
                        Text(option.title).tag(option.id)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Refine punctuation with Apple Intelligence", isOn: $settings.aiEnhanceWithFoundationModels)
                    Text("Model status: \(AISubtitleService.appleIntelligenceStatusDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Automatically load saved AI subtitles on next play", isOn: $settings.autoLoadSavedAISubtitles)

                Toggle("Auto-generate AI subtitles when opening a video without subtitles", isOn: $settings.autoGenerateAISubtitlesOnOpen)

                Toggle("Also write .srt file next to video when folder access permits", isOn: $settings.saveSidecarSRTWhenPossible)

                LabeledContent("Saved AI Subtitles") {
                    HStack(spacing: 8) {
                        Text("\(subtitleStore.savedCount) videos (\(subtitleStore.totalStorageDescription))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Show in Finder") {
                            NSWorkspace.shared.open(subtitleStore.storageFolderURL)
                        }
                        .controlSize(.small)
                        Button("Clear All", role: .destructive) {
                            confirmClearAISubtitles = true
                        }
                        .controlSize(.small)
                        .disabled(subtitleStore.savedCount == 0)
                    }
                }
            }

            Section("Subtitle Style") {
                LabeledContent("Font Size (\(Int(settings.subtitleFontSize)) pt)") {
                    Slider(value: $settings.subtitleFontSize, in: 14...64, step: 1)
                        .controlSize(.small)
                        .frame(maxWidth: 220)
                }
                .onChange(of: settings.subtitleFontSize) { _, _ in syncAppearanceToEngine() }

                Picker("Text Color", selection: $settings.subtitleColorOption) {
                    ForEach(SubtitleColorOption.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .onChange(of: settings.subtitleColorOption) { _, _ in syncAppearanceToEngine() }

                LabeledContent("Backdrop Opacity (\(Int((settings.subtitleBackgroundOpacity * 100).rounded()))%)") {
                    Slider(value: $settings.subtitleBackgroundOpacity, in: 0...1)
                        .controlSize(.small)
                        .frame(maxWidth: 220)
                }
                .onChange(of: settings.subtitleBackgroundOpacity) { _, _ in syncAppearanceToEngine() }

                LabeledContent("Bottom Offset (\(Int(settings.subtitleBottomOffset)) pt)") {
                    Slider(value: $settings.subtitleBottomOffset, in: 20...260, step: 2)
                        .controlSize(.small)
                        .frame(maxWidth: 220)
                }
                .onChange(of: settings.subtitleBottomOffset) { _, _ in syncAppearanceToEngine() }

                Toggle("Bold Subtitle Text", isOn: $settings.subtitleBoldText)
                    .onChange(of: settings.subtitleBoldText) { _, _ in syncAppearanceToEngine() }

                HStack {
                    Spacer()
                    Text("Sample AI Subtitle Preview")
                        .font(.system(
                            size: min(CGFloat(settings.subtitleFontSize) * 0.75, 28),
                            weight: settings.subtitleBoldText ? .semibold : .regular
                        ))
                        .foregroundStyle(settings.subtitleColorOption.swiftUIColor)
                        .shadow(color: .black, radius: 2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.black.opacity(settings.subtitleBackgroundOpacity))
                        )
                        .animation(.snappy(duration: 0.16), value: settings.subtitleFontSize)
                        .animation(.snappy(duration: 0.16), value: settings.subtitleColorOption)
                        .animation(.snappy(duration: 0.16), value: settings.subtitleBoldText)
                        .animation(.snappy(duration: 0.16), value: settings.subtitleBackgroundOpacity)
                    Spacer()
                }
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.14), Color(white: 0.26)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Delete All Saved AI Subtitles?",
            isPresented: $confirmClearAISubtitles,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                subtitleStore.clearAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes cached AI transcripts for \(subtitleStore.savedCount) videos (\(subtitleStore.totalStorageDescription)). Any .srt files saved next to your videos will remain untouched.")
        }
    }

    private func syncAppearanceToEngine() {
        engine.subtitleAppearance = settings.currentSubtitleAppearance
    }
}
