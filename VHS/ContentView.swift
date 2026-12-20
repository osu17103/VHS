import SwiftUI
import AVFoundation
import AppKit

struct ContentView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(AppSettings.self) private var settings

    @FocusState private var rootFocused: Bool
    @State private var isDropTargeted = false
    @State private var controlsAwake = true
    @State private var isHoveringControls = false
    @State private var isMouseInsidePlayer = false
    @State private var lastHoverLocation: CGPoint?
    @State private var hideTask: Task<Void, Never>?
    @State private var singleTapTask: Task<Void, Never>?
    @State private var panBase: CGSize?
    @State private var magnifyBaseScale: CGFloat?
    @State private var scrollWheelMonitor: Any?
    @State private var scrollSeekAccumulator: CGFloat = 0
    @State private var scrollVolumeAccumulator: CGFloat = 0
    @State private var isHoveringTitlePill = false

    private var controlsVisible: Bool {
        controlsAwake || !engine.isPlaying || isHoveringControls || !engine.hasMedia
    }

    private var shouldShowTrafficLights: Bool {
        !engine.hasMedia || engine.showFileHub || controlsVisible || engine.activeSheet != nil
    }

    var body: some View {
        @Bindable var engine = engine

        observedLayout
            .sheet(item: $engine.activeSheet) { sheet in
                sheetContent(for: sheet)
            }
            .confirmationDialog(
                "Move “\(engine.currentPlaylistItem?.url.lastPathComponent ?? "this video")” to Trash?",
                isPresented: $engine.pendingTrashConfirmation,
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    Task { await engine.trashCurrentVideoAndAdvance() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if engine.playlist.count > 1 {
                    Text("The video file will be moved to the Trash and playback will automatically advance to the next video in your playlist.")
                } else {
                    Text("The video file will be moved to the Trash.")
                }
            }
            .alert(
                "VHS",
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
        case .addChapter:
            ChapterEditorSheet(existingChapter: nil).environment(engine)
        case .editChapter:
            ChapterEditorSheet(existingChapter: engine.editingChapter).environment(engine)
        case .savePlaylist:
            SavePlaylistSheet().environment(engine)
        case .editSavedPlaylist:
            EditSavedPlaylistSheet(playlistID: engine.editingSavedPlaylistID).environment(engine)
        case .bulkAddToPlaylist:
            BulkAddVideosSheet(target: engine.bulkAddTarget).environment(engine)
        case .quickRename:
            QuickRenameSheet().environment(engine)
        case .batchRename:
            BatchRenameSheet().environment(engine)
        case .addBookmark:
            BookmarkEditorSheet(existingBookmark: engine.editingBookmark).environment(engine)
        case .keyboardShortcuts:
            KeyboardShortcutsSheet()
        }
    }

    /// Layout plus the observers that push UI-bound state into the player.
    private var observedLayout: some View {
        interactiveLayout
            .background(WindowAccessor { window in
                engine.attachHostWindow(window)
            })
            .onChange(of: engine.volume) { _, newValue in
                if newValue > 0 && engine.isMuted {
                    engine.isMuted = false
                }
                engine.applyVolume()
            }
            .onChange(of: engine.isMuted) { engine.applyVolume() }
            .onChange(of: engine.speed) { engine.applySpeed() }
            .onChange(of: engine.pitchMode) { engine.applyPitchMode() }
            .onChange(of: engine.equalizer) { engine.applyEqualizer() }
            .onChange(of: engine.adjustments.aspectMode) { engine.applyAspectMode() }
            .onChange(of: colorSignature) { engine.refreshVideoComposition() }
            .onChange(of: engine.subtitleAppearance) { _, newValue in
                settings.updateSubtitleAppearance(newValue)
            }
            .onChange(of: settings.controlsAutoHideSeconds) { wakeControls() }
            .onChange(of: engine.isPlaying) { wakeControls() }
            .onChange(of: shouldShowTrafficLights) { _, visible in
                engine.setTrafficLightsVisible(visible, animated: true)
            }
            .onChange(of: engine.activeSheet) { _, newValue in
                if newValue == nil { rootFocused = true }
            }
            .onAppear {
                rootFocused = true
                installScrollWheelMonitorIfNeeded()
                engine.setTrafficLightsVisible(shouldShowTrafficLights, animated: false)
            }
            .onDisappear {
                removeScrollWheelMonitor()
            }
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
                if engine.showFileHub {
                    return engine.addURLsToFileHub(urls) > 0
                }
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
        .frame(
            minWidth: engine.isChromelessFloating ? 320 : 720,
            minHeight: engine.isChromelessFloating ? 180 : 440
        )
        .navigationTitle(engine.currentPlaylistItem?.title ?? "VHS")
    }

    // MARK: - Player area

    private var playerArea: some View {
        ZStack {
            Color.black
            mediaLayers
            statusLayers
            dragStrip
            controlsLayer
        }
        .clipped()
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let wasOutside = !isMouseInsidePlayer
                isMouseInsidePlayer = true
                if wasOutside {
                    lastHoverLocation = location
                    wakeControls()
                } else if let prev = lastHoverLocation {
                    let dx = location.x - prev.x
                    let dy = location.y - prev.y
                    if (dx * dx + dy * dy) >= 6.25 {
                        lastHoverLocation = location
                        wakeControls()
                    }
                } else {
                    lastHoverLocation = location
                    wakeControls()
                }
            case .ended:
                isMouseInsidePlayer = false
                lastHoverLocation = nil
            }
        }
        .animation(.smooth(duration: 0.24), value: engine.showFileHub)
        .animation(.snappy(duration: 0.2), value: engine.osd != nil)
        .animation(.smooth(duration: 0.22), value: engine.isLoading)
        .animation(.smooth(duration: 0.22), value: engine.isBuffering)
        .animation(.smooth(duration: 0.22), value: engine.loadError != nil)
        .animation(.smooth(duration: 0.22), value: engine.isExporting)
        .animation(.smooth(duration: 0.22), value: engine.isSavingChapters)
        .animation(.smooth(duration: 0.22), value: engine.isGeneratingAISubtitles)
        .animation(.smooth(duration: 0.22), value: engine.adjustments.hasGeometryChanges)
        .animation(.snappy(duration: 0.18), value: isDropTargeted)
    }

    @ViewBuilder
    private var mediaLayers: some View {
        if engine.showFileHub {
            FileHubView()
                .transition(.opacity)
        } else if !engine.hasMedia {
            WelcomeView(isDropTargeted: isDropTargeted)
                .transition(.opacity)
        } else {
            videoStage

            if engine.loadError == nil, engine.isAudioOnly {
                audioOnlyBadge
                    .transition(.opacity)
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
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                Spacer()
            }
            .padding(.top, 56)
            .allowsHitTesting(false)
        }

        if engine.hasMedia && engine.adjustments.hasGeometryChanges && controlsVisible && !engine.isChromelessFloating {
            VStack {
                geometryResetBadge
                Spacer()
            }
            .padding(.top, engine.isFullScreen ? 56 : 72)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        }

        if engine.isLoading {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.large)
                Text("Loading\u{2026}")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        } else if engine.isBuffering && engine.hasMedia {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Buffering\u{2026}")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
            .allowsHitTesting(false)
        }

        if let error = engine.loadError {
            errorCard(error)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }

        if engine.isExporting {
            exportCard
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }

        if engine.isSavingChapters {
            savingChaptersCard
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }

        if engine.isGeneratingAISubtitles {
            VStack {
                HStack {
                    Spacer()
                    aiSubtitleBanner
                }
                Spacer()
            }
            .padding(.top, 52)
            .padding(.trailing, 16)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if isDropTargeted && engine.hasMedia && !engine.showFileHub {
            activePlaybackDropOverlay
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
        }
    }

    private var geometryResetBadge: some View {
        var parts: [String] = []
        if abs(engine.adjustments.zoomScale - 1.0) > 0.01 {
            parts.append("\(Int((engine.adjustments.zoomScale * 100).rounded()))%")
        }
        if engine.adjustments.rotationDegrees != 0 {
            parts.append("\(engine.adjustments.rotationDegrees)°")
        }
        if engine.adjustments.flipHorizontal || engine.adjustments.flipVertical {
            parts.append("Flipped")
        }
        if engine.adjustments.aspectMode != .fit {
            parts.append(engine.adjustments.aspectMode.rawValue)
        }
        let summary = parts.isEmpty ? "Adjusted" : parts.joined(separator: " • ")

        return Button {
            withAnimation(.spring(duration: 0.3, bounce: 0.12)) {
                engine.resetVideoGeometry()
            }
        } label: {
            HStack(spacing: 6) {
                Text(summary)
                    .font(.caption.monospacedDigit().weight(.medium))
                Text("Reset")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
        .glassEffect(.regular.interactive(), in: .capsule)
        .onHover { isHoveringControls = $0 }
        .help("Reset zoom, rotation, flip, and aspect ratio")
    }

    @ViewBuilder
    private var controlsLayer: some View {
        if engine.showFileHub {
            EmptyView()
        } else if engine.hasMedia {
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.45), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: engine.isChromelessFloating ? 54 : 96)

                    Spacer()

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.5)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: engine.isChromelessFloating ? 72 : 128)
                }
                .allowsHitTesting(false)

                VStack {
                    floatingTopBar
                        .padding(.top, engine.isChromelessFloating ? 8 : (engine.isFullScreen ? 14 : 30))
                        .padding(.horizontal, engine.isChromelessFloating ? 10 : 16)
                        .offset(y: controlsVisible ? 0 : -6)
                        .onHover { isHoveringControls = $0 }

                    Spacer()

                    ControlsView()
                        .frame(maxWidth: 940)
                        .padding(.horizontal, engine.isChromelessFloating ? 10 : 16)
                        .padding(.bottom, engine.isChromelessFloating ? 10 : 16)
                        .offset(y: controlsVisible ? 0 : 8)
                        .onHover { isHoveringControls = $0 }
                }
            }
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.smooth(duration: 0.24), value: controlsVisible)
        } else {
            VStack {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Spacer()

                        FileHubQuickButton()

                        DiskAccessQuickButton()

                        HStack(spacing: 4) {
                            ControlButton(
                                systemName: "folder.badge.gearshape",
                                size: 13,
                                isActive: engine.showSidebar && engine.sidebarSection == .library,
                                help: "Smart Folder Library (⌥⌘1)"
                            ) {
                                withAnimation(.smooth(duration: 0.25)) {
                                    if engine.showSidebar && engine.sidebarSection == .library {
                                        engine.showSidebar = false
                                    } else {
                                        engine.sidebarSection = .library
                                        engine.showSidebar = true
                                    }
                                }
                            }

                            ControlButton(
                                systemName: "keyboard",
                                size: 13,
                                help: "Keyboard Shortcuts (⌘/)"
                            ) {
                                engine.activeSheet = .keyboardShortcuts
                            }

                            SettingsLink {
                                HoverableIconBadge {
                                    Image(systemName: "gearshape")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(width: 30, height: 30)
                                        .foregroundStyle(Color.primary)
                                        .contentShape(Circle())
                                }
                            }
                            .buttonStyle(TactileControlButtonStyle())
                            .help("Settings (⌘,)")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .glassEffect(.regular, in: .capsule)
                    }
                }
                .padding(.top, engine.isFullScreen ? 14 : 10)
                .padding(.horizontal, 16)
                Spacer()
            }
        }
    }

    /// Floating title bar supporting 1-click quick file rename, Finder tag badges, chapter indicator, 1-click lossless MP4 remux, PiP, and Chromeless Floating Mode.
    @ViewBuilder
    private var floatingTopBar: some View {
        if engine.isChromelessFloating {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        engine.returnToHome()
                    } label: {
                        Image(systemName: "house")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(TactileControlButtonStyle(pressedScale: 0.94))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("Back to Home")

                    Button {
                        engine.toggleChromelessFloatingMode()
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(TactileControlButtonStyle(pressedScale: 0.94))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("Restore standard window mode (⌥⌘F)")

                    Text(engine.currentPlaylistItem?.title ?? "")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassEffect(.regular, in: .capsule)

                    Spacer(minLength: 4)

                    ControlButton(
                        systemName: engine.isAlwaysOnTop ? "pin.fill" : "pin",
                        size: 12,
                        isActive: engine.isAlwaysOnTop,
                        help: engine.isAlwaysOnTop ? "Unpin Floating Window" : "Pin on Top"
                    ) {
                        engine.toggleAlwaysOnTop()
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        } else {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        engine.returnToHome()
                    } label: {
                        Label("Home", systemImage: "house")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .help("Back to Home (saves playback position)")

                    Button {
                        if engine.canRenameCurrentMedia {
                            engine.presentQuickRenameSheet()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(engine.currentPlaylistItem?.title ?? "")
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)

                            if !engine.currentFinderTags.isEmpty {
                                HStack(spacing: 3) {
                                    ForEach(engine.currentFinderTags.prefix(4), id: \.self) { tag in
                                        Circle()
                                            .fill(FinderTagService.color(for: tag))
                                            .frame(width: 8, height: 8)
                                    }
                                }
                            }

                            if engine.canRenameCurrentMedia {
                                Image(systemName: "pencil")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .opacity(isHoveringTitlePill ? 0.95 : 0.42)
                                    .animation(.easeOut(duration: 0.16), value: isHoveringTitlePill)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(TactileControlButtonStyle(pressedScale: 0.97))
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .onHover { isHoveringTitlePill = $0 }
                    .help(engine.canRenameCurrentMedia ? "Click to rename video file on disk (⌥⌘R)" : "")

                    if let chapter = engine.currentChapter {
                        Button {
                            withAnimation(.smooth(duration: 0.25)) {
                                engine.sidebarSection = .chapters
                                engine.showSidebar = true
                            }
                        } label: {
                            Label(chapter.title, systemImage: "flag.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .help("Current chapter — click to open Chapters panel")
                    }

                    if engine.isCurrentNonMP4LocalVideo {
                        Button {
                            Task { await engine.oneClickRemuxCurrentToMP4() }
                        } label: {
                            Label("Remux MP4", systemImage: "bolt.horizontal.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .help("One-click lossless remux to .mp4 without re-encoding (⌥⌘E)")
                    }

                    Spacer(minLength: 8)

                    FileHubQuickButton(compact: true)

                    HStack(spacing: 4) {
                        ControlButton(
                            systemName: "folder.badge.gearshape",
                            size: 13,
                            isActive: engine.showSidebar && engine.sidebarSection == .library,
                            help: "Smart Folder Library & Tag Browser (⌥⌘1)"
                        ) {
                            withAnimation(.smooth(duration: 0.25)) {
                                if engine.showSidebar && engine.sidebarSection == .library {
                                    engine.showSidebar = false
                                } else {
                                    engine.sidebarSection = .library
                                    engine.showSidebar = true
                                }
                            }
                        }

                        ControlButton(
                            systemName: engine.pipBridge.isPiPActive ? "pip.exit" : "pip",
                            size: 13,
                            isActive: engine.pipBridge.isPiPActive,
                            help: "Picture in Picture (⌃⌘P)"
                        ) {
                            engine.togglePictureInPicture()
                        }

                        ControlButton(
                            systemName: "macwindow.on.rectangle",
                            size: 13,
                            isActive: engine.isChromelessFloating,
                            help: "Chromeless Always-on-Top Floating Mode (⌥⌘F)"
                        ) {
                            engine.toggleChromelessFloatingMode()
                        }

                        ControlButton(
                            systemName: engine.isAlwaysOnTop ? "pin.fill" : "pin",
                            size: 13,
                            isActive: engine.isAlwaysOnTop,
                            help: "Always on Top"
                        ) {
                            engine.toggleAlwaysOnTop()
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .glassEffect(.regular, in: .capsule)
                }
            }
            .animation(.snappy(duration: 0.22), value: engine.currentChapter?.id)
            .frame(maxWidth: 940)
        }
    }

    /// Invisible strip so the window can still be dragged or double-clicked to zoom with the title bar hidden.
    private var dragStrip: some View {
        VStack {
            Color.clear
                .frame(height: 28)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) {
                    engine.performNativeTitlebarDoubleClick()
                }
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
                .animation(.spring(duration: 0.3, bounce: 0.1), value: adjustments.rotationDegrees)
                .animation(.spring(duration: 0.26, bounce: 0.08), value: adjustments.flipHorizontal)
                .animation(.spring(duration: 0.26, bounce: 0.08), value: adjustments.flipVertical)
                .animation(.smooth(duration: 0.24), value: adjustments.aspectMode)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var videoLayer: some View {
        if engine.useVLC {
            // libVLC renders into its own surface for formats AVFoundation can't play.
            VLCVideoView(videoView: engine.vlcBackend.videoView)
        } else if let ratio = engine.adjustments.aspectMode.targetRatio {
            PlayerVideoView(player: engine.player, gravity: .resize, pipBridge: engine.pipBridge)
                .aspectRatio(ratio, contentMode: .fit)
        } else {
            PlayerVideoView(player: engine.player, gravity: gravity, pipBridge: engine.pipBridge)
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
                singleTapTask?.cancel()
                singleTapTask = nil
                switch settings.doubleClickAction {
                case .fullScreen:
                    engine.toggleFullScreen()
                case .playPause:
                    engine.togglePlayPause()
                case .none:
                    break
                }
            }
            .onTapGesture(count: 1) {
                rootFocused = true
                if settings.doubleClickAction == .none {
                    engine.togglePlayPause()
                } else {
                    singleTapTask?.cancel()
                    singleTapTask = Task {
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled else { return }
                        engine.togglePlayPause()
                    }
                }
            }
            .gesture(
                WindowDragGesture(),
                including: (engine.isChromelessFloating && engine.adjustments.zoomScale <= 1.01) ? .all : .subviews
            )
            .gesture(
                panGesture,
                including: engine.adjustments.zoomScale > 1.01 ? .all : .subviews
            )
            .simultaneousGesture(magnifyGesture)
            .contextMenu {
                videoContextMenu
            }
    }

    @ViewBuilder
    private var videoContextMenu: some View {
        Button(engine.isPlaying ? "Pause" : "Play") {
            engine.togglePlayPause()
        }
        Button("Stop") {
            engine.stop()
        }

        Divider()

        Menu("Speed") {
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
        }

        Menu("Aspect Ratio") {
            ForEach(VideoAspectMode.allCases) { mode in
                Button {
                    engine.adjustments.aspectMode = mode
                } label: {
                    if engine.adjustments.aspectMode == mode {
                        Label(mode.rawValue, systemImage: "checkmark")
                    } else {
                        Text(mode.rawValue)
                    }
                }
            }
            if engine.adjustments.hasGeometryChanges {
                Divider()
                Button("Reset Video Geometry") {
                    engine.resetVideoGeometry()
                }
            }
        }

        if !engine.audioOptions.isEmpty {
            Menu("Audio Track") {
                ForEach(engine.audioOptions) { option in
                    Button {
                        engine.selectAudio(option.id)
                    } label: {
                        if engine.selectedAudioIndex == option.id {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            }
        }

        Menu("Subtitles") {
            Button {
                engine.selectSubtitle(nil)
            } label: {
                if engine.selectedSubtitleIndex == nil && engine.externalCues.isEmpty {
                    Label("Off", systemImage: "checkmark")
                } else {
                    Text("Off")
                }
            }
            ForEach(engine.subtitleOptions) { option in
                Button {
                    engine.selectSubtitle(option.id)
                } label: {
                    if engine.selectedSubtitleIndex == option.id && engine.externalCues.isEmpty {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            Divider()
            Button("Load Subtitle File\u{2026}") {
                engine.chooseSubtitleFile()
            }
            if engine.canGenerateAISubtitles {
                Button(engine.isGeneratingAISubtitles ? "Cancel AI Subtitles" : "Generate AI Subtitles") {
                    if engine.isGeneratingAISubtitles {
                        engine.cancelAISubtitles()
                    } else {
                        engine.generateAISubtitles()
                    }
                }
            }
        }

        Divider()

        Button("Quick Bookmark") {
            engine.addBookmark()
        }
        if engine.canEditChapters {
            Button("Add Chapter\u{2026}") {
                engine.presentAddChapterSheet()
            }
        }
        Button("Save Frame\u{2026}") {
            Task { await engine.saveScreenshot() }
        }
        Button("Copy Frame") {
            Task { await engine.copyScreenshot() }
        }

        Divider()

        Button(engine.pipBridge.isPiPActive ? "Exit Picture in Picture" : "Picture in Picture") {
            engine.togglePictureInPicture()
        }
        Button(engine.isChromelessFloating ? "Exit Chromeless Floating Mode" : "Chromeless Floating Mode") {
            engine.toggleChromelessFloatingMode()
        }
        Button(engine.isFullScreen ? "Exit Full Screen" : "Enter Full Screen") {
            engine.toggleFullScreen()
        }

        Divider()

        if engine.currentPlaylistItem?.url.isFileURL == true {
            Button("Reveal in Finder") {
                engine.revealCurrentInFinder()
            }
        }
        Button("Media Inspector") {
            withAnimation(.smooth(duration: 0.25)) {
                engine.sidebarSection = .inspector
                engine.showSidebar = true
            }
        }
        Button("Keyboard Shortcuts\u{2026}") {
            engine.activeSheet = .keyboardShortcuts
        }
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

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = magnifyBaseScale ?? engine.adjustments.zoomScale
                magnifyBaseScale = base
                let raw = min(max(base * value.magnification, 0.5), 4.0)
                let snapped = abs(raw - 1.0) < 0.04 ? 1.0 : raw
                engine.adjustments.zoomScale = snapped
                if snapped <= 1.0 {
                    engine.adjustments.panOffset = .zero
                }
            }
            .onEnded { _ in
                magnifyBaseScale = nil
                let percent = Int((engine.adjustments.zoomScale * 100).rounded())
                engine.showOSD(icon: "magnifyingglass", title: "Zoom \(percent)%")
            }
    }

    // MARK: - Controls auto-hide

    private func wakeControls() {
        hideTask?.cancel()
        NSCursor.setHiddenUntilMouseMoves(false)
        if !controlsAwake {
            withAnimation(.easeOut(duration: 0.2)) { controlsAwake = true }
        }
        guard engine.isPlaying, settings.controlsAutoHideSeconds > 0 else { return }
        let hideDelay = settings.controlsAutoHideSeconds
        hideTask = Task {
            try? await Task.sleep(for: .seconds(hideDelay))
            guard !Task.isCancelled, engine.isPlaying, !isHoveringControls, !engine.showQuickTagPopover else { return }
            controlsAwake = false
            if isMouseInsidePlayer,
               engine.mainWindow?.isKeyWindow == true,
               engine.activeSheet == nil {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    // MARK: - Overlays

    private var activePlaybackDropOverlay: some View {
        ZStack {
            Color.black.opacity(0.42)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    Color.accentColor.opacity(0.85),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .padding(22)

            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.bounce, value: isDropTargeted)
                Text("Drop Videos or Subtitles")
                    .font(.title3.weight(.semibold))
                Text("Release to open video files or attach .srt / .vtt subtitles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
        .allowsHitTesting(false)
    }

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
                Button("Home") { engine.returnToHome() }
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

    private var savingChaptersCard: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Saving chapters to video file…")
                .font(.callout.weight(.medium))
        }
        .padding(24)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var aiSubtitleBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.pulse.wholeSymbol, isActive: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(engine.aiSubtitleStatusMessage.isEmpty ? "Generating AI subtitles…" : engine.aiSubtitleStatusMessage)
                    .font(.caption.weight(.medium))
                    .contentTransition(.numericText())
                    .lineLimit(1)
                ProgressView(value: min(max(engine.aiSubtitleProgress, 0.02), 1.0))
                    .progressViewStyle(.linear)
                    .frame(width: 180)
            }

            Button {
                engine.cancelAISubtitles()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Cancel AI subtitle generation")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    // MARK: - Mouse Scroll Wheel Seeking & Option+Scroll Volume

    private func installScrollWheelMonitorIfNeeded() {
        guard scrollWheelMonitor == nil else { return }
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handleScrollWheelEvent(event)
        }
    }

    private func removeScrollWheelMonitor() {
        if let monitor = scrollWheelMonitor {
            NSEvent.removeMonitor(monitor)
            scrollWheelMonitor = nil
        }
    }

    private func handleScrollWheelEvent(_ event: NSEvent) -> NSEvent? {
        let isOptionVolume = event.modifierFlags.contains(.option)
            && !event.modifierFlags.contains(.command)
            && !event.modifierFlags.contains(.control)
        guard isOptionVolume || settings.scrollWheelSeekEnabled else { return event }
        guard engine.hasMedia,
              !engine.showFileHub,
              engine.activeSheet == nil,
              !engine.showQuickTagPopover else {
            return event
        }
        guard let playerWindow = engine.mainWindow,
              event.window === playerWindow else {
            return event
        }

        // Allow native scrolling inside the trailing 340pt Sidebar when open.
        if engine.showSidebar {
            let sidebarLeadingX = playerWindow.contentLayoutRect.maxX - 342
            if event.locationInWindow.x >= sidebarLeadingX {
                return event
            }
        }

        // Ignore trackpad coasting momentum so seeking/volume stops as soon as fingers lift.
        if !event.momentumPhase.isEmpty {
            return event
        }
        if event.phase == .ended || event.phase == .cancelled {
            scrollSeekAccumulator = 0
            scrollVolumeAccumulator = 0
            return event
        }

        let dominantDelta: CGFloat
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            dominantDelta = event.isDirectionInvertedFromDevice
                ? -event.scrollingDeltaY
                : event.scrollingDeltaY
        } else {
            dominantDelta = event.isDirectionInvertedFromDevice
                ? -event.scrollingDeltaX
                : event.scrollingDeltaX
        }

        guard abs(dominantDelta) > 0.0001 else { return event }

        // Option + Scroll Wheel adjusts volume smoothly in 5% increments.
        if isOptionVolume {
            let volumeStep = 0.05
            if !event.hasPreciseScrollingDeltas {
                let sign: Double = dominantDelta > 0 ? 1.0 : -1.0
                wakeControls()
                engine.adjustVolume(by: sign * volumeStep)
                return nil
            } else {
                let stepThreshold: CGFloat = 18.0
                scrollVolumeAccumulator += dominantDelta
                if abs(scrollVolumeAccumulator) >= stepThreshold {
                    let steps = Int(scrollVolumeAccumulator / stepThreshold)
                    scrollVolumeAccumulator -= CGFloat(steps) * stepThreshold
                    wakeControls()
                    engine.adjustVolume(by: Double(steps) * volumeStep)
                }
                return nil
            }
        }

        let skipUnit = settings.scrollWheelSkipSeconds
        let directionMultiplier: Double = settings.invertScrollWheelSeek ? -1.0 : 1.0

        if !event.hasPreciseScrollingDeltas {
            // Discrete physical mouse wheel notch
            let sign: Double = dominantDelta > 0 ? 1.0 : -1.0
            wakeControls()
            engine.skip(by: sign * directionMultiplier * skipUnit)
            return nil
        } else {
            // Smooth trackpad / Magic Mouse gesture: accumulate 28pt per step
            let stepThreshold: CGFloat = 28.0
            scrollSeekAccumulator += dominantDelta
            if abs(scrollSeekAccumulator) >= stepThreshold {
                let steps = Int(scrollSeekAccumulator / stepThreshold)
                scrollSeekAccumulator -= CGFloat(steps) * stepThreshold
                wakeControls()
                engine.skip(by: Double(steps) * directionMultiplier * skipUnit)
            }
            return nil
        }
    }

    // MARK: - Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // Don't hijack keystrokes while typing inside a sidebar or popover TextField.
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return .ignored
        }

        if engine.showFileHub {
            if press.key == .escape, press.modifiers.isEmpty {
                engine.closeFileHub()
                return .handled
            }
            return .ignored
        }

        // Instant Finder color tags via ⌃1 … ⌃7 while watching
        if press.modifiers == .control,
           let digit = Int(press.characters),
           (1...7).contains(digit) {
            guard engine.canTagCurrentMedia else { return .ignored }
            wakeControls()
            engine.toggleFinderColorDigit(digit)
            return .handled
        }

        // Leave menu-style shortcuts (⌘… / ⌥…) to the menu bar.
        guard !press.modifiers.contains(.command), !press.modifiers.contains(.option) else {
            return .ignored
        }
        let shift = press.modifiers.contains(.shift)

        if press.key == .escape {
            if engine.showQuickTagPopover {
                engine.showQuickTagPopover = false
                return .handled
            }
            if engine.isChromelessFloating {
                engine.toggleChromelessFloatingMode()
                return .handled
            }
            if engine.isFullScreen {
                engine.toggleFullScreen()
                return .handled
            }
            return .ignored
        }

        if press.key == .space {
            wakeControls()
            engine.togglePlayPause()
            return .handled
        }

        guard engine.hasMedia else { return .ignored }
        wakeControls()

        switch press.key {
        case .leftArrow:
            let base = settings.arrowKeySkipSeconds
            engine.skip(by: -(shift ? base * 6.0 : base))
            return .handled
        case .rightArrow:
            let base = settings.arrowKeySkipSeconds
            engine.skip(by: shift ? base * 6.0 : base)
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

        if let digit = Int(press.characters) {
            if engine.showQuickTagPopover, (1...7).contains(digit) {
                engine.toggleFinderColorDigit(digit)
                return .handled
            }
            if !engine.showQuickTagPopover, (0...9).contains(digit), engine.duration > 0 {
                let target = engine.duration * Double(digit) * 0.1
                engine.seek(to: target)
                engine.showOSD(
                    icon: "clock",
                    title: "Jump to \(digit * 10)%",
                    detail: TimeFormatter.string(from: target)
                )
                return .handled
            }
        }

        switch press.characters.lowercased() {
        case "j":
            engine.skip(by: -Double(settings.skipInterval))
        case "k":
            engine.togglePlayPause()
        case "l":
            engine.skip(by: Double(settings.skipInterval))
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
            if shift {
                engine.presentAddLabeledBookmarkSheet()
            } else {
                engine.addBookmark()
            }
        case "t":
            if engine.canTagCurrentMedia {
                engine.showQuickTagPopover.toggle()
            }
        default:
            return .ignored
        }
        return .handled
    }
}

/// Captures the hosting `NSWindow` of the main player scene so window-level actions never target auxiliary windows (like Settings).
private struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onResolve = onResolve
        if let window = nsView.window {
            onResolve(window)
        }
    }

    final class ObserverView: NSView {
        var onResolve: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onResolve?(window)
            }
        }
    }
}
