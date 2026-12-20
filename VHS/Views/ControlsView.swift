import SwiftUI

// MARK: - Small reusable buttons

struct TactileControlButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.90

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.84 : 1.0)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct HoverableIconBadge<Content: View>: View {
    @State private var isHovering = false
    var isCapsule: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background {
                if isCapsule {
                    Capsule()
                        .fill(Color.primary.opacity(isHovering ? 0.14 : 0))
                } else {
                    Circle()
                        .fill(Color.primary.opacity(isHovering ? 0.14 : 0))
                }
            }
            .animation(.easeOut(duration: 0.15), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

struct ControlButton: View {
    @Environment(\.isEnabled) private var isEnabled

    let systemName: String
    var size: CGFloat = 15
    var isActive = false
    var tint: Color?
    var help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .foregroundStyle(isActive ? Color.accentColor : (tint ?? Color.primary))
                .opacity(isEnabled ? 1.0 : 0.36)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(isHovering && isEnabled ? 0.22 : 0.12)
                                : Color.primary.opacity(isHovering && isEnabled ? 0.14 : 0)
                        )
                )
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.15), value: isHovering)
                .animation(.easeOut(duration: 0.18), value: isActive)
        }
        .buttonStyle(TactileControlButtonStyle())
        .onHover { isHovering = $0 }
        .help(help)
    }
}

struct RewindFastForwardButton: View {
    @Environment(\.isEnabled) private var isEnabled

    let isForward: Bool
    let seconds: Double
    var compact: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    private var badgeText: String {
        AppSettings.formatSeconds(seconds)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: isForward ? "forward.fill" : "backward.fill")
                    .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
                Text(badgeText)
                    .font(.system(size: compact ? 8 : 8.5, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
            }
            .frame(minWidth: compact ? 28 : 32, minHeight: compact ? 26 : 30)
            .padding(.horizontal, 3)
            .foregroundStyle(Color.primary)
            .opacity(isEnabled ? 1.0 : 0.36)
            .background(Capsule().fill(Color.primary.opacity(isHovering && isEnabled ? 0.14 : 0)))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: isHovering)
        }
        .buttonStyle(TactileControlButtonStyle())
        .onHover { isHovering = $0 }
        .help("\(isForward ? "Fast-Forward" : "Rewind") \(badgeText)")
    }
}

private struct FinderColorSwatchButton: View {
    let colorTag: FinderColorTag
    let isTagged: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(colorTag.color)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isTagged ? Color.white : Color.black.opacity(0.2),
                                    lineWidth: isTagged ? 2 : 1
                                )
                        )
                        .shadow(color: isTagged ? colorTag.color.opacity(0.55) : .clear, radius: 4)
                        .scaleEffect(isHovering ? 1.12 : 1.0)

                    if isTagged {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Text("\(colorTag.shortcutDigit)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                Text(colorTag.rawValue)
                    .font(.system(size: 9))
                    .foregroundStyle(isTagged ? .primary : .secondary)
            }
            .animation(.snappy(duration: 0.16), value: isHovering)
            .animation(.snappy(duration: 0.18), value: isTagged)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.88))
        .onHover { isHovering = $0 }
        .help("Toggle \(colorTag.rawValue) Finder tag (⌃\(colorTag.shortcutDigit))")
    }
}

// MARK: - Quick In-Player Finder Tag Popover

