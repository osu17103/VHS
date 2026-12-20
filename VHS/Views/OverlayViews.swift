import SwiftUI

// MARK: - Overlays

/// Renders external (.srt / .vtt) subtitles over the video.
struct SubtitleOverlay: View {
    @Environment(PlayerEngine.self) private var engine
    var controlsVisible: Bool

    var body: some View {
        let appearance = engine.subtitleAppearance
        let isCompact = engine.isChromelessFloating
        let effectiveFontSize = isCompact ? max(12, appearance.fontSize * 0.65) : appearance.fontSize
        let effectiveBottomOffset: CGFloat = if isCompact {
            controlsVisible ? 58 : 16
        } else {
            controlsVisible ? max(appearance.bottomOffset + 70, 118) : appearance.bottomOffset
        }

        VStack {
            Spacer()
            if let text = engine.currentSubtitleText {
                Text(text)
                    .font(.system(size: effectiveFontSize, weight: appearance.boldText ? .semibold : .regular))
                    .foregroundStyle(appearance.colorOption.swiftUIColor)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                    .padding(.horizontal, isCompact ? 10 : 14)
                    .padding(.vertical, isCompact ? 4 : 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.black.opacity(appearance.backgroundOpacity))
                    )
                    .padding(.horizontal, isCompact ? 14 : 40)
                    .padding(.bottom, effectiveBottomOffset)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.24), value: controlsVisible)
        .animation(.easeOut(duration: 0.12), value: engine.currentSubtitleText)
        .allowsHitTesting(false)
    }
}

struct OSDView: View {
    let message: OSDMessage

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: message.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.title)
                        .font(.headline)
                        .contentTransition(.numericText())
                    if let detail = message.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                }
            }
            if let level = message.level {
                ProgressView(value: min(max(level, 0), 1))
                    .progressViewStyle(.linear)
                    .frame(width: 160)
                    .animation(.easeOut(duration: 0.12), value: level)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .animation(.snappy(duration: 0.16), value: message.id)
    }
}

// MARK: - Welcome screen

