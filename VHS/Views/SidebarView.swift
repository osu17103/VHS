import SwiftUI

// MARK: - Sidebar container

struct SidebarView: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine

        VStack(spacing: 0) {
            Picker("Section", selection: $engine.sidebarSection) {
                ForEach(SidebarSection.allCases) { section in
                    Image(systemName: section.iconName)
                        .help(section.rawValue)
                        .tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            Group {
                switch engine.sidebarSection {
                case .playlist:
                    PlaylistPanel()
                case .chapters:
                    ChaptersPanel()
                case .video:
                    VideoPanel()
                case .audioSubtitles:
                    AudioSubtitlePanel()
                case .inspector:
                    InspectorPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.ultraThinMaterial)
    }
}

// MARK: - Playlist

struct PlaylistPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    engine.presentOpenPanel(append: true)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                Button {
                    engine.activeSheet = .openURL
                } label: {
                    Label("URL", systemImage: "link")
                }
                Spacer()
                Button {
                    engine.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundStyle(engine.shuffleEnabled ? Color.accentColor : Color.secondary)
                }
                .help("Shuffle")
                Button {
                    engine.cycleLoopMode()
                } label: {
                    Image(systemName: engine.loopMode.iconName)
                        .foregroundStyle(engine.loopMode == .off ? Color.secondary : Color.accentColor)
                }
                .help("Repeat: \(engine.loopMode.rawValue)")
                Menu {
                    Button("Merge Clips Into One Movie…") {
                        Task { await engine.mergePlaylist() }
                    }
                    .disabled(engine.playlist.count < 2)
                    Divider()
                    Button("Clear Playlist", role: .destructive) {
                        engine.clearPlaylist()
                    }
                    .disabled(engine.playlist.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if engine.playlist.isEmpty {
                ContentUnavailableView(
                    "Playlist Empty",
                    systemImage: "music.note.list",
                    description: Text("Open or drop files to build a playlist.")
                )
            } else {
                List {
                    ForEach(Array(engine.playlist.enumerated()), id: \.element.id) { index, item in
                        PlaylistRow(item: item, isCurrent: item.id == engine.currentItemID)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { engine.play(index: index) }
                            .contextMenu {
                                Button("Play") { engine.play(index: index) }
                                if item.url.isFileURL {
                                    Button("Reveal in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                    }
                                }
                                Divider()
                                Button("Remove from Playlist", role: .destructive) {
                                    engine.removeFromPlaylist(ids: [item.id])
                                }
                            }
                    }
                    .onMove { source, destination in
                        engine.movePlaylist(from: source, to: destination)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

struct PlaylistRow: View {
    let item: PlaylistItem
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isCurrent ? "speaker.wave.2.fill" : (item.isNetworkStream ? "globe" : "film"))
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(item.title)
                .lineLimit(2)
                .fontWeight(isCurrent ? .semibold : .regular)
            Spacer(minLength: 4)
            if let duration = item.duration, duration > 0 {
                Text(TimeFormatter.string(from: duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Chapters & Bookmarks

struct ChaptersPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chapters & Bookmarks")
                    .font(.headline)
                Spacer()
                Button {
                    engine.addBookmark()
                } label: {
                    Label("Bookmark", systemImage: "bookmark.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!engine.hasMedia)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if engine.chapters.isEmpty && engine.userBookmarks.isEmpty {
                ContentUnavailableView(
                    "No Chapters",
                    systemImage: "list.bullet.rectangle",
                    description: Text("This file has no chapters. Press B to bookmark the current time.")
                )
            } else {
                List {
                    if !engine.chapters.isEmpty {
                        Section("Chapters") {
                            ForEach(engine.chapters) { chapter in
                                ChapterRow(
                                    chapter: chapter,
                                    isCurrent: engine.chapter(at: engine.currentTime)?.id == chapter.id
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { engine.seek(to: chapter.startTime) }
                            }
                        }
                    }
                    if !engine.userBookmarks.isEmpty {
                        Section("Bookmarks") {
                            ForEach(engine.userBookmarks) { bookmark in
                                ChapterRow(chapter: bookmark, isCurrent: false)
                                    .contentShape(Rectangle())
                                    .onTapGesture { engine.seek(to: bookmark.startTime) }
                                    .contextMenu {
                                        Button("Remove Bookmark", role: .destructive) {
                                            engine.userBookmarks.removeAll { $0.id == bookmark.id }
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

struct ChapterRow: View {
    let chapter: ChapterMarker
    let isCurrent: Bool

    var body: some View {
        HStack {
            Image(systemName: chapter.isUserBookmark ? "bookmark.fill" : "flag.fill")
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(chapter.title)
                .fontWeight(isCurrent ? .semibold : .regular)
                .lineLimit(2)
            Spacer()
            Text(TimeFormatter.string(from: chapter.startTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Video adjustments

struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.callout)
                Spacer()
                Text(value, format: .number.precision(.fractionLength(2)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
                .onTapGesture(count: 2) { value = defaultValue }
        }
    }
}

struct VideoPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine

        Form {
            Section("Color") {
                Picker("Preset", selection: $engine.adjustments.preset) {
                    ForEach(VideoFilterPreset.allCases) { preset in
                        Label(preset.rawValue, systemImage: preset.iconName).tag(preset)
                    }
                }
                AdjustmentSlider(title: "Brightness", value: $engine.adjustments.brightness, range: -0.5...0.5, defaultValue: 0)
                AdjustmentSlider(title: "Contrast", value: $engine.adjustments.contrast, range: 0.25...2, defaultValue: 1)
                AdjustmentSlider(title: "Saturation", value: $engine.adjustments.saturation, range: 0...2, defaultValue: 1)
                AdjustmentSlider(title: "Gamma", value: $engine.adjustments.gamma, range: 0.4...2.2, defaultValue: 1)
                AdjustmentSlider(title: "Exposure (EV)", value: $engine.adjustments.exposureEV, range: -2...2, defaultValue: 0)
                AdjustmentSlider(title: "Hue", value: $engine.adjustments.hueDegrees, range: -180...180, defaultValue: 0)
                AdjustmentSlider(title: "Sharpness", value: $engine.adjustments.sharpness, range: 0...2, defaultValue: 0)
                Button("Reset Color") {
                    engine.adjustments.resetColorFilters()
                }
                .disabled(!engine.adjustments.hasColorFilterChanges)
            }

            Section("Geometry") {
                HStack {
                    Button {
                        engine.rotate(by: -90)
                    } label: {
                        Label("Rotate Left", systemImage: "rotate.left")
                    }
                    Button {
                        engine.rotate(by: 90)
                    } label: {
                        Label("Rotate Right", systemImage: "rotate.right")
                    }
                }
                Toggle("Flip Horizontal", isOn: $engine.adjustments.flipHorizontal)
                Toggle("Flip Vertical", isOn: $engine.adjustments.flipVertical)
                Picker("Aspect Ratio", selection: $engine.adjustments.aspectMode) {
                    ForEach(VideoAspectMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Zoom")
                            .font(.callout)
                        Spacer()
                        Text("\(Int(engine.adjustments.zoomScale * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $engine.adjustments.zoomScale, in: 0.5...4)
                        .controlSize(.small)
                }
                Button("Reset Geometry") {
                    engine.adjustments.resetGeometry()
                    engine.refreshVideoComposition()
                }
                .disabled(!engine.adjustments.hasGeometryChanges)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Audio & subtitles

struct AudioSubtitlePanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine

        Form {
            Section("Audio") {
                if engine.audioOptions.count > 1 {
                    Picker("Track", selection: Binding(
                        get: { engine.selectedAudioIndex ?? engine.audioOptions.first?.id ?? 0 },
                        set: { engine.selectAudio($0) }
                    )) {
                        ForEach(engine.audioOptions) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                } else if let only = engine.audioOptions.first {
                    LabeledContent("Track", value: only.title)
                }
                LabeledContent("Volume") {
                    Slider(value: $engine.volume, in: 0...1)
                        .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Speed")
                            .font(.callout)
                        Spacer()
                        Text("\(engine.speed, format: .number.precision(.fractionLength(2)))×")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $engine.speed, in: 0.25...4, step: 0.05)
                        .controlSize(.small)
                }
                Picker("Pitch", selection: $engine.pitchMode) {
                    ForEach(PitchCorrectionMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
            }

            Section("Subtitles") {
                if !engine.subtitleOptions.isEmpty {
                    Picker("Embedded", selection: Binding(
                        get: { engine.selectedSubtitleIndex ?? -1 },
                        set: { engine.selectSubtitle($0 < 0 ? nil : $0) }
                    )) {
                        Text("Off").tag(-1)
                        ForEach(engine.subtitleOptions) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                }
                HStack {
                    Text(engine.externalSubtitleName ?? "No external subtitle")
                        .font(.callout)
                        .foregroundStyle(engine.externalSubtitleName == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Load…") { engine.chooseSubtitleFile() }
                }
                LabeledContent("Delay") {
                    HStack(spacing: 6) {
                        Text("\(engine.subtitleDelay, format: .number.precision(.fractionLength(1))) s")
                            .font(.caption.monospacedDigit())
                        Stepper("Delay", onIncrement: {
                            engine.adjustSubtitleDelay(by: 0.1)
                        }, onDecrement: {
                            engine.adjustSubtitleDelay(by: -0.1)
                        })
                        .labelsHidden()
                    }
                }
            }

            Section("Subtitle Appearance") {
                LabeledContent("Size") {
                    Slider(value: $engine.subtitleAppearance.fontSize, in: 14...64)
                        .controlSize(.small)
                }
                Picker("Color", selection: $engine.subtitleAppearance.colorOption) {
                    ForEach(SubtitleColorOption.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                LabeledContent("Background") {
                    Slider(value: $engine.subtitleAppearance.backgroundOpacity, in: 0...1)
                        .controlSize(.small)
                }
                LabeledContent("Position") {
                    Slider(value: $engine.subtitleAppearance.bottomOffset, in: 20...260)
                        .controlSize(.small)
                }
                Toggle("Bold", isOn: $engine.subtitleAppearance.boldText)
            }

            Section("Sleep Timer") {
                Menu {
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { minutes in
                        Button("\(minutes) minutes") { engine.setSleepTimer(minutes: minutes) }
                    }
                    Divider()
                    Button("Off") { engine.setSleepTimer(minutes: nil) }
                } label: {
                    if let ends = engine.sleepTimerEndsAt {
                        Text("Stops at \(ends.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Text("Off")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Inspector

struct InspectorPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        let info = engine.technicalInfo

        Form {
            Section("General") {
                LabeledContent("File", value: info.fileName)
                LabeledContent("Format", value: info.formatContainer)
                LabeledContent("Size", value: info.fileSizeDescription)
                LabeledContent("Duration", value: info.durationDescription)
            }
            Section("Video") {
                LabeledContent("Resolution", value: info.resolutionDescription)
                LabeledContent("Codec", value: info.videoCodec)
                LabeledContent("Frame Rate", value: info.nominalFPS > 0 ? String(format: "%.2f fps", info.nominalFPS) : "—")
                LabeledContent("Bitrate", value: info.videoBitrateDescription)
                LabeledContent("Color", value: info.colorProfileDescription)
                LabeledContent("HDR", value: info.isHDR ? "Yes" : "No")
            }
            Section("Audio") {
                LabeledContent("Codec", value: info.audioCodec)
                LabeledContent("Channels", value: info.audioChannelsDescription)
                LabeledContent("Sample Rate", value: info.audioSampleRateDescription)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
