import AVFoundation
import Darwin
import Foundation
import Observation

// MARK: - Smart Folder Library Models & Filters

struct WatchedLibraryFolder: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var path: String
    var bookmarkData: Data?
    var addedAt: Date
}

enum LibraryResolutionFilter: String, CaseIterable, Identifiable {
    case all = "All Res"
    case uhd4K = "4K+"
    case hd1080 = "1080p+"
    case hd720 = "720p+"
    case sd = "SD (<720p)"

    var id: String { rawValue }

    func matches(size: CGSize) -> Bool {
        let maxDim = max(size.width, size.height)
        let minDim = min(size.width, size.height)
        switch self {
        case .all:
            return true
        case .uhd4K:
            return maxDim >= 3800 || minDim >= 2100
        case .hd1080:
            return maxDim >= 1900 || minDim >= 1060
        case .hd720:
            return maxDim >= 1260 || minDim >= 700
        case .sd:
            return maxDim > 0 && maxDim < 1260 && minDim < 700
        }
    }
}

enum LibraryDurationFilter: String, CaseIterable, Identifiable {
    case all = "Any Length"
    case short = "< 5 min"
    case medium = "5–30 min"
    case long = "> 30 min"

    var id: String { rawValue }

    func matches(duration: Double) -> Bool {
        switch self {
        case .all:
            return true
        case .short:
            return duration > 0 && duration < 300
        case .medium:
            return duration >= 300 && duration <= 1800
        case .long:
            return duration > 1800
        }
    }
}

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case name = "Name"
    case dateModified = "Newest"
    case duration = "Longest"
    case fileSize = "Largest"

    var id: String { rawValue }
}

struct LibraryVideoItem: Identifiable, Hashable {
    var id: String { canonicalPath }
    let url: URL
    let canonicalPath: String
    var title: String
    var fileName: String
    var folderName: String
    var fileSize: Int64
    var modifiedAt: Date
    var duration: Double
    var naturalSize: CGSize
    var finderTags: [String]

    var resolutionBadge: String? {
        let h = min(naturalSize.width, naturalSize.height)
        let w = max(naturalSize.width, naturalSize.height)
        guard w > 0 && h > 0 else { return nil }
        if w >= 3800 || h >= 2100 { return "4K" }
        if w >= 2500 || h >= 1400 { return "1440p" }
        if w >= 1900 || h >= 1060 { return "1080p" }
        if w >= 1260 || h >= 700 { return "720p" }
        return "\(Int(h))p"
    }
}

private struct CachedProbeMetadata: Codable {
    var fileSize: Int64
    var modifiedTimestamp: TimeInterval
    var duration: Double
    var width: Double
    var height: Double
}

// MARK: - Batch Rename Models (Python rename_videos.py Style Presets)

enum BatchRenamePreset: String, CaseIterable, Identifiable {
    case cleanSceneTags = "Clean Web / Scene Junk"
    case sequentialNumbering = "Sequential Numbering (01 - Title)"
    case datePrefix = "Date Prefix (YYYY-MM-DD - Title)"
    case snakeCase = "Clean Snake Case (my_video_clip)"
    case customPattern = "Custom Find / Regex Replace"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .cleanSceneTags:
            return "Strips [tags], (1080p), codecs (x264/HEVC/WEB-DL), dots & underscores, and tidies spacing."
        case .sequentialNumbering:
            return "Numbers files sequentially with zero-padded indices and an optional prefix."
        case .datePrefix:
            return "Prepends each file's modification date in ISO YYYY-MM-DD format."
        case .snakeCase:
            return "Converts filenames to lowercase ASCII-friendly words joined by underscores."
        case .customPattern:
            return "Run literal or Regular Expression find & replace with optional prefix, suffix, and casing."
        }
    }
}

enum BatchCaseTransform: String, CaseIterable, Identifiable {
    case preserve = "Keep Case"
    case titleCase = "Title Case"
    case lowercase = "lowercase"
    case uppercase = "UPPERCASE"

    var id: String { rawValue }
}

struct BatchRenameConfiguration: Equatable {
    var preset: BatchRenamePreset = .cleanSceneTags
    var findPattern: String = ""
    var replaceWith: String = ""
    var useRegex: Bool = false
    var prefix: String = ""
    var suffix: String = ""
    var startNumber: Int = 1
    var zeroPadDigits: Int = 2
    var alsoCleanBaseName: Bool = true
    var caseTransform: BatchCaseTransform = .preserve
}

