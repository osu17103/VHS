import Darwin
import Foundation
import SwiftUI

// MARK: - Standard macOS Finder Color Tags

enum FinderColorTag: String, CaseIterable, Identifiable, Sendable {
    case red = "Red"
    case orange = "Orange"
    case yellow = "Yellow"
    case green = "Green"
    case blue = "Blue"
    case purple = "Purple"
    case gray = "Gray"

    var id: String { rawValue }

    /// Keyboard shortcut digit (1…7) used inside the Quick-Tag popover and ⌃1…⌃7 shortcuts.
    nonisolated var shortcutDigit: Int {
        switch self {
        case .red: return 1
        case .orange: return 2
        case .yellow: return 3
        case .green: return 4
        case .blue: return 5
        case .purple: return 6
        case .gray: return 7
        }
    }

    /// macOS Finder `_kMDItemUserTags` label color code (`1`…`7`).
    nonisolated var finderLabelCode: Int {
        switch self {
        case .gray: return 1
        case .green: return 2
        case .purple: return 3
        case .blue: return 4
        case .yellow: return 5
        case .red: return 6
        case .orange: return 7
        }
    }

    nonisolated var color: Color {
        switch self {
        case .red:
            return Color(red: 1.0, green: 0.27, blue: 0.23)
        case .orange:
            return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .yellow:
            return Color(red: 1.0, green: 0.84, blue: 0.04)
        case .green:
            return Color(red: 0.19, green: 0.82, blue: 0.35)
        case .blue:
            return Color(red: 0.04, green: 0.52, blue: 1.0)
        case .purple:
            return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .gray:
            return Color(red: 0.56, green: 0.56, blue: 0.58)
        }
    }

    nonisolated static func matching(_ tagName: String) -> FinderColorTag? {
        let lower = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCases.first { $0.rawValue.lowercased() == lower }
    }

    nonisolated static func forDigit(_ digit: Int) -> FinderColorTag? {
        allCases.first { $0.shortcutDigit == digit }
    }
}

enum FinderTagError: LocalizedError {
    case notLocalFile
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .notLocalFile:
            return "Finder tags can only be read or written on local files."
        case .writeFailed(let reason):
            return "Couldn’t update Finder tags: \(reason)"
        }
    }
}

/// Reads and writes native macOS Finder tags directly via `NSURL.tagNamesKey` and `com.apple.metadata:_kMDItemUserTags` xattr.
enum FinderTagService {
    nonisolated private static let userTagsXattrName = "com.apple.metadata:_kMDItemUserTags"

    nonisolated static func color(for tagName: String) -> Color {
        if let standard = FinderColorTag.matching(tagName) {
            return standard.color
        }
        return .accentColor
    }

    nonisolated static func readTags(for url: URL) -> [String] {
        guard url.isFileURL else { return [] }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var mutableURL = url
        mutableURL.removeAllCachedResourceValues()

        if let values = try? (mutableURL as NSURL).resourceValues(forKeys: [.tagNamesKey]),
           let names = values[.tagNamesKey] as? [String] {
            return normalizeTags(names)
        }

        if let xattrTags = readTagsFromXattr(path: url.path(percentEncoded: false)) {
            return normalizeTags(xattrTags)
        }

        return []
    }

    nonisolated static func writeTags(_ rawTags: [String], to url: URL) throws {
        guard url.isFileURL else {
            throw FinderTagError.notLocalFile
        }
        let cleaned = normalizeTags(rawTags)

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var nsURLError: Error?
        let path = url.path(percentEncoded: false)
        // Preserve any existing custom tag color suffixes ("\n<code>") from the xattr before writing.
        let existingRawEntries = readTagsFromXattr(path: path) ?? []
        var existingRawByLowerName: [String: String] = [:]
        for rawEntry in existingRawEntries {
            let base = rawEntry.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? rawEntry
            let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                existingRawByLowerName[trimmed.lowercased()] = rawEntry
            }
        }

        do {
            try (url as NSURL).setResourceValue(cleaned, forKey: .tagNamesKey)
        } catch {
            nsURLError = error
        }

        // Synchronize the extended attribute directly so Finder & Spotlight always reflect color codes,
        // while preserving custom tag color suffixes.
        let xattrSucceeded = writeTagsToXattr(
            cleaned,
            path: path,
            preservedRawByLowerName: existingRawByLowerName
        )
        if let nsURLError, !xattrSucceeded {
            throw FinderTagError.writeFailed(nsURLError.localizedDescription)
        }
    }

    @discardableResult
    nonisolated static func toggleTag(_ tagName: String, on url: URL) throws -> (tags: [String], added: Bool) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (readTags(for: url), false)
        }
        let canonical = FinderColorTag.matching(trimmed)?.rawValue ?? trimmed
        var current = readTags(for: url)
        if let existingIndex = current.firstIndex(where: { $0.caseInsensitiveCompare(canonical) == .orderedSame }) {
            current.remove(at: existingIndex)
            try writeTags(current, to: url)
            return (current, false)
        } else {
            current.append(canonical)
            try writeTags(current, to: url)
            return (current, true)
        }
    }

    @discardableResult
    nonisolated static func addTag(_ tagName: String, to url: URL) throws -> [String] {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return readTags(for: url) }
        let canonical = FinderColorTag.matching(trimmed)?.rawValue ?? trimmed
        var current = readTags(for: url)
        if !current.contains(where: { $0.caseInsensitiveCompare(canonical) == .orderedSame }) {
            current.append(canonical)
            try writeTags(current, to: url)
        }
        return current
    }

    @discardableResult
    nonisolated static func removeTag(_ tagName: String, from url: URL) throws -> [String] {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return readTags(for: url) }
        var current = readTags(for: url)
        let originalCount = current.count
        current.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        if current.count != originalCount {
            try writeTags(current, to: url)
        }
        return current
    }

    nonisolated private static func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in tags {
            // Strip optional Finder "\n<colorIndex>" suffix if coming from raw xattr strings.
            let base = raw.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? raw
            let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let canonical = FinderColorTag.matching(trimmed)?.rawValue ?? trimmed
            let key = canonical.lowercased()
            if seen.insert(key).inserted {
                result.append(canonical)
            }
        }
        return result
    }

    nonisolated private static func readTagsFromXattr(path: String) -> [String]? {
        let length = getxattr(path, userTagsXattrName, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var buffer = Data(count: length)
        let readCount = buffer.withUnsafeMutableBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return getxattr(path, userTagsXattrName, base, length, 0, 0)
        }
        guard readCount > 0 else { return nil }
        return try? PropertyListSerialization.propertyList(
            from: buffer.prefix(readCount),
            options: [],
            format: nil
        ) as? [String]
    }

    @discardableResult
    nonisolated private static func writeTagsToXattr(
        _ tags: [String],
        path: String,
        preservedRawByLowerName: [String: String] = [:]
    ) -> Bool {
        if tags.isEmpty {
            let status = removexattr(path, userTagsXattrName, 0)
            return status == 0 || errno == ENOATTR
        }
        let encodedEntries: [String] = tags.map { tag in
            if let standard = FinderColorTag.matching(tag) {
                return "\(standard.rawValue)\n\(standard.finderLabelCode)"
            }
            if let preserved = preservedRawByLowerName[tag.lowercased()] {
                return preserved
            }
            return tag
        }
        guard let plistData = try? PropertyListSerialization.data(
            fromPropertyList: encodedEntries,
            format: .binary,
            options: 0
        ) else {
            return false
        }
        let status = plistData.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return setxattr(path, userTagsXattrName, base, plistData.count, 0, 0)
        }
        return status == 0
    }
}
