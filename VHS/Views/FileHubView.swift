import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Top-Right File Hub Quick Button

/// Quick button in the top-right corner of the Home page (and player bar) to open or close the File Hub.
struct FileHubQuickButton: View {
    @Environment(PlayerEngine.self) private var engine
    var compact: Bool = false

    var body: some View {
        let hub = engine.fileHubStore
        let count = hub.totalVideoCount

        Button {
            engine.toggleFileHub()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: engine.showFileHub ? "square.grid.2x2.fill" : "square.grid.2x2")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(engine.showFileHub ? Color.accentColor : Color.primary)
                    .contentTransition(.symbolEffect(.replace))

                Text("File Hub")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                if count > 0 && !compact {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: compact ? 30 : 36)
            .contentShape(Capsule())
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.95))
        .glassEffect(.regular.interactive(), in: .capsule)
        .help("Open File Hub to add and organize all your videos however you want")
    }
}

// MARK: - Full-Window File Hub Workspace

struct FileHubView: View {
    @Environment(PlayerEngine.self) private var engine

    @State private var selectedEntryIDs: Set<UUID> = []
    @State private var showingBulkImporter = false
    @State private var showingNewCollectionSheet = false
    @State private var editingCollection: HubCollection?
    @State private var pendingCollectionSeedIDs: Set<UUID> = []
    @State private var inspectingEntryID: UUID?
    @State private var showingBulkTagSheet = false
    @State private var bulkTagDraft = ""
    @State private var draggedEntryID: UUID?
    @State private var statusBanner: String?
    @State private var statusBannerTask: Task<Void, Never>?
    @State private var dropTargetedSidebar: HubSidebarSelection?

    private var hub: FileHubStore {
        engine.fileHubStore
    }

    private var visibleEntries: [HubVideoEntry] {
        hub.displayedEntries(profileStore: engine.profileStore, recents: engine.recents)
    }

    private var currentSectionTitle: String {
        switch hub.selectedSidebar {
        case .all:
            return "All Videos"
        case .favorites:
            return "Favorites"
        case .continueWatching:
            return "Continue Watching"
        case .unwatched:
            return "Unwatched"
        case .watched:
            return "Watched"
        case .unorganized:
            return "Unorganized"
        case .recentlyAdded:
            return "Recently Added"
        case .collection(let id):
            return hub.collection(for: id)?.name ?? "Collection"
        case .tag(let tag):
            return "#\(tag)"
        }
    }

