import SwiftUI

// MARK: - Small reusable button

struct ControlButton: View {
    let systemName: String
    var size: CGFloat = 15
    var isActive = false
    var help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 30, height: 30)
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .background(Circle().fill(Color.primary.opacity(isHovering ? 0.14 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

// MARK: - Seek bar

struct SeekBar: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var hoverFraction: Double?
    @State private var isDragging = false

    private let trackHeight: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let duration = engine.duration
            let fraction = duration > 0 ? min(max(engine.currentTime / duration, 0), 1) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.2))
                    .frame(height: trackHeight)

                if duration > 0, let a = engine.abLoop.pointA {
                    let b = engine.abLoop.pointB ?? a
                    Rectangle()
                        .fill(Color.orange.opacity(0.55))
                        .frame(width: max(2, width * (b - a) / duration), height: trackHeight + 3)
                        .offset(x: width * a / duration)
                }

                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: width * fraction, height: trackHeight)

                if duration > 0 {
                    ForEach(engine.chapters.dropFirst()) { chapter in
                        Rectangle()
                            .fill(Color.primary.opacity(0.7))
                            .frame(width: 2, height: trackHeight + 3)
                            .offset(x: width * chapter.startTime / duration - 1)
                    }
                    ForEach(engine.userBookmarks) { bookmark in
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                            .offset(x: width * bookmark.startTime / duration - 4, y: -9)
                    }
                }

                Circle()
                    .fill(.white)
                    .frame(width: 13, height: 13)
                    .shadow(radius: 2)
                    .offset(x: width * fraction - 6.5)
                    .opacity(isDragging || hoverFraction != nil ? 1 : 0)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        isDragging = true
                        engine.isScrubbing = true
                        let target = min(max(value.location.x / width, 0), 1) * duration
                        engine.seek(to: target, precise: false)
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        let target = min(max(value.location.x / width, 0), 1) * duration
                        engine.seek(to: target, precise: true)
                        engine.isScrubbing = false
                        isDragging = false
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverFraction = min(max(location.x / width, 0), 1)
                case .ended:
                    hoverFraction = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hoverFraction, duration > 0 {
                    let time = hoverFraction * duration
                    VStack(spacing: 1) {
                        Text(TimeFormatter.string(from: time))
                            .font(.caption.monospacedDigit().weight(.semibold))
                        if let title = engine.chapter(at: time)?.title {
                            Text(title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .glassEffect(.regular, in: .rect(cornerRadius: 8))
                    .fixedSize()
                    .offset(x: min(max(hoverFraction * width - 40, 0), max(width - 90, 0)), y: -42)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 20)
        .disabled(engine.duration <= 0)
    }
}

// MARK: - Control bar

struct ControlsView: View {
    @Environment(PlayerEngine.self) private var engine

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
        @Bindable var engine = engine

        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Text(TimeFormatter.string(from: engine.currentTime))
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 48, alignment: .leading)
                SeekBar()
                Text(trailingLabel)
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 56, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onTapGesture { engine.timeDisplayMode.cycle() }
                    .help("Click to switch between remaining time, total duration and frame number")
            }

            HStack(spacing: 4) {
                // Left cluster: transport
                ControlButton(systemName: "backward.end.fill", size: 13, help: "Previous (\u{2318}\u{2190})") { engine.previousTrack() }
                ControlButton(systemName: "gobackward.10", help: "Back 10 seconds") { engine.skip(by: -10) }
                ControlButton(systemName: engine.isPlaying ? "pause.fill" : "play.fill", size: 20, help: "Play / Pause (Space)") {
                    engine.togglePlayPause()
                }
                .frame(width: 38)
                ControlButton(systemName: "goforward.10", help: "Forward 10 seconds") { engine.skip(by: 10) }
                ControlButton(systemName: "forward.end.fill", size: 13, help: "Next (\u{2318}\u{2192})") { engine.nextTrack() }

                Spacer(minLength: 8)

                // Volume
                ControlButton(
                    systemName: engine.isMuted || engine.volume == 0 ? "speaker.slash.fill" : (engine.volume < 0.4 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
                    help: "Mute (M)"
                ) { engine.toggleMute() }
                Slider(value: $engine.volume, in: 0...1)
                    .controlSize(.small)
                    .frame(width: 80)

                // Speed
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
                    Text(String(format: "%.2g\u{00D7}", engine.speed))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 34)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Playback speed ([ and ])")

                ControlButton(
                    systemName: engine.abLoop.isActive ? "repeat.circle.fill" : (engine.abLoop.hasPartialA ? "a.circle.fill" : "repeat.circle"),
                    isActive: engine.abLoop.pointA != nil,
                    help: "Set A\u{2013}B loop (A)"
                ) { engine.cycleABLoop() }

                ControlButton(systemName: engine.loopMode.iconName, isActive: engine.loopMode != .off, help: "Loop: \(engine.loopMode.rawValue)") {
                    engine.cycleLoopMode()
                }
                ControlButton(systemName: "shuffle", isActive: engine.shuffleEnabled, help: "Shuffle") { engine.toggleShuffle() }
                ControlButton(systemName: "camera", help: "Save current frame (\u{2318}S)") {
                    Task { await engine.saveScreenshot() }
                }
                ControlButton(
                    systemName: "captions.bubble",
                    isActive: engine.selectedSubtitleIndex != nil || engine.externalSubtitleName != nil,
                    help: "Subtitles (C)"
                ) { engine.cycleSubtitles() }

                Menu {
                    Button("Half Size") { engine.resizeWindow(scale: 0.5) }
                    Button("Actual Size") { engine.resizeWindow(scale: 1.0) }
                    Button("Double Size") { engine.resizeWindow(scale: 2.0) }
                    Divider()
                    Button("Enter Full Screen") { engine.toggleFullScreen() }
                    Button(engine.isAlwaysOnTop ? "Disable Always on Top" : "Always on Top") { engine.toggleAlwaysOnTop() }
                    Divider()
                    Button("Add Bookmark") { engine.addBookmark() }
                    Button("Go to Time\u{2026}") { engine.activeSheet = .goToTime }
                    Button("Export / Trim\u{2026}") { engine.activeSheet = .export }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                ControlButton(systemName: "sidebar.right", isActive: engine.showSidebar, help: "Sidebar (\u{2325}\u{2318}S)") {
                    withAnimation(.smooth(duration: 0.25)) { engine.showSidebar.toggle() }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 860)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}
