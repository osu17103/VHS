import AppKit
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
                case .library:
                    LibraryPanel()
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
            .animation(.easeInOut(duration: 0.16), value: engine.sidebarSection)
        }
        .background(.ultraThinMaterial)
    }
}

// MARK: - Smart Folder Library & Finder Tag Filtering

struct LibraryPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        @Bindable var store = engine.libraryStore
        let filtered = store.filteredItems(profileStore: engine.profileStore)

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    engine.presentAddWatchedFolderPanel()
                } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }

                Button {
                    engine.presentBatchRenameForLibrary()
                } label: {
                    Label("Batch Rename", systemImage: "pencil.and.list.clipboard")
                }
                .disabled(filtered.isEmpty)
                .help("Batch rename filtered library videos with regex/pattern presets")

                Spacer()

                if store.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                }

                Button {
                    store.refreshLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(store.watchedFolders.isEmpty)
                .help("Rescan watched folders")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if !store.watchedFolders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.watchedFolders) { folder in
                            HStack(spacing: 4) {
                                Image(systemName: "folder.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                Text(folder.name)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                Button {
                                    store.removeWatchedFolder(id: folder.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Stop watching “\(folder.name)”")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
                                }
                                Divider()
                                Button("Stop Watching Folder", role: .destructive) {
                                    store.removeWatchedFolder(id: folder.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                }
            }

            Divider()

            // Search & Multi-Facet Filter Bar
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Search title, folder, or tag…", text: $store.searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if store.hasActiveFilters {
                        Button("Reset") {
                            store.resetFilters()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))

                // Finder Tag Filter Pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        TagFilterPill(
                            title: "All Tags",
                            dotColor: nil,
                            isSelected: store.selectedTag == nil
                        ) {
                            store.selectedTag = nil
                        }

                        TagFilterPill(
                            title: "Untagged",
                            dotColor: .secondary.opacity(0.5),
                            isSelected: store.selectedTag == MediaLibraryStore.untaggedFilterToken
                        ) {
                            store.selectedTag = (store.selectedTag == MediaLibraryStore.untaggedFilterToken)
                                ? nil
                                : MediaLibraryStore.untaggedFilterToken
                        }

                        ForEach(store.availableTags, id: \.self) { tag in
                            let selected = store.selectedTag?.caseInsensitiveCompare(tag) == .orderedSame
                            TagFilterPill(
                                title: tag,
                                dotColor: FinderTagService.color(for: tag),
                                isSelected: selected
                            ) {
                                store.selectedTag = selected ? nil : tag
                            }
                        }
                    }
                }

                // Watch Status, Resolution, Duration & Sort Menus
                HStack(spacing: 6) {
                    Menu {
                        ForEach(MediaWatchStatus.allCases) { status in
                            Button {
                                store.watchStatusFilter = status
                            } label: {
                                if store.watchStatusFilter == status {
                                    Label(status.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(status.rawValue)
                                }
                            }
                        }
                    } label: {
                        FilterChipLabel(
                            title: store.watchStatusFilter == .all ? "Status" : store.watchStatusFilter.rawValue,
                            isActive: store.watchStatusFilter != .all
                        )
                    }
                    .menuStyle(.borderlessButton)

                    Menu {
                        ForEach(LibraryResolutionFilter.allCases) { res in
                            Button {
                                store.resolutionFilter = res
                            } label: {
                                if store.resolutionFilter == res {
                                    Label(res.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(res.rawValue)
                                }
                            }
                        }
                    } label: {
                        FilterChipLabel(
                            title: store.resolutionFilter == .all ? "Res" : store.resolutionFilter.rawValue,
                            isActive: store.resolutionFilter != .all
                        )
                    }
                    .menuStyle(.borderlessButton)

                    Menu {
                        ForEach(LibraryDurationFilter.allCases) { dur in
                            Button {
                                store.durationFilter = dur
                            } label: {
                                if store.durationFilter == dur {
                                    Label(dur.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(dur.rawValue)
                                }
                            }
                        }
                    } label: {
                        FilterChipLabel(
                            title: store.durationFilter == .all ? "Length" : store.durationFilter.rawValue,
                            isActive: store.durationFilter != .all
                        )
                    }
                    .menuStyle(.borderlessButton)

                    Spacer()

                    Menu {
                        ForEach(LibrarySortOrder.allCases) { order in
                            Button {
                                store.sortOrder = order
                            } label: {
                                if store.sortOrder == order {
                                    Label(order.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(order.rawValue)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(store.sortOrder.rawValue)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if store.watchedFolders.isEmpty {
                ContentUnavailableView {
                    Label("No Watched Folders", systemImage: "folder.badge.gearshape")
                } description: {
                    Text("Watch local folders to browse, instant-filter by Finder tags, resolution, duration, or watch status, and batch-rename clips.")
                } actions: {
                    Button("Add Watched Folder…") {
                        engine.presentAddWatchedFolderPanel()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if filtered.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Videos", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Indexed \(store.items.count) videos across \(store.watchedFolders.count) watched \(store.watchedFolders.count == 1 ? "folder" : "folders").")
                } actions: {
                    if store.hasActiveFilters {
                        Button("Reset Filters") {
                            store.resetFilters()
                        }
                    }
                }
            } else {
                List(filtered) { item in
                    let isCurrent = engine.currentPlaylistItem?.url.standardizedFileURL == item.url.standardizedFileURL
                    let profile = engine.profileStore.profile(for: item.url)
                    LibraryVideoRow(
                        item: item,
                        isCurrent: isCurrent,
                        isPlaying: isCurrent && engine.isPlaying,
                        watchStatus: profile?.watchStatus ?? .unwatched,
                        progressFraction: profile?.progressFraction ?? 0,
                        onPlay: { engine.playLibraryItem(item) }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        engine.playLibraryItem(item)
                    }
                    .contextMenu {
                        Button("Play") {
                            engine.playLibraryItem(item)
                        }
                        Button("Add to Playlist") {
                            engine.appendLibraryItem(item)
                        }

                        Divider()

                        Menu("Finder Tags") {
                            ForEach(FinderColorTag.allCases) { colorTag in
                                let hasTag = item.finderTags.contains {
                                    $0.caseInsensitiveCompare(colorTag.rawValue) == .orderedSame
                                }
                                Button {
                                    engine.toggleFinderTag(colorTag.rawValue, on: item.url)
                                } label: {
                                    if hasTag {
                                        Label(colorTag.rawValue, systemImage: "checkmark")
                                    } else {
                                        Text(colorTag.rawValue)
                                    }
                                }
                            }
                        }

                        let watched = (profile?.watchStatus == .watched)
                        Button(watched ? "Mark as Unwatched" : "Mark as Watched") {
                            engine.profileStore.markWatched(!watched, for: item.url)
                        }

                        if item.url.pathExtension.lowercased() != "mp4" {
                            Button("One-Click Lossless Remux to MP4…") {
                                Task { await engine.remuxFileToMP4(item.url) }
                            }
                        }

                        Divider()

                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

private struct TagFilterPill: View {
    let title: String
    let dotColor: Color?
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.caption2.weight(isSelected ? .semibold : .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(
                    isSelected
                        ? Color.accentColor.opacity(isHovering ? 0.30 : 0.24)
                        : Color.primary.opacity(isHovering ? 0.12 : 0.07)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.75) : Color.clear,
                    lineWidth: 1
                )
            )
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.snappy(duration: 0.16), value: isSelected)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.94))
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

private struct FilterChipLabel: View {
    let title: String
    let isActive: Bool

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 3) {
            Text(title)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
        }
        .font(.caption2.weight(isActive ? .semibold : .medium))
        .foregroundStyle(isActive ? Color.accentColor : (isHovering ? Color.primary : Color.secondary))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isActive
                        ? Color.accentColor.opacity(isHovering ? 0.24 : 0.16)
                        : Color.primary.opacity(isHovering ? 0.12 : 0.06)
                )
        )
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

private struct LibraryVideoRow: View {
    let item: LibraryVideoItem
    let isCurrent: Bool
    let isPlaying: Bool
    let watchStatus: MediaWatchStatus
    let progressFraction: Double
    let onPlay: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            watchBadge
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.callout.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isHovering {
                        Button(action: onPlay) {
                            Image(systemName: "play.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("Play “\(item.title)”")
                    } else if item.duration > 0 {
                        Text(TimeFormatter.string(from: item.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 5) {
                    Text(item.folderName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    if let res = item.resolutionBadge {
                        Text(res)
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
                    }

                    Text(item.url.pathExtension.uppercased())
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 2)

                    if !item.finderTags.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(item.finderTags.prefix(5), id: \.self) { tag in
                                Circle()
                                    .fill(FinderTagService.color(for: tag))
                                    .frame(width: 7, height: 7)
                                    .help(tag)
                            }
                        }
                    }
                }

                if watchStatus == .inProgress, progressFraction > 0.02 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.12))
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: geo.size.width * progressFraction)
                        }
                    }
                    .frame(height: 2.5)
                }
            }
        }
        .padding(.vertical, 3)
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var watchBadge: some View {
        if isCurrent {
            Image(systemName: "speaker.wave.2.fill")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.variableColor.iterative, isActive: isPlaying)
        } else {
            switch watchStatus {
            case .unwatched:
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .help("Unwatched")
            case .inProgress:
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help("In Progress")
            case .watched:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green.opacity(0.8))
                    .help("Watched")
            case .all:
                EmptyView()
            }
        }
    }
}