struct WelcomeView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.colorScheme) private var colorScheme
    var isDropTargeted: Bool
    @State private var confirmClearRecents = false

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor.opacity(0.18))
                                .frame(width: 96, height: 96)
                                .blur(radius: 18)

                            Image(systemName: "play.rectangle.fill")
                                .font(.system(size: 56, weight: .medium))
                                .foregroundStyle(.tint)
                                .symbolRenderingMode(.hierarchical)
                        }

                        VStack(spacing: 5) {
                            Text("VHS")
                                .font(.largeTitle.weight(.bold))
                            Text("Your Mac Video Hub — drop videos or folders here, or open File Hub to organize everything")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    GlassEffectContainer(spacing: 10) {
                        if geo.size.width >= 660 {
                            HStack(spacing: 10) {
                                welcomePrimaryButtons
                            }
                            .controlSize(.large)
                        } else {
                            VStack(spacing: 10) {
                                HStack(spacing: 10) {
                                    Button("File Hub", systemImage: "square.grid.2x2.fill") {
                                        engine.openFileHub()
                                    }
                                    .buttonStyle(.glassProminent)

                                    Button("Open Files\u{2026}", systemImage: "folder") { engine.presentOpenPanel() }
                                        .buttonStyle(.glass)
                                }
                                HStack(spacing: 10) {
                                    Button("New Playlist\u{2026}", systemImage: "play.square.stack") {
                                        engine.createSavedPlaylistFromOpenPanel()
                                    }
                                    .buttonStyle(.glass)

                                    Button("Open URL\u{2026}", systemImage: "link") { engine.activeSheet = .openURL }
                                        .buttonStyle(.glass)
                                }
                            }
                            .controlSize(.large)
                        }
                    }

                    WelcomeFileHubSummaryCard()

                    if !engine.savedPlaylistStore.playlists.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(
                                    "Saved Playlists (\(engine.savedPlaylistStore.playlists.count)/\(SavedPlaylistStore.maxPlaylists))",
                                    systemImage: "play.square.stack.fill"
                                )
                                .font(.headline)
                                Spacer()
                                if engine.savedPlaylistStore.canAddMore {
                                    Button("+ New") { engine.createSavedPlaylistFromOpenPanel() }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                }
                            }

                            VStack(spacing: 4) {
                                ForEach(engine.savedPlaylistStore.playlists) { saved in
                                    WelcomeSavedPlaylistRow(saved: saved)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: 460)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    }

                    if !engine.recents.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Recent", systemImage: "clock")
                                    .font(.headline)
                                Spacer()
                                Button("Clear") { confirmClearRecents = true }
                                    .buttonStyle(.link)
                                    .font(.caption)
                            }
                            VStack(spacing: 2) {
                                ForEach(engine.recents.prefix(8)) { entry in
                                    WelcomeRecentRow(entry: entry)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: 460)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    }

                    HStack(spacing: 12) {
                        Button("⇧⌘H File Hub") {
                            engine.openFileHub()
                        }
                        .buttonStyle(.plain)
                        Text("•")
                        Button("⌘O Open") {
                            engine.presentOpenPanel()
                        }
                        .buttonStyle(.plain)
                        Text("•")
                        Button("⌘U Open URL") {
                            engine.activeSheet = .openURL
                        }
                        .buttonStyle(.plain)
                        Text("•")
                        Button("⌘/ Shortcuts") {
                            engine.activeSheet = .keyboardShortcuts
                        }
                        .buttonStyle(.plain)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .confirmationDialog(
            "Clear Recent History?",
            isPresented: $confirmClearRecents,
            titleVisibility: .visible
        ) {
            Button("Clear Recent History", role: .destructive) {
                engine.clearRecents()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes recently played items from the Welcome screen. Your media files on disk are not affected.")
        }
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                RadialGradient(
                    colors: [
                        Color.accentColor.opacity(colorScheme == .dark ? 0.11 : 0.06),
                        Color.clear
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 460
                )
            }
            .ignoresSafeArea()
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                        .background(
                            RoundedRectangle(cornerRadius: 20)
                                .fill(Color.accentColor.opacity(0.08))
                        )
                        .padding(20)

                    Label("Drop videos or folders to play", systemImage: "arrow.down.doc.fill")
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .glassEffect(.regular, in: .capsule)
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.snappy(duration: 0.2), value: isDropTargeted)
    }

    @ViewBuilder
    private var welcomePrimaryButtons: some View {
        Button("File Hub", systemImage: "square.grid.2x2.fill") {
            engine.openFileHub()
        }
        .buttonStyle(.glassProminent)

        Button("Open Files\u{2026}", systemImage: "folder") { engine.presentOpenPanel() }
            .buttonStyle(.glass)

        Button("New Playlist\u{2026}", systemImage: "play.square.stack") {
            engine.createSavedPlaylistFromOpenPanel()
        }
        .buttonStyle(.glass)

        Button("Open URL\u{2026}", systemImage: "link") { engine.activeSheet = .openURL }
            .buttonStyle(.glass)
    }
}

