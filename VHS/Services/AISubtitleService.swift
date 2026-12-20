import AVFoundation
import CryptoKit
import Foundation
import FoundationModels
import Observation
import os
import Speech
import VLCKitSPM

// MARK: - Errors

enum AISubtitleError: LocalizedError {
    case localFilesOnly
    case noAudioTrack
    case speechNotAuthorized
    case recognizerUnavailable
    case noSpeechDetected
    case extractionTimedOut

    var errorDescription: String? {
        switch self {
        case .localFilesOnly:
            return "AI subtitle generation is available for local video and audio files."
        case .noAudioTrack:
            return "This media file does not contain an audio track to transcribe."
        case .speechNotAuthorized:
            return "Speech recognition permission was denied. Enable Speech Recognition for VHS in System Settings > Privacy & Security."
        case .recognizerUnavailable:
            return "On-device speech recognition is not available for the selected language."
        case .noSpeechDetected:
            return "No spoken dialogue was detected in this video."
        case .extractionTimedOut:
            return "Audio extraction timed out before finishing."
        }
    }
}

// MARK: - Persistent Saved AI Subtitles Library

struct SavedAISubtitleRecord: Codable, Identifiable, Hashable {
    var id: String { storageKey }
    let storageKey: String
    let originalPath: String
    let fileName: String
    let fileSize: Int64
    let srtFileName: String
    let cueCount: Int
    let createdAt: Date
}

struct LoadedAISubtitle {
    let cues: [SubtitleCue]
    let displayName: String
    let fileURL: URL
}

/// Persists AI-generated `.srt` subtitles inside `Application Support/VHS/AISubtitles`
/// so subtitles automatically load the next time the user opens the same video, even under App Sandbox.
@Observable
final class AISubtitleStore {
    static let shared = AISubtitleStore()

    private(set) var records: [SavedAISubtitleRecord] = []

    @ObservationIgnored private let fileManager = FileManager.default
    @ObservationIgnored private let directoryURL: URL
    @ObservationIgnored private let manifestURL: URL

    var savedCount: Int {
        records.count
    }

    var storageFolderURL: URL {
        directoryURL
    }

