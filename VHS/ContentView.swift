import SwiftUI
import AVFoundation
import AppKit

struct ContentView: View {
    @Environment(PlayerEngine.self) private var engine

    @FocusState private var rootFocused: Bool
    @State private var isDropTargeted = false
    @State private var controlsAwake = true
    @State private var isHoveringControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var panBase: CGSize?

    private var controlsVisible: Bool {
        controlsAwake || !engine.isPlaying || isHoveringControls || !engine.hasMedia
    }

    var body: some View {
        @Bindable var engine = engine

        observedLayout
            .sheet(item: $engine.activeSheet) { sheet in
                sheetContent(for: sheet)
            }
            .alert(
                "Video Player",
                isPresented: Binding(
                    get: { engine.alertMessage != nil },
                    set: { if !$0 { engine.alertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(engine.alertMessage ?? "")
            }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .openURL:
            OpenURLSheet().environment(engine)
        case .goToTime:
            GoToTimeSheet().environment(engine)
        case .export:
            ExportSheet().environment(engine)
        }
    }

    /// Layout plus the observers that push UI-bound state into the player.
    private var observedLayout: some View {
        interactiveLayout
            .onChange(of: engine.volume) { engine.applyVolume() }
            .onChange(of: engine.isMuted) { engine.applyVolume() }
            .onChange(of: engine.speed) { engine.applySpeed() }
            .onChange(of: engine.pitchMode) { engine.applyPitchMode() }
            .onChange(of: colorSignature) { engine.refreshVideoComposition() }
            .onChange(of: engine.isPlaying) { wakeControls() }
            .onChange(of: engine.activeSheet) { _, newValue in
                if newValue == nil { rootFocused = true }
            }
            .onAppear { rootFocused = true }
    }

    /// Layout plus keyboard and drag-and-drop handling.
    private var interactiveLayout: some View {
        mainLayout
            .focusable()
            .focused($rootFocused)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleKey(press)
            }
            .dropDestination(for: URL.self) { urls, _ in
                engine.openFiles(urls)
                return true
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
    }

    private var mainLayout: some View {
        HStack(spacing: 0) {
            playerArea

            if engine.showSidebar {
                Divider()
                SidebarView()
                    .frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.smooth(duration: 0.25), value: engine.showSidebar)
        .background(Color.black)
        .frame(minWidth: 720, minHeight: 440)
        .navigationTitle(engine.currentPlaylistItem?.title ?? "Video Player")
    }

    // MARK: - Player area

    private var playerArea: some View {
        ZStack {
            Color.black
            mediaLayers
            statusLayers
            controlsLayer
            dragStrip
        }
        .clipped()
        .onContinuousHover { phase in
            if case .active = phase { wakeControls() }
        }
        .animation(.easeInOut(duration: 0.2), value: engine.osd)
    }

    @ViewBuilder
    private var mediaLayers: some View {
        if !engine.hasMedia {
            WelcomeView(isDropTargeted: isDropTargeted)
        } else {
            videoStage

            if engine.loadError == nil, !engine.isLoading, engine.technicalInfo.naturalSize == .zero {
                audioOnlyBadge
            }

            SubtitleOverlay(controlsVisible: controlsVisible)

            interactionOverlay
        }
    }

    @ViewBuilder
    private var statusLayers: some View {
        if let osd = engine.osd {
            VStack {
                OSDView(message: osd)
                    .id(osd.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                Spacer()
            }
            .padding(.top, 44)
            .allowsHitTesting(false)
        }

        if engine.isLoading {
            ProgressView()
                .controlSize(.large)
                .padding(20)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
        }

        if let error = engine.loadError {
            errorCard(error)
        }

        if engine.isExporting {
            exportCard
        }
    }

    @ViewBuilder
    private var controlsLayer: some View {
        if engine.hasMedia {
            VStack {
                Spacer()
                ControlsView()
                    .frame(maxWidth: 900)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .onHover { isHoveringControls = $0 }
            }
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.easeOut(duration: 0.25), value: controlsVisible)
        }
    }

    /// Invisible strip so the window can still be dragged with the title bar hidden.
    private var dragStrip: some View {
        VStack {
            Color.clear
                .frame(height: 28)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
            Spacer()
        }
    }

    // MARK: - Video stage with geometry transforms

    private var videoStage: some View {
        GeometryReader { proxy in
            let adjustments = engine.adjustments
            let layer = layerSize(in: proxy.size)

            videoLayer
                .scaleEffect(
                    x: adjustments.flipHorizontal ? -1 : 1,
                    y: adjustments.flipVertical ? -1 : 1
                )
                .rotationEffect(.degrees(Double(adjustments.rotationDegrees)))
                .scaleEffect(rotationFitScale(container: proxy.size, layer: layer))
                .scaleEffect(adjustments.zoomScale)
                .offset(adjustments.panOffset)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var videoLayer: some View {
        if let ratio = engine.adjustments.aspectMode.targetRatio {
            PlayerVideoView(player: engine.player, gravity: .resize)
                .aspectRatio(ratio, contentMode: .fit)
        } else {
            PlayerVideoView(player: engine.player, gravity: gravity)
        }
    }

    private var gravity: AVLayerVideoGravity {
        switch engine.adjustments.aspectMode {
        case .fit:
            return .resizeAspect
        case .fill:
            return .resizeAspectFill
        default:
            return .resize
        }
    }

    private func layerSize(in container: CGSize) -> CGSize {
        guard let ratio = engine.adjustments.aspectMode.targetRatio, container.height > 0 else {
            return container
        }
        if container.width / container.height > ratio {
            return CGSize(width: container.height * ratio, height: container.height)
        }
        return CGSize(width: container.width, height: container.width / ratio)
    }

    /// When rotated by 90°/270° the picture is scaled so it still fits inside the window.
    private func rotationFitScale(container: CGSize, layer: CGSize) -> CGFloat {
        guard (engine.adjustments.rotationDegrees / 90) % 2 != 0 else { return 1 }

        var content = layer
        let natural = engine.technicalInfo.naturalSize
        if engine.adjustments.aspectMode == .fit, natural.width > 0, natural.height > 0 {
            let scale = min(layer.width / natural.width, layer.height / natural.height)
            content = CGSize(width: natural.width * scale, height: natural.height * scale)
        }
        guard content.width > 0, content.height > 0 else { return 1 }
        return min(container.width / content.height, container.height / content.width)
    }

    /// Changes only when a color/filter value changes, so pan and zoom don’t rebuild the video composition.
    private var colorSignature: [Double] {
        let adjustments = engine.adjustments
        return [
            adjustments.brightness, adjustments.contrast, adjustments.saturation,
            adjustments.gamma, adjustments.exposureEV, adjustments.hueDegrees,
            adjustments.sharpness, Double(VideoFilterPreset.allCases.firstIndex(of: adjustments.preset) ?? 0)
        ]
    }

    // MARK: - Interaction

    private var interactionOverlay: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                engine.toggleFullScreen()
            }
            .onTapGesture {
                rootFocused = true
                engine.togglePlayPause()
            }
            .gesture(panGesture, including: engine.adjustments.zoomScale > 1 ? .all : .subviews)
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let base = panBase ?? engine.adjustments.panOffset
                panBase = base
                engine.adjustments.panOffset = CGSize(
                    width: base.width + value.translation.width,
                    height: base.height + value.translation.height
                )
            }
            .onEnded { _ in
                panBase = nil
            }
    }

    // MARK: - Controls auto-hide

    private func wakeControls() {
        hideTask?.cancel()
        if !controlsAwake {
            withAnimation(.easeOut(duration: 0.2)) { controlsAwake = true }
        }
        guard engine.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, engine.isPlaying, !isHoveringControls else { return }
            controlsAwake = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    // MARK: - Overlays

    private var audioOnlyBadge: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 72, weight: .light))
                .symbolEffect(.variableColor.iterative, isActive: engine.isPlaying)
            Text(engine.currentPlaylistItem?.title ?? "")
                .font(.title3)
                .lineLimit(2)
        }
        .foregroundStyle(.white.opacity(0.7))
        .padding()
        .allowsHitTesting(false)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.yellow)
            Text(message)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack {
                Button("Open Another File…") { engine.presentOpenPanel() }
                if engine.playlist.count > 1 {
                    Button("Skip to Next") { engine.nextTrack() }
                }
            }
        }
        .padding(24)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var exportCard: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(engine.exportMessage)
                .font(.callout)
        }
        .padding(24)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    // MARK: - Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // Leave menu-style shortcuts (⌘…) to the menu bar.
        guard !press.modifiers.contains(.command), !press.modifiers.contains(.option) else {
            return .ignored
        }
        let shift = press.modifiers.contains(.shift)
        wakeControls()

        switch press.key {
        case .space:
            engine.togglePlayPause()
            return .handled
        case .leftArrow:
            engine.skip(by: shift ? -30 : -5)
            return .handled
        case .rightArrow:
            engine.skip(by: shift ? 30 : 5)
            return .handled
        case .upArrow:
            engine.adjustVolume(by: 0.05)
            return .handled
        case .downArrow:
            engine.adjustVolume(by: -0.05)
            return .handled
        default:
            break
        }

        switch press.characters.lowercased() {
        case "m":
            engine.toggleMute()
        case "f":
            engine.toggleFullScreen()
        case "[":
            engine.changeSpeed(by: -0.25)
        case "]":
            engine.changeSpeed(by: 0.25)
        case "\\":
            engine.resetSpeed()
        case ",", "<":
            engine.stepFrame(by: -1)
        case ".", ">":
            engine.stepFrame(by: 1)
        case "a":
            engine.cycleABLoop()
        case "s":
            Task { await engine.saveScreenshot() }
        case "n":
            engine.nextTrack()
        case "p":
            engine.previousTrack()
        case "c":
            engine.cycleSubtitles()
        case "z":
            engine.adjustSubtitleDelay(by: -0.1)
        case "x":
            engine.adjustSubtitleDelay(by: 0.1)
        case "b":
            engine.addBookmark()
        default:
            return .ignored
        }
        return .handled
    }
}