private struct WelcomeFileHubSummaryCard: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        let hub = engine.fileHubStore
        let total = hub.totalVideoCount
        let collections = hub.collections
        let continueCount = hub.count(for: .continueWatching, profileStore: engine.profileStore)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    total > 0 ? "File Hub (\(total) \(total == 1 ? "video" : "videos"))" : "File Hub",
                    systemImage: "square.grid.2x2.fill"
                )
                .font(.headline)

                Spacer()

                Button(total > 0 ? "Open Hub →" : "Add & Organize Videos →") {
                    engine.openFileHub()
                }
                .buttonStyle(.link)
                .font(.caption.weight(.semibold))
            }

            if total == 0 && collections.isEmpty {
                Text("Add any amount of video files or folders from across your Mac and organize them into custom Collections, Tags, Favorites, and drag-and-drop Custom Orders.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        WelcomeHubChip(
                            title: "All (\(total))",
                            systemImage: "film.stack",
                            iconColor: .accentColor,
                            tint: .accentColor
                        ) {
                            engine.openFileHub(selection: .all)
                        }

                        if hub.favoritesCount > 0 {
                            WelcomeHubChip(
                                title: "Favorites (\(hub.favoritesCount))",
                                systemImage: "star.fill",
                                iconColor: .yellow,
                                tint: .yellow
                            ) {
                                engine.openFileHub(selection: .favorites)
                            }
                        }

                        if continueCount > 0 {
                            WelcomeHubChip(
                                title: "Continue (\(continueCount))",
                                systemImage: "play.circle.fill",
                                iconColor: .orange,
                                tint: .orange
                            ) {
                                engine.openFileHub(selection: .continueWatching)
                            }
                        }

                        ForEach(collections) { col in
                            let colCount = hub.count(for: .collection(col.id), profileStore: engine.profileStore)
                            WelcomeHubChip(
                                title: "\(col.name) (\(colCount))",
                                systemImage: col.icon,
                                iconColor: col.color.swiftUIColor,
                                tint: col.color.swiftUIColor
                            ) {
                                engine.openFileHub(selection: .collection(col.id))
                            }
                            .contextMenu {
                                Button("Open “\(col.name)” in File Hub") {
                                    engine.openFileHub(selection: .collection(col.id))
                                }
                                Button("Play “\(col.name)” Now") {
                                    let items = hub.displayedEntries(
                                        for: .collection(col.id),
                                        searchQuery: "",
                                        profileStore: engine.profileStore,
                                        recents: engine.recents
                                    )
                                    engine.playHubEntries(items)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

private struct WelcomeHubChip: View {
    let title: String
    let systemImage: String
    let iconColor: Color
    let tint: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(tint.opacity(isHovering ? 0.28 : 0.16))
            )
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(isHovering ? 0.45 : 0), lineWidth: 1)
            )
            .animation(.easeOut(duration: 0.15), value: isHovering)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
        .onHover { isHovering = $0 }
    }
}

private struct WelcomeSavedPlaylistRow: View {
    @Environment(PlayerEngine.self) private var engine
    let saved: SavedPlaylist
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                engine.playSavedPlaylist(saved)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tint)
                    Text(saved.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Text(saved.summaryLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click once to play “\(saved.name)”")

            HStack(spacing: 2) {
                Button {
                    engine.bulkAddFilesToSavedPlaylist(saved)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Bulk add videos to “\(saved.name)”")

                Button {
                    engine.presentEditSavedPlaylistSheet(saved)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Edit “\(saved.name)”")
            }
            .opacity(isHovering ? 1 : 0.45)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
        )
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Play Now") { engine.playSavedPlaylist(saved) }
            Button("Edit Playlist…") { engine.presentEditSavedPlaylistSheet(saved) }
            Button("Bulk Add Videos…") { engine.bulkAddFilesToSavedPlaylist(saved) }
            Divider()
            Button("Delete Saved Playlist", role: .destructive) {
                engine.deleteSavedPlaylist(saved)
            }
        }
    }
}

private struct WelcomeRecentRow: View {
    @Environment(PlayerEngine.self) private var engine
    let entry: RecentMediaEntry
    @State private var isHovering = false

