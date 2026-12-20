import AppKit
import AVFoundation
import Foundation
import Observation
import os
import QuickLookThumbnailing
import SwiftUI

// MARK: - File Hub Models

enum HubCollectionColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case blue = "Blue"
    case purple = "Purple"
    case pink = "Pink"
    case red = "Red"
    case orange = "Orange"
    case yellow = "Yellow"
    case green = "Green"
    case teal = "Teal"

    var id: String { rawValue }

    var swiftUIColor: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        }
    }
}

struct HubCollection: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var icon: String
    var color: HubCollectionColor
    /// Preserves custom drag-and-drop video ordering inside this collection.
    var orderedEntryIDs: [UUID]
    let createdAt: Date

    static let presetIcons: [String] = [
        "folder.fill",
        "film.stack",
        "star.fill",
        "flame.fill",
        "tv.fill",
        "sparkles.tv",
        "play.rectangle.on.rectangle.fill",
        "camera.fill",
        "gamecontroller.fill",
        "graduationcap.fill",
        "music.note.tv",
        "heart.fill"
    ]

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "folder.fill",
        color: HubCollectionColor = .blue,
        orderedEntryIDs: [UUID] = [],
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.orderedEntryIDs = orderedEntryIDs
        self.createdAt = createdAt
    }
}

struct HubVideoEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var urlString: String
    var canonicalPath: String
    var bookmarkData: Data?
    var defaultTitle: String
    var customTitle: String?
    var folderName: String
    var fileExtension: String
    var fileSize: Int64
    var modifiedAt: Date
    let addedAt: Date
    var duration: Double
    var width: Double
    var height: Double
    var isFavorite: Bool
    var customTags: [String]
    var notes: String
    var collectionIDs: [UUID]
    var metadataProbed: Bool

    var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        return defaultTitle
    }

    var hasCustomTitle: Bool {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle != defaultTitle
        }
        return false
    }

    var resolutionBadge: String? {
        let w = max(width, height)
        let h = min(width, height)
        guard w > 0 && h > 0 else { return nil }
        if w >= 3800 || h >= 2100 { return "4K" }
        if w >= 2500 || h >= 1400 { return "1440p" }
        if w >= 1900 || h >= 1060 { return "1080p" }
        if w >= 1260 || h >= 700 { return "720p" }
        return "\(Int(h))p"
    }

    nonisolated func resolvedURL() -> URL? {
        if let data = bookmarkData {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return url
            }
        }
        return URL(string: urlString)
    }
}

enum HubSidebarSelection: Hashable {
    case all
    case favorites
    case continueWatching
    case unwatched
    case watched
    case unorganized
    case recentlyAdded
    case collection(UUID)
    case tag(String)
}

enum HubSortField: String, CaseIterable, Codable, Identifiable, Sendable {
    case custom = "Custom Order"
    case name = "Name"
    case dateAdded = "Date Added"
    case dateModified = "File Date"
    case lastOpened = "Last Opened"
    case size = "Size"
    case duration = "Duration"

    var id: String { rawValue }

    var defaultAscending: Bool {
        switch self {
        case .custom, .name:
            return true
        case .dateAdded, .dateModified, .lastOpened, .size, .duration:
            return false
        }
    }
}

enum HubLayoutMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case grid = "Grid"
    case list = "List"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

private struct FileHubDatabase: Codable {
    var entries: [HubVideoEntry] = []
    var collections: [HubCollection] = []
    var layoutMode: HubLayoutMode = .grid
    var sortField: HubSortField = .custom
    var sortAscending: Bool = true
}

// MARK: - Thumbnail Cache