    var body: some View {
        @Bindable var bindableHub = engine.fileHubStore
        let entries = visibleEntries

        VStack(spacing: 0) {
            hubTopBar(bindableHub: bindableHub, entries: entries)

            Divider()

            HStack(spacing: 0) {
                hubSidebar(bindableHub: bindableHub)
                    .frame(width: 230)

                Divider()

                VStack(spacing: 0) {
                    if !selectedEntryIDs.isEmpty {
                        bulkOrganizationBar(entries: entries)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        Divider()
                    } else if let statusBanner {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                            Text(statusBanner)
                                .font(.caption.weight(.medium))
                            Spacer()
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    self.statusBanner = nil
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.08))
                        .transition(.move(edge: .top).combined(with: .opacity))
                        Divider()
                    }

                    mainBrowserArea(entries: entries)
                }
                .animation(.snappy(duration: 0.22), value: selectedEntryIDs.isEmpty)
                .animation(.snappy(duration: 0.22), value: statusBanner)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: statusBanner) { _, newValue in
            statusBannerTask?.cancel()
            guard let newValue else { return }
            statusBannerTask = Task {
                try? await Task.sleep(for: .seconds(4.0))
                guard !Task.isCancelled else { return }
                if statusBanner == newValue {
                    withAnimation(.smooth(duration: 0.25)) {
                        statusBanner = nil
                    }
                }
            }
        }
        .sheet(isPresented: $showingBulkImporter) {
            BulkAddVideosSheet(
                customTitle: importerTitle,
                existingKeys: existingKeysForImporter
            ) { items in
                let added = hub.addPlaylistItems(items)
                statusBanner = added > 0
                    ? "Added \(added) \(added == 1 ? "video" : "videos") to File Hub"
                    : "Updated collection membership in File Hub"
            }
            .environment(engine)
        }
        .sheet(isPresented: $showingNewCollectionSheet) {
            HubCollectionEditorSheet(
                existing: nil,
                onSave: { name, icon, color in
                    let created = hub.createCollection(
                        name: name,
                        icon: icon,
                        color: color,
                        initialEntryIDs: pendingCollectionSeedIDs
                    )
                    let seededCount = pendingCollectionSeedIDs.count
                    pendingCollectionSeedIDs.removeAll()
                    hub.selectedSidebar = .collection(created.id)
                    if seededCount > 0 {
                        statusBanner = "Created “\(created.name)” with \(seededCount) \(seededCount == 1 ? "video" : "videos")"
                    }
                }
            )
        }
        .sheet(item: $editingCollection) { collection in
            HubCollectionEditorSheet(
                existing: collection,
                onSave: { name, icon, color in
                    hub.updateCollection(id: collection.id, name: name, icon: icon, color: color)
                }
            )
        }
        .sheet(isPresented: $showingBulkTagSheet) {
            bulkTagEditorSheet
        }
        .sheet(
            isPresented: Binding(
                get: { inspectingEntryID != nil },
                set: { if !$0 { inspectingEntryID = nil } }
            )
        ) {
            if let entryID = inspectingEntryID,
               let entry = hub.entries.first(where: { $0.id == entryID }) {
                HubEntryInspectorSheet(entry: entry)
                    .environment(engine)
            }
        }
    }

    private var importerTitle: String {
        if case .collection(let id) = hub.selectedSidebar,
           let col = hub.collection(for: id) {
            return "Add Videos to “\(col.name)” in File Hub"
        }
        return "Add Videos & Folders to File Hub"
    }

    private var existingKeysForImporter: Set<String> {
        if case .collection(let id) = hub.selectedSidebar {
            return Set(hub.entries.filter { $0.collectionIDs.contains(id) }.map(\.canonicalPath))
        }
        return Set(hub.entries.map(\.canonicalPath))
    }

    // MARK: - Top Header Bar

    private func hubTopBar(bindableHub: FileHubStore, entries: [HubVideoEntry]) -> some View {
        @Bindable var bindableHub = bindableHub

        return HStack(spacing: 10) {
            Button {
                engine.closeFileHub()
            } label: {
                Label(engine.hasMedia ? "Back to Video" : "Home", systemImage: engine.hasMedia ? "play.tv" : "house")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help(engine.hasMedia ? "Return to video player" : "Return to Home screen")

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("File Hub")
                        .font(.headline)
                    Text("•")
                        .foregroundStyle(.tertiary)
                    Text(currentSectionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

                HStack(spacing: 6) {
                    Text("\(entries.count) shown (\(hub.totalVideoCount) total)")
                    if hub.totalByteSize > 0 {
                        Text("•")
                        Text(ByteCountFormatter.string(fromByteCount: hub.totalByteSize, countStyle: .file))
                    }
                    if hub.isProbingMetadata {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search videos, collections, tags, notes…", text: $bindableHub.searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(minWidth: 160, maxWidth: 240)
                if !hub.searchText.isEmpty {
                    Button {
                        hub.searchText = ""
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
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))

            // Sort menu + direction button
            HStack(spacing: 3) {
                Menu {
                    ForEach(HubSortField.allCases) { field in
                        Button {
                            if hub.sortField == field {
                                hub.sortAscending.toggle()
                            } else {
                                hub.sortField = field
                                hub.sortAscending = field.defaultAscending
                            }
                        } label: {
                            if hub.sortField == field {
                                Label(field.rawValue, systemImage: "checkmark")
                            } else {
                                Text(field.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(hub.sortField.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                }
                .controlSize(.small)
                .fixedSize()

                Button {
                    hub.sortAscending.toggle()
                } label: {
                    Image(systemName: hub.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(hub.sortAscending ? "Ascending — click to reverse" : "Descending — click to reverse")
            }

            // Grid / List picker
            Picker("View", selection: $bindableHub.layoutMode) {
                ForEach(HubLayoutMode.allCases) { mode in
                    Image(systemName: mode.icon)
                        .help("\(mode.rawValue) View")
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 68)

            // Play visible queue
            Button {
                engine.playHubEntries(entries)
            } label: {
                Label("Play All", systemImage: "play.fill")
            }
            .buttonStyle(.bordered)
            .disabled(entries.isEmpty)
            .help("Play all videos in the current view in this exact order")

            // Add files / folders
            Menu {
                Button {
                    showingBulkImporter = true
                } label: {
                    Label("Browse & Bulk Pick Videos / Folders…", systemImage: "checklist")
                }

                Button {
                    let picked = engine.pickMediaItemsFromOpenPanel(
                        message: "Select any number of videos or folders to add to File Hub"
                    )
                    if !picked.isEmpty {
                        let added = hub.addPlaylistItems(picked)
                        statusBanner = "Added \(added) \(added == 1 ? "video" : "videos") to File Hub"
                    }
                } label: {
                    Label("Add via Finder Open Dialog…", systemImage: "folder.badge.plus")
                }

                if !engine.libraryStore.items.isEmpty {
                    Divider()
                    Button {
                        let libItems = engine.libraryStore.items.map {
                            PlaylistItem(
                                url: $0.url,
                                title: $0.title,
                                duration: $0.duration > 0 ? $0.duration : nil
                            )
                        }
                        let added = hub.addPlaylistItems(libItems)
                        statusBanner = "Imported \(added) new \(added == 1 ? "video" : "videos") from Watched Library"
                    } label: {
                        Label("Import All Watched Library Videos (\(engine.libraryStore.items.count))", systemImage: "arrow.down.doc")
                    }
                }

                Divider()

                Button {
                    if let folder = DiskAccessService.shared.grantFolderEditAccessViaPanel() {
                        statusBanner = "Granted edit & rename permission for “\(folder.lastPathComponent)”"
                    }
                } label: {
                    Label("Grant Folder Edit & Rename Permission…", systemImage: "lock.open.fill")
                }

                if !hub.entries.isEmpty {
                    Button {
                        let synced = DiskAccessService.shared.syncFoldersFromHubAndLibrary(
                            hubEntries: hub.entries,
                            libraryFolders: engine.libraryStore.watchedFolders
                        )
                        let total = DiskAccessService.shared.editableFolders.count
                        statusBanner = synced > 0
                            ? "Registered \(synced) new folder(s) (\(total) total editable folders)"
                            : "All \(total) File Hub folder(s) are registered for edit & rename"
                    } label: {
                        Label("Sync Edit Permissions for All Hub Folders", systemImage: "checkmark.shield")
                    }
                }
            } label: {
                Label("Add Videos", systemImage: "plus")
            } primaryAction: {
                showingBulkImporter = true
            }
            .buttonStyle(.borderedProminent)
            .help("Click to bulk-add any number of files or folders into File Hub")
        }
        .padding(.horizontal, 16)
        .padding(.top, engine.isFullScreen ? 14 : 30)
        .padding(.bottom, 10)
    }

    // MARK: - Left Organization Sidebar

    private func hubSidebar(bindableHub: FileHubStore) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Smart Views
                VStack(alignment: .leading, spacing: 3) {
                    Text("LIBRARY")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)

                    sidebarRow(
                        title: "All Videos",
                        icon: "film.stack",
                        tint: .accentColor,
                        selection: .all,
                        count: hub.totalVideoCount
                    )

                    sidebarRow(
                        title: "Favorites",
                        icon: "star.fill",
                        tint: .yellow,
                        selection: .favorites,
                        count: hub.favoritesCount
                    )
                    .dropDestination(for: String.self) { payloads, _ in
                        let ids = parseDroppedEntryIDs(payloads)
                        guard !ids.isEmpty else { return false }
                        hub.setFavorite(true, for: ids)
                        statusBanner = "Added \(ids.count) \(ids.count == 1 ? "video" : "videos") to Favorites"
                        return true
                    } isTargeted: { targeted in
                        dropTargetedSidebar = targeted ? .favorites : (dropTargetedSidebar == .favorites ? nil : dropTargetedSidebar)
                    }

                    sidebarRow(
                        title: "Continue Watching",
                        icon: "play.circle.fill",
                        tint: .orange,
                        selection: .continueWatching,
                        count: hub.count(for: .continueWatching, profileStore: engine.profileStore)
                    )

                    sidebarRow(
                        title: "Unwatched",
                        icon: "circle.dotted",
                        tint: .blue,
                        selection: .unwatched,
                        count: hub.count(for: .unwatched, profileStore: engine.profileStore)
                    )

                    sidebarRow(
                        title: "Watched",
                        icon: "checkmark.circle.fill",
                        tint: .green,
                        selection: .watched,
                        count: hub.count(for: .watched, profileStore: engine.profileStore)
                    )

                    sidebarRow(
                        title: "Unorganized",
                        icon: "tray",
                        tint: .secondary,
                        selection: .unorganized,
                        count: hub.unorganizedCount
                    )

                    sidebarRow(
                        title: "Recently Added",
                        icon: "clock",
                        tint: .purple,
                        selection: .recentlyAdded,
                        count: hub.count(for: .recentlyAdded, profileStore: engine.profileStore)
                    )
                }

                Divider()

                // User-Created Collections
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("COLLECTIONS")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            pendingCollectionSeedIDs = []
                            showingNewCollectionSheet = true
                        } label: {
                            Label("New", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Create a custom Collection / Folder to organize videos")
                    }
                    .padding(.horizontal, 8)

                    if hub.collections.isEmpty {
                        Button {
                            pendingCollectionSeedIDs = []
                            showingNewCollectionSheet = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundStyle(Color.accentColor)
                                Text("Create First Collection…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 4)
                    } else {
                        ForEach(hub.collections) { collection in
                            sidebarRow(
                                title: collection.name,
                                icon: collection.icon,
                                tint: collection.color.swiftUIColor,
                                selection: .collection(collection.id),
                                count: hub.count(for: .collection(collection.id), profileStore: engine.profileStore)
                            )
                            .dropDestination(for: String.self) { payloads, _ in
                                let ids = parseDroppedEntryIDs(payloads)
                                guard !ids.isEmpty else { return false }
                                hub.assignEntries(ids, toCollection: collection.id)
                                statusBanner = "Added \(ids.count) \(ids.count == 1 ? "video" : "videos") to “\(collection.name)”"
                                return true
                            } isTargeted: { targeted in
                                let sel: HubSidebarSelection = .collection(collection.id)
                                dropTargetedSidebar = targeted ? sel : (dropTargetedSidebar == sel ? nil : dropTargetedSidebar)
                            }
                            .contextMenu {
                                Button("Play “\(collection.name)”") {
                                    let items = hub.displayedEntriesForCollection(
                                        collection.id,
                                        profileStore: engine.profileStore,
                                        recents: engine.recents
                                    )
                                    engine.playHubEntries(items)
                                }
                                Button("Add Videos to “\(collection.name)”…") {
                                    hub.selectedSidebar = .collection(collection.id)
                                    showingBulkImporter = true
                                }
                                Button("Save as Home Quick Playlist") {
                                    saveCollectionAsSavedPlaylist(collection)
                                }
                                Divider()
                                Button("Edit Name, Icon & Color…") {
                                    editingCollection = collection
                                }
                                Button("Delete Collection", role: .destructive) {
                                    hub.deleteCollection(id: collection.id)
                                }
                            }
                        }
                    }
                }

                // Custom Tags
                let tags = hub.allCustomTags
                if !tags.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 3) {
                        Text("TAGS")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)

                        ForEach(tags, id: \.self) { tag in
                            sidebarRow(
                                title: "#\(tag)",
                                icon: "tag.fill",
                                tint: .teal,
                                selection: .tag(tag),
                                count: hub.count(for: .tag(tag), profileStore: engine.profileStore)
                            )
                            .dropDestination(for: String.self) { payloads, _ in
                                let ids = parseDroppedEntryIDs(payloads)
                                guard !ids.isEmpty else { return false }
                                hub.addTag(tag, to: ids)
                                statusBanner = "Tagged \(ids.count) \(ids.count == 1 ? "video" : "videos") with #\(tag)"
                                return true
                            } isTargeted: { targeted in
                                let sel: HubSidebarSelection = .tag(tag)
                                dropTargetedSidebar = targeted ? sel : (dropTargetedSidebar == sel ? nil : dropTargetedSidebar)
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(Color.primary.opacity(0.025))
    }

    private func sidebarRow(
        title: String,
        icon: String,
        tint: Color,
        selection: HubSidebarSelection,
        count: Int
    ) -> some View {
        HubSidebarRow(
            title: title,
            icon: icon,
            tint: tint,
            count: count,
            isSelected: hub.selectedSidebar == selection,
            isDropTargeted: dropTargetedSidebar == selection
        ) {
            withAnimation(.snappy(duration: 0.18)) {
                hub.selectedSidebar = selection
                selectedEntryIDs.removeAll()
            }
        }
    }

    // MARK: - Multi-Select Bulk Organization Bar

    private func bulkOrganizationBar(entries: [HubVideoEntry]) -> some View {
        let visibleIDs = Set(entries.map(\.id))
        let allVisibleSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedEntryIDs)

        return HStack(spacing: 8) {
            Text("\(selectedEntryIDs.count) selected")
                .font(.caption.monospacedDigit().weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))

            Button(allVisibleSelected ? "Deselect All" : "Select All (\(entries.count))") {
                if allVisibleSelected {
                    selectedEntryIDs.removeAll()
                } else {
                    selectedEntryIDs.formUnion(visibleIDs)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Divider().frame(height: 16)

            // Organize into Collections
            Menu {
                Button {
                    pendingCollectionSeedIDs = selectedEntryIDs
                    showingNewCollectionSheet = true
                } label: {
                    Label("New Collection from Selected…", systemImage: "folder.badge.plus")
                }

                if !hub.collections.isEmpty {
                    Divider()
                    ForEach(hub.collections) { col in
                        Button {
                            hub.assignEntries(selectedEntryIDs, toCollection: col.id)
                            statusBanner = "Added \(selectedEntryIDs.count) to “\(col.name)”"
                        } label: {
                            Label("Add to “\(col.name)”", systemImage: col.icon)
                        }
                    }

                    if case .collection(let currentColID) = hub.selectedSidebar,
                       let currentCol = hub.collection(for: currentColID) {
                        Divider()
                        Button(role: .destructive) {
                            hub.removeEntries(selectedEntryIDs, fromCollection: currentColID)
                            selectedEntryIDs.removeAll()
                        } label: {
                            Label("Remove from “\(currentCol.name)”", systemImage: "folder.badge.minus")
                        }
                    }
                }
            } label: {
                Label("Collections", systemImage: "folder")
            }
            .controlSize(.small)
            .fixedSize()

            // Tags menu
            Menu {
                Button {
                    bulkTagDraft = ""
                    showingBulkTagSheet = true
                } label: {
                    Label("Add New Tag…", systemImage: "plus")
                }

                let tags = hub.allCustomTags
                if !tags.isEmpty {
                    Divider()
                    ForEach(tags, id: \.self) { tag in
                        Button("Apply #\(tag)") {
                            hub.addTag(tag, to: selectedEntryIDs)
                            statusBanner = "Tagged \(selectedEntryIDs.count) videos with #\(tag)"
                        }
                    }
                    Divider()
                    ForEach(tags, id: \.self) { tag in
                        Button("Remove #\(tag)", role: .destructive) {
                            hub.removeTag(tag, from: selectedEntryIDs)
                        }
                    }
                }
            } label: {
                Label("Tag", systemImage: "tag")
            }
            .controlSize(.small)
            .fixedSize()

            // Favorite / Unfavorite
            Button {
                let selectedEntries = hub.entries.filter { selectedEntryIDs.contains($0.id) }
                let shouldFav = !selectedEntries.allSatisfy(\.isFavorite)
                hub.setFavorite(shouldFav, for: selectedEntryIDs)
            } label: {
                Label("Favorite", systemImage: "star")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            // Play / Send to Saved Playlist
            Menu {
                Button {
                    let chosen = entries.filter { selectedEntryIDs.contains($0.id) }
                    engine.playHubEntries(chosen.isEmpty ? hub.entries.filter { selectedEntryIDs.contains($0.id) } : chosen)
                } label: {
                    Label("Play Selected Now", systemImage: "play.fill")
                }

                Divider()

                Button {
                    let chosen = entries.filter { selectedEntryIDs.contains($0.id) }
                    let items = hub.toPlaylistItems(chosen)
                    guard !items.isEmpty else { return }
                    engine.pendingItemsForSavedPlaylist = items
                    engine.activeSheet = .savePlaylist
                } label: {
                    Label("Save as New Playlist…", systemImage: "star.square.on.square")
                }

                if !engine.savedPlaylistStore.playlists.isEmpty {
                    Divider()
                    ForEach(engine.savedPlaylistStore.playlists) { saved in
                        Button("Add to “\(saved.name)“") {
                            let chosen = entries.filter { selectedEntryIDs.contains($0.id) }
                            let items = hub.toPlaylistItems(chosen)
                            let added = engine.commitBulkAddToSavedPlaylist(id: saved.id, items: items)
                            statusBanner = "Added \(added) to playlist “\(saved.name)”"
                        }
                    }
                }
            } label: {
                Label("Playlist", systemImage: "play.square.stack")
            }
            .controlSize(.small)
            .fixedSize()

            // Batch Rename on Disk
            Button {
                let urls = entries
                    .filter { selectedEntryIDs.contains($0.id) }
                    .compactMap { $0.resolvedURL() }
                    .filter(\.isFileURL)
                guard !urls.isEmpty else { return }
                engine.batchRenameTargetURLs = urls
                engine.activeSheet = .batchRename
            } label: {
                Label("Batch Rename…", systemImage: "character.cursor.ibeam")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Button(role: .destructive) {
                let count = selectedEntryIDs.count
                hub.removeEntriesFromHub(selectedEntryIDs)
                selectedEntryIDs.removeAll()
                statusBanner = "Removed \(count) \(count == 1 ? "video" : "videos") from File Hub (files kept on disk)"
            } label: {
                Label("Remove from Hub", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Clear") {
                selectedEntryIDs.removeAll()
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.07))
    }

    // MARK: - Main Browser Area (Grid / List / Empty State)

    @ViewBuilder
    private func mainBrowserArea(entries: [HubVideoEntry]) -> some View {
        if hub.entries.isEmpty {
            emptyHubView
        } else if entries.isEmpty {
            emptyFilteredView
        } else if hub.layoutMode == .grid {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 220, maximum: 290), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(entries) { entry in
                        HubVideoCard(
                            entry: entry,
                            isSelected: selectedEntryIDs.contains(entry.id),
                            collections: collectionsForEntry(entry),
                            watchProgress: hub.progressFraction(for: entry, profileStore: engine.profileStore),
                            watchStatus: hub.watchStatus(for: entry, profileStore: engine.profileStore),
                            onPlay: {
                                engine.playHubEntry(entry, within: entries)
                            },
                            onToggleSelect: {
                                toggleSelection(entry.id)
                            },
                            onToggleFavorite: {
                                hub.toggleFavorite(id: entry.id)
                            },
                            onInspect: {
                                inspectingEntryID = entry.id
                            }
                        )
                        .draggable(dragPayload(for: entry.id)) {
                            HStack(spacing: 6) {
                                Image(systemName: "film.fill")
                                Text(dragPreviewLabel(for: entry))
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                        }
                        .dropDestination(for: String.self) { payloads, _ in
                            guard let firstID = parseDroppedEntryIDs(payloads).first else { return false }
                            hub.reorderDisplayedEntries(
                                moving: firstID,
                                before: entry.id,
                                currentlyDisplayed: entries
                            )
                            return true
                        }
                        .contextMenu {
                            entryContextMenu(for: entry, in: entries)
                        }
                    }
                }
                .padding(16)
            }
        } else {
            List {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    HubVideoListRow(
                        index: index + 1,
                        entry: entry,
                        isSelected: selectedEntryIDs.contains(entry.id),
                        collections: collectionsForEntry(entry),
                        watchStatus: hub.watchStatus(for: entry, profileStore: engine.profileStore),
                        onPlay: {
                            engine.playHubEntry(entry, within: entries)
                        },
                        onToggleSelect: {
                            toggleSelection(entry.id)
                        },
                        onToggleFavorite: {
                            hub.toggleFavorite(id: entry.id)
                        },
                        onInspect: {
                            inspectingEntryID = entry.id
                        }
                    )
                    .draggable(dragPayload(for: entry.id))
                    .contextMenu {
                        entryContextMenu(for: entry, in: entries)
                    }
                }
                .onMove { source, destination in
                    hub.moveDisplayedEntries(
                        from: source,
                        to: destination,
                        currentlyDisplayed: entries
                    )
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var emptyHubView: some View {
        VStack(spacing: 16) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 88, height: 88)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text("Your Mac Video File Hub")
                    .font(.title2.weight(.bold))
                Text("Add any number of videos or folders from anywhere on your Mac and organize them into custom Collections, Tags, Favorites, and drag-and-drop Custom Orders — without moving files on disk.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            HStack(spacing: 10) {
                Button {
                    showingBulkImporter = true
                } label: {
                    Label("Add Videos & Folders…", systemImage: "plus.rectangle.on.folder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    pendingCollectionSeedIDs = []
                    showingNewCollectionSheet = true
                } label: {
                    Label("New Collection…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if !engine.libraryStore.items.isEmpty {
                    Button {
                        let libItems = engine.libraryStore.items.map {
                            PlaylistItem(
                                url: $0.url,
                                title: $0.title,
                                duration: $0.duration > 0 ? $0.duration : nil
                            )
                        }
                        let added = hub.addPlaylistItems(libItems)
                        statusBanner = "Imported \(added) videos from Watched Library"
                    } label: {
                        Label("Import Library (\(engine.libraryStore.items.count))", systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

            Text("Tip: You can also drag and drop any number of files or folders from Finder directly onto this window.")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var emptyFilteredView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "film")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No videos in “\(currentSectionTitle)”")
                .font(.headline)
            Text(
                hub.searchText.isEmpty
                    ? "Drag videos onto this section in the sidebar, or click Add Videos to import directly here."
                    : "No videos matched “\(hub.searchText)”."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if !hub.searchText.isEmpty {
                    Button("Clear Search") {
                        hub.searchText = ""
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    showingBulkImporter = true
                } label: {
                    Label("Add Videos Here…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Context Menu & Helpers

    @ViewBuilder
    private func entryContextMenu(for entry: HubVideoEntry, in contextEntries: [HubVideoEntry]) -> some View {
        Button {
            engine.playHubEntry(entry, within: contextEntries)
        } label: {
            Label("Play Now", systemImage: "play.fill")
        }

        Button {
            inspectingEntryID = entry.id
        } label: {
            Label("Organize / Edit Title, Notes & Tags…", systemImage: "slider.horizontal.3")
        }

        Button {
            hub.toggleFavorite(id: entry.id)
        } label: {
            Label(entry.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: entry.isFavorite ? "star.slash" : "star")
        }

        Menu("Collections") {
            Button("New Collection with Video…") {
                pendingCollectionSeedIDs = [entry.id]
                showingNewCollectionSheet = true
            }
            if !hub.collections.isEmpty {
                Divider()
                ForEach(hub.collections) { col in
                    let inCol = entry.collectionIDs.contains(col.id)
                    Button {
                        hub.toggleCollectionMembership(entryID: entry.id, collectionID: col.id)
                    } label: {
                        if inCol {
                            Label(col.name, systemImage: "checkmark")
                        } else {
                            Text(col.name)
                        }
                    }
                }
            }
        }

        if !engine.savedPlaylistStore.playlists.isEmpty {
            Menu("Add to Saved Playlist") {
                ForEach(engine.savedPlaylistStore.playlists) { saved in
                    Button(saved.name) {
                        let items = hub.toPlaylistItems([entry])
                        _ = engine.commitBulkAddToSavedPlaylist(id: saved.id, items: items)
                    }
                }
            }
        }

        if let url = entry.resolvedURL(), url.isFileURL {
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }

        Divider()

        if case .collection(let colID) = hub.selectedSidebar,
           let col = hub.collection(for: colID) {
            Button("Remove from “\(col.name)”") {
                hub.removeEntries([entry.id], fromCollection: colID)
            }
        }

        Button("Remove from File Hub", role: .destructive) {
            hub.removeEntriesFromHub([entry.id])
            selectedEntryIDs.remove(entry.id)
        }
    }

    private var bulkTagEditorSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tag \(selectedEntryIDs.count) Selected \(selectedEntryIDs.count == 1 ? "Video" : "Videos")")
                .font(.headline)

            TextField("Tag name (e.g. Action, Sci-Fi, Favorite Scenes, To Edit)", text: $bulkTagDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    commitBulkTag()
                }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    showingBulkTagSheet = false
                }
                Button("Apply Tag") {
                    commitBulkTag()
                }
                .buttonStyle(.borderedProminent)
                .disabled(bulkTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func commitBulkTag() {
        let tag = bulkTagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        hub.addTag(tag, to: selectedEntryIDs)
        statusBanner = "Tagged \(selectedEntryIDs.count) \(selectedEntryIDs.count == 1 ? "video" : "videos") with #\(tag)"
        showingBulkTagSheet = false
    }

    private func collectionsForEntry(_ entry: HubVideoEntry) -> [HubCollection] {
        entry.collectionIDs.compactMap { hub.collection(for: $0) }
    }

    private func toggleSelection(_ id: UUID) {
        if selectedEntryIDs.contains(id) {
            selectedEntryIDs.remove(id)
        } else {
            selectedEntryIDs.insert(id)
        }
    }

    private func dragPayload(for id: UUID) -> String {
        if selectedEntryIDs.contains(id), selectedEntryIDs.count > 1 {
            return selectedEntryIDs.map(\.uuidString).joined(separator: ",")
        }
        return id.uuidString
    }

    private func dragPreviewLabel(for entry: HubVideoEntry) -> String {
        if selectedEntryIDs.contains(entry.id), selectedEntryIDs.count > 1 {
            return "\(selectedEntryIDs.count) videos"
        }
        return entry.displayTitle
    }

    private func parseDroppedEntryIDs(_ payloads: [String]) -> Set<UUID> {
        var result = Set<UUID>()
        for payload in payloads {
            for part in payload.split(separator: ",") {
                if let id = UUID(uuidString: String(part)) {
                    result.insert(id)
                }
            }
        }
        return result
    }

    private func saveCollectionAsSavedPlaylist(_ collection: HubCollection) {
        let entries = hub.displayedEntriesForCollection(
            collection.id,
            profileStore: engine.profileStore,
            recents: engine.recents
        )
        let items = hub.toPlaylistItems(entries)
        guard !items.isEmpty else {
            statusBanner = "Add videos to “\(collection.name)” before saving as a playlist."
            return
        }
        if engine.savedPlaylistStore.canAddMore {
            _ = engine.commitBulkNewSavedPlaylist(name: collection.name, items: items)
            statusBanner = "Saved “\(collection.name)” to Home Saved Playlists"
        } else {
            engine.pendingItemsForSavedPlaylist = items
            engine.activeSheet = .savePlaylist
        }
    }
}

extension FileHubStore {
    func displayedEntriesForCollection(
        _ collectionID: UUID,
        profileStore: MediaProfileStore,
        recents: [RecentMediaEntry]
    ) -> [HubVideoEntry] {
        let previous = selectedSidebar
        let prevSearch = searchText
        defer {
            selectedSidebar = previous
            searchText = prevSearch
        }
        selectedSidebar = .collection(collectionID)
        searchText = ""
        return displayedEntries(profileStore: profileStore, recents: recents)
    }
}

// MARK: - Sidebar Row

private struct HubSidebarRow: View {
    let title: String
    let icon: String
    let tint: Color
    let count: Int
    let isSelected: Bool
    let isDropTargeted: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.callout)
                    .foregroundStyle(isSelected ? .white : tint)
                    .frame(width: 18)

                Text(title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(
                            isSelected ? Color.white.opacity(0.2) : Color.primary.opacity(0.07)
                        )
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isDropTargeted
                                ? Color.accentColor.opacity(0.2)
                                : Color.primary.opacity(isHovering ? 0.07 : 0))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.clear,
                        lineWidth: 1.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.snappy(duration: 0.16), value: isDropTargeted)
        }
        .buttonStyle(TactileControlButtonStyle(pressedScale: 0.98))
        .onHover { isHovering = $0 }
    }
}

// MARK: - Grid Video Card

private struct HubVideoCard: View {
    let entry: HubVideoEntry
    let isSelected: Bool
    let collections: [HubCollection]
    let watchProgress: Double
    let watchStatus: MediaWatchStatus
    let onPlay: () -> Void
    let onToggleSelect: () -> Void
    let onToggleFavorite: () -> Void
    let onInspect: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Thumbnail stage
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        LinearGradient(
                            colors: [Color.primary.opacity(0.11), Color.primary.opacity(0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 132)
                        .scaleEffect(isHovering ? 1.03 : 1.0)
                        .clipped()
                        .transition(.opacity)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.6))
                }

                // Hover play button
                Color.black.opacity(isHovering ? 0.28 : 0)
                    .allowsHitTesting(false)

                if isHovering {
                    Button(action: onPlay) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    }
                    .buttonStyle(TactileControlButtonStyle(pressedScale: 0.88))
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                }

                // Top-left checkbox & top-right favorite + organize
                VStack {
                    HStack {
                        Button(action: onToggleSelect) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.accentColor : .white)
                                .padding(5)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                        }
                        .buttonStyle(.plain)
                        .opacity(isSelected || isHovering ? 1 : 0.65)
                        .help(isSelected ? "Deselect video" : "Select video for bulk organization")

                        Spacer()

                        HStack(spacing: 4) {
                            if isHovering {
                                Button(action: onInspect) {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 24, height: 24)
                                        .background(Circle().fill(Color.black.opacity(0.55)))
                                }
                                .buttonStyle(.plain)
                                .help("Edit title, notes, collections & tags")
                            }

                            if entry.isFavorite || isHovering {
                                Button(action: onToggleFavorite) {
                                    Image(systemName: entry.isFavorite ? "star.fill" : "star")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(entry.isFavorite ? Color.yellow : .white)
                                        .frame(width: 24, height: 24)
                                        .background(Circle().fill(Color.black.opacity(0.55)))
                                }
                                .buttonStyle(.plain)
                                .help(entry.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                            }
                        }
                    }
                    .padding(7)

                    Spacer()

                    // Bottom badges + progress bar
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            if let res = entry.resolutionBadge {
                                Text(res)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.65)))
                            } else if !entry.fileExtension.isEmpty {
                                Text(entry.fileExtension)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.65)))
                            }

                            if watchStatus == .watched {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.green)
                                    .padding(3)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                            }

                            Spacer()

                            if entry.duration > 0 {
                                Text(TimeFormatter.string(from: entry.duration))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.7)))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.bottom, watchProgress > 0.02 ? 2 : 6)

                        if watchProgress > 0.02 && watchProgress < 0.99 {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.28))
                                    Rectangle()
                                        .fill(Color.accentColor)
                                        .frame(width: proxy.size.width * watchProgress)
                                }
                            }
                            .frame(height: 3.5)
                        }
                    }
                }
            }
            .frame(height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .onTapGesture(perform: onPlay)
            .animation(.easeOut(duration: 0.22), value: thumbnail != nil)

            // Metadata & Organization Pills
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .help(entry.displayTitle)

                HStack(spacing: 5) {
                    Text(entry.folderName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if entry.fileSize > 0 {
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                if !collections.isEmpty || !entry.customTags.isEmpty || !entry.notes.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(collections.prefix(3)) { col in
                                HStack(spacing: 3) {
                                    Circle()
                                        .fill(col.color.swiftUIColor)
                                        .frame(width: 6, height: 6)
                                    Text(col.name)
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(col.color.swiftUIColor.opacity(0.15)))
                            }

                            ForEach(entry.customTags.prefix(3), id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.teal)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.teal.opacity(0.14)))
                            }

                            if !entry.notes.isEmpty {
                                Image(systemName: "note.text")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .help(entry.notes)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 13)
                .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(isHovering ? 0.065 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor
                        : Color.primary.opacity(isHovering ? 0.16 : 0.08),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .shadow(color: .black.opacity(isHovering ? 0.14 : 0), radius: isHovering ? 8 : 0, y: isHovering ? 3 : 0)
        .animation(.easeOut(duration: 0.16), value: isHovering)
        .animation(.snappy(duration: 0.16), value: isSelected)
        .onHover { isHovering = $0 }
        .task(id: entry.canonicalPath) {
            if let hit = HubThumbnailCache.shared.cachedImage(for: entry.canonicalPath) {
                thumbnail = hit
            } else {
                thumbnail = await HubThumbnailCache.shared.thumbnail(for: entry)
            }
        }
    }
}

// MARK: - List View Row

private struct HubVideoListRow: View {
    let index: Int
    let entry: HubVideoEntry
    let isSelected: Bool
    let collections: [HubCollection]
    let watchStatus: MediaWatchStatus
    let onPlay: () -> Void
    let onToggleSelect: () -> Void
    let onToggleFavorite: () -> Void
    let onInspect: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleSelect) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Text("\(index)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 24, alignment: .trailing)

            Button(action: onToggleFavorite) {
                Image(systemName: entry.isFavorite ? "star.fill" : "star")
                    .font(.caption)
                    .foregroundStyle(entry.isFavorite ? Color.yellow : .secondary.opacity(0.6))
            }
            .buttonStyle(.plain)

            Button(action: onPlay) {
                HStack(spacing: 8) {
                    Image(systemName: watchStatus == .watched ? "checkmark.circle.fill" : "play.circle.fill")
                        .foregroundStyle(watchStatus == .watched ? Color.green : Color.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.displayTitle)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text(entry.folderName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if !entry.notes.isEmpty {
                                Text("• \(entry.notes)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            ForEach(collections.prefix(2)) { col in
                HStack(spacing: 3) {
                    Circle()
                        .fill(col.color.swiftUIColor)
                        .frame(width: 6, height: 6)
                    Text(col.name)
                        .font(.caption2)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(col.color.swiftUIColor.opacity(0.15)))
            }

            ForEach(entry.customTags.prefix(2), id: \.self) { tag in
                Text("#\(tag)")
                    .font(.caption2)
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.teal.opacity(0.14)))
            }

            if entry.fileSize > 0 {
                Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(width: 66, alignment: .trailing)
            }

            if entry.duration > 0 {
                Text(TimeFormatter.string(from: entry.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }

            Button(action: onInspect) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .opacity(isHovering ? 1.0 : 0.55)
            .help("Organize / Edit video details")
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : (isHovering ? Color.primary.opacity(0.06) : Color.clear))
        )
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Create / Edit Collection Sheet

private struct HubCollectionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existing: HubCollection?
    let onSave: (String, String, HubCollectionColor) -> Void

    @State private var name: String = ""
    @State private var selectedIcon: String = "folder.fill"
    @State private var selectedColor: HubCollectionColor = .blue
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                existing == nil ? "New Collection" : "Edit Collection",
                systemImage: selectedIcon
            )
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Collection Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Movies, Tutorials, Sci-Fi, Favorites…", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(commit)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Color")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(HubCollectionColor.allCases) { color in
                        let isSelected = selectedColor == color
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                selectedColor = color
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(color.swiftUIColor.gradient)
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.white, lineWidth: isSelected ? 2 : 0)
                                    )
                                    .shadow(color: isSelected ? color.swiftUIColor.opacity(0.45) : .clear, radius: 3)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .scaleEffect(isSelected ? 1.08 : 1.0)
                        }
                        .buttonStyle(.plain)
                        .help(color.rawValue)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Icon")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(HubCollection.presetIcons, id: \.self) { icon in
                        let active = selectedIcon == icon
                        Button {
                            withAnimation(.snappy(duration: 0.16)) {
                                selectedIcon = icon
                            }
                        } label: {
                            Image(systemName: icon)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(active ? .white : selectedColor.swiftUIColor)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(active ? selectedColor.swiftUIColor : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Create Collection" : "Save") {
                    commit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if let existing {
                name = existing.name
                selectedIcon = existing.icon
                selectedColor = existing.color
            }
            isNameFocused = true
        }
    }

    private func commit() {
        onSave(name, selectedIcon, selectedColor)
        dismiss()
    }
}