    var totalStorageDescription: String {
        var totalBytes: Int64 = 0
        for record in records {
            let fileURL = directoryURL.appendingPathComponent(record.srtFileName)
            if let size = (try? fileManager.attributesOfItem(atPath: fileURL.path(percentEncoded: false)))?[.size] as? Int64 {
                totalBytes += size
            }
        }
        return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("VHS", isDirectory: true)
            .appendingPathComponent("AISubtitles", isDirectory: true)
        self.directoryURL = dir
        self.manifestURL = dir.appendingPathComponent("manifest.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        loadManifest()
    }

    func hasSavedSubtitles(for videoURL: URL) -> Bool {
        findRecord(for: videoURL) != nil
    }

    func loadSavedSubtitles(for videoURL: URL) -> LoadedAISubtitle? {
        guard videoURL.isFileURL, let record = findRecord(for: videoURL) else { return nil }
        let srtURL = directoryURL.appendingPathComponent(record.srtFileName)
        guard let cues = try? SubtitleParser.load(from: srtURL), !cues.isEmpty else {
            return nil
        }
        return LoadedAISubtitle(
            cues: cues,
            displayName: "AI Subtitles (\(cues.count) cues)",
            fileURL: srtURL
        )
    }

    @discardableResult
    func saveSubtitles(
        cues: [SubtitleCue],
        for videoURL: URL,
        alsoWriteSidecar: Bool
    ) throws -> URL {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let srtText = SubtitleParser.serializeSRT(cues: cues)
        let standardizedPath = videoURL.standardizedFileURL.path(percentEncoded: false)
        let key = Self.sha256Hex(standardizedPath)
        let srtFileName = "\(key).srt"
        let destinationURL = directoryURL.appendingPathComponent(srtFileName)
        try srtText.write(to: destinationURL, atomically: true, encoding: .utf8)

        if alsoWriteSidecar {
            writeOpportunisticSidecar(srtText: srtText, alongside: videoURL)
        }

        let size = Self.fileSize(for: videoURL)
        let record = SavedAISubtitleRecord(
            storageKey: key,
            originalPath: standardizedPath,
            fileName: videoURL.lastPathComponent,
            fileSize: size,
            srtFileName: srtFileName,
            cueCount: cues.count,
            createdAt: .now
        )

        records.removeAll { $0.storageKey == key }
        records.insert(record, at: 0)
        persistManifest()
        return destinationURL
    }

    func removeSavedSubtitles(for videoURL: URL) {
        guard videoURL.isFileURL else { return }
        let exactKey = Self.sha256Hex(videoURL.standardizedFileURL.path(percentEncoded: false))
        guard let record = records.first(where: { $0.storageKey == exactKey }) else { return }
        let srtURL = directoryURL.appendingPathComponent(record.srtFileName)
        try? fileManager.removeItem(at: srtURL)
        records.removeAll { $0.storageKey == exactKey }
        persistManifest()
    }

    func migrateFile(from oldURL: URL, to newURL: URL) {
        guard oldURL.isFileURL, newURL.isFileURL else { return }
        let oldKey = Self.sha256Hex(oldURL.standardizedFileURL.path(percentEncoded: false))
        guard let existing = records.first(where: { $0.storageKey == oldKey }) else { return }
        let newPath = newURL.standardizedFileURL.path(percentEncoded: false)
        let newKey = Self.sha256Hex(newPath)
        guard existing.storageKey != newKey else { return }

        let oldSRT = directoryURL.appendingPathComponent(existing.srtFileName)
        let newSRTName = "\(newKey).srt"
        let newSRT = directoryURL.appendingPathComponent(newSRTName)
        if fileManager.fileExists(atPath: oldSRT.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: newSRT)
            try? fileManager.moveItem(at: oldSRT, to: newSRT)
        }

        let newSize = Self.fileSize(for: newURL)
        let updated = SavedAISubtitleRecord(
            storageKey: newKey,
            originalPath: newPath,
            fileName: newURL.lastPathComponent,
            fileSize: newSize > 0 ? newSize : existing.fileSize,
            srtFileName: newSRTName,
            cueCount: existing.cueCount,
            createdAt: existing.createdAt
        )
        records.removeAll { $0.storageKey == existing.storageKey || $0.storageKey == newKey }
        records.insert(updated, at: 0)
        persistManifest()
    }

    func clearAll() {
        for record in records {
            let srtURL = directoryURL.appendingPathComponent(record.srtFileName)
            try? fileManager.removeItem(at: srtURL)
        }
        records = []
        persistManifest()
    }

    // MARK: - Private helpers

    private func findRecord(for videoURL: URL) -> SavedAISubtitleRecord? {
        guard videoURL.isFileURL else { return nil }
        let standardizedPath = videoURL.standardizedFileURL.path(percentEncoded: false)
        let key = Self.sha256Hex(standardizedPath)

        if let exact = records.first(where: { $0.storageKey == key }) {
            let fileURL = directoryURL.appendingPathComponent(exact.srtFileName)
            if fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) {
                return exact
            }
        }

        // Secondary match if the same video file was moved to another folder.
        let name = videoURL.lastPathComponent
        let size = Self.fileSize(for: videoURL)
        if size > 0,
           let movedMatch = records.first(where: { $0.fileName == name && $0.fileSize == size }) {
            let fileURL = directoryURL.appendingPathComponent(movedMatch.srtFileName)
            if fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) {
                return movedMatch
            }
        }

        return nil
    }

    private func writeOpportunisticSidecar(srtText: String, alongside videoURL: URL) {
        let accessed = videoURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                videoURL.stopAccessingSecurityScopedResource()
            }
        }
        let sidecarURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        // Do not clobber a pre-existing user-supplied sidecar .srt file.
        guard !fileManager.fileExists(atPath: sidecarURL.path(percentEncoded: false)) else { return }
        try? srtText.write(to: sidecarURL, atomically: true, encoding: .utf8)
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL) else {
            records = []
            return
        }
        guard let decoded = try? JSONDecoder().decode([SavedAISubtitleRecord].self, from: data) else {
            let stamp = Int(Date.now.timeIntervalSince1970)
            let backupURL = directoryURL.appendingPathComponent("manifest.corrupt-\(stamp).json")
            try? fileManager.moveItem(at: manifestURL, to: backupURL)
            records = []
            return
        }
        records = decoded.filter { record in
            let srtURL = directoryURL.appendingPathComponent(record.srtFileName)
            return fileManager.fileExists(atPath: srtURL.path(percentEncoded: false))
        }
    }

    private func persistManifest() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    private static func fileSize(for url: URL) -> Int64 {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let bytes = values.fileSize {
            return Int64(bytes)
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.size] as? Int64 {
            return size
        }
        return 0
    }

    private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Structured FoundationModels Polishing Schema