// MARK: - Playlist

struct PlaylistPanel: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var renamingPlaylist: SavedPlaylist?
    @State private var renameText = ""

    private var isShowingRenameAlert: Binding<Bool> {
        Binding(
            get: { renamingPlaylist != nil },
            set: { if !$0 { renamingPlaylist = nil } }
        )
    }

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
                Button {
                    engine.presentSaveCurrentPlaylistSheet()
                } label: {
                    Label("Save", systemImage: "star.square.on.square")
                }
                .disabled(engine.playlist.isEmpty)
                .help("Save current queue as a 1-click playlist (up to \(SavedPlaylistStore.maxPlaylists))")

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
                    Button("Save Current Playlist…") {
                        engine.presentSaveCurrentPlaylistSheet()
                    }
                    .disabled(engine.playlist.isEmpty)

                    Button("New Saved Playlist from Files…") {
                        engine.createSavedPlaylistFromOpenPanel()
                    }

                    Divider()

                    Button("Batch Rename Playlist Files…") {
                        engine.presentBatchRenameForPlaylist()
                    }
                    .disabled(engine.playlist.isEmpty)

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

            savedPlaylistsSection

            Divider()

            if engine.playlist.isEmpty {
                ContentUnavailableView(
                    "Playlist Empty",
                    systemImage: "music.note.list",
                    description: Text("Click a saved playlist above for 1-click playback, or open files to build a queue.")
                )
            } else {
                List {
                    ForEach(Array(engine.playlist.enumerated()), id: \.element.id) { index, item in
                        let isCurrent = item.id == engine.currentItemID
                        PlaylistRow(item: item, isCurrent: isCurrent, isPlaying: isCurrent && engine.isPlaying)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { engine.play(index: index) }
                            .contextMenu {
                                Button("Play") { engine.play(index: index) }
                                if item.url.isFileURL {
                                    Menu("Finder Tags") {
                                        let tags = FinderTagService.readTags(for: item.url)
                                        ForEach(FinderColorTag.allCases) { colorTag in
                                            let hasTag = tags.contains {
                                                $0.caseInsensitiveCompare(colorTag.rawValue) == .orderedSame
                                            }
                                            Button {
                                                engine.toggleFinderTag(colorTag.rawValue, on: item.url)
                                            } label: {
                                                if hasTag {
                                                    Label(colorTag.rawValue, systemImage: "checkmark")
                                                } else {
                                                    Text(colorTag.rawValue)
                                                }
                                            }
                                        }
                                    }
                                    if item.url.pathExtension.lowercased() != "mp4" {
                                        Button("One-Click Lossless Remux to MP4…") {
                                            Task { await engine.remuxFileToMP4(item.url) }
                                        }
                                    }
                                    Button("Reveal in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                    }
                                }
                                Divider()
                                Button("Remove from Playlist", role: .destructive) {
                                    engine.removeFromPlaylist(ids: [item.id])
                                }
                                if item.url.isFileURL {
                                    Button("Move to Trash", role: .destructive) {
                                        Task { await engine.trashPlaylistItem(item) }
                                    }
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
        .alert("Rename Saved Playlist", isPresented: isShowingRenameAlert) {
            TextField("Playlist name", text: $renameText)
            Button("Save") {
                if let target = renamingPlaylist {
                    engine.savedPlaylistStore.renamePlaylist(id: target.id, newName: renameText)
                }
                renamingPlaylist = nil
            }
            Button("Cancel", role: .cancel) {
                renamingPlaylist = nil
            }
        } message: {
            Text("Enter a new name for this saved playlist.")
        }
    }

    private var savedPlaylistsSection: some View {
        let savedList = engine.savedPlaylistStore.playlists

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(
                    "Saved Playlists (\(savedList.count)/\(SavedPlaylistStore.maxPlaylists))",
                    systemImage: "play.square.stack.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

                Spacer()

                Button {
                    engine.createSavedPlaylistFromOpenPanel()
                } label: {
                    Label("New", systemImage: "plus.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Pick videos to create a saved 1-click playlist")
            }

            if savedList.isEmpty {
                Text("Save up to \(SavedPlaylistStore.maxPlaylists) video playlists and play any of them later with a single click.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 2)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(savedList) { saved in
                            SavedPlaylistButtonRow(
                                playlist: saved,
                                isActive: engine.activeSavedPlaylistID == saved.id,
                                onPlay: { engine.playSavedPlaylist(saved) },
                                onAppend: { engine.appendSavedPlaylist(saved) },
                                onEdit: { engine.presentEditSavedPlaylistSheet(saved) },
                                onBulkAdd: { engine.bulkAddFilesToSavedPlaylist(saved) },
                                onUpdateFromQueue: { engine.updateSavedPlaylistWithCurrentQueue(saved) },
                                canUpdateFromQueue: !engine.playlist.isEmpty,
                                onRename: {
                                    renameText = saved.name
                                    renamingPlaylist = saved
                                },
                                onDelete: { engine.deleteSavedPlaylist(saved) }
                            )
                        }
                    }
                }
                .frame(maxHeight: savedList.count > 4 ? 172 : nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct SavedPlaylistButtonRow: View {
    let playlist: SavedPlaylist
    let isActive: Bool
    let onPlay: () -> Void
    let onAppend: () -> Void
    let onEdit: () -> Void
    let onBulkAdd: () -> Void
    let onUpdateFromQueue: () -> Void
    let canUpdateFromQueue: Bool
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "speaker.wave.2.circle.fill" : "play.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.85))

                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name)
                        .font(.callout.weight(isActive ? .semibold : .medium))
                        .lineLimit(1)
                    Text(playlist.summaryLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text("Play")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                    .opacity(isHovering || isActive ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(
                        isActive
                            ? Color.accentColor.opacity(0.16)
                            : Color.primary.opacity(isHovering ? 0.08 : 0.03)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.98))
        .onHover { isHovering = $0 }
        .help("Click once to load and play “\(playlist.name)”")
        .contextMenu {
            Button("Play Now", action: onPlay)
            Button("Add to Current Queue", action: onAppend)
            Divider()
            Button("Edit Playlist…", action: onEdit)
            Button("Bulk Add Videos…", action: onBulkAdd)
            Button("Update with Current Queue", action: onUpdateFromQueue)
                .disabled(!canUpdateFromQueue)
            Button("Rename…", action: onRename)
            Divider()
            Button("Delete Saved Playlist", role: .destructive, action: onDelete)
        }
    }
}

struct PlaylistRow: View {
    let item: PlaylistItem
    let isCurrent: Bool
    var isPlaying: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isCurrent ? "speaker.wave.2.fill" : (item.isNetworkStream ? "globe" : "film"))
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                .symbolEffect(.variableColor.iterative, isActive: isCurrent && isPlaying)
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

// MARK: - Chapters & Persistent Bookmarks

struct ChaptersPanel: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var quickChapterTitle = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Chapters")
                    .font(.headline)
                Spacer()
                Button {
                    engine.presentAddChapterSheet()
                } label: {
                    Label("Chapter…", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!engine.canEditChapters || engine.isSavingChapters)
                .help("Add a chapter and save it into the video file")

                Button {
                    engine.presentAddLabeledBookmarkSheet()
                } label: {
                    Label("Bookmark…", systemImage: "bookmark.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!engine.hasMedia)
                .help("Drop a persistent labeled timestamp bookmark (⇧B)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if engine.canEditChapters {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField(
                            "New chapter at playhead…",
                            text: $quickChapterTitle
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit {
                            addQuickChapter()
                        }

                        Button("Add") {
                            addQuickChapter()
                        }
                        .controlSize(.small)
                        .disabled(engine.isSavingChapters)
                        .help("Mark a chapter at the current playhead time")
                    }

                    HStack(spacing: 6) {
                        if engine.hasUnsavedChapters {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(.orange)
                            Text("Unsaved chapter edits")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(
                                engine.canEmbedChaptersDirectly
                                    ? "Saves directly into video file"
                                    : "Saves alongside video file"
                            )
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        }

                        Spacer()

                        if engine.hasUnsavedChapters {
                            Button {
                                Task { await engine.saveChaptersToCurrentFile() }
                            } label: {
                                Label("Save to File", systemImage: "square.and.arrow.down.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(engine.isSavingChapters)
                        } else {
                            Button {
                                Task { await engine.saveChaptersToCurrentFile() }
                            } label: {
                                Label("Save to File", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(engine.isSavingChapters || engine.chapters.isEmpty)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Divider()

            if engine.chapters.isEmpty && engine.userBookmarks.isEmpty {
                ContentUnavailableView(
                    "No Chapters or Bookmarks",
                    systemImage: "list.bullet.rectangle",
                    description: Text(
                        engine.canEditChapters
                            ? "Add chapters into the video file or press B / ⇧B to drop persistent scene bookmarks."
                            : "Open a video file to add chapters or persistent scene bookmarks."
                    )
                )
            } else {
                List {
                    if !engine.chapters.isEmpty {
                        Section("Chapters (\(engine.chapters.count))") {
                            ForEach(engine.chapters) { chapter in
                                ChapterRow(
                                    chapter: chapter,
                                    isCurrent: engine.currentChapter?.id == chapter.id,
                                    canEdit: engine.canEditChapters && !engine.isSavingChapters,
                                    onSelect: { engine.seek(to: chapter.startTime) },
                                    onEdit: { engine.presentEditChapterSheet(chapter) },
                                    onDelete: {
                                        Task { await engine.deleteChapter(id: chapter.id, saveImmediately: false) }
                                    }
                                )
                                .contextMenu {
                                    Button("Jump to Chapter") {
                                        engine.seek(to: chapter.startTime)
                                    }
                                    if engine.canEditChapters {
                                        Divider()
                                        Button("Edit Chapter…") {
                                            engine.presentEditChapterSheet(chapter)
                                        }
                                        Button("Set Start to Current Playhead (\(TimeFormatter.string(from: engine.currentTime)))") {
                                            Task {
                                                await engine.updateChapter(
                                                    id: chapter.id,
                                                    title: chapter.title,
                                                    startTime: engine.currentTime,
                                                    saveImmediately: false
                                                )
                                            }
                                        }
                                        Divider()
                                        Button("Delete Chapter", role: .destructive) {
                                            Task { await engine.deleteChapter(id: chapter.id, saveImmediately: false) }
                                        }
                                        Button("Delete & Save to File", role: .destructive) {
                                            Task { await engine.deleteChapter(id: chapter.id, saveImmediately: true) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if !engine.userBookmarks.isEmpty {
                        Section {
                            ForEach(engine.userBookmarks) { bookmark in
                                ChapterRow(
                                    chapter: bookmark,
                                    isCurrent: false,
                                    canEdit: true,
                                    onSelect: { engine.seek(to: bookmark.startTime) },
                                    onEdit: { engine.presentEditBookmarkSheet(bookmark) },
                                    onDelete: { engine.deleteBookmark(id: bookmark.id) }
                                )
                                .contextMenu {
                                    Button("Jump to Bookmark") {
                                        engine.seek(to: bookmark.startTime)
                                    }
                                    Button("Rename / Edit Bookmark…") {
                                        engine.presentEditBookmarkSheet(bookmark)
                                    }
                                    if engine.canEditChapters {
                                        Divider()
                                        Button("Convert to Chapter") {
                                            Task {
                                                await engine.promoteBookmarkToChapter(bookmark, saveImmediately: false)
                                            }
                                        }
                                        Button("Convert to Chapter & Save to File") {
                                            Task {
                                                await engine.promoteBookmarkToChapter(bookmark, saveImmediately: true)
                                            }
                                        }
                                    }
                                    Divider()
                                    Button("Remove Bookmark", role: .destructive) {
                                        engine.deleteBookmark(id: bookmark.id)
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text("Saved Bookmarks (\(engine.userBookmarks.count))")
                                Spacer()
                                if engine.canEditChapters {
                                    Button("Save as Chapters") {
                                        Task { await engine.convertBookmarksToChapters(saveImmediately: true) }
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption2)
                                    .disabled(engine.isSavingChapters)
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

    private func addQuickChapter() {
        let title = quickChapterTitle
        quickChapterTitle = ""
        Task {
            await engine.addChapter(title: title, at: engine.currentTime, saveImmediately: false)
        }
    }
}

struct ChapterRow: View {
    let chapter: ChapterMarker
    let isCurrent: Bool
    var canEdit = false
    var onSelect: (() -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                onSelect?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: chapter.isUserBookmark ? "bookmark.fill" : "flag.fill")
                        .foregroundStyle(isCurrent ? Color.accentColor : (chapter.isUserBookmark ? .yellow : Color.secondary))
                        .frame(width: 18)
                    Text(chapter.title)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(TimeFormatter.string(from: chapter.startTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canEdit && isHovering {
                Button {
                    onEdit?()
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(chapter.isUserBookmark ? "Edit bookmark" : "Edit chapter")

                Button {
                    onDelete?()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(chapter.isUserBookmark ? "Delete bookmark" : "Delete chapter")
            }
        }
        .onHover { isHovering = $0 }
    }
}

// MARK: - Video adjustments

struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double

    private var isModified: Bool {
        abs(value - defaultValue) > 0.005
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.callout)
                Spacer()
                if isModified {
                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            value = defaultValue
                        }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(title) to default")
                }
                Text(value, format: .number.precision(.fractionLength(2)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isModified ? Color.accentColor : .secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
                .onTapGesture(count: 2) {
                    withAnimation(.snappy(duration: 0.16)) {
                        value = defaultValue
                    }
                }
                .help("Double-click slider to reset \(title)")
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
                        .onTapGesture(count: 2) {
                            engine.adjustments.zoomScale = 1.0
                            engine.adjustments.panOffset = .zero
                        }
                }
                Button("Reset Geometry") {
                    engine.resetVideoGeometry()
                    engine.refreshVideoComposition()
                }
                .disabled(!engine.adjustments.hasGeometryChanges)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Audio, Persistent 10-Band EQ & Subtitles

struct AudioSubtitlePanel: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var showingSaveEQAlert = false
    @State private var newEQPresetName = ""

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

            Section("10-Band Audio Equalizer") {
                Toggle("Enable Equalizer", isOn: $engine.equalizer.isEnabled)

                LabeledContent("Preset") {
                    Menu {
                        Section("Built-In Presets") {
                            ForEach(BuiltInAudioEQPreset.presets) { preset in
                                Button {
                                    engine.selectBuiltInEQPreset(preset)
                                } label: {
                                    if engine.equalizer.presetName == preset.name {
                                        Label(preset.name, systemImage: "checkmark")
                                    } else {
                                        Text(preset.name)
                                    }
                                }
                            }
                        }

                        if !engine.profileStore.customEQPresets.isEmpty {
                            Section("Custom Saved Presets") {
                                ForEach(engine.profileStore.customEQPresets) { custom in
                                    Button {
                                        engine.selectCustomEQPreset(custom)
                                    } label: {
                                        if engine.equalizer.presetName == custom.name {
                                            Label(custom.name, systemImage: "checkmark")
                                        } else {
                                            Text(custom.name)
                                        }
                                    }
                                }
                            }
                        }

                        Divider()

                        Button("Save Current Curve as Preset…") {
                            newEQPresetName = ""
                            showingSaveEQAlert = true
                        }

                        if !engine.profileStore.customEQPresets.isEmpty {
                            Menu("Delete Custom Preset") {
                                ForEach(engine.profileStore.customEQPresets) { custom in
                                    Button(custom.name, role: .destructive) {
                                        engine.deleteCustomEQPreset(custom)
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(engine.equalizer.presetName)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Preamp")
                            .font(.caption)
                        Spacer()
                        Text(String(format: "%+.1f dB", engine.equalizer.preamp))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $engine.equalizer.preamp, in: -12...12, step: 0.5)
                        .controlSize(.small)
                        .onTapGesture(count: 2) {
                            engine.equalizer.preamp = 0
                        }
                }

                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(0..<10, id: \.self) { bandIndex in
                        VerticalEQFader(
                            label: BuiltInAudioEQPreset.shortLabels[bandIndex],
                            gain: Binding(
                                get: {
                                    engine.equalizer.bandGains.indices.contains(bandIndex)
                                        ? engine.equalizer.bandGains[bandIndex]
                                        : 0
                                },
                                set: { newGain in
                                    if engine.equalizer.bandGains.count != 10 {
                                        engine.equalizer.bandGains = Array(repeating: 0, count: 10)
                                    }
                                    engine.equalizer.bandGains[bandIndex] = newGain
                                    engine.equalizer.presetName = "Custom"
                                    if !engine.equalizer.isEnabled {
                                        engine.equalizer.isEnabled = true
                                    }
                                }
                            )
                        )
                    }
                }
                .padding(.vertical, 4)

                HStack {
                    Button("Reset Flat") {
                        engine.resetEqualizer()
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Save Preset…") {
                        newEQPresetName = ""
                        showingSaveEQAlert = true
                    }
                    .controlSize(.small)
                }

                if engine.currentPlaylistItem?.url.isFileURL == true {
                    HStack {
                        Button("Save Speed & EQ as Folder Default") {
                            engine.saveCurrentProfileAsFolderDefault()
                        }
                        .controlSize(.small)

                        if engine.hasFolderDefaultForCurrentMedia {
                            Spacer()
                            Button("Clear Folder Default", role: .destructive) {
                                engine.clearCurrentFolderDefault()
                            }
                            .controlSize(.small)
                        }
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
                    if !engine.externalCues.isEmpty {
                        Button("Off") { engine.clearExternalSubtitles() }
                    }
                    Button("Load…") { engine.chooseSubtitleFile() }
                }

                if engine.isGeneratingAISubtitles {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(
                                engine.aiSubtitleStatusMessage.isEmpty ? "Generating AI subtitles…" : engine.aiSubtitleStatusMessage,
                                systemImage: "sparkles"
                            )
                            .font(.caption)
                            .lineLimit(1)
                            Spacer()
                            Button("Cancel") {
                                engine.cancelAISubtitles()
                            }
                            .controlSize(.small)
                        }
                        ProgressView(value: min(max(engine.aiSubtitleProgress, 0.02), 1.0))
                            .progressViewStyle(.linear)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if engine.hasSavedAISubtitlesForCurrentMedia && !engine.isUsingAISubtitles {
                            Button {
                                engine.loadSavedAISubtitlesIfAvailable()
                            } label: {
                                Label("Load Saved AI Subtitles", systemImage: "captions.bubble.fill")
                            }
                        }

                        HStack {
                            Button {
                                engine.generateAISubtitles()
                            } label: {
                                Label(
                                    engine.hasSavedAISubtitlesForCurrentMedia ? "Regenerate AI Subtitles" : "Generate AI Subtitles",
                                    systemImage: "sparkles"
                                )
                            }
                            .disabled(!engine.canGenerateAISubtitles)

                            Spacer()

                            if !engine.externalCues.isEmpty {
                                Button("Export .srt…") {
                                    engine.exportCurrentSubtitlesAsSRT()
                                }
                            }
                        }
                    }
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
        .alert("Save Custom Audio EQ Preset", isPresented: $showingSaveEQAlert) {
            TextField("Preset name", text: $newEQPresetName)
            Button("Save") {
                engine.saveCustomEQPreset(name: newEQPresetName)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved EQ presets persist across launches and can be assigned per file or per folder.")
        }
    }
}

private struct VerticalEQFader: View {
    let label: String
    @Binding var gain: Double

    @State private var isHovering = false
    @State private var isDragging = false

    private let trackHeight: CGFloat = 86

    private var isActive: Bool {
        isHovering || isDragging
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(String(format: "%+.0f", gain))
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(isDragging ? Color.accentColor : (abs(gain) > 0.2 ? Color.primary : Color.secondary))
                .contentTransition(.numericText())

            GeometryReader { geo in
                let h = max(geo.size.height, 1)
                let midY = h / 2
                let normalized = min(max((gain + 12.0) / 24.0, 0), 1) // 0 = -12 dB, 1 = +12 dB
                let thumbY = h * (1.0 - normalized)
                let fillTop = min(midY, thumbY)
                let fillHeight = max(2, abs(midY - thumbY))
                let thumbDiameter: CGFloat = isDragging ? 13 : (isHovering ? 11.5 : 10)

                ZStack {
                    Capsule()
                        .fill(Color.primary.opacity(isActive ? 0.22 : 0.16))
                        .frame(width: 4, height: h)

                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 10, height: 1)
                        .position(x: geo.size.width / 2, y: midY)

                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 4, height: fillHeight)
                        .position(x: geo.size.width / 2, y: fillTop + fillHeight / 2)

                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.accentColor.opacity(isDragging ? 0.7 : 0), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(isActive ? 0.35 : 0.22), radius: isDragging ? 2.5 : 1.2)
                        .position(x: geo.size.width / 2, y: thumbY)
                        .animation(.snappy(duration: 0.14), value: isActive)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging { isDragging = true }
                            let frac = 1.0 - min(max(value.location.y / h, 0), 1)
                            let rawDB = -12.0 + frac * 24.0
                            gain = (rawDB * 2).rounded() / 2
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.22, bounce: 0.15)) {
                        gain = 0
                    }
                }
            }
            .frame(height: trackHeight)

            Text(label)
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .onHover { isHovering = $0 }
        .help("\(label) Hz: \(String(format: "%+.1f dB", gain)) (double-click to reset)")
    }
}

// MARK: - Inspector

struct InspectorPanel: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        if !engine.hasMedia {
            ContentUnavailableView {
                Label("No Media Open", systemImage: "info.circle")
            } description: {
                Text("Open a video or audio file to inspect codecs, resolution, bitrate, HDR metadata, and Finder tags.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let info = engine.technicalInfo

            Form {
                Section("General") {
                    LabeledContent("File", value: info.fileName)
                    LabeledContent("Format", value: info.formatContainer)
                    LabeledContent("Size", value: info.fileSizeDescription)
                    LabeledContent("Duration", value: info.durationDescription)
                    if !engine.currentFinderTags.isEmpty {
                        LabeledContent("Finder Tags", value: engine.currentFinderTags.joined(separator: ", "))
                    }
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
                Section("Actions") {
                    if engine.currentPlaylistItem?.url.isFileURL == true {
                        Button {
                            engine.revealCurrentInFinder()
                        } label: {
                            Label("Reveal in Finder", systemImage: "folder")
                        }
                    }
                    Button {
                        let summary = """
                        File: \(info.fileName)
                        Format: \(info.formatContainer)
                        Size: \(info.fileSizeDescription)
                        Duration: \(info.durationDescription)
                        Video: \(info.resolutionDescription), \(info.videoCodec), \(info.nominalFPS > 0 ? String(format: "%.2f fps", info.nominalFPS) : "—"), \(info.videoBitrateDescription)
                        Color: \(info.colorProfileDescription) (HDR: \(info.isHDR ? "Yes" : "No"))
                        Audio: \(info.audioCodec), \(info.audioChannelsDescription), \(info.audioSampleRateDescription)
                        """
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                        engine.showOSD(icon: "doc.on.clipboard", title: "Technical Info Copied")
                    } label: {
                        Label("Copy Technical Info", systemImage: "doc.on.doc")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}