struct QuickTagPopoverView: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var customTagText = ""

    private var nonColorCustomTags: [String] {
        engine.currentFinderTags.filter { FinderColorTag.matching($0) == nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Finder Tags", systemImage: "tag.fill")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text("1–7 / ⌃1–⌃7")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(FinderColorTag.allCases) { colorTag in
                    let isTagged = engine.currentFinderTags.contains {
                        $0.caseInsensitiveCompare(colorTag.rawValue) == .orderedSame
                    }
                    FinderColorSwatchButton(colorTag: colorTag, isTagged: isTagged) {
                        engine.toggleFinderTag(colorTag.rawValue)
                    }
                }
            }

            if !nonColorCustomTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(nonColorCustomTags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text(tag)
                                    .font(.caption2.weight(.medium))
                                Button {
                                    engine.toggleFinderTag(tag)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("Custom Finder tag…", text: $customTagText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit(submitCustomTag)

                Button("Add", action: submitCustomTag)
                    .controlSize(.small)
                    .disabled(customTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 268)
    }

    private func submitCustomTag() {
        let tag = customTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        customTagText = ""
        engine.addCustomFinderTag(tag)
    }
}

// MARK: - Seek bar with YouTube-style Hover Timeline Thumbnails

struct SeekBar: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings
    @State private var hoverFraction: Double?
    @State private var isHoveringBar = false
    @State private var isDragging = false

    private var activeTrackHeight: CGFloat {
        (isDragging || isHoveringBar) ? 7 : 5
    }

    private func nearestBookmarkTitle(at seconds: Double, duration: Double) -> String? {
        guard duration > 0 else { return nil }
        let tolerance = max(1.5, duration * 0.012)
        return engine.userBookmarks.first { abs($0.startTime - seconds) <= tolerance }?.title
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let duration = engine.duration
            let fraction = duration > 0 ? min(max(engine.currentTime / duration, 0), 1) : 0
            let trackH = activeTrackHeight

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.2))
                    .frame(height: trackH)

                if engine.bufferedFraction > fraction {
                    Capsule()
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: width * min(max(engine.bufferedFraction, 0), 1), height: trackH)
                }

                if let hoverFraction, hoverFraction > fraction {
                    Capsule()
                        .fill(Color.primary.opacity(0.18))
                        .frame(width: width * hoverFraction, height: trackH)
                }

                if duration > 0, let a = engine.abLoop.pointA {
                    let b = engine.abLoop.pointB ?? a
                    let startX = min(max(width * a / duration, 0), width)
                    let endX = min(max(width * b / duration, startX), width)
                    Rectangle()
                        .fill(Color.orange.opacity(0.42))
                        .frame(width: max(2, endX - startX), height: trackH + 3)
                        .offset(x: startX)

                    Capsule()
                        .fill(Color.orange)
                        .frame(width: 2.5, height: trackH + 6)
                        .offset(x: max(0, startX - 1.25))

                    if engine.abLoop.pointB != nil {
                        Capsule()
                            .fill(Color.orange)
                            .frame(width: 2.5, height: trackH + 6)
                            .offset(x: min(max(0, endX - 1.25), max(0, width - 2.5)))
                    }
                }

                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: width * fraction, height: trackH)

                if duration > 0 {
                    ForEach(engine.chapters.filter { $0.startTime > 0.25 && $0.startTime < duration }) { chapter in
                        let markerX = min(max(width * chapter.startTime / duration - 1, 0), max(0, width - 2))
                        Rectangle()
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 2, height: trackH + 3)
                            .offset(x: markerX)
                    }
                    ForEach(engine.userBookmarks) { bookmark in
                        let bookmarkX = min(max(width * bookmark.startTime / duration - 4, 0), max(0, width - 8))
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                            .offset(x: bookmarkX, y: -10)
                    }
                }

                if let hoverFraction {
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 2, height: trackH + 4)
                        .offset(x: min(max(width * hoverFraction - 1, 0), max(0, width - 2)))
                        .opacity(isHoveringBar && !isDragging ? 1 : 0)
                }

                Circle()
                    .fill(.white)
                    .frame(width: isDragging ? 14 : 12, height: isDragging ? 14 : 12)
                    .shadow(
                        color: isDragging ? Color.accentColor.opacity(0.55) : .black.opacity(0.35),
                        radius: isDragging ? 5 : 2,
                        y: 1
                    )
                    .scaleEffect(isDragging || hoverFraction != nil ? 1.0 : 0.6)
                    .offset(x: min(max(width * fraction - (isDragging ? 7 : 6), 0), max(0, width - (isDragging ? 14 : 12))))
                    .opacity(isDragging || hoverFraction != nil ? 1 : 0)
            }
            .animation(.snappy(duration: 0.16), value: isHoveringBar)
            .animation(.snappy(duration: 0.14), value: isDragging)
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        isDragging = true
                        engine.isScrubbing = true
                        let frac = min(max(value.location.x / width, 0), 1)
                        hoverFraction = frac
                        let target = frac * duration
                        if settings.showTimelineHoverThumbnails {
                            engine.thumbnailService.requestThumbnail(
                                at: target,
                                duration: duration,
                                customFFmpegPath: settings.customFFmpegPath
                            )
                        }
                        engine.seek(to: target, precise: false)
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        let target = min(max(value.location.x / width, 0), 1) * duration
                        engine.isScrubbing = false
                        engine.seek(to: target, precise: true)
                        isDragging = false
                        if !isHoveringBar {
                            hoverFraction = nil
                            engine.thumbnailService.clearHover()
                        }
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    isHoveringBar = true
                    let frac = min(max(location.x / width, 0), 1)
                    hoverFraction = frac
                    if settings.showTimelineHoverThumbnails && duration > 0 {
                        engine.thumbnailService.requestThumbnail(
                            at: frac * duration,
                            duration: duration,
                            customFFmpegPath: settings.customFFmpegPath
                        )
                    }
                case .ended:
                    isHoveringBar = false
                    if !isDragging {
                        hoverFraction = nil
                        engine.thumbnailService.clearHover()
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let hoverFraction, duration > 0 {
                    let time = hoverFraction * duration
                    let wantsThumb = settings.showTimelineHoverThumbnails && !engine.isAudioOnly
                    let previewImage = wantsThumb ? engine.thumbnailService.currentPreviewImage : nil
                    let showThumbFrame = wantsThumb && (previewImage != nil || engine.thumbnailService.isGeneratingPreview)
                    let subtitleLabel = nearestBookmarkTitle(at: time, duration: duration)
                        ?? engine.chapter(at: time)?.title
                    let cardWidth: CGFloat = showThumbFrame ? 176 : 96

                    VStack(spacing: 4) {
                        if showThumbFrame {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(Color.black.opacity(0.55))

                                if let previewImage {
                                    Image(nsImage: previewImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .transition(.opacity)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            .frame(width: 164, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                            )
                            .animation(.easeOut(duration: 0.12), value: engine.thumbnailService.currentPreviewBucket)
                        }

                        Text(TimeFormatter.string(from: time))
                            .font(.caption.monospacedDigit().weight(.semibold))

                        if let subtitleLabel {
                            Text(subtitleLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: 160)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .rect(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                    .fixedSize()
                    .offset(
                        x: min(max(hoverFraction * width - cardWidth / 2, 0), max(width - cardWidth, 0)),
                        y: -26
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    .allowsHitTesting(false)
                }
            }
            .animation(.snappy(duration: 0.16), value: hoverFraction != nil)
        }
        .frame(height: 20)
        .disabled(engine.duration <= 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(
            engine.duration > 0
                ? "\(TimeFormatter.string(from: engine.currentTime)) of \(TimeFormatter.string(from: engine.duration))"
                : "No media"
        )
        .accessibilityAdjustableAction { direction in
            guard engine.duration > 0 else { return }
            let step = settings.arrowKeySkipSeconds
            switch direction {
            case .increment:
                engine.skip(by: step)
            case .decrement:
                engine.skip(by: -step)
            @unknown default:
                break
            }
        }
    }
}

// MARK: - Timeline row (isolated from transport buttons so 30 Hz playhead ticks only update this row)

private struct TimelineBarRow: View {
    @Environment(PlayerEngine.self) private var engine
    let compact: Bool

    private var trailingLabel: String {
        guard engine.duration > 0 else { return "LIVE" }
        switch engine.timeDisplayMode {
        case .remaining:
            return TimeFormatter.string(from: -(engine.duration - engine.currentTime))
        case .totalDuration:
            return TimeFormatter.string(from: engine.duration)
        case .frameNumber:
            let fps = engine.technicalInfo.nominalFPS > 0 ? engine.technicalInfo.nominalFPS : 24
            return "F \(Int(engine.currentTime * fps))"
        }
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Text(TimeFormatter.string(from: engine.currentTime))
                .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                .foregroundStyle(compact ? .primary : .secondary)
                .frame(minWidth: compact ? 38 : 48, alignment: .leading)

            SeekBar()

            Text(trailingLabel)
                .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                .foregroundStyle(compact ? .primary : .secondary)
                .frame(minWidth: compact ? 44 : 56, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { engine.timeDisplayMode.cycle() }
                .help("Click to cycle remaining / total / frame")
        }
    }
}

// MARK: - Control bar

struct ControlsView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    private var primaryTagTint: Color? {
        guard let first = engine.currentFinderTags.first else { return nil }
        return FinderTagService.color(for: first)
    }

    private var hasVolumeGroup: Bool {
        settings.isControlVisible(.volume)
    }

    private var hasPlaybackModeGroup: Bool {
        settings.isControlVisible(.speed) ||
            settings.isControlVisible(.abLoop) ||
            settings.isControlVisible(.loopMode) ||
            settings.isControlVisible(.shuffle)
    }

    private var hasUtilityGroup: Bool {
        settings.isControlVisible(.finderTags) ||
            settings.isControlVisible(.screenshot) ||
            settings.isControlVisible(.subtitles) ||
            settings.isControlVisible(.aiSubtitles) ||
            settings.isControlVisible(.trash) ||
            settings.isControlVisible(.savedPlaylists) ||
            settings.isControlVisible(.moreMenu) ||
            settings.isControlVisible(.sidebar)
    }

    var body: some View {
        if engine.isChromelessFloating {
            compactFloatingControls
        } else {
            standardControls
        }
    }

    private var compactFloatingControls: some View {
        VStack(spacing: 4) {
            TimelineBarRow(compact: true)

            HStack(spacing: 4) {
                if settings.isControlVisible(.rewindFastForward) {
                    RewindFastForwardButton(
                        isForward: false,
                        seconds: settings.rewindFastForwardSeconds,
                        compact: true
                    ) {
                        engine.skip(by: -settings.rewindFastForwardSeconds)
                    }
                } else if settings.isControlVisible(.skipInterval) {
                    ControlButton(
                        systemName: settings.skipBackwardIconName,
                        size: 13,
                        help: "Back \(settings.skipInterval) seconds"
                    ) {
                        engine.skip(by: -Double(settings.skipInterval))
                    }
                }

                ControlButton(
                    systemName: engine.isPlaying ? "pause.fill" : "play.fill",
                    size: 17,
                    help: "Play / Pause (Space)"
                ) {
                    engine.togglePlayPause()
                }

                if settings.isControlVisible(.rewindFastForward) {
                    RewindFastForwardButton(
                        isForward: true,
                        seconds: settings.rewindFastForwardSeconds,
                        compact: true
                    ) {
                        engine.skip(by: settings.rewindFastForwardSeconds)
                    }
                } else if settings.isControlVisible(.skipInterval) {
                    ControlButton(
                        systemName: settings.skipForwardIconName,
                        size: 13,
                        help: "Forward \(settings.skipInterval) seconds"
                    ) {
                        engine.skip(by: Double(settings.skipInterval))
                    }
                }

                Spacer(minLength: 4)

                if settings.isControlVisible(.volume) {
                    ControlButton(
                        systemName: engine.isMuted || engine.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        size: 13,
                        help: "Mute (M)"
                    ) {
                        engine.toggleMute()
                    }
                }

                if settings.isControlVisible(.speed) {
                    Menu {
                        ForEach(PlayerEngine.speedSteps, id: \.self) { step in
                            Button {
                                engine.speed = step
                            } label: {
                                if engine.speed == step {
                                    Label(String(format: "%.2g\u{00D7}", step), systemImage: "checkmark")
                                } else {
                                    Text(String(format: "%.2g\u{00D7}", step))
                                }
                            }
                        }
                    } label: {
                        HoverableIconBadge(isCapsule: true) {
                            Text(String(format: "%.2g\u{00D7}", engine.speed))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(abs(engine.speed - 1.0) > 0.01 ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 28, minHeight: 24)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Playback speed ([ and ])")
                }

                ControlButton(
                    systemName: "arrow.up.left.and.arrow.down.right",
                    size: 12,
                    help: "Restore Standard Window (⌥⌘F)"
                ) {
                    engine.toggleChromelessFloatingMode()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    private var standardControls: some View {
        @Bindable var engine = engine

        return VStack(spacing: 6) {
            TimelineBarRow(compact: false)

            HStack(spacing: 3) {
                // Left cluster: transport
                if settings.isControlVisible(.previousNext) {
                    ControlButton(systemName: "backward.end.fill", size: 13, help: "Previous (\u{2318}\u{2190})") {
                        engine.previousTrack()
                    }
                    .disabled(!engine.hasPreviousTrack && engine.duration <= 0)
                }

                if settings.isControlVisible(.skipInterval) {
                    ControlButton(
                        systemName: settings.skipBackwardIconName,
                        help: "Jump back \(settings.skipInterval) seconds (J)"
                    ) {
                        engine.skip(by: -Double(settings.skipInterval))
                    }
                }

                if settings.isControlVisible(.rewindFastForward) {
                    RewindFastForwardButton(
                        isForward: false,
                        seconds: settings.rewindFastForwardSeconds
                    ) {
                        engine.skip(by: -settings.rewindFastForwardSeconds)
                    }
                }

                ControlButton(systemName: engine.isPlaying ? "pause.fill" : "play.fill", size: 20, help: "Play / Pause (Space)") {
                    engine.togglePlayPause()
                }
                .frame(width: 36)

                if settings.isControlVisible(.rewindFastForward) {
                    RewindFastForwardButton(
                        isForward: true,
                        seconds: settings.rewindFastForwardSeconds
                    ) {
                        engine.skip(by: settings.rewindFastForwardSeconds)
                    }
                }

                if settings.isControlVisible(.skipInterval) {
                    ControlButton(
                        systemName: settings.skipForwardIconName,
                        help: "Jump forward \(settings.skipInterval) seconds (L)"
                    ) {
                        engine.skip(by: Double(settings.skipInterval))
                    }
                }

                if settings.isControlVisible(.previousNext) {
                    ControlButton(systemName: "forward.end.fill", size: 13, help: "Next (\u{2318}\u{2192})") {
                        engine.nextTrack()
                    }
                    .disabled(!engine.hasNextTrack)
                }

                Spacer(minLength: 6)

                // Volume
                if settings.isControlVisible(.volume) {
                    ControlButton(
                        systemName: engine.isMuted || engine.volume == 0 ? "speaker.slash.fill" : (engine.volume < 0.4 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
                        help: "Mute (M)"
                    ) { engine.toggleMute() }
                    Slider(value: $engine.volume, in: 0...1)
                        .controlSize(.small)
                        .frame(width: 68)
                        .help("Volume (\(Int((engine.volume * 100).rounded()))%) — Option+Scroll to adjust")
                }

                if hasVolumeGroup && hasPlaybackModeGroup {
                    Divider()
                        .frame(height: 16)
                        .opacity(0.35)
                        .padding(.horizontal, 2)
                }

                // Speed & playback modes
                if settings.isControlVisible(.speed) {
                    Menu {
                        ForEach(PlayerEngine.speedSteps, id: \.self) { step in
                            Button {
                                engine.speed = step
                            } label: {
                                if engine.speed == step {
                                    Label(String(format: "%.2g\u{00D7}", step), systemImage: "checkmark")
                                } else {
                                    Text(String(format: "%.2g\u{00D7}", step))
                                }
                            }
                        }
                    } label: {
                        HoverableIconBadge(isCapsule: true) {
                            Text(String(format: "%.2g\u{00D7}", engine.speed))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(abs(engine.speed - 1.0) > 0.01 ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 7)
                                .frame(minWidth: 34, minHeight: 28)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Playback speed ([ and ])")
                }

                if settings.isControlVisible(.abLoop) {
                    ControlButton(
                        systemName: engine.abLoop.isActive ? "repeat.circle.fill" : (engine.abLoop.hasPartialA ? "a.circle.fill" : "repeat.circle"),
                        isActive: engine.abLoop.pointA != nil,
                        help: "Set A\u{2013}B loop (A)"
                    ) { engine.cycleABLoop() }
                }

                if settings.isControlVisible(.loopMode) {
                    ControlButton(systemName: engine.loopMode.iconName, isActive: engine.loopMode != .off, help: "Loop: \(engine.loopMode.rawValue)") {
                        engine.cycleLoopMode()
                    }
                }

                if settings.isControlVisible(.shuffle) {
                    ControlButton(systemName: "shuffle", isActive: engine.shuffleEnabled, help: "Shuffle") { engine.toggleShuffle() }
                }

                if (hasVolumeGroup || hasPlaybackModeGroup) && hasUtilityGroup {
                    Divider()
                        .frame(height: 16)
                        .opacity(0.35)
                        .padding(.horizontal, 2)
                }

                // Instant In-Player Finder Tagging Button & Popover
                if settings.isControlVisible(.finderTags) {
                    ControlButton(
                        systemName: engine.currentFinderTags.isEmpty ? "tag" : "tag.fill",
                        tint: primaryTagTint,
                        help: "Quick Finder Tags (T or ⌃1…⌃7)"
                    ) {
                        engine.showQuickTagPopover.toggle()
                    }
                    .disabled(!engine.canTagCurrentMedia)
                    .popover(isPresented: $engine.showQuickTagPopover, arrowEdge: .top) {
                        QuickTagPopoverView()
                            .environment(engine)
                    }
                }

                if settings.isControlVisible(.screenshot) {
                    ControlButton(systemName: "camera", help: "Save current frame (\u{2318}S)") {
                        Task { await engine.saveScreenshot() }
                    }
                }

                if settings.isControlVisible(.subtitles) {
                    ControlButton(
                        systemName: "captions.bubble",
                        isActive: engine.selectedSubtitleIndex != nil || engine.externalSubtitleName != nil,
                        help: "Subtitles (C)"
                    ) { engine.cycleSubtitles() }
                }

                // AI Auto-Subtitles button
                if settings.isControlVisible(.aiSubtitles) {
                    ControlButton(
                        systemName: engine.isGeneratingAISubtitles ? "sparkles.rectangle.stack.fill" : "sparkles",
                        isActive: engine.isUsingAISubtitles || engine.isGeneratingAISubtitles,
                        help: engine.isGeneratingAISubtitles
                            ? "Cancel AI Subtitle Generation (\u{2325}\u{2318}G)"
                            : (engine.hasSavedAISubtitlesForCurrentMedia && !engine.isUsingAISubtitles
                                ? "Enable Saved AI Subtitles (Right-click to regenerate)"
                                : "Auto-Generate AI Subtitles & Save for Next Time (\u{2325}\u{2318}G)")
                    ) {
                        if engine.isGeneratingAISubtitles {
                            engine.cancelAISubtitles()
                        } else if engine.hasSavedAISubtitlesForCurrentMedia, !engine.isUsingAISubtitles {
                            engine.loadSavedAISubtitlesIfAvailable()
                        } else {
                            engine.generateAISubtitles()
                        }
                    }
                    .disabled(!engine.canGenerateAISubtitles)
                    .contextMenu {
                        Button {
                            engine.generateAISubtitles()
                        } label: {
                            Label(
                                engine.hasSavedAISubtitlesForCurrentMedia ? "Regenerate AI Subtitles" : "Generate AI Subtitles",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(!engine.canGenerateAISubtitles || engine.isGeneratingAISubtitles)

                        if engine.hasSavedAISubtitlesForCurrentMedia, !engine.isUsingAISubtitles {
                            Button {
                                engine.loadSavedAISubtitlesIfAvailable()
                            } label: {
                                Label("Load Saved AI Subtitles", systemImage: "captions.bubble.fill")
                            }
                        }

                        if !engine.externalCues.isEmpty {
                            Button {
                                engine.exportCurrentSubtitlesAsSRT()
                            } label: {
                                Label("Export Subtitles (.srt)\u{2026}", systemImage: "square.and.arrow.down")
                            }

                            Divider()

                            Button {
                                engine.clearExternalSubtitles()
                            } label: {
                                Label("Turn Off Subtitles", systemImage: "captions.bubble")
                            }
                        }
                    }
                }

                // Delete Current Video (Move to Trash & Play Next) button
                if settings.isControlVisible(.trash) {
                    ControlButton(
                        systemName: "trash",
                        help: "Move Current Video to Trash & Play Next (\u{2318}\u{232B})"
                    ) {
                        engine.requestTrashCurrentVideo()
                    }
                    .disabled(!engine.canTrashCurrentMedia)
                }

                // Saved Playlists (Up to 10, 1-click playback)
                if settings.isControlVisible(.savedPlaylists) {
                    Menu {
                        if engine.savedPlaylistStore.playlists.isEmpty {
                            Text("No Saved Playlists (0/\(SavedPlaylistStore.maxPlaylists))")
                        } else {
                            Section("Click to Play (\(engine.savedPlaylistStore.playlists.count)/\(SavedPlaylistStore.maxPlaylists))") {
                                ForEach(engine.savedPlaylistStore.playlists) { saved in
                                    Button {
                                        engine.playSavedPlaylist(saved)
                                    } label: {
                                        if engine.activeSavedPlaylistID == saved.id {
                                            Label("\(saved.name) (\(saved.trackCount))", systemImage: "checkmark")
                                        } else {
                                            Text("\(saved.name) (\(saved.trackCount))")
                                        }
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Save Current Playlist\u{2026}") {
                            engine.presentSaveCurrentPlaylistSheet()
                        }
                        .disabled(engine.playlist.isEmpty)

                        Button("New Saved Playlist from Files\u{2026}") {
                            engine.createSavedPlaylistFromOpenPanel()
                        }
                    } label: {
                        HoverableIconBadge {
                            Image(systemName: engine.activeSavedPlaylistID != nil ? "play.square.stack.fill" : "play.square.stack")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(engine.activeSavedPlaylistID != nil ? Color.accentColor : Color.primary)
                                .frame(width: 30, height: 30)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Saved Playlists (\(engine.savedPlaylistStore.playlists.count)/\(SavedPlaylistStore.maxPlaylists))")
                }

                if settings.isControlVisible(.moreMenu) {
                    Menu {
                        Button("Rename Current Video\u{2026}") {
                            engine.presentQuickRenameSheet()
                        }
                        .disabled(!engine.canRenameCurrentMedia)

                        Button("Batch Rename Videos\u{2026}") {
                            engine.presentBatchRenameForLibrary()
                        }

                        Button("One-Click Lossless Remux to MP4\u{2026}") {
                            Task { await engine.oneClickRemuxCurrentToMP4() }
                        }
                        .disabled(!engine.canRemuxCurrentToMP4)

                        if engine.currentPlaylistItem?.url.isFileURL == true {
                            Button("Reveal in Finder") {
                                engine.revealCurrentInFinder()
                            }
                        }

                        Divider()

                        Button("Add Labeled Bookmark\u{2026}") {
                            engine.presentAddLabeledBookmarkSheet()
                        }
                        .disabled(!engine.hasMedia)

                        Button("Add Chapter to Video\u{2026}") {
                            engine.presentAddChapterSheet()
                        }
                        .disabled(!engine.canEditChapters || engine.isSavingChapters)

                        Button("Save Chapters to Video File") {
                            Task { await engine.saveChaptersToCurrentFile() }
                        }
                        .disabled(!engine.canEditChapters || engine.isSavingChapters || (!engine.hasUnsavedChapters && engine.chapters.isEmpty))

                        Divider()

                        Button(engine.isGeneratingAISubtitles ? "Cancel AI Subtitles" : "Generate AI Subtitles") {
                            if engine.isGeneratingAISubtitles {
                                engine.cancelAISubtitles()
                            } else {
                                engine.generateAISubtitles()
                            }
                        }
                        .disabled(!engine.canGenerateAISubtitles)

                        if !engine.externalCues.isEmpty {
                            Button("Export Subtitles (.srt)\u{2026}") {
                                engine.exportCurrentSubtitlesAsSRT()
                            }
                        }

                        Divider()

                        Button(engine.pipBridge.isPiPActive ? "Exit Picture in Picture" : "Picture in Picture") {
                            engine.togglePictureInPicture()
                        }
                        .disabled(!engine.hasMedia)

                        Button(engine.isChromelessFloating ? "Exit Chromeless Floating Mode" : "Chromeless Floating Mode") {
                            engine.toggleChromelessFloatingMode()
                        }

                        Button(engine.isAlwaysOnTop ? "Disable Always on Top" : "Always on Top") {
                            engine.toggleAlwaysOnTop()
                        }

                        Button(engine.isFullScreen ? "Exit Full Screen" : "Enter Full Screen") {
                            engine.toggleFullScreen()
                        }

                        Divider()

                        Button("Half Size") { engine.resizeWindow(scale: 0.5) }
                        Button("Actual Size") { engine.resizeWindow(scale: 1.0) }
                        Button("Double Size") { engine.resizeWindow(scale: 2.0) }

                        Divider()

                        Button("Go to Time\u{2026}") { engine.activeSheet = .goToTime }
                        Button("Remux / Trim Clip / GIF\u{2026}") { engine.activeSheet = .export }

                        Divider()

                        Button("Move Current Video to Trash", role: .destructive) {
                            engine.requestTrashCurrentVideo()
                        }
                        .disabled(!engine.canTrashCurrentMedia)

                        Divider()

                        Button("Keyboard Shortcuts\u{2026}") {
                            engine.activeSheet = .keyboardShortcuts
                        }

                        SettingsLink {
                            Text("Settings\u{2026}")
                        }
                    } label: {
                        HoverableIconBadge {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 30, height: 30)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More actions")
                }

                if settings.isControlVisible(.sidebar) {
                    ControlButton(systemName: "sidebar.right", isActive: engine.showSidebar, help: "Sidebar (\u{2325}\u{2318}S)") {
                        withAnimation(.smooth(duration: 0.25)) { engine.showSidebar.toggle() }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 990)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}