@Generable(description: "Polished subtitle cues matching the exact count and order of input cues")
struct PolishedSubtitleBatch {
    @Guide(description: "Cleaned subtitle lines with proper capitalization and punctuation, in the exact same order and count as the numbered input cues")
    var polishedCues: [String]
}

// MARK: - AI Subtitle Generation Service

enum AISubtitleService {
    struct TimedWord: Sendable {
        let text: String
        let start: Double
        let end: Double
    }

    static var isAppleIntelligenceAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    static var appleIntelligenceStatusDescription: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Ready (On-Device Apple Intelligence)"
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled:
                return "Turned off in System Settings"
            case .deviceNotEligible:
                return "Not supported on this Mac"
            case .modelNotReady:
                return "Downloading on-device model…"
            @unknown default:
                return "Unavailable"
            }
        }
    }

    /// Transcribes spoken audio from `videoURL` into timestamped `SubtitleCue` items,
    /// optionally refines punctuation/formatting with `FoundationModels`, and streams live progress.
    static func generateSubtitles(
        for videoURL: URL,
        locale: Locale,
        knownDuration: Double,
        enhanceWithLLM: Bool,
        onProgress: @escaping (Double, String, [SubtitleCue]) -> Void
    ) async throws -> [SubtitleCue] {
        guard videoURL.isFileURL else {
            throw AISubtitleError.localFilesOnly
        }

        let accessed = videoURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                videoURL.stopAccessingSecurityScopedResource()
            }
        }

        onProgress(0.02, "Preparing audio track…", [])

        // Resolve an AVAsset with a playable audio track, extracting via libVLC for MKV/AVI/WebM containers if needed.
        var tempAudioURL: URL?
        defer {
            if let tempAudioURL {
                try? FileManager.default.removeItem(at: tempAudioURL)
            }
        }

        let audioAsset: AVURLAsset
        let audioTrack: AVAssetTrack
        let directAsset = AVURLAsset(url: videoURL)
        if let candidateTrack = (try? await directAsset.loadTracks(withMediaType: .audio))?.first,
           (try? await candidateTrack.load(.isPlayable)) == true {
            audioAsset = directAsset
            audioTrack = candidateTrack
        } else {
            onProgress(0.05, "Extracting audio stream for AI transcription…", [])
            let extractedWAV = try await extractAudioViaVLC(from: videoURL)
            tempAudioURL = extractedWAV
            let wavAsset = AVURLAsset(url: extractedWAV)
            guard let wavTrack = (try? await wavAsset.loadTracks(withMediaType: .audio))?.first else {
                throw AISubtitleError.noAudioTrack
            }
            audioAsset = wavAsset
            audioTrack = wavTrack
        }

        try Task.checkCancellation()

        let assetDurationSeconds: Double
        if let loadedDuration = try? await audioAsset.load(.duration),
           loadedDuration.isNumeric, loadedDuration.seconds > 0 {
            assetDurationSeconds = loadedDuration.seconds
        } else {
            assetDurationSeconds = max(knownDuration, 1)
        }

        // Primary pipeline: macOS 26 SpeechAnalyzer + SpeechTranscriber (fast on-device Neural Engine transcription)
        var rawCues: [SubtitleCue]
        let effectiveLocale: Locale
        if let supportedLocale = await resolveTranscriberLocale(preferred: locale) {
            effectiveLocale = supportedLocale
            rawCues = try await transcribeWithSpeechAnalyzer(
                asset: audioAsset,
                track: audioTrack,
                locale: supportedLocale,
                totalDuration: assetDurationSeconds,
                onProgress: onProgress
            )
        } else {
            // Fallback pipeline: SFSpeechRecognizer on audio URL
            effectiveLocale = locale
            let sourceAudioURL = tempAudioURL ?? videoURL
            rawCues = try await transcribeWithLegacyRecognizer(
                audioURL: sourceAudioURL,
                locale: locale,
                totalDuration: assetDurationSeconds,
                onProgress: onProgress
            )
        }

        try Task.checkCancellation()

        guard !rawCues.isEmpty else {
            throw AISubtitleError.noSpeechDetected
        }

        // Optional Apple Intelligence pass using FoundationModels to refine punctuation & casing
        if enhanceWithLLM,
           SystemLanguageModel.default.isAvailable,
           SystemLanguageModel.default.supportsLocale(effectiveLocale) {
            onProgress(0.92, "Refining subtitles with Apple Intelligence…", rawCues)
            rawCues = await polishCuesWithFoundationModel(rawCues, onProgress: onProgress)
            try Task.checkCancellation()
        }

        onProgress(1.0, "AI subtitles ready", rawCues)
        return rawCues
    }

    // MARK: - SpeechAnalyzer + SpeechTranscriber Pipeline

    private static func resolveTranscriberLocale(preferred: Locale) async -> Locale? {
        if let exact = await SpeechTranscriber.supportedLocale(equivalentTo: preferred) {
            return exact
        }
        // If SpeechTranscriber doesn't support the requested locale, let legacy SFSpeechRecognizer handle it
        // rather than silently hijacking a non-English request into English.
        if let legacy = SFSpeechRecognizer(locale: preferred), legacy.isAvailable {
            return nil
        }
        if let current = await SpeechTranscriber.supportedLocale(equivalentTo: .current) {
            return current
        }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
    }

    private static func transcribeWithSpeechAnalyzer(
        asset: AVAsset,
        track: AVAssetTrack,
        locale: Locale,
        totalDuration: Double,
        onProgress: @escaping (Double, String, [SubtitleCue]) -> Void
    ) async throws -> [SubtitleCue] {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        if let installationRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onProgress(0.08, "Downloading on-device speech model…", [])
            try await installationRequest.downloadAndInstall()
        }

        try Task.checkCancellation()
        onProgress(0.12, "Transcribing speech with AI…", [])

        let provider = try await AssetInputSequenceProvider.provider(
            from: asset,
            track: track,
            compatibleWith: [transcriber]
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        var collectedWords: [TimedWord] = []

        let collectorTask = Task { @MainActor in
            var lastEmit = ContinuousClock.now - .milliseconds(350)
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let newWords = extractTimedWords(from: result.text, fallbackRange: result.range)
                if !newWords.isEmpty {
                    collectedWords.append(contentsOf: newWords)
                    let now = ContinuousClock.now
                    if now - lastEmit >= .milliseconds(300) {
                        lastEmit = now
                        let liveCues = buildSubtitleCues(from: collectedWords)
                        let endSeconds = result.range.end.seconds.isFinite ? result.range.end.seconds : 0
                        let fraction = min(max(endSeconds / max(totalDuration, 1), 0), 1)
                        let mappedProgress = 0.12 + fraction * 0.78
                        let percent = Int((fraction * 100).rounded())
                        onProgress(mappedProgress, "Transcribing speech… \(percent)%", liveCues)
                    }
                }
            }
        }

        do {
            let lastSampleTime = try await analyzer.analyzeSequence(provider.analyzerInputs)
            if let lastSampleTime {
                try await analyzer.finalizeAndFinish(through: lastSampleTime)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            try await collectorTask.value
        } catch {
            collectorTask.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }

        return buildSubtitleCues(from: collectedWords)
    }

    private static func extractTimedWords(
        from attributed: AttributedString,
        fallbackRange: CMTimeRange
    ) -> [TimedWord] {
        var words: [TimedWord] = []
        let fallbackStart = fallbackRange.start.seconds.isFinite ? max(0, fallbackRange.start.seconds) : 0
        let fallbackEnd = fallbackRange.end.seconds.isFinite ? max(fallbackStart + 0.3, fallbackRange.end.seconds) : (fallbackStart + 1.5)

        for run in attributed.runs {
            let rawPiece = String(attributed[run.range].characters)
            let trimmed = rawPiece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let timeRange = run.audioTimeRange,
               timeRange.start.seconds.isFinite,
               timeRange.duration.seconds.isFinite {
                let start = max(0, timeRange.start.seconds)
                let end = max(start + 0.08, timeRange.end.seconds)
                words.append(TimedWord(text: trimmed, start: start, end: end))
            } else if let last = words.popLast() {
                // Attach standalone punctuation runs without their own audioTimeRange to the preceding word.
                let separator = trimmed.first.map { ".,!?;:)]}\"'".contains($0) } == true ? "" : " "
                words.append(TimedWord(text: last.text + separator + trimmed, start: last.start, end: last.end))
            } else {
                words.append(TimedWord(text: trimmed, start: fallbackStart, end: fallbackEnd))
            }
        }

        if words.isEmpty {
            let plain = String(attributed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty {
                words.append(TimedWord(text: plain, start: fallbackStart, end: fallbackEnd))
            }
        }

        return words
    }

    // MARK: - Legacy SFSpeechRecognizer Fallback

    nonisolated private final class LegacyRecognitionController: @unchecked Sendable {
        struct State {
            var finished = false
            var task: SFSpeechRecognitionTask?
            var continuation: CheckedContinuation<[TimedWord], Error>?
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func attach(task: SFSpeechRecognitionTask, continuation: CheckedContinuation<[TimedWord], Error>) {
            let shouldCancelImmediately: Bool = lock.withLock { state in
                state.task = task
                state.continuation = continuation
                return state.finished
            }
            if shouldCancelImmediately {
                task.cancel()
                finish(with: .failure(CancellationError()))
            }
        }

        func finish(with result: Result<[TimedWord], Error>) {
            let (cont, task): (CheckedContinuation<[TimedWord], Error>?, SFSpeechRecognitionTask?) = lock.withLock { state in
                guard !state.finished else { return (nil, nil) }
                state.finished = true
                let c = state.continuation
                state.continuation = nil
                let t = state.task
                state.task = nil
                return (c, t)
            }
            if case .failure = result {
                task?.cancel()
            }
            cont?.resume(with: result)
        }

        func cancel() {
            let (cont, task): (CheckedContinuation<[TimedWord], Error>?, SFSpeechRecognitionTask?) = lock.withLock { state in
                if state.finished { return (nil, nil) }
                state.finished = true
                let c = state.continuation
                state.continuation = nil
                let t = state.task
                state.task = nil
                return (c, t)
            }
            task?.cancel()
            cont?.resume(throwing: CancellationError())
        }
    }

    private static func transcribeWithLegacyRecognizer(
        audioURL: URL,
        locale: Locale,
        totalDuration: Double,
        onProgress: @escaping (Double, String, [SubtitleCue]) -> Void
    ) async throws -> [SubtitleCue] {
        let authStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard authStatus == .authorized else {
            throw AISubtitleError.speechNotAuthorized
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            throw AISubtitleError.recognizerUnavailable
        }

        onProgress(0.15, "Transcribing audio…", [])

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let controller = LegacyRecognitionController()
        let words: [TimedWord] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        let mappedWords = result.bestTranscription.segments.compactMap { seg -> TimedWord? in
                            let t = seg.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !t.isEmpty else { return nil }
                            let start = max(0, seg.timestamp)
                            let end = max(start + 0.1, start + max(seg.duration, 0.2))
                            return TimedWord(text: t, start: start, end: end)
                        }
                        let liveCues = buildSubtitleCues(from: mappedWords)
                        let lastTime = mappedWords.last?.end ?? 0
                        let fraction = min(max(lastTime / max(totalDuration, 1), 0), 1)
                        Task { @MainActor in
                            onProgress(0.15 + fraction * 0.75, "Transcribing speech… \(Int((fraction * 100).rounded()))%", liveCues)
                        }

                        if result.isFinal {
                            controller.finish(with: .success(mappedWords))
                            return
                        }
                    }
                    if let error {
                        controller.finish(with: .failure(error))
                    }
                }
                controller.attach(task: task, continuation: continuation)
            }
        } onCancel: {
            controller.cancel()
        }

        return buildSubtitleCues(from: words)
    }

    // MARK: - libVLC Audio Extraction for MKV / AVI / WebM / FLV

    private static func extractAudioViaVLC(from videoURL: URL) async throws -> URL {
        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("vhs-ai-sub-\(UUID().uuidString).wav")
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: tempWAV)
            }
        }

        let escapedDst = tempWAV.path(percentEncoded: false)
            .replacingOccurrences(of: "\"", with: "\\\"")

        let extractor = VLCMediaPlayer()
        let media = VLCMedia(url: videoURL)
        media.addOption(":no-video")
        media.addOption(":no-sout-video")
        media.addOption(":sout=#transcode{acodec=s16l,channels=1,samplerate=16000}:std{access=file,mux=wav,dst=\"\(escapedDst)\"}")
        extractor.media = media
        extractor.audio?.isMuted = true
        extractor.play()
        defer {
            extractor.stop()
        }

        var started = false
        let startTime = Date()
        let maxWaitSeconds: TimeInterval = 180

        while Date().timeIntervalSince(startTime) < maxWaitSeconds {
            try Task.checkCancellation()
            switch extractor.state {
            case .playing, .buffering, .opening, .esAdded:
                started = true
            case .ended:
                extractor.stop()
                let validURL = try validateExtractedWAV(at: tempWAV)
                succeeded = true
                return validURL
            case .error:
                extractor.stop()
                throw AISubtitleError.noAudioTrack
            case .stopped:
                if started || Date().timeIntervalSince(startTime) > 8.0 {
                    extractor.stop()
                    let validURL = try validateExtractedWAV(at: tempWAV)
                    succeeded = true
                    return validURL
                }
            default:
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        extractor.stop()
        throw AISubtitleError.extractionTimedOut
    }

    private static func validateExtractedWAV(at url: URL) throws -> URL {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              let size = attrs[.size] as? Int64,
              size > 512 else {
            throw AISubtitleError.noAudioTrack
        }
        return url
    }

    // MARK: - Smart Subtitle Cue Segmentation

    /// Groups timestamped words into readable, naturally paced 1–2 line subtitle cues.
    static func buildSubtitleCues(from words: [TimedWord]) -> [SubtitleCue] {
        guard !words.isEmpty else { return [] }

        let maxCharsPerCue = 82
        let maxLineLength = 42
        let maxCueDuration = 5.2
        let minCueDuration = 0.85
        let silenceGapSplit = 0.55

        var cues: [SubtitleCue] = []
        var bucket: [TimedWord] = []
        var cueID = 0

        func flushBucket(nextWordStart: Double?) {
            guard let first = bucket.first, let last = bucket.last else { return }
            let joined = joinTokens(bucket.map(\.text))
            let wrapped = wrapIntoTwoLines(joined, maxLineLength: maxLineLength)
            if !wrapped.isEmpty {
                cueID += 1
                let start = first.start
                var end = max(last.end, start + minCueDuration)
                if let nextWordStart, nextWordStart > start + 0.25 {
                    end = min(end, nextWordStart - 0.04)
                    end = max(end, start + 0.25)
                }
                cues.append(SubtitleCue(id: cueID, startTime: start, endTime: end, text: wrapped))
            }
            bucket.removeAll(keepingCapacity: true)
        }

        for word in words {
            if let first = bucket.first, let prev = bucket.last {
                let currentText = joinTokens(bucket.map(\.text) + [word.text])
                let pauseGap = word.start - prev.end
                let span = word.end - first.start
                let endedSentence = prev.text.last.map { ".?!".contains($0) } == true && currentText.count >= 24

                if pauseGap >= silenceGapSplit ||
                    currentText.count > maxCharsPerCue ||
                    span > maxCueDuration ||
                    endedSentence {
                    flushBucket(nextWordStart: word.start)
                }
            }
            bucket.append(word)
        }

        flushBucket(nextWordStart: nil)
        return cues
    }

    private static func joinTokens(_ tokens: [String]) -> String {
        var result = ""
        for token in tokens {
            if result.isEmpty {
                result = token
            } else if let first = token.first, ".,!?;:)]}".contains(first) || token.hasPrefix("'") || token.hasPrefix("’") {
                result += token
            } else {
                result += " " + token
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func wrapIntoTwoLines(_ text: String, maxLineLength: Int) -> String {
        let cleaned = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxLineLength else { return cleaned }

        let words = cleaned.split(separator: " ").map(String.init)
        guard words.count >= 4 else { return cleaned }

        let targetMid = cleaned.count / 2
        var bestSplit = words.count / 2
        var bestDistance = Int.max
        var runningLength = 0

        for index in 1..<(words.count - 1) {
            runningLength += words[index - 1].count + (index > 1 ? 1 : 0)
            let distance = abs(runningLength - targetMid)
            if distance < bestDistance {
                bestDistance = distance
                bestSplit = index
            }
        }

        let line1 = words[..<bestSplit].joined(separator: " ")
        let line2 = words[bestSplit...].joined(separator: " ")
        return "\(line1)\n\(line2)"
    }

    // MARK: - Apple Intelligence (FoundationModels) Punctuation & Readability Polishing

    private static func polishCuesWithFoundationModel(
        _ cues: [SubtitleCue],
        onProgress: @escaping (Double, String, [SubtitleCue]) -> Void
    ) async -> [SubtitleCue] {
        guard !cues.isEmpty else { return cues }

        let batchSize = 10
        var updated = cues
        let instructions = """
        You are a subtitle editor for a video player. \
        Add natural sentence capitalization and punctuation to each subtitle cue without changing the spoken meaning, language, or order. \
        Return the EXACT same number of subtitle strings as provided in the input batch.
        """

        let totalBatches = Int(ceil(Double(cues.count) / Double(batchSize)))

        for batchIndex in 0..<totalBatches {
            if Task.isCancelled { return updated }
            let startIdx = batchIndex * batchSize
            let endIdx = min(startIdx + batchSize, cues.count)
            let slice = Array(updated[startIdx..<endIdx])

            let numberedPrompt = slice.enumerated().map { offset, cue in
                let flat = cue.text.replacingOccurrences(of: "\n", with: " ")
                return "\(offset + 1). \(flat)"
            }.joined(separator: "\n")

            let prompt = """
            Polish these \(slice.count) subtitle lines while keeping the exact count of \(slice.count) items:
            \(numberedPrompt)
            """

            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, generating: PolishedSubtitleBatch.self)
                let generated = response.content.polishedCues
                if generated.count == slice.count {
                    for offset in 0..<slice.count {
                        let cleaned = generated[offset]
                            .replacingOccurrences(of: #"^\d+[\.\)]\s*"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            let original = updated[startIdx + offset]
                            updated[startIdx + offset] = SubtitleCue(
                                id: original.id,
                                startTime: original.startTime,
                                endTime: original.endTime,
                                text: wrapIntoTwoLines(cleaned, maxLineLength: 42)
                            )
                        }
                    }
                }
            } catch {
                // Keep raw speech cues if any batch hits context or guardrail limits.
                continue
            }

            let batchFraction = Double(batchIndex + 1) / Double(max(totalBatches, 1))
            onProgress(0.92 + batchFraction * 0.07, "Refining subtitles with Apple Intelligence…", updated)
        }

        return updated
    }
}
