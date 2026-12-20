import AppKit
import Darwin
import Foundation
import Observation

/// Manages macOS Full Disk Access, standard folder access checks/requests, and persistent
/// security-scoped folder edit permissions so VHS can view, add, rename, and organize media
/// files across all locations on the Mac.
@MainActor
@Observable
final class DiskAccessService {
    struct FolderAccessStatus: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let icon: String
        let url: URL
        let isGranted: Bool
    }

    struct EditableFolderGrant: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        var name: String
        var path: String
        var bookmarkData: Data?
        var addedAt: Date

        var isWritableNow: Bool {
            FileManager.default.isWritableFile(atPath: path)
        }
    }

    static let shared = DiskAccessService()

    private(set) var hasFullDiskAccess: Bool = false
    private(set) var folderStatuses: [FolderAccessStatus] = []
    private(set) var editableFolders: [EditableFolderGrant] = []
    private(set) var isRequestingFolders: Bool = false
    private(set) var statusNote: String?
    /// Incremented whenever folder permissions change so SwiftUI views re-evaluate `isWritableNow`.
    private(set) var permissionsRevision: Int = 0

    @ObservationIgnored private let editableFoldersStorageURL: URL
    @ObservationIgnored private var activeScopedFolderURLs: [UUID: URL] = [:]
    @ObservationIgnored private var activeObserverTask: Task<Void, Never>?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VHS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.editableFoldersStorageURL = dir.appendingPathComponent("editable_folders.json")

        loadEditableFolders()
        activateAllEditableFolderGrants()
        refreshFullDiskAccessStatus()
        startObservingAppActivation()
    }

    deinit {
        activeObserverTask?.cancel()
    }

    /// Re-checks whether macOS Full Disk Access is currently granted without triggering any prompt.
    func refreshFullDiskAccessStatus() {
        let granted = Self.checkFullDiskAccessSilently()
        hasFullDiskAccess = granted
        if granted {
            folderStatuses = Self.standardFolders().map { entry in
                FolderAccessStatus(
                    id: entry.id,
                    name: entry.name,
                    icon: entry.icon,
                    url: entry.url,
                    isGranted: true
                )
            }
            statusNote = nil
        }
        permissionsRevision += 1
    }

    /// Opens System Settings directly to Privacy & Security → Full Disk Access.
    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        statusNote = "Toggle VHS ON in Full Disk Access. If VHS isn’t listed yet, click + or drag VHS.app into the list."
    }

    /// Opens System Settings directly to Privacy & Security → Files & Folders.
    func openFilesAndFoldersSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Reveals the running VHS.app bundle in Finder so the user can easily add or drag it into Full Disk Access.
    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Proactively requests access to Desktop, Documents, Downloads, Movies, and External Drives,
    /// triggering macOS's native Allow prompts where needed.
    func requestStandardFolderAccess() async {
        guard !isRequestingFolders else { return }
        isRequestingFolders = true
        statusNote = nil
        defer { isRequestingFolders = false }

        let folders = Self.standardFolders()
        let results = await Task.detached(priority: .userInitiated) {
            folders.map { entry -> FolderAccessStatus in
                let readable: Bool
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: entry.url.path(percentEncoded: false))
                    readable = true
                } catch {
                    readable = false
                }
                return FolderAccessStatus(
                    id: entry.id,
                    name: entry.name,
                    icon: entry.icon,
                    url: entry.url,
                    isGranted: readable
                )
            }
        }.value

        // Skip non-writable system roots like /Volumes so they don't show a permanently unfixable warning badge.
        let grantedWritableURLs = results
            .filter { $0.isGranted && $0.id != "volumes" && FileManager.default.isWritableFile(atPath: $0.url.path(percentEncoded: false)) }
            .map(\.url)
        if !grantedWritableURLs.isEmpty {
            registerEditableFolders(for: grantedWritableURLs)
        }

        refreshFullDiskAccessStatus()
        if !hasFullDiskAccess {
            folderStatuses = results
            let grantedCount = results.filter(\.isGranted).count
            if grantedCount == results.count {
                statusNote = "Standard folders are accessible. Enable Full Disk Access for unrestricted access to all Mac locations."
            } else {
                statusNote = "\(grantedCount) of \(results.count) standard locations granted. Enable Full Disk Access for all locations."
            }
        }
    }

    // MARK: - Folder Edit & Rename Permissions

    /// Normalizes a folder path by stripping trailing slashes (except root `"/"`).
    nonisolated static func normalizeFolderPath(_ rawPath: String) -> String {
        var normalized = rawPath
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Registers and activates edit/rename permissions for the folders containing `urls` (or the directories themselves).
    @discardableResult
    func registerEditableFolders(for urls: [URL]) -> Int {
        guard !urls.isEmpty else { return 0 }
        let fm = FileManager.default
        var addedCount = 0
        var didMutate = false

        for rawURL in urls where rawURL.isFileURL {
            let standardized = rawURL.standardizedFileURL
            let rawPath = standardized.path(percentEncoded: false)
            var isDir: ObjCBool = false
            let folderURL: URL
            if fm.fileExists(atPath: rawPath, isDirectory: &isDir), isDir.boolValue {
                folderURL = standardized
            } else {
                folderURL = standardized.deletingLastPathComponent().standardizedFileURL
            }

            let folderPath = Self.normalizeFolderPath(folderURL.path(percentEncoded: false))
            guard !folderPath.isEmpty, folderPath != "/", folderPath != "/Volumes" else { continue }

            let bookmark = try? folderURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )

            if let existingIndex = editableFolders.firstIndex(where: { $0.path == folderPath }) {
                if let bookmark, editableFolders[existingIndex].bookmarkData != bookmark {
                    editableFolders[existingIndex].bookmarkData = bookmark
                    didMutate = true
                }
                let existingID = editableFolders[existingIndex].id
                // Only start a new security-scoped access if we aren't already holding one for this grant.
                if activeScopedFolderURLs[existingID] == nil {
                    if folderURL.startAccessingSecurityScopedResource() {
                        activeScopedFolderURLs[existingID] = folderURL
                    }
                }
                continue
            }

            let grant = EditableFolderGrant(
                id: UUID(),
                name: folderURL.lastPathComponent.isEmpty ? folderPath : folderURL.lastPathComponent,
                path: folderPath,
                bookmarkData: bookmark,
                addedAt: .now
            )
            if folderURL.startAccessingSecurityScopedResource() {
                activeScopedFolderURLs[grant.id] = folderURL
            }
            editableFolders.append(grant)
            addedCount += 1
            didMutate = true
        }

        if didMutate {
            editableFolders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            persistEditableFolders()
        }
        permissionsRevision += 1
        return addedCount
    }

    /// Opens an `NSOpenPanel` so the user can explicitly grant VHS full read/write/rename permission to one or more folders.
    @discardableResult
    func grantFolderEditAccessViaPanel(
        startingAt directory: URL? = nil,
        promptMessage: String? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if let directory {
            panel.directoryURL = directory
        }
        panel.prompt = "Grant Edit Access"
        panel.message = promptMessage ?? "Select folder(s) to grant VHS full edit & file rename permissions"

        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            return nil
        }
        registerEditableFolders(for: panel.urls)
        return panel.urls.first
    }

    /// Registers all folders currently referenced by File Hub entries and Watched Library folders.
    @discardableResult
    func syncFoldersFromHubAndLibrary(
        hubEntries: [HubVideoEntry],
        libraryFolders: [WatchedLibraryFolder]
    ) -> Int {
        var urls: [URL] = hubEntries.compactMap { $0.resolvedURL() }
        urls.append(contentsOf: libraryFolders.map { URL(fileURLWithPath: $0.path, isDirectory: true) })
        return registerEditableFolders(for: urls)
    }

    func removeEditableFolder(id: UUID) {
        if let active = activeScopedFolderURLs.removeValue(forKey: id) {
            active.stopAccessingSecurityScopedResource()
        }
        editableFolders.removeAll { $0.id == id }
        persistEditableFolders()
        permissionsRevision += 1
    }

    /// Ensures any saved security-scoped bookmark covering `fileURL`'s parent folder is active before renaming or writing.
    func activateGrantedAccessForParent(of fileURL: URL) {
        guard fileURL.isFileURL else { return }
        let parentPath = Self.normalizeFolderPath(
            fileURL.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
        )
        for index in editableFolders.indices {
            let folderPath = Self.normalizeFolderPath(editableFolders[index].path)
            if parentPath == folderPath || parentPath.hasPrefix(folderPath + "/") {
                activateGrant(at: index)
            }
        }
    }

    /// Detects whether a file operation error is due to macOS folder/file permission restrictions.
    nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileWriteNoPermissionError ||
                nsError.code == NSFileReadNoPermissionError {
                return true
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            if nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
                return true
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }

    // MARK: - Private helpers

    private func loadEditableFolders() {
        guard let data = try? Data(contentsOf: editableFoldersStorageURL) else { return }
        guard let decoded = try? JSONDecoder().decode([EditableFolderGrant].self, from: data) else {
            // Quarantine corrupt file instead of silently overwriting it on next save
            let backupURL = editableFoldersStorageURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: editableFoldersStorageURL, to: backupURL)
            return
        }

        // Normalize paths and deduplicate any historical trailing-slash or /Volumes entries
        var seen = Set<String>()
        var normalized: [EditableFolderGrant] = []
        var didClean = false
        for var grant in decoded {
            let cleanPath = Self.normalizeFolderPath(grant.path)
            if cleanPath == "/" || cleanPath == "/Volumes" {
                didClean = true
                continue
            }
            if grant.path != cleanPath {
                grant.path = cleanPath
                didClean = true
            }
            if seen.insert(cleanPath).inserted {
                normalized.append(grant)
            } else {
                didClean = true
            }
        }
        editableFolders = normalized
        if didClean {
            persistEditableFolders()
        }
    }

    private func persistEditableFolders() {
        guard let data = try? JSONEncoder().encode(editableFolders) else { return }
        try? data.write(to: editableFoldersStorageURL, options: .atomic)
    }

    private func activateAllEditableFolderGrants() {
        for index in editableFolders.indices {
            activateGrant(at: index)
        }
    }

    private func activateGrant(at index: Int) {
        guard editableFolders.indices.contains(index) else { return }
        let grant = editableFolders[index]
        if activeScopedFolderURLs[grant.id] != nil {
            return
        }

        if let data = grant.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeScopedFolderURLs[grant.id] = resolved
                }
                let resolvedPath = Self.normalizeFolderPath(resolved.standardizedFileURL.path(percentEncoded: false))
                let resolvedName = resolved.lastPathComponent.isEmpty ? resolvedPath : resolved.lastPathComponent
                var needsPersist = false
                if editableFolders[index].path != resolvedPath {
                    editableFolders[index].path = resolvedPath
                    editableFolders[index].name = resolvedName
                    needsPersist = true
                }
                if isStale,
                   let refreshed = try? resolved.bookmarkData(
                       options: .withSecurityScope,
                       includingResourceValuesForKeys: nil,
                       relativeTo: nil
                   ) {
                    editableFolders[index].bookmarkData = refreshed
                    needsPersist = true
                }
                if needsPersist {
                    persistEditableFolders()
                }
                return
            }
        }

        let fallbackURL = URL(fileURLWithPath: grant.path, isDirectory: true)
        if fallbackURL.startAccessingSecurityScopedResource() {
            activeScopedFolderURLs[grant.id] = fallbackURL
        }
    }

    private func startObservingAppActivation() {
        activeObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                guard let self else { return }
                self.refreshFullDiskAccessStatus()
            }
        }
    }

    /// Checks TCC-protected files that do not trigger a popup prompt.
    /// Opening any of these read-only succeeds only when Full Disk Access is granted.
    private nonisolated static func checkFullDiskAccessSilently() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let probePaths = [
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Preferences/com.apple.TimeMachine.plist",
            home + "/Library/Safari/Bookmarks.plist"
        ]

        for path in probePaths {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
        }
        return false
    }

    private struct FolderSpec: Sendable {
        let id: String
        let name: String
        let icon: String
        let url: URL
    }

    private nonisolated static func standardFolders() -> [FolderSpec] {
        let fm = FileManager.default
        var specs: [FolderSpec] = []
        if let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
            specs.append(FolderSpec(id: "desktop", name: "Desktop", icon: "menubar.dock.rectangle", url: desktop))
        }
        if let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            specs.append(FolderSpec(id: "documents", name: "Documents", icon: "doc.fill", url: documents))
        }
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            specs.append(FolderSpec(id: "downloads", name: "Downloads", icon: "arrow.down.circle.fill", url: downloads))
        }
        if let movies = fm.urls(for: .moviesDirectory, in: .userDomainMask).first {
            specs.append(FolderSpec(id: "movies", name: "Movies", icon: "film.fill", url: movies))
        }
        specs.append(FolderSpec(id: "volumes", name: "External Drives", icon: "externaldrive.fill", url: URL(fileURLWithPath: "/Volumes", isDirectory: true)))
        return specs
    }
}
