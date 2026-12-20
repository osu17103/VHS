import AppKit
import SwiftUI

// MARK: - Open URL & Go To Time Sheets

struct OpenURLSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isFieldFocused: Bool

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasValidScheme: Bool {
        guard let url = URL(string: trimmedText), let scheme = url.scheme?.lowercased() else {
            return false
        }
        return (scheme == "http" || scheme == "https" || scheme == "rtsp" || scheme == "rtmp") && url.host != nil
    }

    private var clipboardURLString: String? {
        guard let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https" || scheme == "rtsp" || scheme == "rtmp"),
              url.host != nil else {
            return nil
        }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Open URL", systemImage: "globe")
                .font(.title3.weight(.semibold))

            Text("Enter a web address to a video or HLS stream (http/https).")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                TextField("https://example.com/video.mp4", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .onSubmit {
                        if !trimmedText.isEmpty { open() }
                    }

                if let clip = clipboardURLString, clip != trimmedText {
                    Button {
                        text = clip
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Paste URL from clipboard")
                }
            }

            if !trimmedText.isEmpty && !hasValidScheme {
                Label("Enter a valid URL starting with https:// or http://", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open", action: open)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedText.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .animation(.snappy(duration: 0.16), value: hasValidScheme)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func open() {
        engine.openURLString(trimmedText)
        dismiss()
    }
}

struct GoToTimeSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isFieldFocused: Bool

    private var parsedTime: Double? {
        TimeFormatter.parseTimecode(text)
    }

    private var exceedsDuration: Bool {
        guard let t = parsedTime, engine.duration > 0 else { return false }
        return t > engine.duration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Go to Time", systemImage: "clock.arrow.2.circlepath")
                    .font(.title3.weight(.semibold))
                Spacer()
                if engine.duration > 0 {
                    Text("Length \(TimeFormatter.string(from: engine.duration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Text("Enter seconds (90), mm:ss (1:30) or hh:mm:ss (0:01:30).")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField(TimeFormatter.string(from: engine.currentTime), text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .focused($isFieldFocused)
                .onSubmit {
                    if parsedTime != nil { go() }
                }

            if engine.duration > 0 {
                HStack(spacing: 6) {
                    Text("Jump:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach([(0.0, "Start"), (0.25, "25%"), (0.5, "50%"), (0.75, "75%")], id: \.1) { fraction, label in
                        Button(label) {
                            text = TimeFormatter.string(from: engine.duration * fraction)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                }
            }

            if !text.trimmingCharacters(in: .whitespaces).isEmpty && parsedTime == nil {
                Label("Use seconds (90) or timecode (mm:ss)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if exceedsDuration {
                Label("Will clamp to end of video (\(TimeFormatter.string(from: engine.duration)))", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(parsedTime == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func go() {
        if let target = parsedTime {
            engine.seek(to: target)
        }
        dismiss()
    }
}

// MARK: - Export, Lossless MP4 Remux, Quick Clip Trim & Animated GIF Sheet

struct ExportSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var quality: ExportQualityOption = .losslessMP4Remux
    @State private var useCustomTrim = false
    @State private var startTimeText = "00:00"
    @State private var endTimeText = "00:10"
    @State private var gifFPS: Int = 12
    @State private var gifMaxWidth: Int = 540
    @State private var applyFilters = false

    private var availableOptions: [ExportQualityOption] {
        if engine.useVLC {
            return ExportQualityOption.allCases.filter(\.worksWithVLCOnlyContainers)
        }
        return ExportQualityOption.allCases
    }

    private var parsedTrimRange: (start: Double, end: Double)? {
        guard useCustomTrim,
              let s = TimeFormatter.parseTimecode(startTimeText),
              let e = TimeFormatter.parseTimecode(endTimeText),
              e > s + 0.1 else {
            return nil
        }
        return (s, e)
    }

    private var supportsFilterBaking: Bool {
        switch quality {
        case .losslessMP4Remux, .losslessPassthrough, .animatedGIF, .audioOnlyM4A:
            return false
        default:
            return engine.adjustments.hasColorFilterChanges && !engine.useVLC
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Remux, Trim Clip & Export", systemImage: "square.and.arrow.up")
                .font(.title3.weight(.semibold))

            Text("Remux “\(engine.currentPlaylistItem?.title ?? "video")” losslessly into MP4 without re-encoding, or trim a quick video clip or animated GIF.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Picker("Format", selection: $quality) {
                ForEach(availableOptions) { option in
                    Text(option.rawValue).tag(option)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Trim to Quick Clip Range", isOn: $useCustomTrim)
                        .fontWeight(.medium)
                    Spacer()
                    if engine.abLoop.isActive, let a = engine.abLoop.pointA, let b = engine.abLoop.pointB {
                        Button("Use A–B Loop (\(TimeFormatter.string(from: a))–\(TimeFormatter.string(from: b)))") {
                            useCustomTrim = true
                            startTimeText = TimeFormatter.string(from: a)
                            endTimeText = TimeFormatter.string(from: b)
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }

                if useCustomTrim {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Start")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Playhead") {
                                    startTimeText = TimeFormatter.string(from: engine.currentTime)
                                }
                                .buttonStyle(.link)
                                .font(.caption2)
                            }
                            TextField("00:00", text: $startTimeText)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("End")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Playhead") {
                                    endTimeText = TimeFormatter.string(from: engine.currentTime)
                                }
                                .buttonStyle(.link)
                                .font(.caption2)
                            }
                            TextField("00:10", text: $endTimeText)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Quick Length:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach([5, 10, 15, 30], id: \.self) { secs in
                            Button("+\(secs)s") {
                                let base = TimeFormatter.parseTimecode(startTimeText) ?? engine.currentTime
                                let upper = engine.duration > 0 ? min(engine.duration, base + Double(secs)) : (base + Double(secs))
                                startTimeText = TimeFormatter.string(from: base)
                                endTimeText = TimeFormatter.string(from: upper)
                            }
                            .controlSize(.mini)
                        }
                        Spacer()
                        if let range = parsedTrimRange {
                            Text("Clip: \(TimeFormatter.string(from: range.end - range.start))")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Text("End must be after Start")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            if quality == .animatedGIF {
                HStack(spacing: 14) {
                    Picker("Frame Rate", selection: $gifFPS) {
                        Text("8 fps").tag(8)
                        Text("12 fps").tag(12)
                        Text("15 fps").tag(15)
                        Text("20 fps").tag(20)
                    }
                    Picker("Width", selection: $gifMaxWidth) {
                        Text("360 px").tag(360)
                        Text("540 px").tag(540)
                        Text("720 px").tag(720)
                    }
                }
            } else {
                Toggle("Bake in video adjustments & filters", isOn: $applyFilters)
                    .disabled(!supportsFilterBaking)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(quality == .losslessMP4Remux ? "Remux MP4…" : "Export…") {
                    let chosenQuality = quality
                    let range = parsedTrimRange
                    let fps = gifFPS
                    let maxW = gifMaxWidth
                    let filters = applyFilters && supportsFilterBaking
                    dismiss()
                    Task {
                        await engine.exportCurrent(
                            quality: chosenQuality,
                            trimToABLoop: false,
                            customRange: range,
                            gifFPS: fps,
                            gifMaxWidth: maxW,
                            applyFilters: filters
                        )
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(useCustomTrim && parsedTrimRange == nil)
            }
        }
        .padding(20)
        .frame(width: 490)
        .animation(.snappy(duration: 0.2), value: useCustomTrim)
        .animation(.snappy(duration: 0.2), value: quality)
        .onAppear {
            quality = .losslessMP4Remux
            if engine.abLoop.isActive, let a = engine.abLoop.pointA, let b = engine.abLoop.pointB {
                useCustomTrim = true
                startTimeText = TimeFormatter.string(from: a)
                endTimeText = TimeFormatter.string(from: b)
            } else {
                let start = engine.currentTime
                let end = engine.duration > 0 ? min(engine.duration, start + 10) : (start + 10)
                startTimeText = TimeFormatter.string(from: start)
                endTimeText = TimeFormatter.string(from: max(start + 1, end))
            }
        }
        .onChange(of: quality) { _, newQuality in
            if newQuality == .animatedGIF && !useCustomTrim {
                useCustomTrim = true
                let start = engine.currentTime
                let end = engine.duration > 0 ? min(engine.duration, start + 6) : (start + 6)
                startTimeText = TimeFormatter.string(from: start)
                endTimeText = TimeFormatter.string(from: max(start + 1, end))
            }
        }
    }
}

// MARK: - In-App Single-File Quick Rename Sheet

struct QuickRenameSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var stemText: String = ""
    @State private var originalStem: String = ""
    @FocusState private var isFieldFocused: Bool

    private var currentURL: URL? {
        engine.currentPlaylistItem?.url
    }

    private var fileExtension: String {
        currentURL?.pathExtension ?? ""
    }

    private var sanitizedStem: String {
        MediaLibraryStore.sanitizeFileNameComponent(stemText)
    }

    private var isUnchanged: Bool {
        sanitizedStem == originalStem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Rename Current Video", systemImage: "pencil.line")
                .font(.title3.weight(.semibold))

            Text("Renames the file directly on disk while preserving your playback position, Finder tags, bookmarks, and saved playlists.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                TextField("Video title", text: $stemText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .onSubmit {
                        if !sanitizedStem.isEmpty && !isUnchanged { commit() }
                    }

                if !fileExtension.isEmpty {
                    Text(".\(fileExtension)")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                }
            }

            HStack {
                Button {
                    stemText = MediaLibraryStore.cleanSceneFilename(stemText)
                } label: {
                    Label("Clean Web / Scene Tags", systemImage: "wand.and.stars")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(sanitizedStem.isEmpty || isUnchanged)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            if let url = currentURL {
                let stem = url.deletingPathExtension().lastPathComponent
                stemText = stem
                originalStem = stem
            }
            isFieldFocused = true
        }
    }

    private func commit() {
        let target = sanitizedStem
        guard !target.isEmpty, target != originalStem else { return }
        dismiss()
        Task {
            await engine.renameCurrentMedia(to: target)
        }
    }
}

// MARK: - Batch Rename Sheet (Pattern / Regex Presets)

struct BatchRenameSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var config = BatchRenameConfiguration()
    @State private var previews: [BatchRenamePreviewItem] = []
    @State private var isComputingPreviews = false
    @State private var isApplying = false

    private var actionableCount: Int {
        previews.filter(\.willRename).count
    }

    private var conflictCount: Int {
        previews.filter { $0.hasConflict || $0.errorReason != nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Batch Rename Videos", systemImage: "text.badge.checkmark")
                        .font(.title3.weight(.semibold))
                    Text(config.preset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(engine.batchRenameTargetURLs.count) files")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
            }

            Form {
                Picker("Preset", selection: $config.preset) {
                    ForEach(BatchRenamePreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }

                if config.preset == .customPattern {
                    HStack(spacing: 10) {
                        TextField("Find text or regex pattern", text: $config.findPattern)
                            .textFieldStyle(.roundedBorder)
                        TextField("Replace with", text: $config.replaceWith)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Regex", isOn: $config.useRegex)
                            .toggleStyle(.checkbox)
                    }
                }

                if config.preset == .sequentialNumbering {
                    HStack(spacing: 16) {
                        Stepper("Start #: \(config.startNumber)", value: $config.startNumber, in: 0...9999)
                        Stepper("Zero-Pad: \(config.zeroPadDigits) digits", value: $config.zeroPadDigits, in: 1...5)
                    }
                }

                HStack(spacing: 10) {
                    TextField("Prefix (optional)", text: $config.prefix)
                        .textFieldStyle(.roundedBorder)
                    TextField("Suffix (optional)", text: $config.suffix)
                        .textFieldStyle(.roundedBorder)
                    Picker("Case", selection: $config.caseTransform) {
                        ForEach(BatchCaseTransform.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .frame(width: 155)
                }

                if config.preset != .cleanSceneTags && config.preset != .snakeCase {
                    Toggle("Also strip web/scene tags ([1080p], x264, dots & underscores)", isOn: $config.alsoCleanBaseName)
                }
            }
            .formStyle(.grouped)
            .frame(height: config.preset == .customPattern || config.preset == .sequentialNumbering ? 195 : 155)
            .animation(.snappy(duration: 0.2), value: config.preset)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Live Preview")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if isComputingPreviews {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                    if conflictCount > 0 {
                        Label("\(conflictCount) skipped (conflict/error)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    Text("\(actionableCount) will rename")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(actionableCount > 0 ? Color.accentColor : .secondary)
                        .contentTransition(.numericText())
                }

                List(previews) { item in
                    HStack(spacing: 8) {
                        Image(
                            systemName: item.hasConflict || item.errorReason != nil
                                ? "exclamationmark.triangle.fill"
                                : (item.isUnchanged ? "minus.circle" : "arrow.right.circle.fill")
                        )
                        .foregroundStyle(
                            item.hasConflict || item.errorReason != nil
                                ? .orange
                                : (item.isUnchanged ? .secondary : .green)
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.originalName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let err = item.errorReason {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            } else if item.hasConflict {
                                Text("\(item.proposedName) (filename conflict — skipped)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                            } else {
                                Text(item.proposedName)
                                    .font(.callout.weight(item.isUnchanged ? .regular : .semibold))
                                    .foregroundStyle(item.isUnchanged ? .secondary : .primary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered)
                .frame(height: 220)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isApplying)
                Button("Rename \(actionableCount) \(actionableCount == 1 ? "File" : "Files")") {
                    let currentPreviews = previews
                    isApplying = true
                    Task {
                        _ = await engine.applyBatchRename(currentPreviews)
                        isApplying = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(actionableCount == 0 || isApplying || isComputingPreviews)
            }
        }
        .padding(20)
        .frame(width: 620)
        .task(id: config) {
            let urls = engine.batchRenameTargetURLs
            let snapshotConfig = config
            isComputingPreviews = true
            // Brief debounce while typing custom patterns, instant on first appear
            if !previews.isEmpty {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
            }
            let computed = await Task.detached(priority: .userInitiated) {
                MediaLibraryStore.buildBatchRenamePreview(urls: urls, config: snapshotConfig)
            }.value
            guard !Task.isCancelled else { return }
            previews = computed
            isComputingPreviews = false
        }
    }
}

// MARK: - Persistent Labeled Timestamp Bookmark Sheet

struct BookmarkEditorSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    let existingBookmark: ChapterMarker?

    @State private var title: String = ""
    @State private var timeText: String = ""
    @FocusState private var isTitleFocused: Bool

    private var isEditing: Bool {
        existingBookmark != nil
    }

    private var parsedSeconds: Double? {
        TimeFormatter.parseTimecode(timeText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                isEditing ? "Edit Timestamp Bookmark" : "Add Labeled Bookmark",
                systemImage: "bookmark.fill"
            )
            .font(.title3.weight(.semibold))

            Text("Labeled bookmarks are saved in your local VHS media database so you can jump back to favorite scenes across sessions without modifying the video file.")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Label")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Favorite scene…", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                    .onSubmit(commit)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Timestamp")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use Current Playhead (\(TimeFormatter.string(from: engine.currentTime)))") {
                        timeText = TimeFormatter.string(from: engine.currentTime)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                TextField("00:00", text: $timeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                    .onSubmit(commit)
                if !timeText.trimmingCharacters(in: .whitespaces).isEmpty && parsedSeconds == nil {
                    Label("Enter seconds or mm:ss / hh:mm:ss", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            HStack {
                if let existingBookmark {
                    Button("Delete Bookmark", role: .destructive) {
                        engine.deleteBookmark(id: existingBookmark.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save Bookmark" : "Add Bookmark", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(parsedSeconds == nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            if let existingBookmark {
                title = existingBookmark.title
                timeText = TimeFormatter.string(from: existingBookmark.startTime)
            } else {
                title = "Scene \(engine.userBookmarks.count + 1)"
                timeText = TimeFormatter.string(from: engine.currentTime)
            }
            isTitleFocused = true
        }
    }

    private func commit() {
        guard let target = parsedSeconds else { return }
        engine.saveBookmark(id: existingBookmark?.id, title: title, time: target)
        dismiss()
    }
}

// MARK: - Add / Edit Chapter Sheet

struct ChapterEditorSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    let existingChapter: ChapterMarker?

    @State private var title: String = ""
    @State private var timeText: String = ""
    @State private var saveDirectlyToFile: Bool = true
    @FocusState private var isTitleFocused: Bool

    private var isEditing: Bool {
        existingChapter != nil
    }

    private var parsedSeconds: Double? {
        TimeFormatter.parseTimecode(timeText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                isEditing ? "Edit Video Chapter" : "Add Video Chapter",
                systemImage: "flag.fill"
            )
            .font(.title3.weight(.semibold))

            Text(
                engine.canEmbedChaptersDirectly
                    ? "Chapters are written directly into “\(engine.currentPlaylistItem?.url.lastPathComponent ?? "video")” without re-encoding video or audio."
                    : "Chapters will be saved for “\(engine.currentPlaylistItem?.url.lastPathComponent ?? "video")”."
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Chapter Title")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Chapter \(engine.chapters.count + 1)", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                    .onSubmit(commit)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Start Time")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use Current Playhead (\(TimeFormatter.string(from: engine.currentTime)))") {
                        timeText = TimeFormatter.string(from: engine.currentTime)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                TextField("00:00", text: $timeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                    .onSubmit(commit)
                if !timeText.trimmingCharacters(in: .whitespaces).isEmpty && parsedSeconds == nil {
                    Label("Enter seconds or mm:ss / hh:mm:ss", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Toggle("Save directly to video file immediately", isOn: $saveDirectlyToFile)

            HStack {
                if let existingChapter {
                    Button("Delete Chapter", role: .destructive) {
                        let shouldSave = saveDirectlyToFile
                        let chapterID = existingChapter.id
                        dismiss()
                        Task {
                            await engine.deleteChapter(id: chapterID, saveImmediately: shouldSave)
                        }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(primaryButtonLabel, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(parsedSeconds == nil)
            }
        }
        .padding(20)
        .frame(width: 450)
        .onAppear {
            if let existingChapter {
                title = existingChapter.title
                timeText = TimeFormatter.string(from: existingChapter.startTime)
            } else {
                title = "Chapter \(engine.chapters.count + 1)"
                timeText = TimeFormatter.string(from: engine.currentTime)
            }
            isTitleFocused = true
        }
    }

    private var primaryButtonLabel: String {
        if saveDirectlyToFile {
            return isEditing ? "Update & Save to File" : "Add & Save to File"
        }
        return isEditing ? "Update Chapter" : "Add Chapter"
    }

    private func commit() {
        guard let targetSeconds = parsedSeconds else { return }
        let chosenTitle = title
        let shouldSave = saveDirectlyToFile
        let editingID = existingChapter?.id
        dismiss()
        Task {
            if let editingID {
                await engine.updateChapter(
                    id: editingID,
                    title: chosenTitle,
                    startTime: targetSeconds,
                    saveImmediately: shouldSave
                )
            } else {
                await engine.addChapter(
                    title: chosenTitle,
                    at: targetSeconds,
                    saveImmediately: shouldSave
                )
            }
        }
    }
}

// MARK: - Save Video Playlist Sheet (Up to 10 Slots)

struct SavePlaylistSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var saveMode: SaveMode = .newSlot
    @State private var selectedReplaceID: UUID?
    @State private var showingBulkBrowser = false
    @FocusState private var isNameFocused: Bool

    private enum SaveMode: String, CaseIterable, Identifiable {
        case newSlot = "New Playlist Slot"
        case replaceExisting = "Replace Existing Slot"

        var id: String { rawValue }
    }

    private var store: SavedPlaylistStore {
        engine.savedPlaylistStore
    }

    private var itemsToSave: [PlaylistItem] {
        engine.pendingItemsForSavedPlaylist ?? engine.playlist
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Save Video Playlist", systemImage: "play.square.stack.fill")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(store.playlists.count) / \(SavedPlaylistStore.maxPlaylists) saved")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            }

            Text("Save \(itemsToSave.count) \(itemsToSave.count == 1 ? "video" : "videos") for instant single-click playback anytime (up to \(SavedPlaylistStore.maxPlaylists) playlists).")
                .font(.callout)
                .foregroundStyle(.secondary)

            if !store.playlists.isEmpty {
                if store.canAddMore {
                    Picker("Destination", selection: $saveMode) {
                        Text("New Slot (\(store.playlists.count + 1) of \(SavedPlaylistStore.maxPlaylists))").tag(SaveMode.newSlot)
                        Text("Update Existing Slot").tag(SaveMode.replaceExisting)
                    }
                    .pickerStyle(.segmented)
                } else {
                    Label(
                        "All \(SavedPlaylistStore.maxPlaylists) playlist slots are full. Choose a slot below to replace:",
                        systemImage: "info.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }

                if !store.canAddMore || saveMode == .replaceExisting {
                    Picker("Replace Slot", selection: $selectedReplaceID) {
                        ForEach(Array(store.playlists.enumerated()), id: \.element.id) { idx, saved in
                            Text("Slot \(idx + 1): \(saved.name) (\(saved.trackCount) videos)")
                                .tag(Optional(saved.id))
                        }
                    }
                    .onChange(of: selectedReplaceID) { _, newID in
                        if let newID, let match = store.playlists.first(where: { $0.id == newID }), name.isEmpty {
                            name = match.name
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Playlist Name")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showingBulkBrowser = true
                    } label: {
                        Label("Bulk Add More…", systemImage: "plus.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                }
                TextField("Movie Night", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(save)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    engine.pendingItemsForSavedPlaylist = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(isReplacing ? "Replace Playlist" : "Save Playlist", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(itemsToSave.isEmpty || (isReplacing && selectedReplaceID == nil))
            }
        }
        .padding(20)
        .frame(width: 460)
        .animation(.snappy(duration: 0.2), value: saveMode)
        .sheet(isPresented: $showingBulkBrowser) {
            BulkAddVideosSheet(
                customTitle: "Add Videos to \(name.isEmpty ? "Playlist" : name)",
                existingKeys: Set(itemsToSave.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString) }),
                onCommit: { picked in
                    guard !picked.isEmpty else { return }
                    var base = engine.pendingItemsForSavedPlaylist ?? engine.playlist
                    let existing = Set(base.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString) })
                    let fresh = picked.filter { !existing.contains(SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString)) }
                    base.append(contentsOf: fresh)
                    engine.pendingItemsForSavedPlaylist = base
                }
            )
            .environment(engine)
        }
        .onAppear {
            name = store.defaultPlaylistName(for: itemsToSave)
            if !store.canAddMore {
                saveMode = .replaceExisting
                selectedReplaceID = engine.activeSavedPlaylistID ?? store.playlists.first?.id
            } else {
                saveMode = .newSlot
                selectedReplaceID = engine.activeSavedPlaylistID ?? store.playlists.first?.id
            }
            isNameFocused = true
        }
    }

    private var isReplacing: Bool {
        !store.canAddMore || saveMode == .replaceExisting
    }

    private func save() {
        let replaceID = isReplacing ? selectedReplaceID : nil
        engine.commitSavedPlaylist(name: name, replacingID: replaceID)
        dismiss()
    }
}

// MARK: - Edit Saved Playlist Sheet (Rename, Reorder, Bulk Add & Bulk Remove)

struct EditSavedPlaylistSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private enum TrackSortCriterion: String, CaseIterable, Identifiable {
        case name = "Name"
        case size = "Size"
        case date = "Date"
        case lastOpened = "Last Opened"

        var id: String { rawValue }
        var label: String { rawValue }

        var defaultAscending: Bool {
            switch self {
            case .name: return true
            case .size, .date, .lastOpened: return false
            }
        }
    }

    private struct TrackSortMetadata: Sendable {
        let fileSize: Int64?
        let fileDate: Date?
        let lastOpenedDate: Date?
    }

    let playlistID: UUID?

    @State private var name: String = ""
    @State private var tracks: [SavedPlaylistTrack] = []
    @State private var selectedTrackIDs: Set<UUID> = []
    @State private var isDropTargeted = false
    @State private var showingBulkBrowser = false
    @State private var showingLibraryBulkPicker = false
    @State private var librarySearchText = ""
    @State private var selectedLibraryPaths: Set<String> = []
    @State private var statusBanner: String?
    @State private var activeSort: TrackSortCriterion?
    @State private var sortAscending = true
    @State private var trackMetadataCache: [UUID: TrackSortMetadata] = [:]
    @State private var isSorting = false
    @State private var sortTask: Task<Void, Never>?
    @State private var bannerDismissTask: Task<Void, Never>?
    @State private var confirmDeletePlaylist = false

    private var savedPlaylist: SavedPlaylist? {
        guard let playlistID else { return nil }
        return engine.savedPlaylistStore.playlists.first { $0.id == playlistID }
    }

    private var existingTrackKeys: Set<String> {
        Set(tracks.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.urlString) })
    }

    private var availableLibraryItems: [LibraryVideoItem] {
        let all = engine.libraryStore.items
        let query = librarySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            return all
        }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
            $0.folderName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Edit Playlist", systemImage: "play.square.stack.fill")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(tracks.count) \(tracks.count == 1 ? "video" : "videos")")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Playlist Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Playlist name", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 6) {
                Button {
                    bulkAddFromOpenPanel()
                } label: {
                    Label("Bulk Add…", systemImage: "plus.rectangle.on.folder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if !engine.libraryStore.items.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showingLibraryBulkPicker.toggle()
                        }
                    } label: {
                        Label(
                            showingLibraryBulkPicker ? "Done" : "Library",
                            systemImage: "checklist"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(showingLibraryBulkPicker ? "Return to playlist videos" : "Bulk add videos from Smart Folder Library")
                }

                Divider()
                    .frame(height: 18)
                    .padding(.horizontal, 2)

                Text("Sort:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                ForEach(TrackSortCriterion.allCases) { criterion in
                    let isActive = activeSort == criterion
                    Button {
                        applySort(criterion)
                    } label: {
                        HStack(spacing: 3) {
                            Text(criterion.label)
                            if isActive {
                                Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(isActive ? .accentColor : nil)
                    .controlSize(.small)
                    .disabled(tracks.count < 2 || showingLibraryBulkPicker)
                    .help("Sort videos by \(criterion.label.lowercased()) (click again to reverse order)")
                }

                if isSorting {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer(minLength: 0)
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showingLibraryBulkPicker {
                libraryBulkPickerSection
            } else {
                playlistTracksSection
            }

            HStack {
                if savedPlaylist != nil {
                    Button("Delete Playlist", role: .destructive) {
                        confirmDeletePlaylist = true
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Changes") {
                    commitChanges()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(
                    playlistID == nil ||
                    tracks.isEmpty ||
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 680, height: 540)
        .animation(.snappy(duration: 0.2), value: statusBanner)
        .animation(.snappy(duration: 0.2), value: showingLibraryBulkPicker)
        .animation(.snappy(duration: 0.16), value: isDropTargeted)
        .confirmationDialog(
            "Delete Playlist “\(savedPlaylist?.name ?? name)”?",
            isPresented: $confirmDeletePlaylist,
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) {
                if let saved = savedPlaylist {
                    engine.deleteSavedPlaylist(saved)
                }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved playlist from VHS. Your video files on disk won’t be touched.")
        }
        .onChange(of: statusBanner) { _, newBanner in
            bannerDismissTask?.cancel()
            guard newBanner != nil else { return }
            bannerDismissTask = Task {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                statusBanner = nil
            }
        }
        .onDisappear {
            sortTask?.cancel()
            bannerDismissTask?.cancel()
        }
        .sheet(isPresented: $showingBulkBrowser) {
            BulkAddVideosSheet(
                customTitle: "Bulk Add to “\(name.isEmpty ? "Playlist" : name)”",
                existingKeys: existingTrackKeys
            ) { items in
                appendUniqueItems(items)
            }
            .environment(engine)
        }
        .onAppear {
            if let saved = savedPlaylist {
                name = saved.name
                tracks = saved.tracks
            }
        }
    }

    private var playlistTracksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Videos — drag rows to reorder, or drop files & folders here")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !selectedTrackIDs.isEmpty {
                    Button(role: .destructive) {
                        tracks.removeAll { selectedTrackIDs.contains($0.id) }
                        selectedTrackIDs.removeAll()
                    } label: {
                        Label("Remove Selected (\(selectedTrackIDs.count))", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
                if !tracks.isEmpty {
                    Button(selectedTrackIDs.count == tracks.count ? "Deselect All" : "Select All") {
                        if selectedTrackIDs.count == tracks.count {
                            selectedTrackIDs.removeAll()
                        } else {
                            selectedTrackIDs = Set(tracks.map(\.id))
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if tracks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No videos in this playlist")
                        .font(.callout.weight(.medium))
                    Text("Click “Bulk Add…” or drop multiple videos here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.04))
                )
            } else {
                List(selection: $selectedTrackIDs) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        HStack(spacing: 8) {
                            Text("\(index + 1)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 22, alignment: .trailing)

                            Image(systemName: track.isNetworkStream ? "globe" : "film")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(track.title)
                                .font(.callout)
                                .lineLimit(1)

                            Spacer(minLength: 6)

                            if let detail = sortDetailLabel(for: track) {
                                Text(detail)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }

                            if let duration = track.duration, duration > 0 {
                                Text(TimeFormatter.string(from: duration))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Button {
                                tracks.removeAll { $0.id == track.id }
                                selectedTrackIDs.remove(track.id)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove “\(track.title)”")
                        }
                        .padding(.vertical, 2)
                        .tag(track.id)
                    }
                    .onMove { source, destination in
                        tracks.move(fromOffsets: source, toOffset: destination)
                        activeSort = nil
                    }
                }
                .listStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let items = engine.expandMediaURLsToItems(urls)
            appendUniqueItems(items)
            return !items.isEmpty
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }

    private var libraryBulkPickerSection: some View {
        let items = availableLibraryItems
        let selectableItems = items.filter { !existingTrackKeys.contains($0.canonicalPath) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Filter library videos…", text: $librarySearchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))

                Button(selectedLibraryPaths.count == selectableItems.count && !selectableItems.isEmpty ? "Deselect All" : "Select All") {
                    if selectedLibraryPaths.count == selectableItems.count && !selectableItems.isEmpty {
                        selectedLibraryPaths.removeAll()
                    } else {
                        selectedLibraryPaths = Set(selectableItems.map(\.canonicalPath))
                    }
                }
                .controlSize(.small)
                .disabled(selectableItems.isEmpty)

                Button("Add Selected (\(selectedLibraryPaths.count))") {
                    let chosen = engine.libraryStore.items
                        .filter { selectedLibraryPaths.contains($0.canonicalPath) }
                        .map {
                            PlaylistItem(
                                url: $0.url,
                                title: $0.title,
                                duration: $0.duration > 0 ? $0.duration : nil
                            )
                        }
                    appendUniqueItems(chosen)
                    selectedLibraryPaths.removeAll()
                    showingLibraryBulkPicker = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selectedLibraryPaths.isEmpty)
            }

            List(items) { item in
                let alreadyInPlaylist = existingTrackKeys.contains(item.canonicalPath)
                let isChecked = selectedLibraryPaths.contains(item.canonicalPath)

                Button {
                    guard !alreadyInPlaylist else { return }
                    if isChecked {
                        selectedLibraryPaths.remove(item.canonicalPath)
                    } else {
                        selectedLibraryPaths.insert(item.canonicalPath)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(
                            systemName: alreadyInPlaylist
                                ? "checkmark.circle.fill"
                                : (isChecked ? "checkmark.square.fill" : "square")
                        )
                        .foregroundStyle(
                            alreadyInPlaylist
                                ? Color.secondary.opacity(0.6)
                                : (isChecked ? Color.accentColor : Color.secondary)
                        )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.callout)
                                .foregroundStyle(alreadyInPlaylist ? .secondary : .primary)
                                .lineLimit(1)
                            Text(alreadyInPlaylist ? "Already in playlist • \(item.folderName)" : item.folderName)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }

                        Spacer()

                        if item.duration > 0 {
                            Text(TimeFormatter.string(from: item.duration))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(alreadyInPlaylist)
            }
            .listStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bulkAddFromOpenPanel() {
        showingBulkBrowser = true
    }

    private func applySort(_ criterion: TrackSortCriterion) {
        if activeSort == criterion {
            sortAscending.toggle()
        } else {
            activeSort = criterion
            sortAscending = criterion.defaultAscending
        }
        sortTracks(by: criterion, ascending: sortAscending)
    }

    private func sortTracks(by criterion: TrackSortCriterion, ascending: Bool) {
        guard tracks.count > 1 else { return }

        sortTask?.cancel()

        if criterion == .name {
            isSorting = false
            applySortOrdering(criterion: criterion, ascending: ascending, metadata: trackMetadataCache)
            return
        }

        // Snapshot MainActor store state up front, then resolve bookmarks, filesystem attributes,
        // and Spotlight last-used dates off the main thread.
        var recentByKey: [String: Date] = [:]
        for recent in engine.recents {
            let key = SavedPlaylistStore.canonicalTrackKey(urlString: recent.urlString)
            if let existing = recentByKey[key] {
                recentByKey[key] = max(existing, recent.lastPlayedAt)
            } else {
                recentByKey[key] = recent.lastPlayedAt
            }
        }

        var librarySizeByKey: [String: Int64] = [:]
        var libraryDateByKey: [String: Date] = [:]
        for item in engine.libraryStore.items {
            if item.fileSize > 0 {
                librarySizeByKey[item.canonicalPath] = item.fileSize
            }
            libraryDateByKey[item.canonicalPath] = item.modifiedAt
        }

        var profileDateByKey: [String: Date] = [:]
        for (urlKey, profile) in engine.profileStore.fileProfiles {
            profileDateByKey[urlKey] = profile.updatedAt
        }

        struct TrackProbeInput: Sendable {
            let id: UUID
            let urlString: String
            let canonicalKey: String
            let bookmarkData: Data?
        }

        let inputs = tracks.map { track in
            TrackProbeInput(
                id: track.id,
                urlString: track.urlString,
                canonicalKey: SavedPlaylistStore.canonicalTrackKey(urlString: track.urlString),
                bookmarkData: track.bookmarkData
            )
        }

        isSorting = true
        sortTask = Task {
            let computed = await Task.detached(priority: .userInitiated) { () -> [UUID: TrackSortMetadata] in
                let resourceKeys: Set<URLResourceKey> = [
                    .fileSizeKey,
                    .contentModificationDateKey,
                    .creationDateKey,
                    .contentAccessDateKey
                ]
                var updated: [UUID: TrackSortMetadata] = [:]
                for input in inputs {
                    if Task.isCancelled { break }
                    var resolvedURL: URL?
                    if let data = input.bookmarkData {
                        var isStale = false
                        resolvedURL = try? URL(
                            resolvingBookmarkData: data,
                            options: .withSecurityScope,
                            relativeTo: nil,
                            bookmarkDataIsStale: &isStale
                        )
                    }
                    if resolvedURL == nil {
                        resolvedURL = URL(string: input.urlString)
                    }

                    var fileSize: Int64? = librarySizeByKey[input.canonicalKey]
                    var fileDate: Date? = libraryDateByKey[input.canonicalKey]
                    var explicitOpenedDates: [Date] = []
                    if let recentDate = recentByKey[input.canonicalKey] {
                        explicitOpenedDates.append(recentDate)
                    }
                    if let profileDate = profileDateByKey[input.canonicalKey] {
                        explicitOpenedDates.append(profileDate)
                    }

                    var accessDateFallback: Date?
                    if let url = resolvedURL, url.isFileURL {
                        let stdKey = url.standardizedFileURL.path(percentEncoded: false)
                        if let stdProfileDate = profileDateByKey[stdKey] {
                            explicitOpenedDates.append(stdProfileDate)
                        }
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer {
                            if accessed {
                                url.stopAccessingSecurityScopedResource()
                            }
                        }

                        if let values = try? url.resourceValues(forKeys: resourceKeys) {
                            if let size = values.fileSize {
                                fileSize = Int64(size)
                            }
                            if let modDate = values.contentModificationDate ?? values.creationDate {
                                fileDate = modDate
                            }
                            accessDateFallback = values.contentAccessDate
                        }

                        if let spotlightDate = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date {
                            explicitOpenedDates.append(spotlightDate)
                        }
                    }

                    let lastOpened = explicitOpenedDates.max() ?? accessDateFallback
                    updated[input.id] = TrackSortMetadata(
                        fileSize: fileSize,
                        fileDate: fileDate,
                        lastOpenedDate: lastOpened
                    )
                }
                return updated
            }.value

            guard !Task.isCancelled else { return }
            trackMetadataCache = computed
            isSorting = false
            applySortOrdering(criterion: criterion, ascending: ascending, metadata: computed)
        }
    }

    private func applySortOrdering(
        criterion: TrackSortCriterion,
        ascending: Bool,
        metadata: [UUID: TrackSortMetadata]
    ) {
        tracks.sort { lhs, rhs in
            switch criterion {
            case .name:
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                if cmp == .orderedSame { return lhs.id.uuidString < rhs.id.uuidString }
                return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)

            case .size:
                let lVal = metadata[lhs.id]?.fileSize
                let rVal = metadata[rhs.id]?.fileSize
                switch (lVal, rVal) {
                case let (l?, r?) where l != r:
                    return ascending ? (l < r) : (l > r)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }

            case .date:
                let lVal = metadata[lhs.id]?.fileDate
                let rVal = metadata[rhs.id]?.fileDate
                switch (lVal, rVal) {
                case let (l?, r?) where l != r:
                    return ascending ? (l < r) : (l > r)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }

            case .lastOpened:
                let lVal = metadata[lhs.id]?.lastOpenedDate
                let rVal = metadata[rhs.id]?.lastOpenedDate
                switch (lVal, rVal) {
                case let (l?, r?) where l != r:
                    return ascending ? (l < r) : (l > r)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            }
        }

        let orderText: String
        switch criterion {
        case .name:
            orderText = ascending ? "A–Z" : "Z–A"
        case .size:
            orderText = ascending ? "Smallest first" : "Largest first"
        case .date:
            orderText = ascending ? "Oldest first" : "Newest first"
        case .lastOpened:
            orderText = ascending ? "Least recent first" : "Most recent first"
        }
        statusBanner = "Sorted by \(criterion.label) (\(orderText))"
    }

    private func sortDetailLabel(for track: SavedPlaylistTrack) -> String? {
        guard let activeSort, let meta = trackMetadataCache[track.id] else { return nil }
        switch activeSort {
        case .name:
            return nil
        case .size:
            guard let size = meta.fileSize, size > 0 else { return "—" }
            return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        case .date:
            guard let date = meta.fileDate else { return "—" }
            return date.formatted(date: .abbreviated, time: .omitted)
        case .lastOpened:
            guard let date = meta.lastOpenedDate else { return "Never" }
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    private func appendUniqueItems(_ items: [PlaylistItem]) {
        guard !items.isEmpty else { return }
        var keys = existingTrackKeys
        var added = 0
        var skipped = 0
        for item in items {
            let key = SavedPlaylistStore.canonicalTrackKey(urlString: item.url.absoluteString)
            if keys.contains(key) {
                skipped += 1
                continue
            }
            keys.insert(key)
            tracks.append(SavedPlaylistTrack(from: item))
            added += 1
        }
        if added > 0, let activeSort {
            sortTracks(by: activeSort, ascending: sortAscending)
        }
        if added > 0 {
            let suffix = skipped > 0 ? " (\(skipped) already in playlist)" : ""
            statusBanner = "Added \(added) \(added == 1 ? "video" : "videos")\(suffix)"
        } else if skipped > 0 {
            statusBanner = "All \(skipped) selected \(skipped == 1 ? "video is" : "videos are") already in this playlist"
        }
    }

    private func commitChanges() {
        guard let playlistID else { return }
        engine.saveEditedPlaylist(id: playlistID, name: name, tracks: tracks)
        dismiss()
    }
}

// MARK: - Bulk Video Multi-Select Picker Sheet (Click-to-Toggle Across Folders)

struct BulkAddVideosSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private enum Mode {
        case newSavedPlaylist
        case existingSavedPlaylist(UUID)
        case custom(title: String, existingKeys: Set<String>, onCommit: ([PlaylistItem]) -> Void)
    }

    private struct FolderEntry: Identifiable, Hashable, Sendable {
        let url: URL
        let name: String
        let isDirectory: Bool
        let fileSize: Int64

        var id: String { url.standardizedFileURL.path(percentEncoded: false) }
        var canonicalKey: String { url.standardizedFileURL.path(percentEncoded: false) }
    }

    private struct QuickLocation: Identifiable {
        let id: String
        let title: String
        let icon: String
        let url: URL
    }

    private let mode: Mode

    @State private var currentDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var entries: [FolderEntry] = []
    @State private var isLoadingDirectory = false
    @State private var directoryLoadTask: Task<Void, Never>?
    @State private var directoryLoadError: String?
    @State private var searchText = ""
    @State private var selectedItems: [PlaylistItem] = []
    @State private var selectedKeys: Set<String> = []
    @State private var selectedFolders: [FolderEntry] = []
    @State private var selectedFolderKeys: Set<String> = []
    @State private var playlistName = ""
    @State private var selectedReplaceID: UUID?
    @State private var isDropTargeted = false
    @State private var createdPlaylistID: UUID?
    @State private var sessionAddedKeys: Set<String> = []
    @State private var sessionAddedCount = 0
    @State private var lastAddedBanner: String?
    @State private var addedFolderIDs: Set<String> = []

    init(target: BulkAddTarget) {
        switch target {
        case .newSavedPlaylist:
            self.mode = .newSavedPlaylist
        case .existingSavedPlaylist(let id):
            self.mode = .existingSavedPlaylist(id)
        }
    }

    init(customTitle: String, existingKeys: Set<String>, onCommit: @escaping ([PlaylistItem]) -> Void) {
        self.mode = .custom(title: customTitle, existingKeys: existingKeys, onCommit: onCommit)
    }

    private var activeSavedPlaylistID: UUID? {
        switch mode {
        case .existingSavedPlaylist(let id):
            return id
        case .newSavedPlaylist:
            return createdPlaylistID
        case .custom:
            return nil
        }
    }

    private var targetSavedPlaylist: SavedPlaylist? {
        guard let id = activeSavedPlaylistID else { return nil }
        return engine.savedPlaylistStore.playlists.first { $0.id == id }
    }

    private var isCreatingNew: Bool {
        if case .newSavedPlaylist = mode, createdPlaylistID == nil { return true }
        return false
    }

    private var needsSlotReplacement: Bool {
        isCreatingNew && !engine.savedPlaylistStore.canAddMore
    }

    private var alreadyIncludedKeys: Set<String> {
        var keys = sessionAddedKeys
        switch mode {
        case .newSavedPlaylist:
            if let tracks = targetSavedPlaylist?.tracks {
                keys.formUnion(tracks.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.urlString) })
            }
        case .existingSavedPlaylist:
            if let tracks = targetSavedPlaylist?.tracks {
                keys.formUnion(tracks.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.urlString) })
            }
        case .custom(_, let existingKeys, _):
            keys.formUnion(existingKeys)
        }
        return keys
    }

    private var headerTitle: String {
        switch mode {
        case .newSavedPlaylist:
            if let created = targetSavedPlaylist {
                return "Add Videos to “\(created.name)”"
            }
            return "New Saved Playlist"
        case .existingSavedPlaylist:
            return "Add Videos to “\(targetSavedPlaylist?.name ?? "Playlist")”"
        case .custom(let title, _, _):
            return title
        }
    }

    private var selectionSummaryBadgeText: String {
        let folderCount = selectedFolders.count
        let fileCount = selectedItems.count
        if folderCount > 0 && fileCount > 0 {
            return "\(folderCount) \(folderCount == 1 ? "folder" : "folders"), \(fileCount) \(fileCount == 1 ? "video" : "videos") selected"
        }
        if folderCount > 0 {
            return "\(folderCount) \(folderCount == 1 ? "folder" : "folders") selected"
        }
        return "\(fileCount) selected"
    }

    private var hasAnyPendingSelection: Bool {
        !selectedItems.isEmpty || !selectedFolders.isEmpty
    }

    private var primaryButtonTitle: String {
        let fileCount = selectedItems.count
        let folderCount = selectedFolders.count
        if isCreatingNew {
            let base = needsSlotReplacement ? "Replace Playlist" : "Create Playlist"
            if folderCount > 0 && fileCount > 0 {
                return "\(base) (\(folderCount)F + \(fileCount)V)"
            } else if folderCount > 0 {
                return "\(base) (\(folderCount) \(folderCount == 1 ? "Folder" : "Folders"))"
            } else if fileCount > 0 {
                return "\(base) (\(fileCount))"
            }
            return base
        }
        if folderCount > 0 && fileCount > 0 {
            return "Add \(folderCount) \(folderCount == 1 ? "Folder" : "Folders") + \(fileCount) \(fileCount == 1 ? "Video" : "Videos")"
        }
        if folderCount > 0 {
            return "Add All from \(folderCount) \(folderCount == 1 ? "Folder" : "Folders")"
        }
        if fileCount == 0 { return "Add Videos" }
        return "Add \(fileCount) \(fileCount == 1 ? "Video" : "Videos")"
    }

    private var quickLocations: [QuickLocation] {
        var locations: [QuickLocation] = []
        var seenPaths = Set<String>()

        func appendLocation(title: String, icon: String, url: URL?) {
            guard let url else { return }
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard !seenPaths.contains(path),
                  FileManager.default.fileExists(atPath: path) else { return }
            seenPaths.insert(path)
            locations.append(QuickLocation(id: path, title: title, icon: icon, url: url))
        }

        for folder in engine.libraryStore.watchedFolders {
            appendLocation(title: folder.name, icon: "folder.badge.gearshape", url: URL(fileURLWithPath: folder.path))
        }
        appendLocation(
            title: "Movies",
            icon: "film",
            url: FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        )
        appendLocation(
            title: "Downloads",
            icon: "arrow.down.circle",
            url: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        )
        appendLocation(
            title: "Desktop",
            icon: "menubar.dock.rectangle",
            url: FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        )
        appendLocation(
            title: "Home",
            icon: "house",
            url: FileManager.default.homeDirectoryForCurrentUser
        )

        return locations
    }

    private var filteredEntries: [FolderEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var visibleFolders: [FolderEntry] {
        filteredEntries.filter(\.isDirectory)
    }

    private var selectableVisibleFiles: [FolderEntry] {
        let already = alreadyIncludedKeys
        return filteredEntries.filter { !$0.isDirectory && !already.contains($0.canonicalKey) }
    }

    private var allVisibleEntriesSelected: Bool {
        let folders = visibleFolders
        let files = selectableVisibleFiles
        guard !folders.isEmpty || !files.isEmpty else { return false }
        let foldersSelected = folders.allSatisfy { selectedFolderKeys.contains($0.canonicalKey) }
        let filesSelected = files.allSatisfy { selectedKeys.contains($0.canonicalKey) }
        return foldersSelected && filesSelected
    }

    private var canAddAll: Bool {
        !selectedFolders.isEmpty ||
            !selectedItems.isEmpty ||
            !visibleFolders.isEmpty ||
            !selectableVisibleFiles.isEmpty
    }

    private var addAllHelpText: String {
        if !selectedFolders.isEmpty {
            return "Immediately add all video files from the \(selectedFolders.count) selected \(selectedFolders.count == 1 ? "folder" : "folders")"
        }
        if !visibleFolders.isEmpty {
            return "Immediately add all video files from all \(visibleFolders.count) \(visibleFolders.count == 1 ? "folder" : "folders") in this view"
        }
        return "Immediately add all selected or visible video files"
    }

    private var canGoUp: Bool {
        let parent = currentDirectory.deletingLastPathComponent()
        return parent.standardizedFileURL != currentDirectory.standardizedFileURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.title3.weight(.semibold))
                    Text("Check multiple folders or videos (kept across folders), then click Add All to import every video from them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(selectionSummaryBadgeText)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            }

            if isCreatingNew {
                HStack(spacing: 10) {
                    TextField("Playlist name (auto-named if left blank)", text: $playlistName)
                        .textFieldStyle(.roundedBorder)

                    if needsSlotReplacement {
                        Picker("Replace Slot", selection: $selectedReplaceID) {
                            ForEach(Array(engine.savedPlaylistStore.playlists.enumerated()), id: \.element.id) { idx, saved in
                                Text("Slot \(idx + 1): \(saved.name)").tag(Optional(saved.id))
                            }
                        }
                        .frame(width: 210)
                    }
                }
            }

            // Quick location bar
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(quickLocations) { loc in
                            let isCurrent = currentDirectory.standardizedFileURL.path(percentEncoded: false) == loc.id
                            Button {
                                navigate(to: loc.url)
                            } label: {
                                Label(loc.title, systemImage: loc.icon)
                                    .font(.caption.weight(isCurrent ? .semibold : .medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule().fill(
                                            isCurrent
                                                ? Color.accentColor.opacity(0.22)
                                                : Color.primary.opacity(0.07)
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    let chosenFolders = engine.pickFoldersFromOpenPanel(startingAt: currentDirectory)
                    guard !chosenFolders.isEmpty else { return }
                    for folder in chosenFolders {
                        _ = folder.startAccessingSecurityScopedResource()
                    }
                    if chosenFolders.count == 1, let single = chosenFolders.first {
                        navigate(to: single)
                    } else if let first = chosenFolders.first {
                        navigate(to: first.deletingLastPathComponent())
                        addFoldersToSelection(chosenFolders)
                    }
                } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open a folder, or ⌘/⇧-select multiple folders to add all their videos")
            }

            // Two-pane browser + selected basket
            HStack(spacing: 12) {
                // Left pane: Folder browser with click-to-check folders & files
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Button {
                            navigate(to: currentDirectory.deletingLastPathComponent())
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!canGoUp)
                        .help("Go to parent folder")

                        Text(currentDirectory.lastPathComponent.isEmpty ? "/" : currentDirectory.lastPathComponent)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(currentDirectory.path(percentEncoded: false))

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField("Filter…", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.caption)
                                .frame(width: 96)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))

                        Button(allVisibleEntriesSelected ? "Deselect All" : "Select All") {
                            toggleAllVisibleEntries()
                        }
                        .controlSize(.small)
                        .disabled(visibleFolders.isEmpty && selectableVisibleFiles.isEmpty)

                        Button("Add All") {
                            addAllFromSelectedOrVisibleFolders()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canAddAll)
                        .help(addAllHelpText)
                    }

                    if isLoadingDirectory {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                            Text("Reading “\(currentDirectory.lastPathComponent)”…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    } else if let directoryLoadError {
                        VStack(spacing: 10) {
                            Image(systemName: "folder.badge.questionmark")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                            Text(directoryLoadError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Choose Folder…") {
                                if let folder = engine.pickFolderFromOpenPanel(startingAt: currentDirectory) {
                                    _ = folder.startAccessingSecurityScopedResource()
                                    navigate(to: folder)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    } else if filteredEntries.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "film")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                            Text(searchText.isEmpty ? "No videos or folders here" : "No matching files")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("Open another folder above or drop videos into the Selected list on the right.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    } else {
                        List(filteredEntries) { entry in
                            if entry.isDirectory {
                                folderRow(entry)
                            } else {
                                mediaFileRow(entry)
                            }
                        }
                        .listStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Right pane: Persistent selected basket (folders + individual files)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Selected (\(selectedFolders.count + selectedItems.count))")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        if hasAnyPendingSelection {
                            Button("Clear") {
                                selectedFolders.removeAll()
                                selectedFolderKeys.removeAll()
                                selectedItems.removeAll()
                                selectedKeys.removeAll()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }

                    if !hasAnyPendingSelection {
                        VStack(spacing: 8) {
                            Image(systemName: "checklist")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                            Text("Nothing selected yet")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("Check multiple folders or files on the left, then click Add All.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    } else {
                        List {
                            if !selectedFolders.isEmpty {
                                Section("Folders (\(selectedFolders.count))") {
                                    ForEach(selectedFolders) { folder in
                                        HStack(spacing: 6) {
                                            Image(systemName: "folder.fill")
                                                .font(.caption)
                                                .foregroundStyle(Color.accentColor)

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(folder.name)
                                                    .font(.caption.weight(.semibold))
                                                    .lineLimit(1)
                                                Text("All videos in folder")
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 4)

                                            Button {
                                                removeSelectedFolder(folder)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.vertical, 1)
                                    }
                                }
                            }

                            if !selectedItems.isEmpty {
                                Section(selectedFolders.isEmpty ? "Videos (\(selectedItems.count))" : "Individual Videos (\(selectedItems.count))") {
                                    ForEach(Array(selectedItems.enumerated()), id: \.element.id) { index, item in
                                        HStack(spacing: 6) {
                                            Text("\(index + 1)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                                .frame(width: 18, alignment: .trailing)

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.caption.weight(.medium))
                                                    .lineLimit(1)
                                                if item.url.isFileURL {
                                                    Text(item.url.deletingLastPathComponent().lastPathComponent)
                                                        .font(.caption2)
                                                        .foregroundStyle(.tertiary)
                                                        .lineLimit(1)
                                                }
                                            }

                                            Spacer(minLength: 4)

                                            Button {
                                                removeSelected(item)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.vertical, 1)
                                    }
                                    .onMove { source, destination in
                                        selectedItems.move(fromOffsets: source, toOffset: destination)
                                    }
                                }
                            }
                        }
                        .listStyle(.bordered)
                    }
                }
                .frame(width: 245)
                .frame(maxHeight: .infinity)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    let items = engine.expandMediaURLsToItems(urls)
                    addItemsToSelection(items)
                    return !items.isEmpty
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
            }

            // Inline confirmation banner after adding a batch
            if let lastAddedBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(lastAddedBanner)
                        .font(.caption.weight(.medium))
                    Spacer()
                    if sessionAddedCount > 0 {
                        Text("\(sessionAddedCount) added this session")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.green.opacity(0.12))
                )
            }

            // Footer
            HStack {
                Button {
                    let picked = engine.pickMediaItemsFromOpenPanel(
                        message: "Select videos or folders to add to your selection"
                    )
                    addItemsToSelection(picked)
                } label: {
                    Label("Add via Finder…", systemImage: "macwindow")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if sessionAddedCount > 0 && !hasAnyPendingSelection {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(sessionAddedCount > 0 ? "Done" : "Cancel", role: sessionAddedCount > 0 ? nil : .cancel) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                if !hasAnyPendingSelection && sessionAddedCount > 0 {
                    Button(primaryButtonTitle) {
                        commit()
                    }
                    .buttonStyle(.bordered)
                    .disabled(true)
                } else {
                    Button(primaryButtonTitle) {
                        commit()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasAnyPendingSelection || (needsSlotReplacement && selectedReplaceID == nil))
                }
            }
        }
        .padding(20)
        .frame(width: 820, height: 550)
        .animation(.snappy(duration: 0.2), value: lastAddedBanner)
        .animation(.snappy(duration: 0.16), value: isDropTargeted)
        .onAppear {
            let initialDir = quickLocations.first?.url ?? FileManager.default.homeDirectoryForCurrentUser
            navigate(to: initialDir)
            if needsSlotReplacement {
                selectedReplaceID = engine.savedPlaylistStore.playlists.first?.id
            }
        }
        .onDisappear {
            directoryLoadTask?.cancel()
        }
    }

    private func folderRow(_ entry: FolderEntry) -> some View {
        let wasAdded = addedFolderIDs.contains(entry.id)
        let isSelected = selectedFolderKeys.contains(entry.canonicalKey)

        return HStack(spacing: 8) {
            Button {
                toggleFolderSelection(entry)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(isSelected ? "Unselect folder “\(entry.name)”" : "Select folder “\(entry.name)” for Add All")

            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(entry.name)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                navigate(to: entry.url)
            }

            Button {
                quickAddFolder(entry)
            } label: {
                Image(systemName: wasAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(.callout)
                    .foregroundStyle(wasAdded ? Color.green : Color.accentColor)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(
                wasAdded
                    ? "Videos from “\(entry.name)” added — click to check for any remaining videos"
                    : "Immediately add all videos inside “\(entry.name)”"
            )
        }
        .padding(.vertical, 2)
    }

    private func mediaFileRow(_ entry: FolderEntry) -> some View {
        let alreadyInPlaylist = alreadyIncludedKeys.contains(entry.canonicalKey)
        let isSelected = selectedKeys.contains(entry.canonicalKey)
        let ext = entry.url.pathExtension.uppercased()

        return Button {
            guard !alreadyInPlaylist else { return }
            toggleFileSelection(entry)
        } label: {
            HStack(spacing: 8) {
                Image(
                    systemName: alreadyInPlaylist
                        ? "checkmark.circle.fill"
                        : (isSelected ? "checkmark.square.fill" : "square")
                )
                .font(.system(size: 15))
                .foregroundStyle(
                    alreadyInPlaylist
                        ? Color.secondary.opacity(0.55)
                        : (isSelected ? Color.accentColor : Color.secondary)
                )
                .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.url.deletingPathExtension().lastPathComponent)
                        .font(.callout.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(alreadyInPlaylist ? .secondary : .primary)
                        .lineLimit(1)

                    if alreadyInPlaylist {
                        Text("Already in playlist")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 6)

                if !ext.isEmpty {
                    Text(ext)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
                }

                if entry.fileSize > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 50, alignment: .trailing)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(alreadyInPlaylist)
    }

    private func navigate(to directory: URL) {
        currentDirectory = directory
        searchText = ""
        directoryLoadError = nil
        directoryLoadTask?.cancel()
        isLoadingDirectory = true

        let mediaExtensions = PlayerEngine.mediaExtensions
        directoryLoadTask = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[FolderEntry], Error> in
                let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isPackageKey]
                do {
                    let rawURLs = try FileManager.default.contentsOfDirectory(
                        at: directory,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles]
                    )
                    var folders: [FolderEntry] = []
                    var files: [FolderEntry] = []

                    for url in rawURLs {
                        if Task.isCancelled { return .success([]) }
                        let values = try? url.resourceValues(forKeys: Set(keys))
                        let isDir = (values?.isDirectory == true) && (values?.isPackage != true)
                        if isDir {
                            folders.append(FolderEntry(url: url, name: url.lastPathComponent, isDirectory: true, fileSize: 0))
                        } else {
                            let ext = url.pathExtension.lowercased()
                            if mediaExtensions.contains(ext) {
                                files.append(
                                    FolderEntry(
                                        url: url,
                                        name: url.lastPathComponent,
                                        isDirectory: false,
                                        fileSize: Int64(values?.fileSize ?? 0)
                                    )
                                )
                            }
                        }
                    }

                    folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return .success(folders + files)
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }
            isLoadingDirectory = false
            switch result {
            case .success(let loaded):
                entries = loaded
            case .failure(let error):
                entries = []
                directoryLoadError = "Couldn’t read “\(directory.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
    }

    private func toggleFolderSelection(_ entry: FolderEntry) {
        let key = entry.canonicalKey
        if selectedFolderKeys.contains(key) {
            selectedFolderKeys.remove(key)
            selectedFolders.removeAll { $0.canonicalKey == key }
        } else {
            selectedFolderKeys.insert(key)
            selectedFolders.append(entry)
        }
    }

    private func addFoldersToSelection(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let entry = FolderEntry(
                url: url,
                name: url.lastPathComponent.isEmpty ? url.path(percentEncoded: false) : url.lastPathComponent,
                isDirectory: true,
                fileSize: 0
            )
            if !selectedFolderKeys.contains(entry.canonicalKey) {
                selectedFolderKeys.insert(entry.canonicalKey)
                selectedFolders.append(entry)
            }
        }
    }

    private func removeSelectedFolder(_ folder: FolderEntry) {
        selectedFolderKeys.remove(folder.canonicalKey)
        selectedFolders.removeAll { $0.canonicalKey == folder.canonicalKey }
    }

    private func toggleFileSelection(_ entry: FolderEntry) {
        let key = entry.canonicalKey
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
            selectedItems.removeAll { SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString) == key }
        } else {
            selectedKeys.insert(key)
            selectedItems.append(PlaylistItem(url: entry.url))
        }
    }

    private func toggleAllVisibleEntries() {
        let folders = visibleFolders
        let files = selectableVisibleFiles
        guard !folders.isEmpty || !files.isEmpty else { return }

        if allVisibleEntriesSelected {
            let folderRemoveKeys = Set(folders.map(\.canonicalKey))
            selectedFolderKeys.subtract(folderRemoveKeys)
            selectedFolders.removeAll { folderRemoveKeys.contains($0.canonicalKey) }

            let fileRemoveKeys = Set(files.map(\.canonicalKey))
            selectedKeys.subtract(fileRemoveKeys)
            selectedItems.removeAll {
                fileRemoveKeys.contains(SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString))
            }
        } else {
            for folder in folders where !selectedFolderKeys.contains(folder.canonicalKey) {
                selectedFolderKeys.insert(folder.canonicalKey)
                selectedFolders.append(folder)
            }
            for file in files where !selectedKeys.contains(file.canonicalKey) {
                selectedKeys.insert(file.canonicalKey)
                selectedItems.append(PlaylistItem(url: file.url))
            }
        }
    }

    private func addItemsToSelection(_ items: [PlaylistItem]) {
        let already = alreadyIncludedKeys
        for item in items {
            let key = SavedPlaylistStore.canonicalTrackKey(urlString: item.url.absoluteString)
            guard !already.contains(key), !selectedKeys.contains(key) else { continue }
            selectedKeys.insert(key)
            selectedItems.append(item)
        }
    }

    private func removeSelected(_ item: PlaylistItem) {
        let key = SavedPlaylistStore.canonicalTrackKey(urlString: item.url.absoluteString)
        selectedKeys.remove(key)
        selectedItems.removeAll { $0.id == item.id }
    }

    /// Expands all video files from all selected folders (or all visible folders & files if none are checked)
    /// and immediately adds them in one click.
    private func addAllFromSelectedOrVisibleFolders() {
        let targetFolders: [FolderEntry]
        let extraDirectItems: [PlaylistItem]
        let clearAllSelectionsOnCommit: Bool

        if hasAnyPendingSelection {
            targetFolders = selectedFolders
            extraDirectItems = selectedItems
            clearAllSelectionsOnCommit = true
        } else {
            targetFolders = visibleFolders
            extraDirectItems = selectableVisibleFiles.map { PlaylistItem(url: $0.url) }
            clearAllSelectionsOnCommit = false
        }

        let expandedFromFolders = targetFolders.isEmpty
            ? []
            : engine.expandMediaURLsToItems(targetFolders.map(\.url))

        let combinedCandidates = expandedFromFolders + extraDirectItems
        guard !combinedCandidates.isEmpty else {
            if targetFolders.count == 1, let only = targetFolders.first {
                lastAddedBanner = "No videos found inside “\(only.name)”."
            } else if !targetFolders.isEmpty {
                lastAddedBanner = "No videos found inside the \(targetFolders.count) folders."
            } else {
                lastAddedBanner = "No videos found to add."
            }
            return
        }

        let already = alreadyIncludedKeys
        var seen = Set<String>()
        let fresh = combinedCandidates.filter { item in
            let key = SavedPlaylistStore.canonicalTrackKey(urlString: item.url.absoluteString)
            guard !already.contains(key), !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }

        let folderLabel: String? = {
            if targetFolders.count == 1, let only = targetFolders.first, extraDirectItems.isEmpty {
                return only.name
            } else if targetFolders.count > 1 {
                return "\(targetFolders.count) folders"
            }
            return nil
        }()

        guard !fresh.isEmpty else {
            for folder in targetFolders {
                addedFolderIDs.insert(folder.id)
            }
            if clearAllSelectionsOnCommit {
                selectedFolders.removeAll()
                selectedFolderKeys.removeAll()
                selectedItems.removeAll()
                selectedKeys.removeAll()
            }
            if targetFolders.count > 1 {
                lastAddedBanner = "All videos across the \(targetFolders.count) folders are already added."
            } else if let only = targetFolders.first {
                lastAddedBanner = "All videos in “\(only.name)” are already added."
            } else {
                lastAddedBanner = "All visible videos are already added."
            }
            return
        }

        if commitBatch(fresh, folderName: folderLabel, clearAllSelected: clearAllSelectionsOnCommit) {
            for folder in targetFolders {
                addedFolderIDs.insert(folder.id)
            }
            if clearAllSelectionsOnCommit {
                selectedFolders.removeAll()
                selectedFolderKeys.removeAll()
            }
        }
    }

    private func quickAddFolder(_ entry: FolderEntry) {
        let expanded = engine.expandMediaURLsToItems([entry.url])
        guard !expanded.isEmpty else {
            lastAddedBanner = "No videos found inside “\(entry.name)”."
            return
        }

        let already = alreadyIncludedKeys
        var seen = Set<String>()
        let fresh = expanded.filter { item in
            let key = SavedPlaylistStore.canonicalTrackKey(urlString: item.url.absoluteString)
            guard !already.contains(key), !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }

        guard !fresh.isEmpty else {
            addedFolderIDs.insert(entry.id)
            removeSelectedFolder(entry)
            lastAddedBanner = "All videos in “\(entry.name)” are already in this playlist."
            return
        }

        if commitBatch(fresh, folderName: entry.name, clearAllSelected: false) {
            addedFolderIDs.insert(entry.id)
            removeSelectedFolder(entry)
        }
    }

    private func commit() {
        guard hasAnyPendingSelection else { return }
        if !selectedFolders.isEmpty {
            addAllFromSelectedOrVisibleFolders()
        } else {
            _ = commitBatch(selectedItems, folderName: nil, clearAllSelected: true)
        }
    }

    @discardableResult
    private func commitBatch(_ batch: [PlaylistItem], folderName: String?, clearAllSelected: Bool) -> Bool {
        guard !batch.isEmpty else { return false }
        let batchKeys = Set(batch.map { SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString) })
        let sourceSuffix = folderName.map { " from “\($0)”" } ?? ""

        func finalizeSelectionAfterCommit() {
            sessionAddedKeys.formUnion(batchKeys)
            if clearAllSelected {
                selectedItems.removeAll()
                selectedKeys.removeAll()
            } else {
                selectedKeys.subtract(batchKeys)
                selectedItems.removeAll {
                    batchKeys.contains(SavedPlaylistStore.canonicalTrackKey(urlString: $0.url.absoluteString))
                }
            }
        }

        switch mode {
        case .newSavedPlaylist:
            if let existingID = createdPlaylistID {
                let added = engine.commitBulkAddToSavedPlaylist(id: existingID, items: batch)
                finalizeSelectionAfterCommit()
                sessionAddedCount += added
                let label = added == 1 ? "1 video" : "\(added) videos"
                lastAddedBanner = added > 0
                    ? "Added \(label)\(sourceSuffix) — select another folder to add more, or click Done."
                    : "All videos\(sourceSuffix) were already in this playlist."
                return true
            } else {
                guard !needsSlotReplacement || selectedReplaceID != nil else {
                    lastAddedBanner = "Choose a playlist slot to replace first."
                    return false
                }
                let finalName = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved: String
                if !finalName.isEmpty {
                    resolved = finalName
                } else if let folderName, !folderName.isEmpty {
                    resolved = folderName
                } else {
                    resolved = engine.savedPlaylistStore.defaultPlaylistName(for: batch)
                }
                if let created = engine.commitBulkNewSavedPlaylist(
                    name: resolved,
                    items: batch,
                    replacingID: needsSlotReplacement ? selectedReplaceID : nil
                ) {
                    createdPlaylistID = created.id
                    finalizeSelectionAfterCommit()
                    sessionAddedCount += created.trackCount
                    let label = created.trackCount == 1 ? "1 video" : "\(created.trackCount) videos"
                    lastAddedBanner = "Created “\(created.name)” with \(label) — browse more folders to keep adding, or click Done."
                    return true
                }
                return false
            }
        case .existingSavedPlaylist(let id):
            let added = engine.commitBulkAddToSavedPlaylist(id: id, items: batch)
            finalizeSelectionAfterCommit()
            sessionAddedCount += added
            let label = added == 1 ? "1 video" : "\(added) videos"
            lastAddedBanner = added > 0
                ? "Added \(label)\(sourceSuffix) — select another folder to add more, or click Done."
                : "All videos\(sourceSuffix) were already in this playlist."
            return true
        case .custom(_, _, let onCommit):
            onCommit(batch)
            finalizeSelectionAfterCommit()
            sessionAddedCount += batch.count
            let label = batch.count == 1 ? "1 video" : "\(batch.count) videos"
            lastAddedBanner = "Added \(label)\(sourceSuffix) — select another folder to add more, or click Done."
            return true
        }
    }
}

// MARK: - Keyboard Shortcuts Reference Sheet

struct KeyboardShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""

    private struct ShortcutItem: Identifiable {
        var id: String { "\(action)-\(keys)" }
        let action: String
        let keys: String
    }

    private struct ShortcutGroup: Identifiable {
        var id: String { title }
        let title: String
        let icon: String
        let items: [ShortcutItem]
    }

    private var leftGroups: [ShortcutGroup] {
        let settings = AppSettings.shared
        let arrowText = AppSettings.formatSeconds(settings.arrowKeySkipSeconds)
        let shiftArrowText = AppSettings.formatSeconds(settings.arrowKeySkipSeconds * 6)
        let scrollText = AppSettings.formatSeconds(settings.scrollWheelSkipSeconds)
        return [
            ShortcutGroup(
                title: "Playback",
                icon: "play.fill",
                items: [
                    ShortcutItem(action: "Play / Pause", keys: "Space / K"),
                    ShortcutItem(action: "Stop", keys: "⌘."),
                    ShortcutItem(action: "Skip Back / Forward (\(arrowText))", keys: "← / →"),
                    ShortcutItem(action: "Skip Back / Forward (\(shiftArrowText))", keys: "⇧← / ⇧→"),
                    ShortcutItem(action: "Scroll Wheel Seek (\(scrollText))", keys: "Mouse Wheel"),
                    ShortcutItem(action: "Skip by Jump Interval (\(settings.skipInterval)s)", keys: "J / L"),
                    ShortcutItem(action: "Jump to 0%–90%", keys: "0 – 9"),
                    ShortcutItem(action: "Previous / Next Frame", keys: ", / ."),
                    ShortcutItem(action: "Speed Slower / Faster / 1×", keys: "[ / ] / \\"),
                    ShortcutItem(action: "Set / Clear A–B Loop", keys: "A")
                ]
            ),
            ShortcutGroup(
                title: "Audio & Subtitles",
                icon: "waveform",
                items: [
                    ShortcutItem(action: "Volume Up / Down", keys: "↑ / ↓"),
                    ShortcutItem(action: "Scroll Wheel Volume", keys: "⌥ + Mouse Wheel"),
                    ShortcutItem(action: "Mute / Unmute", keys: "M"),
                    ShortcutItem(action: "Cycle Subtitles", keys: "C"),
                    ShortcutItem(action: "Subtitle Delay −0.1s / +0.1s", keys: "Z / X"),
                    ShortcutItem(action: "Load External Subtitle", keys: "⇧⌘O"),
                    ShortcutItem(action: "Generate AI Subtitles", keys: "⌥⌘G")
                ]
            )
        ]
    }

    private let rightGroups: [ShortcutGroup] = [
        ShortcutGroup(
            title: "Files & Organization",
            icon: "list.bullet.rectangle",
            items: [
                ShortcutItem(action: "Open Files / Open URL", keys: "⌘O / ⌘U"),
                ShortcutItem(action: "Toggle File Hub", keys: "⇧⌘H"),
                ShortcutItem(action: "Previous / Next Playlist Item", keys: "P / N"),
                ShortcutItem(action: "Previous / Next Chapter", keys: "⌥⌘← / ⌥⌘→"),
                ShortcutItem(action: "Go to Time", keys: "⌘J"),
                ShortcutItem(action: "Quick / Labeled Bookmark", keys: "B / ⇧B"),
                ShortcutItem(action: "Add / Save Chapter", keys: "⇧⌘M / ⌥⌘M"),
                ShortcutItem(action: "Rename / Batch Rename", keys: "⌥⌘R / ⇧⌥⌘R"),
                ShortcutItem(action: "Quick Finder Tag Popover", keys: "T"),
                ShortcutItem(action: "Toggle Finder Color Tag", keys: "⌃1 – ⌃7"),
                ShortcutItem(action: "Move Video to Trash & Next", keys: "⌘⌫")
            ]
        ),
        ShortcutGroup(
            title: "Window & Export",
            icon: "macwindow",
            items: [
                ShortcutItem(action: "Toggle Full Screen", keys: "F"),
                ShortcutItem(action: "Exit Full Screen / Floating / Hub", keys: "Esc"),
                ShortcutItem(action: "Picture in Picture", keys: "⌃⌘P"),
                ShortcutItem(action: "Chromeless Floating Mode", keys: "⌥⌘F"),
                ShortcutItem(action: "Toggle Sidebar / Library", keys: "⌥⌘S / ⌥⌘1"),
                ShortcutItem(action: "Half / Actual / Double Size", keys: "⌘1 / ⌘2 / ⌘3"),
                ShortcutItem(action: "Rotate Right / Left", keys: "⌘R / ⇧⌘R"),
                ShortcutItem(action: "Save / Copy Frame", keys: "S / ⇧⌘C"),
                ShortcutItem(action: "Remux MP4 / Export Clip", keys: "⌥⌘E / ⌘E"),
                ShortcutItem(action: "Settings", keys: "⌘,")
            ]
        )
    ]

    private func filtered(_ groups: [ShortcutGroup]) -> [ShortcutGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groups }
        return groups.compactMap { group in
            let matches = group.items.filter {
                $0.action.localizedCaseInsensitiveContains(query) ||
                $0.keys.localizedCaseInsensitiveContains(query) ||
                group.title.localizedCaseInsensitiveContains(query)
            }
            guard !matches.isEmpty else { return nil }
            return ShortcutGroup(title: group.title, icon: group.icon, items: matches)
        }
    }

    var body: some View {
        let visibleLeft = filtered(leftGroups)
        let visibleRight = filtered(rightGroups)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label("Keyboard Shortcuts", systemImage: "keyboard")
                    .font(.title3.weight(.semibold))

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Filter shortcuts…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .frame(width: 170)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.06))
                )

                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }

            if visibleLeft.isEmpty && visibleRight.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 20) {
                        if !visibleLeft.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(visibleLeft) { group in
                                    groupView(group)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if !visibleRight.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(visibleRight) { group in
                                    groupView(group)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(20)
        .frame(width: 700, height: 540)
    }

    private func groupView(_ group: ShortcutGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(group.title, systemImage: group.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 4) {
                ForEach(group.items) { item in
                    HStack(spacing: 8) {
                        Text(item.action)
                            .font(.callout)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(item.keys)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                                    )
                                    .shadow(color: .black.opacity(0.12), radius: 0.5, y: 1)
                            )
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }
}