// MARK: - Single Video Inspector / Organization Sheet

private struct HubEntryInspectorSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    let entry: HubVideoEntry

    @State private var customTitle: String = ""
    @State private var notes: String = ""
    @State private var newTagText: String = ""
    @FocusState private var isTitleFocused: Bool

    private var hub: FileHubStore {
        engine.fileHubStore
    }

    private var liveEntry: HubVideoEntry {
        hub.entries.first(where: { $0.id == entry.id }) ?? entry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Organize Video", systemImage: "slider.horizontal.3")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.16)) {
                        hub.toggleFavorite(id: entry.id)
                    }
                } label: {
                    Label(
                        liveEntry.isFavorite ? "Favorited" : "Favorite",
                        systemImage: liveEntry.isFavorite ? "star.fill" : "star"
                    )
                    .foregroundStyle(liveEntry.isFavorite ? Color.yellow : .primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("In-App Display Title")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if customTitle != entry.defaultTitle {
                        Button("Reset to File Name") {
                            customTitle = entry.defaultTitle
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
                TextField(entry.defaultTitle, text: $customTitle)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                Text("File on disk: \(entry.defaultTitle)\(entry.fileExtension.isEmpty ? "" : ".\(entry.fileExtension.lowercased())")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Collections")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                if hub.collections.isEmpty {
                    Text("No collections created yet — create collections in the File Hub sidebar.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(hub.collections) { col in
                                let assigned = liveEntry.collectionIDs.contains(col.id)
                                Button {
                                    withAnimation(.snappy(duration: 0.16)) {
                                        hub.toggleCollectionMembership(entryID: entry.id, collectionID: col.id)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: assigned ? "checkmark.circle.fill" : col.icon)
                                            .font(.caption)
                                        Text(col.name)
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(assigned ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule().fill(
                                            assigned ? col.color.swiftUIColor : Color.primary.opacity(0.08)
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Tags")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField("Add a tag and press Return…", text: $newTagText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(appendTag)
                    Button("Add", action: appendTag)
                        .disabled(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !liveEntry.customTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(liveEntry.customTags, id: \.self) { tag in
                                HStack(spacing: 4) {
                                    Text("#\(tag)")
                                        .font(.caption.weight(.medium))
                                    Button {
                                        withAnimation(.snappy(duration: 0.16)) {
                                            hub.removeTag(tag, from: [entry.id])
                                        }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .foregroundStyle(.teal)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.teal.opacity(0.14)))
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Notes")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Optional notes or description…", text: $notes, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    hub.updateEntryDetails(id: entry.id, customTitle: customTitle, notes: notes)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            customTitle = liveEntry.displayTitle
            notes = liveEntry.notes
            isTitleFocused = true
        }
    }

    private func appendTag() {
        let trimmed = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        hub.addTag(trimmed, to: [entry.id])
        newTagText = ""
    }
}