struct BatchRenamePreviewItem: Identifiable {
    var id: String { sourceURL.path(percentEncoded: false) }
    let sourceURL: URL
    let originalName: String
    let proposedName: String
    let targetURL: URL
    let hasConflict: Bool
    let errorReason: String?

    var isUnchanged: Bool {
        originalName == proposedName
    }

    var willRename: Bool {
        !isUnchanged && !hasConflict && errorReason == nil
    }
}

/// Watches user-selected media folders, caches video metadata & Finder tags, and powers fast tag/resolution/status filtering + batch renaming.
@Observable
final class MediaLibraryStore {
    static let shared = MediaLibraryStore()

    private(set) var watchedFolders: [WatchedLibraryFolder] = []
    private(set) var items: [LibraryVideoItem] = []
    private(set) var isScanning = false

    // Filter state
    var searchText: String = ""
    var selectedTag: String? // nil = All, "__UNTAGGED__" = Untagged
    var watchStatusFilter: MediaWatchStatus = .all
    var resolutionFilter: LibraryResolutionFilter = .all
    var durationFilter: LibraryDurationFilter = .all
    var sortOrder: LibrarySortOrder = .name

    static let untaggedFilterToken = "__UNTAGGED__"

    @ObservationIgnored private let foldersStorageURL: URL
    @ObservationIgnored private let probeCacheURL: URL
    @ObservationIgnored private var probeCache: [String: CachedProbeMetadata] = [:]
    @ObservationIgnored private var folderWatchers: [UUID: DispatchSourceFileSystemObject] = [:]
    @ObservationIgnored private var folderFileDescriptors: [UUID: Int32] = [:]
    @ObservationIgnored private var activeScopedFolderURLs: [UUID: URL] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var watcherDebounceTask: Task<Void, Never>?
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "com.vhs.media-library.io", qos: .utility)

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VHS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.foldersStorageURL = dir.appendingPathComponent("watched_folders.json")
        self.probeCacheURL = dir.appendingPathComponent("library_probe_cache.json")
        loadPersistedState()
        startWatchingAllFolders()
        refreshLibrary()
    }

    /// All distinct Finder tags currently present across indexed library videos.
    var availableTags: [String] {
        var seen = Set<String>()
        var result: [String] = []
        // Surface standard Finder color tags first in canonical order if present.
        for colorTag in FinderColorTag.allCases {
            if items.contains(where: { item in
                item.finderTags.contains { $0.caseInsensitiveCompare(colorTag.rawValue) == .orderedSame }
            }) {
                seen.insert(colorTag.rawValue.lowercased())
                result.append(colorTag.rawValue)
            }
        }
        for item in items {
            for tag in item.finderTags {
                let key = tag.lowercased()
                if seen.insert(key).inserted {
                    result.append(tag)
                }
            }
        }
        return result
    }

    func filteredItems(profileStore: MediaProfileStore = .shared) -> [LibraryVideoItem] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = items.filter { item in
            if !trimmedQuery.isEmpty {
                let matchesTitle = item.title.lowercased().contains(trimmedQuery)
                let matchesFile = item.fileName.lowercased().contains(trimmedQuery)
                let matchesFolder = item.folderName.lowercased().contains(trimmedQuery)
                let matchesTag = item.finderTags.contains { $0.lowercased().contains(trimmedQuery) }
                if !(matchesTitle || matchesFile || matchesFolder || matchesTag) {
                    return false
                }
            }

            if let selectedTag {
                if selectedTag == Self.untaggedFilterToken {
                    if !item.finderTags.isEmpty { return false }
                } else if !item.finderTags.contains(where: { $0.caseInsensitiveCompare(selectedTag) == .orderedSame }) {
                    return false
                }
            }

            if watchStatusFilter != .all {
                let status = profileStore.watchStatus(for: item.url)
                if status != watchStatusFilter {
                    return false
                }
            }

            if !resolutionFilter.matches(size: item.naturalSize) {
                return false
            }

            if !durationFilter.matches(duration: item.duration) {
                return false
            }

            return true
        }

        switch sortOrder {
        case .name:
            return filtered.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .dateModified:
            return filtered.sorted { $0.modifiedAt > $1.modifiedAt }
        case .duration:
            return filtered.sorted { $0.duration > $1.duration }
        case .fileSize:
            return filtered.sorted { $0.fileSize > $1.fileSize }
        }
    }

    var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            selectedTag != nil ||
            watchStatusFilter != .all ||
            resolutionFilter != .all ||
            durationFilter != .all
    }

    func resetFilters() {
        searchText = ""
        selectedTag = nil
        watchStatusFilter = .all
        resolutionFilter = .all
        durationFilter = .all
    }

    // MARK: - Watched Folder Management

    func addWatchedFolder(_ url: URL) {
        guard url.isFileURL else { return }
        let standardized = url.standardizedFileURL
        let path = standardized.path(percentEncoded: false)
        guard !watchedFolders.contains(where: { $0.path == path }) else {
            refreshLibrary()
            return
        }

        let accessed = url.startAccessingSecurityScopedResource()
        let bookmark = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let folder = WatchedLibraryFolder(
            id: UUID(),
            name: standardized.lastPathComponent.isEmpty ? path : standardized.lastPathComponent,
            path: path,
            bookmarkData: bookmark,
            addedAt: .now
        )
        if accessed {
            activeScopedFolderURLs[folder.id] = url
        }
        watchedFolders.append(folder)
        persistFolders()
        Task { @MainActor in
            DiskAccessService.shared.registerEditableFolders(for: [url])
        }
        startWatcher(for: folder, resolvedURL: url)
        refreshLibrary()
    }

    func removeWatchedFolder(id: UUID) {
        stopWatcher(for: id)
        if let scopedURL = activeScopedFolderURLs.removeValue(forKey: id) {
            scopedURL.stopAccessingSecurityScopedResource()
        }
        watchedFolders.removeAll { $0.id == id }
        persistFolders()
        refreshLibrary()
    }

    func handleDeletedFile(url: URL) {
        let key = MediaProfileStore.canonicalKey(for: url)
        items.removeAll { $0.canonicalPath == key }
        if probeCache.removeValue(forKey: key) != nil {
            persistProbeCache()
        }
    }

    func updateItemTags(for url: URL, tags: [String]) {
        let key = MediaProfileStore.canonicalKey(for: url)
        if let idx = items.firstIndex(where: { $0.canonicalPath == key }) {
            items[idx].finderTags = tags
        }
    }

    func handleRenamedFile(from oldURL: URL, to newURL: URL) {
        let oldKey = MediaProfileStore.canonicalKey(for: oldURL)
        let newKey = MediaProfileStore.canonicalKey(for: newURL)
        if let cached = probeCache.removeValue(forKey: oldKey) {
            probeCache[newKey] = cached
            persistProbeCache()
        }
        if let idx = items.firstIndex(where: { $0.canonicalPath == oldKey }) {
            let old = items[idx]
            let preservedDate = (try? newURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? old.modifiedAt
            items[idx] = LibraryVideoItem(
                url: newURL,
                canonicalPath: newKey,
                title: newURL.deletingPathExtension().lastPathComponent,
                fileName: newURL.lastPathComponent,
                folderName: newURL.deletingLastPathComponent().lastPathComponent,
                fileSize: old.fileSize,
                modifiedAt: preservedDate,
                duration: old.duration,
                naturalSize: old.naturalSize,
                finderTags: FinderTagService.readTags(for: newURL)
            )
        }
    }

    // MARK: - Live Directory Watchers & Background Scan

    private func resolveFolderURL(_ folder: WatchedLibraryFolder) -> URL {
        if let active = activeScopedFolderURLs[folder.id] {
            return active
        }
        if let data = folder.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeScopedFolderURLs[folder.id] = resolved
                }
                if isStale,
                   let idx = watchedFolders.firstIndex(where: { $0.id == folder.id }),
                   let fresh = try? resolved.bookmarkData(
                       options: .withSecurityScope,
                       includingResourceValuesForKeys: nil,
                       relativeTo: nil
                   ) {
                    watchedFolders[idx].bookmarkData = fresh
                    watchedFolders[idx].path = resolved.standardizedFileURL.path(percentEncoded: false)
                    watchedFolders[idx].name = resolved.lastPathComponent
                    persistFolders()
                }
                return resolved
            }
        }
        let fallback = URL(fileURLWithPath: folder.path)
        if fallback.startAccessingSecurityScopedResource() {
            activeScopedFolderURLs[folder.id] = fallback
        }
        return fallback
    }

    private func startWatchingAllFolders() {
        for folder in watchedFolders {
            let resolved = resolveFolderURL(folder)
            startWatcher(for: folder, resolvedURL: resolved)
        }
    }

    private func startWatcher(for folder: WatchedLibraryFolder, resolvedURL: URL) {
        stopWatcher(for: folder.id)
        let fd = open(resolvedURL.path(percentEncoded: false), O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleWatcherRefresh()
        }
        source.setCancelHandler {
            close(fd)
        }
        folderFileDescriptors[folder.id] = fd
        folderWatchers[folder.id] = source
        source.resume()
    }

    private func stopWatcher(for id: UUID) {
        if let source = folderWatchers.removeValue(forKey: id) {
            source.cancel()
        }
        folderFileDescriptors.removeValue(forKey: id)
    }

    private func scheduleWatcherRefresh() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.refreshLibrary()
        }
    }

    func refreshLibrary() {
        scanTask?.cancel()
        guard !watchedFolders.isEmpty else {
            items = []
            isScanning = false
            return
        }

        isScanning = true
        let foldersSnapshot = watchedFolders
        let resolvedRoots = foldersSnapshot.map { resolveFolderURL($0) }
        let cachedProbes = probeCache
        let validExtensions = PlayerEngine.videoExtensions

        scanTask = Task { [weak self] in
            let discovered = await Self.scanFolders(
                roots: resolvedRoots,
                validExtensions: validExtensions,
                existingCache: cachedProbes
            )
            guard !Task.isCancelled, let self else { return }
            self.items = discovered.items
            self.probeCache = discovered.updatedCache
            self.isScanning = false
            self.persistProbeCache()

            // Probe unindexed durations/resolutions asynchronously in small batches so UI updates immediately.
            let missingPaths = discovered.needsProbeURLs
            guard !missingPaths.isEmpty else { return }
            await self.probeMissingMetadata(for: missingPaths)
        }
    }

    private func probeMissingMetadata(for urls: [URL]) async {
        var didMutateCache = false
        for url in urls {
            guard !Task.isCancelled else { return }
            let key = MediaProfileStore.canonicalKey(for: url)
            let probed = await Self.probeVideoMetadata(url: url)
            guard !Task.isCancelled else { return }

            if let idx = items.firstIndex(where: { $0.canonicalPath == key }) {
                items[idx].duration = probed.duration
                items[idx].naturalSize = probed.size
                probeCache[key] = CachedProbeMetadata(
                    fileSize: items[idx].fileSize,
                    modifiedTimestamp: items[idx].modifiedAt.timeIntervalSince1970,
                    duration: probed.duration,
                    width: probed.size.width,
                    height: probed.size.height
                )
                didMutateCache = true
            }
        }
        if didMutateCache {
            persistProbeCache()
        }
    }

    nonisolated private static func scanFolders(
        roots: [URL],
        validExtensions: Set<String>,
        existingCache: [String: CachedProbeMetadata]
    ) async -> (items: [LibraryVideoItem], updatedCache: [String: CachedProbeMetadata], needsProbeURLs: [URL]) {
        let worker = Task.detached(priority: .userInitiated) { () -> (items: [LibraryVideoItem], updatedCache: [String: CachedProbeMetadata], needsProbeURLs: [URL]) in
            var seenPaths = Set<String>()
            var collected: [LibraryVideoItem] = []
            var nextCache: [String: CachedProbeMetadata] = [:]
            var needsProbe: [URL] = []

            let keys: [URLResourceKey] = [
                .isRegularFileKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .tagNamesKey
            ]

            for root in roots {
                if Task.isCancelled { break }
                guard let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else {
                    continue
                }

                while let nextObject = enumerator.nextObject() {
                    if Task.isCancelled { break }
                    guard let fileURL = nextObject as? URL else { continue }
                    let ext = fileURL.pathExtension.lowercased()
                    guard validExtensions.contains(ext) else { continue }

                    let canonical = MediaProfileStore.canonicalKey(for: fileURL)
                    guard seenPaths.insert(canonical).inserted else { continue }

                    let values = try? fileURL.resourceValues(forKeys: Set(keys))
                    guard values?.isRegularFile != false else { continue }

                    let size = Int64(values?.fileSize ?? 0)
                    let modDate = values?.contentModificationDate ?? .distantPast
                    let tags: [String]
                    if let values {
                        tags = values.tagNames ?? []
                    } else {
                        tags = FinderTagService.readTags(for: fileURL)
                    }

                    var duration: Double = 0
                    var naturalSize: CGSize = .zero

                    if let cached = existingCache[canonical],
                       cached.fileSize == size,
                       abs(cached.modifiedTimestamp - modDate.timeIntervalSince1970) < 1.0 {
                        duration = cached.duration
                        naturalSize = CGSize(width: cached.width, height: cached.height)
                        nextCache[canonical] = cached
                    } else {
                        needsProbe.append(fileURL)
                    }

                    collected.append(
                        LibraryVideoItem(
                            url: fileURL,
                            canonicalPath: canonical,
                            title: fileURL.deletingPathExtension().lastPathComponent,
                            fileName: fileURL.lastPathComponent,
                            folderName: fileURL.deletingLastPathComponent().lastPathComponent,
                            fileSize: size,
                            modifiedAt: modDate,
                            duration: duration,
                            naturalSize: naturalSize,
                            finderTags: tags
                        )
                    )
                }
            }

            collected.sort { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
            return (collected, nextCache, needsProbe)
        }

        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated private static func probeVideoMetadata(url: URL) async -> (duration: Double, size: CGSize) {
        let asset = AVURLAsset(url: url)
        var seconds: Double = 0
        var videoSize: CGSize = .zero

        if let dur = try? await asset.load(.duration), dur.isNumeric, dur.seconds > 0 {
            seconds = dur.seconds
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize) {
            if let transform = try? await track.load(.preferredTransform) {
                let transformed = natural.applying(transform)
                videoSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            } else {
                videoSize = natural
            }
        }
        return (seconds, videoSize)
    }

    // MARK: - Batch Rename Engine

    nonisolated static func buildBatchRenamePreview(
        urls: [URL],
        config: BatchRenameConfiguration
    ) -> [BatchRenamePreviewItem] {
        var usedDestinations = Set<String>()
        var previews: [BatchRenamePreviewItem] = []

        for (offset, url) in urls.enumerated() {
            let originalName = url.lastPathComponent
            let ext = url.pathExtension
            let rawStem = url.deletingPathExtension().lastPathComponent
            let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now

            let newStemResult = transformStem(
                rawStem,
                index: config.startNumber + offset,
                modifiedDate: modDate,
                config: config
            )

            switch newStemResult {
            case .failure(let error):
                previews.append(
                    BatchRenamePreviewItem(
                        sourceURL: url,
                        originalName: originalName,
                        proposedName: originalName,
                        targetURL: url,
                        hasConflict: false,
                        errorReason: error.localizedDescription
                    )
                )
            case .success(let stem):
                let sanitizedStem = sanitizeFileNameComponent(stem)
                let finalStem = sanitizedStem.isEmpty ? rawStem : sanitizedStem
                let proposedName = ext.isEmpty ? finalStem : "\(finalStem).\(ext)"
                let targetURL = url.deletingLastPathComponent().appendingPathComponent(proposedName)
                let destKey = targetURL.standardizedFileURL.path(percentEncoded: false).lowercased()
                let sourceKey = url.standardizedFileURL.path(percentEncoded: false).lowercased()

                var conflict = false
                if destKey != sourceKey {
                    if usedDestinations.contains(destKey) || FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false)) {
                        conflict = true
                    }
                }
                usedDestinations.insert(destKey)

                previews.append(
                    BatchRenamePreviewItem(
                        sourceURL: url,
                        originalName: originalName,
                        proposedName: proposedName,
                        targetURL: targetURL,
                        hasConflict: conflict,
                        errorReason: nil
                    )
                )
            }
        }
        return previews
    }

    private enum RegexTransformError: LocalizedError {
        case invalidRegex(String)

        var errorDescription: String? {
            switch self {
            case .invalidRegex(let msg):
                return "Invalid regular expression: \(msg)"
            }
        }
    }

    nonisolated private static func transformStem(
        _ rawStem: String,
        index: Int,
        modifiedDate: Date,
        config: BatchRenameConfiguration
    ) -> Result<String, Error> {
        var result: String

        switch config.preset {
        case .cleanSceneTags:
            result = cleanSceneFilename(rawStem)

        case .sequentialNumbering:
            let base = config.alsoCleanBaseName ? cleanSceneFilename(rawStem) : rawStem
            let format = "%0\(max(1, min(6, config.zeroPadDigits)))d"
            let num = String(format: format, index)
            if base.isEmpty {
                result = "\(config.prefix)\(num)\(config.suffix)"
            } else {
                result = "\(config.prefix)\(num) - \(base)\(config.suffix)"
            }
            return .success(applyCase(result, mode: config.caseTransform))

        case .datePrefix:
            let base = config.alsoCleanBaseName ? cleanSceneFilename(rawStem) : rawStem
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            let datePrefix = formatter.string(from: modifiedDate)
            // Avoid double-prefixing if it already begins with YYYY-MM-DD
            if base.range(of: #"^\d{4}-\d{2}-\d{2}\b"#, options: .regularExpression) != nil {
                result = base
            } else {
                result = "\(datePrefix) - \(base)"
            }

        case .snakeCase:
            let cleaned = cleanSceneFilename(rawStem)
            let words = cleaned
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            result = words.joined(separator: "_")

        case .customPattern:
            result = config.alsoCleanBaseName ? cleanSceneFilename(rawStem) : rawStem
            if !config.findPattern.isEmpty {
                if config.useRegex {
                    do {
                        let regex = try NSRegularExpression(pattern: config.findPattern, options: [])
                        let range = NSRange(result.startIndex..<result.endIndex, in: result)
                        result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: config.replaceWith)
                    } catch {
                        return .failure(RegexTransformError.invalidRegex(error.localizedDescription))
                    }
                } else {
                    result = result.replacingOccurrences(of: config.findPattern, with: config.replaceWith)
                }
            }
        }

        if config.preset != .sequentialNumbering {
            result = "\(config.prefix)\(result)\(config.suffix)"
        }
        result = applyCase(result, mode: config.caseTransform)
        return .success(result.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func cleanSceneFilename(_ stem: String) -> String {
        var working = stem
        // Remove bracketed / parenthesized release tags like [1080p], [SubGroup], (Official Video)
        if let bracketRegex = try? NSRegularExpression(pattern: #"\[[^\]]*\]"#, options: []) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = bracketRegex.stringByReplacingMatches(in: working, range: range, withTemplate: " ")
        }
        // Replace dots and underscores separating words with spaces
        working = working.replacingOccurrences(of: "_", with: " ")
        working = working.replacingOccurrences(of: ".", with: " ")

        // Strip common video dump / scene tokens while keeping episode numbers like S01E02
        let junkPattern = #"\b(2160p|1080p|720p|480p|4k|uhd|hdr|hdr10|dv|bluray|blu-ray|brrip|web-dl|webdl|webrip|hdtv|x264|x265|h264|h265|hevc|av1|aac|ac3|eac3|dts|10bit|8bit|proper|repack|yify|yts|rarbg)\b"#
        if let junkRegex = try? NSRegularExpression(pattern: junkPattern, options: [.caseInsensitive]) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = junkRegex.stringByReplacingMatches(in: working, range: range, withTemplate: " ")
        }
        // Remove empty parentheses left behind
        if let emptyParen = try? NSRegularExpression(pattern: #"\(\s*\)"#, options: []) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = emptyParen.stringByReplacingMatches(in: working, range: range, withTemplate: " ")
        }
        // Collapse repeated whitespace and trailing hyphens
        let collapsed = working
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_"))

        return collapsed.isEmpty ? stem : collapsed
    }

    nonisolated private static func applyCase(_ input: String, mode: BatchCaseTransform) -> String {
        switch mode {
        case .preserve:
            return input
        case .titleCase:
            return input.localizedCapitalized
        case .lowercase:
            return input.lowercased()
        case .uppercase:
            return input.uppercased()
        }
    }

    nonisolated static func sanitizeFileNameComponent(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0")
        var cleaned = name
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == "." || cleaned == ".." {
            return ""
        }
        return cleaned
    }

    // MARK: - Persistence

    private func persistFolders() {
        let snapshot = watchedFolders
        let url = foldersStorageURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func persistProbeCache() {
        let snapshot = probeCache
        let url = probeCacheURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Synchronously flushes pending folders and probe cache to disk (used on app termination).
    func persistNow() {
        let foldersSnapshot = watchedFolders
        let cacheSnapshot = probeCache
        let foldersURL = foldersStorageURL
        let cacheURL = probeCacheURL
        ioQueue.sync {
            if let data = try? JSONEncoder().encode(foldersSnapshot) {
                try? data.write(to: foldersURL, options: .atomic)
            }
            if let data = try? JSONEncoder().encode(cacheSnapshot) {
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
    }

    private func loadPersistedState() {
        if let data = try? Data(contentsOf: foldersStorageURL),
           let decoded = try? JSONDecoder().decode([WatchedLibraryFolder].self, from: data) {
            self.watchedFolders = decoded
        }
        if let cacheData = try? Data(contentsOf: probeCacheURL),
           let decodedCache = try? JSONDecoder().decode([String: CachedProbeMetadata].self, from: cacheData) {
            self.probeCache = decodedCache
        }
    }
}