    var body: some View {
        Button {
            engine.openRecent(entry)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: entry.url?.isFileURL == false ? "globe" : "film")
                    .font(.callout)
                    .foregroundStyle(isHovering ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(entry.title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if entry.progressFraction > 0.01 {
                    ProgressView(value: entry.progressFraction)
                        .frame(width: 56)
                    Text(TimeFormatter.string(from: entry.lastPosition))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if entry.duration > 0 {
                    Text(TimeFormatter.string(from: entry.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .animation(.easeOut(duration: 0.15), value: isHovering)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.985))
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Open") { engine.openRecent(entry) }
            if let url = entry.url, url.isFileURL {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Divider()
            Button("Remove from Recent", role: .destructive) {
                engine.removeRecent(entry)
            }
        }
    }
}

// MARK: - Home Page Disk & File Access Quick Button

/// Quick button in the top-right corner of the home page for checking and granting
/// macOS Full Disk Access and folder permissions so VHS can view, add, and modify files everywhere.
struct DiskAccessQuickButton: View {
    @State private var diskAccess = DiskAccessService.shared
    @State private var showingPopover = false

    var body: some View {
        Button {
            diskAccess.refreshFullDiskAccessStatus()
            showingPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: diskAccess.hasFullDiskAccess ? "checkmark.shield.fill" : "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(diskAccess.hasFullDiskAccess ? Color.green : Color.orange)
                    .contentTransition(.symbolEffect(.replace))

                Text(diskAccess.hasFullDiskAccess ? "Full Disk Access" : "Grant Disk Access")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(
            diskAccess.hasFullDiskAccess
                ? "VHS has Full Disk Access to view, add, and modify files across your Mac"
                : "Allow VHS to view, add, and change files across all folders and drives on your Mac"
        )
        .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
            DiskAccessPopoverContent(diskAccess: diskAccess)
        }
    }
}

private struct DiskAccessPopoverContent: View {
    let diskAccess: DiskAccessService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: diskAccess.hasFullDiskAccess ? "checkmark.shield.fill" : "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(diskAccess.hasFullDiskAccess ? Color.green : Color.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Mac File & Disk Access")
                        .font(.headline)
                    Text(diskAccess.hasFullDiskAccess ? "Full Disk Access Enabled" : "Full Disk Access Not Enabled")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(diskAccess.hasFullDiskAccess ? Color.green : Color.orange)
                }

                Spacer()

                Button {
                    diskAccess.refreshFullDiskAccessStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("Re-check permission status")
            }

            Text(
                diskAccess.hasFullDiskAccess
                    ? "VHS has permission to view, add, rename, move, and manage files across all folders and drives on this Mac."
                    : "Grant Full Disk Access so VHS can view, add, rename, and modify videos across all folders and drives on your Mac without prompts."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if diskAccess.hasFullDiskAccess {
                Button {
                    diskAccess.openFullDiskAccessSettings()
                } label: {
                    Label("Open Full Disk Access Settings", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } else {
                Button {
                    diskAccess.openFullDiskAccessSettings()
                } label: {
                    Label("Open Full Disk Access Settings", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                VStack(alignment: .leading, spacing: 3) {
                    Text("1. In System Settings, switch VHS ON under Full Disk Access.")
                    Text("2. If VHS isn’t listed yet, click + and choose VHS.app (or drag it in).")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await diskAccess.requestStandardFolderAccess() }
                } label: {
                    HStack(spacing: 5) {
                        if diskAccess.isRequestingFolders {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "folder.badge.plus")
                        }
                        Text("Allow Common Folders")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(diskAccess.isRequestingFolders)
                .help("Request macOS permission for Desktop, Documents, Downloads, Movies, and External Drives right now")

                Button {
                    diskAccess.revealAppInFinder()
                } label: {
                    Label("Reveal VHS.app", systemImage: "magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Show VHS.app in Finder so you can add or drag it into Full Disk Access")
            }

            if !diskAccess.folderStatuses.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Locations")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(diskAccess.folderStatuses) { folder in
                        HStack(spacing: 8) {
                            Image(systemName: folder.icon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(folder.name)
                                .font(.caption)
                            Spacer()
                            Label(
                                folder.isGranted ? "Allowed" : "Needs Access",
                                systemImage: folder.isGranted ? "checkmark.circle.fill" : "exclamationmark.circle"
                            )
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(folder.isGranted ? Color.green : Color.orange)
                        }
                    }
                }
            }

            if let note = diskAccess.statusNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button("Files & Folders Settings…") {
                    diskAccess.openFilesAndFoldersSettings()
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                Text("Auto-updates on return")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 350)
    }
}
