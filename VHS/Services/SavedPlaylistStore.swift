import CryptoKit
import Foundation
import Observation

// MARK: - Saved Video Playlists (Up to 10 Slots, Single-Click Play)

struct SavedPlaylistTrack: Identifiable, Codable, Hashable {
    let id: UUID
    var urlString: String
    var title: String
    var duration: Double?
    var isNetworkStream: Bool
    var bookmarkData: Data?

    init(
        id: UUID = UUID(),
        urlString: String,
        title: String,
        duration: Double? = nil,
        isNetworkStream: Bool = false,
        bookmarkData: Data? = nil
    ) {
        self.id = id
        self.urlString = urlString
        self.title = title
        self.duration = duration
        self.isNetworkStream = isNetworkStream
        self.bookmarkData = bookmarkData
    }

    init(from item: PlaylistItem) {
        self.id = UUID()
        self.urlString = item.url.absoluteString
        self.title = item.title
        self.duration = item.duration
        self.isNetworkStream = item.isNetworkStream
        if item.url.isFileURL {
            let accessed = item.url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    item.url.stopAccessingSecurityScopedResource()
                }
            }
            self.bookmarkData = try? item.url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } else {
            self.bookmarkData = nil
        }
    }
}

struct SavedPlaylist: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var tracks: [SavedPlaylistTrack]
    let createdAt: Date
    var updatedAt: Date

    var trackCount: Int {
        tracks.count
    }

    var totalDuration: Double {
        tracks.compactMap(\.duration).filter { $0.isFinite && $0 > 0 }.reduce(0, +)
    }

    var summaryLabel: String {
        let countText = "\(tracks.count) \(tracks.count == 1 ? "video" : "videos")"
        let total = totalDuration
        if total.isFinite && total > 0 {
            return "\(countText) • \(TimeFormatter.string(from: total))"
        }
        return countText
    }
}

enum SavedPlaylistError: LocalizedError {
    case emptyItems
    case limitReached(Int)

    var errorDescription: String? {
        switch self {
        case .emptyItems:
            return "Add at least one video before saving a playlist."
        case .limitReached(let limit):
            return "You can save up to \(limit) playlists. Replace or delete an existing playlist slot first."
        }
    }
}

/// Manages up to 10 persistent saved video playlists with security-scoped file bookmarks for instant single-click playback.
@Observable
final class SavedPlaylistStore {
    static let shared = SavedPlaylistStore()
    static let maxPlaylists = 10

    private(set) var playlists: [SavedPlaylist] = []