@MainActor
final class HubThumbnailCache {
    static let shared = HubThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 400
    }

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func thumbnail(for entry: HubVideoEntry, targetSize: CGSize = CGSize(width: 360, height: 202)) async -> NSImage? {
        let key = entry.canonicalPath
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        // Perform security-scoped bookmark resolution, QuickLook generation, and AVAssetImageGenerator
        // fallback completely off the main actor so scrolling large File Hub grids stays at 120 Hz.
        let duration = entry.duration
        let task = Task.detached(priority: .utility) { () -> NSImage? in
            guard let url = entry.resolvedURL(), url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: targetSize,
                scale: 2.0,
                representationTypes: .thumbnail
            )

            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                return rep.nsImage
            }

            // Fallback to AVAssetImageGenerator for formats QuickLook doesn't thumbnail directly
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: targetSize.width * 2, height: targetSize.height * 2)
            let probeTime = CMTime(seconds: min(max(duration * 0.1, 1.0), 15.0), preferredTimescale: 600)
            if let (cgImage, _) = try? await generator.image(at: probeTime) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            return nil
        }

        inFlight[key] = task
        let image = await task.value
        if inFlight[key] == task {
            inFlight.removeValue(forKey: key)
        }
        if !task.isCancelled, let image {
            cache.setObject(image, forKey: key as NSString)
        }
        return image
    }

    func invalidate(for canonicalPath: String) {
        inFlight.removeValue(forKey: canonicalPath)?.cancel()
        cache.removeObject(forKey: canonicalPath as NSString)
    }
}

// MARK: - File Hub Store

/// Central persistent store for the VHS File Hub: holds any number of user-imported video files
/// and lets users organize them freely via custom Collections, drag-and-drop Custom Order,
/// Favorites, Tags, custom titles, notes, and smart watch-state views without moving files on disk.
@MainActor
@Observable
final class FileHubStore {
    static let shared = FileHubStore()

    private(set) var entries: [HubVideoEntry] = []
    private(set) var collections: [HubCollection] = []
    private(set) var isProbingMetadata = false