    @ObservationIgnored private let storageURL: URL
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "com.vhs.saved-playlists.io", qos: .utility)

    var canAddMore: Bool {
        playlists.count < Self.maxPlaylists
    }

    var remainingSlots: Int {
        max(0, Self.maxPlaylists - playlists.count)
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VHS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("saved_playlists.json")
        load()
    }

    @discardableResult
    func saveNewPlaylist(name: String, items: [PlaylistItem]) throws -> SavedPlaylist {
        guard !items.isEmpty else {
            throw SavedPlaylistError.emptyItems
        }
        guard playlists.count < Self.maxPlaylists else {
            throw SavedPlaylistError.limitReached(Self.maxPlaylists)
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? defaultPlaylistName(for: items) : trimmedName
        let tracks = items.map { SavedPlaylistTrack(from: $0) }
        let now = Date.now

        let saved = SavedPlaylist(
            id: UUID(),
            name: resolvedName,
            tracks: tracks,
            createdAt: now,
            updatedAt: now
        )
        playlists.append(saved)
        persist()
        return saved
    }

    @discardableResult
    func updatePlaylist(id: UUID, name: String? = nil, items: [PlaylistItem]) throws -> SavedPlaylist? {
        guard !items.isEmpty else {
            throw SavedPlaylistError.emptyItems
        }
        guard let index = playlists.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                playlists[index].name = trimmed
            }
        }
        playlists[index].tracks = items.map { SavedPlaylistTrack(from: $0) }
        playlists[index].updatedAt = .now
        let updated = playlists[index]
        persist()
        return updated
    }

    @discardableResult
    func updateSavedPlaylist(id: UUID, name: String, tracks: [SavedPlaylistTrack]) throws -> SavedPlaylist? {
        guard !tracks.isEmpty else {
            throw SavedPlaylistError.emptyItems
        }
        guard let index = playlists.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            playlists[index].name = trimmed
        }
        playlists[index].tracks = tracks
        playlists[index].updatedAt = .now
        let updated = playlists[index]
        persist()
        return updated
    }

    @discardableResult
    func appendItems(_ items: [PlaylistItem], to playlistID: UUID, skipDuplicates: Bool = true) -> (updated: SavedPlaylist?, addedCount: Int) {
        guard !items.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == playlistID }) else {
            return (nil, 0)
        }

        var existingKeys = Set<String>()
        if skipDuplicates {
            for track in playlists[index].tracks {
                existingKeys.insert(Self.canonicalTrackKey(urlString: track.urlString))
            }
        }

        var addedTracks: [SavedPlaylistTrack] = []
        for item in items {
            let key = Self.canonicalTrackKey(urlString: item.url.absoluteString)
            if skipDuplicates && existingKeys.contains(key) {
                continue
            }
            existingKeys.insert(key)
            addedTracks.append(SavedPlaylistTrack(from: item))
        }

        guard !addedTracks.isEmpty else {
            return (playlists[index], 0)
        }

        playlists[index].tracks.append(contentsOf: addedTracks)
        playlists[index].updatedAt = .now
        let updated = playlists[index]
        persist()
        return (updated, addedTracks.count)
    }

    static func canonicalTrackKey(urlString: String) -> String {
        if let url = URL(string: urlString), url.isFileURL {
            return url.standardizedFileURL.path(percentEncoded: false)
        }
        return urlString
    }

    func renamePlaylist(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == id }) else {
            return
        }
        playlists[index].name = trimmed
        playlists[index].updatedAt = .now
        persist()
    }

    func deletePlaylist(id: UUID) {
        playlists.removeAll { $0.id == id }
        persist()
    }

    func migrateFile(from oldURL: URL, to newURL: URL) {
        guard oldURL.isFileURL, newURL.isFileURL else { return }
        let oldAbs = oldURL.absoluteString
        let oldPath = oldURL.standardizedFileURL.path(percentEncoded: false)
        let oldDefaultTitle = oldURL.deletingPathExtension().lastPathComponent
        let newDefaultTitle = newURL.deletingPathExtension().lastPathComponent

        let accessed = newURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                newURL.stopAccessingSecurityScopedResource()
            }
        }
        let freshBookmark = try? newURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        var changed = false
        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices {
                var track = playlists[pIdx].tracks[tIdx]
                let trackPath = URL(string: track.urlString)?.standardizedFileURL.path(percentEncoded: false)
                if track.urlString == oldAbs || trackPath == oldPath {
                    track.urlString = newURL.absoluteString
                    if track.title == oldDefaultTitle {
                        track.title = newDefaultTitle
                    }
                    if let freshBookmark {
                        track.bookmarkData = freshBookmark
                    }
                    playlists[pIdx].tracks[tIdx] = track
                    playlists[pIdx].updatedAt = .now
                    changed = true
                }
            }
        }
        if changed {
            persist()
        }
    }

    func handleDeletedFile(url: URL) {
        let targetKey = Self.canonicalTrackKey(urlString: url.absoluteString)
        var changed = false
        for pIdx in playlists.indices {
            let beforeCount = playlists[pIdx].tracks.count
            playlists[pIdx].tracks.removeAll { track in
                Self.canonicalTrackKey(urlString: track.urlString) == targetKey
            }
            if playlists[pIdx].tracks.count != beforeCount {
                playlists[pIdx].updatedAt = .now
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    func movePlaylists(from source: IndexSet, to destination: Int) {
        var copy = playlists
        let moving = source.sorted().map { copy[$0] }
        for idx in source.sorted(by: >) {
            copy.remove(at: idx)
        }
        let adjustedDestination = destination - source.filter { $0 < destination }.count
        let insertIndex = min(max(0, adjustedDestination), copy.count)
        copy.insert(contentsOf: moving, at: insertIndex)
        playlists = copy
        persist()
    }

    /// Resolves security-scoped bookmarks for each track in `playlist`, starting security access so playback works immediately.
    func resolvePlaylistItems(for saved: SavedPlaylist) -> [PlaylistItem] {
        var items: [PlaylistItem] = []
        var refreshedTracks = saved.tracks
        var didRefreshBookmark = false

        for (index, track) in saved.tracks.enumerated() {
            var resolvedURL: URL?
            var didStartScope = false
            var resolvedTitle = track.title

            if let data = track.bookmarkData {
                var isStale = false
                if let url = try? URL(
                    resolvingBookmarkData: data,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    didStartScope = url.startAccessingSecurityScopedResource()
                    resolvedURL = url
                    let oldDefaultTitle = URL(string: track.urlString)?.deletingPathExtension().lastPathComponent
                    if url.absoluteString != track.urlString {
                        refreshedTracks[index].urlString = url.absoluteString
                        if let oldDefaultTitle, track.title == oldDefaultTitle {
                            let updatedTitle = url.deletingPathExtension().lastPathComponent
                            refreshedTracks[index].title = updatedTitle
                            resolvedTitle = updatedTitle
                        }
                        didRefreshBookmark = true
                    }
                    if isStale,
                       let freshData = try? url.bookmarkData(
                           options: .withSecurityScope,
                           includingResourceValuesForKeys: nil,
                           relativeTo: nil
                       ) {
                        refreshedTracks[index].bookmarkData = freshData
                        didRefreshBookmark = true
                    }
                }
            }

            if resolvedURL == nil, let fallback = URL(string: track.urlString) {
                if fallback.isFileURL {
                    didStartScope = fallback.startAccessingSecurityScopedResource()
                }
                resolvedURL = fallback
            }

            guard let finalURL = resolvedURL else { continue }
            if finalURL.isFileURL,
               !FileManager.default.fileExists(atPath: finalURL.path(percentEncoded: false)) {
                if didStartScope {
                    finalURL.stopAccessingSecurityScopedResource()
                }
                continue
            }

            items.append(
                PlaylistItem(
                    url: finalURL,
                    title: resolvedTitle,
                    duration: track.duration,
                    isNetworkStream: track.isNetworkStream
                )
            )
        }

        if didRefreshBookmark, let playlistIndex = playlists.firstIndex(where: { $0.id == saved.id }) {
            playlists[playlistIndex].tracks = refreshedTracks
            persist()
        }

        return items
    }

    func defaultPlaylistName(for items: [PlaylistItem]) -> String {
        if let first = items.first, first.url.isFileURL {
            let parentName = first.url.deletingLastPathComponent().lastPathComponent
            if !parentName.isEmpty, parentName != "/" {
                let candidate = items.count == 1 ? first.title : parentName
                if !playlists.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
                    return candidate
                }
            }
        }
        var number = playlists.count + 1
        while playlists.contains(where: { $0.name.caseInsensitiveCompare("Playlist \(number)") == .orderedSame }) {
            number += 1
        }
        return "Playlist \(number)"
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL) else {
            playlists = []
            return
        }
        if let decoded = try? JSONDecoder().decode([SavedPlaylist].self, from: data) {
            playlists = Array(decoded.prefix(Self.maxPlaylists))
        } else {
            quarantineCorruptFile()
            playlists = []
        }
    }

    private func quarantineCorruptFile() {
        let stamp = Int(Date.now.timeIntervalSince1970)
        let backupURL = storageURL
            .deletingLastPathComponent()
            .appendingPathComponent("saved_playlists.corrupt-\(stamp).json")
        try? FileManager.default.moveItem(at: storageURL, to: backupURL)
    }

    private func persist() {
        if playlists.count > Self.maxPlaylists {
            playlists = Array(playlists.prefix(Self.maxPlaylists))
        }
        let snapshot = playlists
        let url = storageURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Synchronously flushes saved playlists to disk (used on app termination).
    func persistNow() {
        let snapshot = playlists
        let url = storageURL
        ioQueue.sync {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

// MARK: - Fallback Chapter Store for Non-MP4/MOV Containers (MKV / AVI / WebM)

/// Persists chapter markers for containers where AVFoundation cannot remux in-place (e.g. MKV, AVI, WebM),
/// writing both an app-support record and an opportunistic `<video>.chapters.json` sidecar file.
final class SidecarChapterStore {
    static let shared = SidecarChapterStore()

    private let directoryURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("VHS", isDirectory: true)
            .appendingPathComponent("SavedChapters", isDirectory: true)
        self.directoryURL = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func saveChapters(_ chapters: [ChapterMarker], for videoURL: URL) throws {
        guard videoURL.isFileURL else { return }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let key = Self.sha256Hex(videoURL.standardizedFileURL.path(percentEncoded: false))
        let recordURL = directoryURL.appendingPathComponent("\(key).json")
        let sidecarURL = videoURL.deletingPathExtension().appendingPathExtension("chapters.json")

        DiskAccessService.shared.activateGrantedAccessForParent(of: videoURL)

        if chapters.isEmpty {
            try? FileManager.default.removeItem(at: recordURL)
            let accessed = videoURL.startAccessingSecurityScopedResource()
            defer { if accessed { videoURL.stopAccessingSecurityScopedResource() } }
            try? FileManager.default.removeItem(at: sidecarURL)
            return
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(chapters)
        try data.write(to: recordURL, options: .atomic)

        let accessed = videoURL.startAccessingSecurityScopedResource()
        defer { if accessed { videoURL.stopAccessingSecurityScopedResource() } }
        try? data.write(to: sidecarURL, options: .atomic)
    }

    func loadChapters(for videoURL: URL) -> [ChapterMarker]? {
        guard videoURL.isFileURL else { return nil }

        let accessed = videoURL.startAccessingSecurityScopedResource()
        defer { if accessed { videoURL.stopAccessingSecurityScopedResource() } }

        let sidecarURL = videoURL.deletingPathExtension().appendingPathExtension("chapters.json")
        if let sidecarData = try? Data(contentsOf: sidecarURL),
           let decoded = try? JSONDecoder().decode([ChapterMarker].self, from: sidecarData),
           !decoded.isEmpty {
            return decoded.sorted { $0.startTime < $1.startTime }
        }

        let key = Self.sha256Hex(videoURL.standardizedFileURL.path(percentEncoded: false))
        let recordURL = directoryURL.appendingPathComponent("\(key).json")
        if let data = try? Data(contentsOf: recordURL),
           let decoded = try? JSONDecoder().decode([ChapterMarker].self, from: data),
           !decoded.isEmpty {
            return decoded.sorted { $0.startTime < $1.startTime }
        }

        return nil
    }

    func clearFallback(for videoURL: URL) {
        guard videoURL.isFileURL else { return }
        let key = Self.sha256Hex(videoURL.standardizedFileURL.path(percentEncoded: false))
        let recordURL = directoryURL.appendingPathComponent("\(key).json")
        try? FileManager.default.removeItem(at: recordURL)

        DiskAccessService.shared.activateGrantedAccessForParent(of: videoURL)
        let accessed = videoURL.startAccessingSecurityScopedResource()
        defer { if accessed { videoURL.stopAccessingSecurityScopedResource() } }
        let sidecarURL = videoURL.deletingPathExtension().appendingPathExtension("chapters.json")
        try? FileManager.default.removeItem(at: sidecarURL)
    }

    func handleDeletedFile(url: URL) {
        clearFallback(for: url)
    }

    func migrateFile(from oldURL: URL, to newURL: URL) {
        guard oldURL.isFileURL, newURL.isFileURL else { return }
        let oldKey = Self.sha256Hex(oldURL.standardizedFileURL.path(percentEncoded: false))
        let newKey = Self.sha256Hex(newURL.standardizedFileURL.path(percentEncoded: false))
        guard oldKey != newKey else { return }

        let oldRecord = directoryURL.appendingPathComponent("\(oldKey).json")
        let newRecord = directoryURL.appendingPathComponent("\(newKey).json")
        if FileManager.default.fileExists(atPath: oldRecord.path(percentEncoded: false)) {
            try? FileManager.default.removeItem(at: newRecord)
            try? FileManager.default.moveItem(at: oldRecord, to: newRecord)
        }

        DiskAccessService.shared.activateGrantedAccessForParent(of: oldURL)
        DiskAccessService.shared.activateGrantedAccessForParent(of: newURL)
        let accessedOld = oldURL.startAccessingSecurityScopedResource()
        defer { if accessedOld { oldURL.stopAccessingSecurityScopedResource() } }
        let accessedNew = newURL.startAccessingSecurityScopedResource()
        defer { if accessedNew { newURL.stopAccessingSecurityScopedResource() } }

        let oldSidecar = oldURL.deletingPathExtension().appendingPathExtension("chapters.json")
        let newSidecar = newURL.deletingPathExtension().appendingPathExtension("chapters.json")
        let oldSidecarPath = oldSidecar.standardizedFileURL.path(percentEncoded: false)
        let newSidecarPath = newSidecar.standardizedFileURL.path(percentEncoded: false)

        guard FileManager.default.fileExists(atPath: oldSidecarPath) else { return }

        if oldSidecarPath.caseInsensitiveCompare(newSidecarPath) == .orderedSame && oldSidecarPath != newSidecarPath {
            let tempURL = oldSidecar.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).chapters.json.tmp")
            if (try? FileManager.default.moveItem(at: oldSidecar, to: tempURL)) != nil {
                if (try? FileManager.default.moveItem(at: tempURL, to: newSidecar)) == nil {
                    try? FileManager.default.moveItem(at: tempURL, to: oldSidecar)
                }
            }
        } else if !FileManager.default.fileExists(atPath: newSidecarPath) {
            try? FileManager.default.moveItem(at: oldSidecar, to: newSidecar)
        }
    }

    private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