    var selectedSidebar: HubSidebarSelection = .all
    var searchText: String = ""
    var layoutMode: HubLayoutMode = .grid {
        didSet { scheduleSave() }
    }
    var sortField: HubSortField = .custom {
        didSet { scheduleSave() }
    }
    var sortAscending: Bool = true {
        didSet { scheduleSave() }
    }

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "com.vhs.filehubstore.io", qos: .utility)
    @ObservationIgnored private let latestWriteGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VHS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("file_hub.json")
        load()
        DiskAccessService.shared.registerEditableFolders(for: entries.compactMap { $0.resolvedURL() })
        probePendingMetadataIfNeeded()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.persistNow()
            }
        }
    }

    // MARK: - Computed Summaries & Tags

    var totalVideoCount: Int {
        entries.count
    }

    var totalByteSize: Int64 {
        entries.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    var favoritesCount: Int {
        entries.filter(\.isFavorite).count
    }

    var unorganizedCount: Int {
        entries.filter { $0.collectionIDs.isEmpty }.count
    }

    var allCustomTags: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            for tag in entry.customTags {
                let key = tag.lowercased()
                if seen.insert(key).inserted {
                    result.append(tag)
                }
            }
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func count(for selection: HubSidebarSelection, profileStore: MediaProfileStore) -> Int {
        entriesMatchingSidebar(selection, profileStore: profileStore).count
    }

    func collection(for id: UUID) -> HubCollection? {
        collections.first { $0.id == id }
    }

    // MARK: - Filtering & Sorting

    func displayedEntries(profileStore: MediaProfileStore, recents: [RecentMediaEntry]) -> [HubVideoEntry] {
        displayedEntries(
            for: selectedSidebar,
            searchQuery: searchText,
            profileStore: profileStore,
            recents: recents
        )
    }

    func displayedEntries(
        for selection: HubSidebarSelection,
        searchQuery: String = "",
        profileStore: MediaProfileStore,
        recents: [RecentMediaEntry]
    ) -> [HubVideoEntry] {
        let base = entriesMatchingSidebar(selection, profileStore: profileStore)
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let searched: [HubVideoEntry]
        if query.isEmpty {
            searched = base
        } else {
            let collectionNamesByID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0.name.lowercased()) })
            searched = base.filter { entry in
                if entry.displayTitle.lowercased().contains(query) { return true }
                if entry.defaultTitle.lowercased().contains(query) { return true }
                if entry.folderName.lowercased().contains(query) { return true }
                if entry.notes.lowercased().contains(query) { return true }
                if entry.fileExtension.lowercased().contains(query) { return true }
                if entry.customTags.contains(where: { $0.lowercased().contains(query) }) { return true }
                if entry.collectionIDs.contains(where: { collectionNamesByID[$0]?.contains(query) == true }) { return true }
                return false
            }
        }

        return sortEntries(searched, profileStore: profileStore, recents: recents)
    }

    private func entriesMatchingSidebar(_ selection: HubSidebarSelection, profileStore: MediaProfileStore) -> [HubVideoEntry] {
        switch selection {
        case .all:
            return entries
        case .favorites:
            return entries.filter(\.isFavorite)
        case .unorganized:
            return entries.filter { $0.collectionIDs.isEmpty }
        case .recentlyAdded:
            let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: .now) ?? .distantPast
            let recent = entries.filter { $0.addedAt >= cutoff }
            return recent.isEmpty ? Array(entries.sorted { $0.addedAt > $1.addedAt }.prefix(30)) : recent
        case .continueWatching:
            return entries.filter { watchStatus(for: $0, profileStore: profileStore) == .inProgress }
        case .unwatched:
            return entries.filter { watchStatus(for: $0, profileStore: profileStore) == .unwatched }
        case .watched:
            return entries.filter { watchStatus(for: $0, profileStore: profileStore) == .watched }
        case .collection(let collectionID):
            guard let col = collection(for: collectionID) else { return [] }
            let matching = entries.filter { $0.collectionIDs.contains(collectionID) }
            let rank = Dictionary(uniqueKeysWithValues: col.orderedEntryIDs.enumerated().map { ($0.element, $0.offset) })
            return matching.sorted { lhs, rhs in
                let lRank = rank[lhs.id] ?? Int.max
                let rRank = rank[rhs.id] ?? Int.max
                if lRank != rRank { return lRank < rRank }
                return lhs.addedAt < rhs.addedAt
            }
        case .tag(let tag):
            return entries.filter { entry in
                entry.customTags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
            }
        }
    }

    func watchStatus(for entry: HubVideoEntry, profileStore: MediaProfileStore) -> MediaWatchStatus {
        if let url = URL(string: entry.urlString) {
            return profileStore.watchStatus(for: url)
        }
        return profileStore.fileProfiles[entry.canonicalPath]?.watchStatus ?? .unwatched
    }

    func progressFraction(for entry: HubVideoEntry, profileStore: MediaProfileStore) -> Double {
        if let url = URL(string: entry.urlString), let prof = profileStore.profile(for: url) {
            return prof.progressFraction
        }
        return profileStore.fileProfiles[entry.canonicalPath]?.progressFraction ?? 0
    }

    private func sortEntries(
        _ input: [HubVideoEntry],
        profileStore: MediaProfileStore,
        recents: [RecentMediaEntry]
    ) -> [HubVideoEntry] {
        guard input.count > 1 else { return input }

        if sortField == .custom {
            return sortAscending ? input : Array(input.reversed())
        }

        var lastOpenedByKey: [String: Date] = [:]
        if sortField == .lastOpened {
            for r in recents {
                let key = SavedPlaylistStore.canonicalTrackKey(urlString: r.urlString)
                if let prev = lastOpenedByKey[key] {
                    lastOpenedByKey[key] = max(prev, r.lastPlayedAt)
                } else {
                    lastOpenedByKey[key] = r.lastPlayedAt
                }
            }
            for (key, prof) in profileStore.fileProfiles {
                if let prev = lastOpenedByKey[key] {
                    lastOpenedByKey[key] = max(prev, prof.updatedAt)
                } else {
                    lastOpenedByKey[key] = prof.updatedAt
                }
            }
        }

        return input.sorted { lhs, rhs in
            switch sortField {
            case .custom:
                return true
            case .name:
                let cmp = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if cmp == .orderedSame { return lhs.id.uuidString < rhs.id.uuidString }
                return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            case .dateAdded:
                if lhs.addedAt == rhs.addedAt {
                    return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                }
                return sortAscending ? (lhs.addedAt < rhs.addedAt) : (lhs.addedAt > rhs.addedAt)
            case .dateModified:
                if lhs.modifiedAt == rhs.modifiedAt {
                    return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                }
                return sortAscending ? (lhs.modifiedAt < rhs.modifiedAt) : (lhs.modifiedAt > rhs.modifiedAt)
            case .lastOpened:
                let lDate = lastOpenedByKey[lhs.canonicalPath]
                let rDate = lastOpenedByKey[rhs.canonicalPath]
                switch (lDate, rDate) {
                case let (l?, r?) where l != r:
                    return sortAscending ? (l < r) : (l > r)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                }
            case .size:
                if lhs.fileSize == rhs.fileSize {
                    return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                }
                return sortAscending ? (lhs.fileSize < rhs.fileSize) : (lhs.fileSize > rhs.fileSize)
            case .duration:
                if lhs.duration == rhs.duration {
                    return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                }
                return sortAscending ? (lhs.duration < rhs.duration) : (lhs.duration > rhs.duration)
            }
        }
    }

    // MARK: - Importing Any Number of Files

    @discardableResult
    func addPlaylistItems(_ items: [PlaylistItem], toCollection targetCollectionID: UUID? = nil) -> Int {
        guard !items.isEmpty else { return 0 }

        var existingIndexByPath: [String: Int] = [:]
        for (idx, entry) in entries.enumerated() {
            existingIndexByPath[entry.canonicalPath] = idx
        }

        let resourceKeys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
        var addedCount = 0
        var didMutate = false
        let destinationCollectionID: UUID? = targetCollectionID ?? {
            if case .collection(let id) = selectedSidebar { return id }
            return nil
        }()

        let autoFavorite: Bool = {
            guard targetCollectionID == nil else { return false }
            if case .favorites = selectedSidebar { return true }
            return false
        }()

        let autoTag: String? = {
            guard targetCollectionID == nil else { return nil }
            if case .tag(let tag) = selectedSidebar { return tag }
            return nil
        }()

        for item in items {
            let url = item.url
            let canonical = url.isFileURL
                ? url.standardizedFileURL.path(percentEncoded: false)
                : url.absoluteString

            if let existingIdx = existingIndexByPath[canonical] {
                if let colID = destinationCollectionID, !entries[existingIdx].collectionIDs.contains(colID) {
                    entries[existingIdx].collectionIDs.append(colID)
                    appendEntryToCollectionOrder(entryID: entries[existingIdx].id, collectionID: colID)
                    didMutate = true
                }
                if autoFavorite && !entries[existingIdx].isFavorite {
                    entries[existingIdx].isFavorite = true
                    didMutate = true
                }
                if let autoTag, !entries[existingIdx].customTags.contains(where: { $0.caseInsensitiveCompare(autoTag) == .orderedSame }) {
                    entries[existingIdx].customTags.append(autoTag)
                    didMutate = true
                }
                continue
            }

            var fileSize: Int64 = 0
            var modifiedAt: Date = .now
            var bookmark: Data?

            if url.isFileURL {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                if let values = try? url.resourceValues(forKeys: resourceKeys) {
                    fileSize = Int64(values.fileSize ?? 0)
                    modifiedAt = values.contentModificationDate ?? values.creationDate ?? .now
                }
                bookmark = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }

            let newID = UUID()
            var initialCollections: [UUID] = []
            if let colID = destinationCollectionID {
                initialCollections.append(colID)
            }

            let entry = HubVideoEntry(
                id: newID,
                urlString: url.absoluteString,
                canonicalPath: canonical,
                bookmarkData: bookmark,
                defaultTitle: item.title,
                customTitle: nil,
                folderName: url.isFileURL ? url.deletingLastPathComponent().lastPathComponent : (url.host() ?? "Stream"),
                fileExtension: url.pathExtension.uppercased(),
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                addedAt: .now,
                duration: item.duration ?? 0,
                width: 0,
                height: 0,
                isFavorite: autoFavorite,
                customTags: autoTag.map { [$0] } ?? [],
                notes: "",
                collectionIDs: initialCollections,
                metadataProbed: (item.duration ?? 0) > 0 && !url.isFileURL
            )

            entries.append(entry)
            existingIndexByPath[canonical] = entries.count - 1
            if let colID = destinationCollectionID {
                appendEntryToCollectionOrder(entryID: newID, collectionID: colID)
            }
            addedCount += 1
        }

        DiskAccessService.shared.registerEditableFolders(for: items.map(\.url))

        if addedCount > 0 || didMutate {
            scheduleSave()
        }
        if addedCount > 0 {
            probePendingMetadataIfNeeded()
        }
        return addedCount
    }

    // MARK: - Collections Management

    @discardableResult
    func createCollection(
        name: String,
        icon: String = "folder.fill",
        color: HubCollectionColor = .blue,
        initialEntryIDs: Set<UUID> = []
    ) -> HubCollection {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Collection \(collections.count + 1)" : trimmed
        let ordered = entries.filter { initialEntryIDs.contains($0.id) }.map(\.id)
        let collection = HubCollection(
            name: finalName,
            icon: icon,
            color: color,
            orderedEntryIDs: ordered
        )
        collections.append(collection)

        if !initialEntryIDs.isEmpty {
            for idx in entries.indices where initialEntryIDs.contains(entries[idx].id) {
                if !entries[idx].collectionIDs.contains(collection.id) {
                    entries[idx].collectionIDs.append(collection.id)
                }
            }
        }
        scheduleSave()
        return collection
    }

    func updateCollection(id: UUID, name: String, icon: String, color: HubCollectionColor) {
        guard let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            collections[idx].name = trimmed
        }
        collections[idx].icon = icon
        collections[idx].color = color
        scheduleSave()
    }

    func deleteCollection(id: UUID) {
        collections.removeAll { $0.id == id }
        for idx in entries.indices {
            entries[idx].collectionIDs.removeAll { $0 == id }
        }
        if case .collection(let selectedID) = selectedSidebar, selectedID == id {
            selectedSidebar = .all
        }
        scheduleSave()
    }

    func moveCollections(from source: IndexSet, to destination: Int) {
        collections.move(fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    func assignEntries(_ entryIDs: Set<UUID>, toCollection collectionID: UUID) {
        guard !entryIDs.isEmpty else { return }
        for idx in entries.indices where entryIDs.contains(entries[idx].id) {
            if !entries[idx].collectionIDs.contains(collectionID) {
                entries[idx].collectionIDs.append(collectionID)
            }
            appendEntryToCollectionOrder(entryID: entries[idx].id, collectionID: collectionID)
        }
        scheduleSave()
    }

    func removeEntries(_ entryIDs: Set<UUID>, fromCollection collectionID: UUID) {
        guard !entryIDs.isEmpty else { return }
        for idx in entries.indices where entryIDs.contains(entries[idx].id) {
            entries[idx].collectionIDs.removeAll { $0 == collectionID }
        }
        if let colIdx = collections.firstIndex(where: { $0.id == collectionID }) {
            collections[colIdx].orderedEntryIDs.removeAll { entryIDs.contains($0) }
        }
        scheduleSave()
    }

    func toggleCollectionMembership(entryID: UUID, collectionID: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == entryID }) else { return }
        if entries[idx].collectionIDs.contains(collectionID) {
            removeEntries([entryID], fromCollection: collectionID)
        } else {
            assignEntries([entryID], toCollection: collectionID)
        }
    }

    private func appendEntryToCollectionOrder(entryID: UUID, collectionID: UUID) {
        guard let colIdx = collections.firstIndex(where: { $0.id == collectionID }) else { return }
        if !collections[colIdx].orderedEntryIDs.contains(entryID) {
            collections[colIdx].orderedEntryIDs.append(entryID)
        }
    }

    // MARK: - Custom Drag & Drop Ordering

    func reorderDisplayedEntries(
        moving draggedID: UUID,
        before targetID: UUID,
        currentlyDisplayed: [HubVideoEntry]
    ) {
        reorderDisplayedEntries(
            movingIDs: [draggedID],
            before: targetID,
            currentlyDisplayed: currentlyDisplayed
        )
    }

    func reorderDisplayedEntries(
        movingIDs rawDraggedIDs: [UUID],
        before targetID: UUID,
        currentlyDisplayed: [HubVideoEntry]
    ) {
        let displayedIDs = currentlyDisplayed.map(\.id)
        let draggedSet = Set(rawDraggedIDs).subtracting([targetID])
        guard !draggedSet.isEmpty, displayedIDs.contains(targetID) else { return }

        // Preserve relative order of dragged items as shown on screen
        let movingOrdered = displayedIDs.filter { draggedSet.contains($0) }
        guard !movingOrdered.isEmpty else { return }

        var reordered = displayedIDs.filter { !draggedSet.contains($0) }
        guard let targetIdx = reordered.firstIndex(of: targetID) else { return }
        reordered.insert(contentsOf: movingOrdered, at: targetIdx)

        applyCustomDisplayedOrder(reordered)
    }

    func moveDisplayedEntries(
        from source: IndexSet,
        to destination: Int,
        currentlyDisplayed: [HubVideoEntry]
    ) {
        var reordered = currentlyDisplayed
        reordered.move(fromOffsets: source, toOffset: destination)
        applyCustomDisplayedOrder(reordered.map(\.id))
    }

    private func applyCustomDisplayedOrder(_ orderedSubsetIDs: [UUID]) {
        if sortField != .custom || !sortAscending {
            sortField = .custom
            sortAscending = true
        }

        if case .collection(let colID) = selectedSidebar,
           let colIdx = collections.firstIndex(where: { $0.id == colID }) {
            adoptCollectionSubsetOrder(collectionIndex: colIdx, subsetOrderedIDs: orderedSubsetIDs)
            scheduleSave()
            return
        }

        adoptBaselineOrder(orderedSubsetIDs)
        scheduleSave()
    }

    private func adoptCollectionSubsetOrder(collectionIndex: Int, subsetOrderedIDs: [UUID]) {
        let collectionID = collections[collectionIndex].id
        let memberIDs = Set(entries.filter { $0.collectionIDs.contains(collectionID) }.map(\.id))

        // Build complete existing collection order including any members not yet listed
        var fullOrder = collections[collectionIndex].orderedEntryIDs.filter { memberIDs.contains($0) }
        let existingSet = Set(fullOrder)
        for entry in entries where memberIDs.contains(entry.id) && !existingSet.contains(entry.id) {
            fullOrder.append(entry.id)
        }

        let subsetSet = Set(subsetOrderedIDs)
        var subsetIterator = subsetOrderedIDs.makeIterator()
        for idx in fullOrder.indices where subsetSet.contains(fullOrder[idx]) {
            if let next = subsetIterator.next() {
                fullOrder[idx] = next
            }
        }
        collections[collectionIndex].orderedEntryIDs = fullOrder
    }

    private func adoptBaselineOrder(_ subsetOrderedIDs: [UUID]) {
        let subsetSet = Set(subsetOrderedIDs)
        let entryByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let orderedSubset = subsetOrderedIDs.compactMap { entryByID[$0] }
        var subsetIterator = orderedSubset.makeIterator()

        for idx in entries.indices where subsetSet.contains(entries[idx].id) {
            if let next = subsetIterator.next() {
                entries[idx] = next
            }
        }
    }

    // MARK: - Favorites, Tags, Custom Titles & Notes

    func toggleFavorite(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].isFavorite.toggle()
        scheduleSave()
    }

    func setFavorite(_ favorite: Bool, for ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for idx in entries.indices where ids.contains(entries[idx].id) {
            entries[idx].isFavorite = favorite
        }
        scheduleSave()
    }

    func addTag(_ rawTag: String, to ids: Set<UUID>) {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !ids.isEmpty else { return }
        for idx in entries.indices where ids.contains(entries[idx].id) {
            let exists = entries[idx].customTags.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            if !exists {
                entries[idx].customTags.append(trimmed)
            }
        }
        scheduleSave()
    }

    func removeTag(_ tag: String, from ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for idx in entries.indices where ids.contains(entries[idx].id) {
            entries[idx].customTags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        if case .tag(let selectedTag) = selectedSidebar,
           selectedTag.caseInsensitiveCompare(tag) == .orderedSame,
           !allCustomTags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            selectedSidebar = .all
        }
        scheduleSave()
    }

    func updateEntryDetails(id: UUID, customTitle: String?, notes: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let trimmedTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        entries[idx].customTitle = (trimmedTitle.isEmpty || trimmedTitle == entries[idx].defaultTitle) ? nil : trimmedTitle
        entries[idx].notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleSave()
    }

    func removeEntriesFromHub(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        entries.removeAll { ids.contains($0.id) }
        for colIdx in collections.indices {
            collections[colIdx].orderedEntryIDs.removeAll { ids.contains($0) }
        }
        scheduleSave()
    }

    func clearAllHubEntries() {
        entries.removeAll()
        for colIdx in collections.indices {
            collections[colIdx].orderedEntryIDs.removeAll()
        }
        scheduleSave()
    }

    // MARK: - Playback Conversion & Disk Sync

    func toPlaylistItems(_ hubEntries: [HubVideoEntry]) -> [PlaylistItem] {
        hubEntries.compactMap { entry in
            guard let url = entry.resolvedURL() else { return nil }
            return PlaylistItem(
                url: url,
                title: entry.displayTitle,
                duration: entry.duration > 0 ? entry.duration : nil
            )
        }
    }

    func migrateFile(from oldURL: URL, to newURL: URL) {
        let oldCanonical = oldURL.standardizedFileURL.path(percentEncoded: false)
        let newCanonical = newURL.standardizedFileURL.path(percentEncoded: false)
        var changed = false

        let accessedNew = newURL.startAccessingSecurityScopedResource()
        defer {
            if accessedNew {
                newURL.stopAccessingSecurityScopedResource()
            }
        }
        let freshBookmark = try? newURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        for idx in entries.indices where entries[idx].canonicalPath == oldCanonical || entries[idx].urlString == oldURL.absoluteString {
            let hadCustom = entries[idx].hasCustomTitle
            entries[idx].urlString = newURL.absoluteString
            entries[idx].canonicalPath = newCanonical
            entries[idx].defaultTitle = newURL.deletingPathExtension().lastPathComponent
            if !hadCustom {
                entries[idx].customTitle = nil
            }
            entries[idx].folderName = newURL.deletingLastPathComponent().lastPathComponent
            entries[idx].fileExtension = newURL.pathExtension.uppercased()
            if let freshBookmark {
                entries[idx].bookmarkData = freshBookmark
            }
            HubThumbnailCache.shared.invalidate(for: oldCanonical)
            HubThumbnailCache.shared.invalidate(for: newCanonical)
            changed = true
        }
        if changed {
            scheduleSave()
        }
    }

    func handleDeletedFile(url: URL) {
        let canonical = url.standardizedFileURL.path(percentEncoded: false)
        let matchingIDs = Set(entries.filter { $0.canonicalPath == canonical || $0.urlString == url.absoluteString }.map(\.id))
        guard !matchingIDs.isEmpty else { return }
        HubThumbnailCache.shared.invalidate(for: canonical)
        removeEntriesFromHub(matchingIDs)
    }

    // MARK: - Background Metadata Probing

    private func probePendingMetadataIfNeeded() {
        guard probeTask == nil else { return }
        guard entries.contains(where: { !$0.metadataProbed }) else { return }

        isProbingMetadata = true
        probeTask = Task { [weak self] in
            defer {
                self?.isProbingMetadata = false
                self?.probeTask = nil
            }

            while !Task.isCancelled {
                guard let self else { return }
                let pending = self.entries.filter { !$0.metadataProbed }
                guard !pending.isEmpty else { break }

                for entry in pending {
                    guard !Task.isCancelled else { return }
                    guard let url = entry.resolvedURL(), url.isFileURL else {
                        self.markMetadataProbed(id: entry.id, duration: entry.duration, size: .zero)
                        continue
                    }

                    let probed = await Self.probeVideoFile(url: url)
                    guard !Task.isCancelled else { return }
                    self.markMetadataProbed(id: entry.id, duration: probed.duration, size: probed.naturalSize)
                }
                self.scheduleSave()
            }
        }
    }

    private func markMetadataProbed(id: UUID, duration: Double, size: CGSize) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        if duration > 0 {
            entries[idx].duration = duration
        }
        if size.width > 0 && size.height > 0 {
            entries[idx].width = size.width
            entries[idx].height = size.height
        }
        entries[idx].metadataProbed = true
    }

    private nonisolated static func probeVideoFile(url: URL) async -> (duration: Double, naturalSize: CGSize) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let asset = AVURLAsset(url: url)
        var seconds: Double = 0
        var naturalSize: CGSize = .zero

        if let cmDuration = try? await asset.load(.duration) {
            let s = CMTimeGetSeconds(cmDuration)
            if s.isFinite && s > 0 {
                seconds = s
            }
        }
        if let tracks = try? await asset.loadTracks(withMediaType: .video),
           let first = tracks.first,
           let size = try? await first.load(.naturalSize) {
            let transform = (try? await first.load(.preferredTransform)) ?? .identity
            let transformed = size.applying(transform)
            naturalSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        }
        return (seconds, naturalSize)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        guard let decoded = try? JSONDecoder().decode(FileHubDatabase.self, from: data) else {
            let stamp = Int(Date.now.timeIntervalSince1970)
            let backupURL = storageURL
                .deletingLastPathComponent()
                .appendingPathComponent("file_hub.corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: storageURL, to: backupURL)
            return
        }
        self.entries = decoded.entries
        self.collections = decoded.collections
        self.layoutMode = decoded.layoutMode
        self.sortField = decoded.sortField
        self.sortAscending = decoded.sortAscending
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.persistInBackground()
        }
    }

    private func makeEncodedSnapshot() -> Data? {
        let db = FileHubDatabase(
            entries: entries,
            collections: collections,
            layoutMode: layoutMode,
            sortField: sortField,
            sortAscending: sortAscending
        )
        return try? JSONEncoder().encode(db)
    }

    private func persistInBackground() {
        guard let data = makeEncodedSnapshot() else { return }
        let generation = latestWriteGeneration.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let destination = storageURL
        let lock = latestWriteGeneration
        ioQueue.async {
            let current = lock.withLock { $0 }
            guard current == generation else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    func persistNow() {
        saveTask?.cancel()
        guard let data = makeEncodedSnapshot() else { return }
        let generation = latestWriteGeneration.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        let destination = storageURL
        let lock = latestWriteGeneration
        ioQueue.sync {
            let current = lock.withLock { $0 }
            guard current == generation else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }
}
