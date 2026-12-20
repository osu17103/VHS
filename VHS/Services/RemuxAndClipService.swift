import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

enum RemuxClipError: LocalizedError {
    case unsupportedRemuxCodec(String)
    case remuxFailed(String)
    case gifGenerationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedRemuxCodec(let detail):
            return "Lossless MP4 remuxing isn’t supported for \(detail) without FFmpeg installed. Install FFmpeg (e.g. /opt/homebrew/bin/ffmpeg) or select its binary in Settings."
        case .remuxFailed(let reason):
            return "MP4 remux failed: \(reason)"
        case .gifGenerationFailed(let reason):
            return "Animated GIF export failed: \(reason)"
        }
    }
}

/// Provides one-click lossless container remuxing (MKV/MOV/TS/M4V -> MP4) via FFmpeg or native Apple CoreMedia/AVFoundation,
/// plus fast timeline clip trimming and animated GIF export.
enum RemuxAndClipService {

    // MARK: - FFmpeg Binary Discovery

    nonisolated static func resolveFFmpegBinary(customPath: String = "") -> URL? {
        let trimmedCustom = (customPath as NSString).expandingTildeInPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []
        if !trimmedCustom.isEmpty {
            candidates.append(trimmedCustom)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ])
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/ffmpeg")
            }
        }
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    // MARK: - One-Click Lossless MP4 Remuxing (with Optional Quick Trim)

    nonisolated static func remuxToMP4(
        sourceURL: URL,
        destinationURL: URL,
        timeRange: CMTimeRange? = nil,
        customFFmpegPath: String = ""
    ) async throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let (tempDir, tempOutputURL) = MediaExporter.makeSameVolumeTempURL(for: destinationURL, fileExtension: "mp4")
        defer {
            try? FileManager.default.removeItem(at: tempOutputURL)
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        // 1. Fast-path: FFmpeg lossless stream copy (-c copy -movflags +faststart), falling back to AAC audio if needed.
        if let ffmpegURL = resolveFFmpegBinary(customPath: customFFmpegPath) {
            try await remuxWithFFmpeg(
                ffmpegURL: ffmpegURL,
                sourceURL: sourceURL,
                destinationURL: tempOutputURL,
                timeRange: timeRange
            )
            try MediaExporter.replaceOrMoveTempFile(from: tempOutputURL, to: destinationURL)
            return
        }

        // 2. Native Apple AVFoundation / CoreMedia lossless passthrough if AVFoundation can read the container.
        let asset = AVURLAsset(url: sourceURL)
        if let tracks = try? await asset.load(.tracks), !tracks.isEmpty {
            var anyReadable = false
            for track in tracks where track.mediaType == .video || track.mediaType == .audio {
                if (try? await track.load(.isPlayable)) == true {
                    anyReadable = true
                    break
                }
            }
            if anyReadable {
                try await remuxWithAVFoundation(
                    asset: asset,
                    destinationURL: tempOutputURL,
                    timeRange: timeRange
                )
                try MediaExporter.replaceOrMoveTempFile(from: tempOutputURL, to: destinationURL)
                return
            }
        }

        // 3. Built-in Pure-Swift Matroska (.mkv) EBML H.264/HEVC + AAC lossless CoreMedia/AVAssetWriter remuxer!
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "mkv" || ext == "mk3d" {
            _ = try await MatroskaLosslessMP4Remuxer.remux(
                mkvURL: sourceURL,
                to: tempOutputURL,
                timeRange: timeRange
            )
            try MediaExporter.replaceOrMoveTempFile(from: tempOutputURL, to: destinationURL)
            return
        }

        throw RemuxClipError.unsupportedRemuxCodec(".\(sourceURL.pathExtension) containers")
    }

    nonisolated private static func remuxWithFFmpeg(
        ffmpegURL: URL,
        sourceURL: URL,
        destinationURL: URL,
        timeRange: CMTimeRange?
    ) async throws {
        var trimArgs: [String] = []
        if let timeRange, timeRange.duration.isNumeric, timeRange.duration.seconds > 0.05 {
            trimArgs = [
                "-ss", String(format: "%.3f", max(0, timeRange.start.seconds)),
                "-t", String(format: "%.3f", timeRange.duration.seconds)
            ]
        }

        // Pass 1: 100% stream copy of both video and audio.
        let pureCopyArgs = ["-nostdin", "-y"] + trimArgs + [
            "-i", sourceURL.path(percentEncoded: false),
            "-map", "0:v:0?",
            "-map", "0:a?",
            "-c", "copy",
            "-movflags", "+faststart",
            destinationURL.path(percentEncoded: false)
        ]

        let pass1 = await runProcess(executable: ffmpegURL, arguments: pureCopyArgs)
        try Task.checkCancellation()
        if pass1.exitCode == 0,
           FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            return
        }

        try? FileManager.default.removeItem(at: destinationURL)

        // Pass 2: Lossless video bitstream copy + AAC audio transcode (e.g. MKV with Opus/Vorbis/DTS/FLAC audio).
        let aacFallbackArgs = ["-nostdin", "-y"] + trimArgs + [
            "-i", sourceURL.path(percentEncoded: false),
            "-map", "0:v:0?",
            "-map", "0:a?",
            "-c:v", "copy",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            destinationURL.path(percentEncoded: false)
        ]

        let pass2 = await runProcess(executable: ffmpegURL, arguments: aacFallbackArgs)
        try Task.checkCancellation()
        guard pass2.exitCode == 0 else {
            throw RemuxClipError.remuxFailed(pass2.stderr.isEmpty ? "FFmpeg exited with status \(pass2.exitCode)." : pass2.stderr)
        }
    }

    nonisolated private static func remuxWithAVFoundation(
        asset: AVAsset,
        destinationURL: URL,
        timeRange: CMTimeRange?
    ) async throws {
        // First try ultra-fast AVAssetExportSessionPassthrough -> .mp4 if all codecs fit directly into MP4.
        if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
           session.supportedFileTypes.contains(.mp4) {
            if let timeRange {
                session.timeRange = timeRange
            }
            do {
                try await session.export(to: destinationURL, as: .mp4)
                return
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                if error is CancellationError || Task.isCancelled {
                    throw CancellationError()
                }
            }
        }

        // Fallback: AVAssetReader + AVAssetWriter (.mp4) keeping video lossless (outputSettings: nil)
        // and transcoding incompatible audio (e.g. PCM/AC3) to AAC.
        struct Channel: @unchecked Sendable {
            let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            let receiver: AVAssetWriterInput.SampleBufferReceiver
        }

        let tracks = try await asset.load(.tracks)
        let reader = try AVAssetReader(asset: asset)
        if let timeRange {
            reader.timeRange = timeRange
        }
        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
        var channels: [Channel] = []

        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let descriptions = try await track.load(.formatDescriptions)
            if track.mediaType == .video {
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: descriptions.first)
                if let transform = try? await track.load(.preferredTransform) {
                    input.transform = transform
                }
                guard reader.canAdd(out), writer.canAdd(input) else { continue }
                channels.append(Channel(provider: reader.outputProvider(for: out), receiver: writer.inputReceiver(for: input)))
            } else if track.mediaType == .audio {
                // Try direct passthrough first; if MP4 rejects the audio codec (e.g. lpcm), decode & write AAC.
                let passthroughInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: descriptions.first)
                if writer.canAdd(passthroughInput) {
                    let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    if reader.canAdd(out) {
                        channels.append(Channel(provider: reader.outputProvider(for: out), receiver: writer.inputReceiver(for: passthroughInput)))
                    }
                } else {
                    let pcmSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsNonInterleaved: false
                    ]
                    let aacSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 192_000
                    ]
                    let out = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
                    let aacInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                    if reader.canAdd(out), writer.canAdd(aacInput) {
                        channels.append(Channel(provider: reader.outputProvider(for: out), receiver: writer.inputReceiver(for: aacInput)))
                    }
                }
            }
        }

        guard !channels.isEmpty else {
            throw RemuxClipError.unsupportedRemuxCodec("none of the media tracks are MP4-compatible")
        }

        try reader.start()
        try writer.start()
        writer.startSession(atSourceTime: timeRange?.start ?? .zero)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for ch in channels {
                    group.addTask {
                        while let sample = try await ch.provider.next() {
                            try Task.checkCancellation()
                            try await ch.receiver.append(sample)
                        }
                        ch.receiver.finish()
                    }
                }
                try await group.waitForAll()
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }

        await writer.finishWriting()
        if reader.status == .failed {
            throw reader.error ?? RemuxClipError.remuxFailed("Asset reader failed while remuxing.")
        }
        guard writer.status == .completed else {
            throw writer.error ?? RemuxClipError.remuxFailed("Asset writer finished with status \(writer.status.rawValue).")
        }
    }

    // MARK: - Animated GIF Quick Clip Exporter

    nonisolated static func exportAnimatedGIF(
        sourceURL: URL,
        asset: AVAsset?,
        destinationURL: URL,
        startTime: Double,
        endTime: Double,
        fps: Int = 12,
        maxWidth: Int = 540,
        customFFmpegPath: String = ""
    ) async throws {
        let clampedStart = max(0, startTime)
        let clipDuration = max(0.25, min(60.0, endTime - clampedStart))

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let (tempDir, tempGIFURL) = MediaExporter.makeSameVolumeTempURL(for: destinationURL, fileExtension: "gif")
        defer {
            try? FileManager.default.removeItem(at: tempGIFURL)
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        // 1. FFmpeg high-quality 2-pass palette GIF if FFmpeg is installed.
        if let ffmpegURL = resolveFFmpegBinary(customPath: customFFmpegPath) {
            let filter = "fps=\(max(4, min(24, fps))),scale=\(max(160, maxWidth)):-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=256[p];[s1][p]paletteuse=dither=bayer"
            let args = [
                "-nostdin", "-y",
                "-ss", String(format: "%.3f", clampedStart),
                "-t", String(format: "%.3f", clipDuration),
                "-i", sourceURL.path(percentEncoded: false),
                "-vf", filter,
                "-loop", "0",
                tempGIFURL.path(percentEncoded: false)
            ]
            let res = await runProcess(executable: ffmpegURL, arguments: args)
            try Task.checkCancellation()
            if res.exitCode == 0,
               FileManager.default.fileExists(atPath: tempGIFURL.path(percentEncoded: false)) {
                try MediaExporter.replaceOrMoveTempFile(from: tempGIFURL, to: destinationURL)
                return
            }
            try? FileManager.default.removeItem(at: tempGIFURL)
        }

        // 2. Native Apple AVAssetImageGenerator + ImageIO CGImageDestination GIF encoder.
        var tempMKVRemuxURL: URL?
        defer {
            if let tempMKVRemuxURL {
                try? FileManager.default.removeItem(at: tempMKVRemuxURL)
            }
        }

        let targetAsset: AVAsset
        var timelineOriginOffset: Double = 0
        if let asset {
            targetAsset = asset
        } else if sourceURL.pathExtension.lowercased() == "mkv" || sourceURL.pathExtension.lowercased() == "mk3d" {
            // Remux the trimmed MKV clip to a temporary MP4 so AVAssetImageGenerator decodes it in hardware.
            let tempMP4 = FileManager.default.temporaryDirectory
                .appendingPathComponent("vhs-gif-remux-\(UUID().uuidString).mp4")
            tempMKVRemuxURL = tempMP4
            let paddedStart = max(0, clampedStart - 4.0)
            let paddedDuration = (clampedStart - paddedStart) + clipDuration + 2.0
            let trimRange = CMTimeRange(
                start: CMTime(seconds: paddedStart, preferredTimescale: 600),
                duration: CMTime(seconds: paddedDuration, preferredTimescale: 600)
            )
            timelineOriginOffset = try await MatroskaLosslessMP4Remuxer.remux(
                mkvURL: sourceURL,
                to: tempMP4,
                timeRange: trimRange
            )
            targetAsset = AVURLAsset(url: tempMP4)
        } else {
            targetAsset = AVURLAsset(url: sourceURL)
        }

        let effectiveFPS = max(4, min(20, fps))
        let frameInterval = 1.0 / Double(effectiveFPS)
        let frameCount = max(2, min(450, Int((clipDuration * Double(effectiveFPS)).rounded())))

        let generator = AVAssetImageGenerator(asset: targetAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: CGFloat(maxWidth), height: CGFloat(maxWidth))
        let tolerance = CMTime(seconds: frameInterval * 0.45, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var frames: [CGImage] = []
        frames.reserveCapacity(frameCount)

        for idx in 0..<frameCount {
            try Task.checkCancellation()
            let t = max(0, (clampedStart - timelineOriginOffset) + Double(idx) * frameInterval)
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            if let cgImage = try? await generator.image(at: cmTime).image {
                frames.append(cgImage)
            }
        }

        guard !frames.isEmpty else {
            throw RemuxClipError.gifGenerationFailed("No video frames could be decoded in the selected range.")
        }

        guard let destination = CGImageDestinationCreateWithURL(
            tempGIFURL as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw RemuxClipError.gifGenerationFailed("Could not create GIF image destination.")
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameInterval,
                kCGImagePropertyGIFUnclampedDelayTime: frameInterval
            ]
        ]

        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        for frame in frames {
            CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw RemuxClipError.gifGenerationFailed("Could not finalize GIF output file.")
        }

        try MediaExporter.replaceOrMoveTempFile(from: tempGIFURL, to: destinationURL)
    }

    nonisolated private static func runProcess(executable: URL, arguments: [String]) async -> (exitCode: Int32, stderr: String) {
        let activeProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)

        let worker = Task.detached(priority: .userInitiated) { () -> (exitCode: Int32, stderr: String) in
            guard !Task.isCancelled else { return (-1, "Cancelled") }
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            process.standardError = errPipe
            do {
                try process.run()
                activeProcess.withLock { $0 = process }
                if Task.isCancelled {
                    process.terminate()
                }
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                activeProcess.withLock { $0 = nil }
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return (process.terminationStatus, String(errText.suffix(400)))
            } catch {
                activeProcess.withLock { $0 = nil }
                return (-1, error.localizedDescription)
            }
        }

        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
            activeProcess.withLock { proc in
                if let proc, proc.isRunning {
                    proc.terminate()
                }
            }
        }
    }
}

// MARK: - Pure-Swift Matroska (EBML / MKV) -> Lossless MP4 CoreMedia Remuxer

/// Lightweight Matroska (`.mkv`) EBML packet demuxer that remuxes H.264 (`V_MPEG4/ISO/AVC`),
/// HEVC (`V_MPEGH/ISO/HEVC`), and AAC (`A_AAC`) tracks directly into an `.mp4` container via `AVAssetWriter`
/// (`outputSettings: nil`) with zero re-encoding and zero external dependencies.
nonisolated private enum MatroskaLosslessMP4Remuxer {

    private struct MKVTrackInfo {
        var number: UInt64 = 0
        var trackType: UInt64 = 0 // 1 = video, 2 = audio
        var codecID: String = ""
        var codecPrivate: Data = Data()
        var pixelWidth: Int = 0
        var pixelHeight: Int = 0
        var defaultDurationNS: UInt64 = 0
        var sampleRate: Double = 48_000
        var channels: Int = 2
    }

    @discardableResult
    static func remux(mkvURL: URL, to destinationURL: URL, timeRange: CMTimeRange?) async throws -> Double {
        let handle = try FileHandle(forReadingFrom: mkvURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)

        var timestampScaleNS: UInt64 = 1_000_000 // Default Matroska timescale = 1 ms
        var tracks: [MKVTrackInfo] = []
        var firstClusterOffset: UInt64?

        // Scan top-level Segment headers until the first Cluster so we don't load multi-GB MKVs into RAM.
        guard let ebmlHeader = try readElementHeader(from: handle, limit: fileSize),
              ebmlHeader.id == 0x1A45DFA3 else {
            throw RemuxClipError.remuxFailed("Not a valid EBML / Matroska file.")
        }
        try handle.seek(toOffset: boundedEnd(dataOffset: ebmlHeader.dataOffset, size: ebmlHeader.size, limit: fileSize))

        guard let segmentHeader = try readElementHeader(from: handle, limit: fileSize),
              segmentHeader.id == 0x18538067 else {
            throw RemuxClipError.remuxFailed("Matroska Segment element not found.")
        }
        let segmentEnd = segmentHeader.isUnknownSize
            ? fileSize
            : boundedEnd(dataOffset: segmentHeader.dataOffset, size: segmentHeader.size, limit: fileSize)

        while try handle.offset() < segmentEnd {
            let elementStart = try handle.offset()
            guard let header = try readElementHeader(from: handle, limit: segmentEnd) else { break }
            let nextOffset = header.isUnknownSize
                ? segmentEnd
                : boundedEnd(dataOffset: header.dataOffset, size: header.size, limit: segmentEnd)

            if header.id == 0x1549A966 { // Info
                let safeCount = Int(min(header.size, segmentEnd - header.dataOffset))
                let infoData = try readExact(from: handle, count: safeCount)
                timestampScaleNS = parseTimestampScale(infoData) ?? timestampScaleNS
            } else if header.id == 0x1654AE6B { // Tracks
                let safeCount = Int(min(header.size, segmentEnd - header.dataOffset))
                let tracksData = try readExact(from: handle, count: safeCount)
                tracks = parseTracks(tracksData)
            } else if header.id == 0x1F43B675 { // Cluster
                if firstClusterOffset == nil {
                    firstClusterOffset = elementStart
                }
                if !tracks.isEmpty {
                    break
                }
            }
            if nextOffset <= elementStart { break }
            try handle.seek(toOffset: nextOffset)
        }

        guard let clusterStartOffset = firstClusterOffset, !tracks.isEmpty else {
            throw RemuxClipError.remuxFailed("No media tracks or clusters found in MKV file.")
        }

        let videoTrack = tracks.first {
            $0.trackType == 1 && ($0.codecID == "V_MPEG4/ISO/AVC" || $0.codecID == "V_MPEGH/ISO/HEVC")
        }
        let audioTrack = tracks.first {
            $0.trackType == 2 && $0.codecID.hasPrefix("A_AAC")
        }

        guard videoTrack != nil || audioTrack != nil else {
            let foundCodecs = tracks.map(\.codecID).joined(separator: ", ")
            throw RemuxClipError.unsupportedRemuxCodec("MKV codecs (\(foundCodecs))")
        }

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)

        var videoReceiver: AVAssetWriterInput.SampleBufferReceiver?
        var videoFormatDesc: CMVideoFormatDescription?
        var nalLengthSize = 4

        if let vTrack = videoTrack {
            let (desc, lenSize) = try buildVideoFormatDescription(track: vTrack)
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
            guard writer.canAdd(vInput) else {
                throw RemuxClipError.remuxFailed("AVAssetWriter could not add H.264/HEVC video input.")
            }
            videoReceiver = writer.inputReceiver(for: vInput)
            videoFormatDesc = desc
            nalLengthSize = lenSize
        }

        var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
        var audioFormatDesc: CMAudioFormatDescription?

        if let aTrack = audioTrack, let aDesc = buildAACFormatDescription(track: aTrack) {
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: aDesc)
            if writer.canAdd(aInput) {
                audioReceiver = writer.inputReceiver(for: aInput)
                audioFormatDesc = aDesc
            }
        }

        let minPTSSeconds = timeRange.map { max(0, $0.start.seconds) } ?? 0
        let maxPTSSeconds: Double? = {
            guard let tr = timeRange, tr.duration.isNumeric, tr.duration.seconds > 0 else { return nil }
            return tr.start.seconds + tr.duration.seconds
        }()

        try writer.start()
        var sessionStarted = false
        var sessionStartSeconds: Double = 0
        // When trimming a video track, wait for the first IDR keyframe at/after minPTSSeconds so output starts cleanly.
        var hasSeenStartKeyframe = (videoTrack == nil || minPTSSeconds <= 0.001)

        try handle.seek(toOffset: clusterStartOffset)
        let defaultVideoDuration = (videoTrack?.defaultDurationNS ?? 0) > 0
            ? CMTime(seconds: Double(videoTrack?.defaultDurationNS ?? 33_333_333) / 1_000_000_000.0, preferredTimescale: 90_000)
            : CMTime(value: 1, timescale: 30)

        do {
            while try handle.offset() < segmentEnd {
                try Task.checkCancellation()
                let clusterElementStart = try handle.offset()
                guard let header = try readElementHeader(from: handle, limit: segmentEnd) else { break }
                let nextOffset = header.isUnknownSize
                    ? segmentEnd
                    : boundedEnd(dataOffset: header.dataOffset, size: header.size, limit: segmentEnd)

                if header.id == 0x1F43B675 { // Cluster
                    let clusterEnd = nextOffset
                    var clusterTimestamp: Int64 = 0
                    var reachedTrimEnd = false

                    while try handle.offset() < clusterEnd {
                        let subStart = try handle.offset()
                        guard let sub = try readElementHeader(from: handle, limit: clusterEnd) else { break }
                        let subEnd = sub.isUnknownSize
                            ? clusterEnd
                            : boundedEnd(dataOffset: sub.dataOffset, size: sub.size, limit: clusterEnd)
                        let subCount = Int(min(sub.size, clusterEnd - sub.dataOffset))

                        if sub.id == 0xE7 { // Cluster Timestamp
                            let raw = try readExact(from: handle, count: subCount)
                            clusterTimestamp = Int64(parseUInt(raw))
                        } else if sub.id == 0xA3 || sub.id == 0xA0 { // SimpleBlock or BlockGroup
                            let payload: Data
                            let groupKeyframeOverride: Bool?
                            if sub.id == 0xA3 {
                                payload = try readExact(from: handle, count: subCount)
                                groupKeyframeOverride = nil
                            } else {
                                let groupData = try readExact(from: handle, count: subCount)
                                let extracted = extractBlockFromGroup(groupData)
                                payload = extracted.block ?? Data()
                                groupKeyframeOverride = !extracted.hasReferenceBlock
                            }

                            if let block = parseBlock(payload, overrideKeyframe: groupKeyframeOverride) {
                                let totalTicks = clusterTimestamp + Int64(block.relativeTimecode)
                                let ptsSeconds = Double(totalTicks) * Double(timestampScaleNS) / 1_000_000_000.0

                                if let maxPTSSeconds, ptsSeconds > maxPTSSeconds + 0.5 {
                                    reachedTrimEnd = true
                                    break
                                }

                                if ptsSeconds >= minPTSSeconds - 0.001 {
                                    let isVideoBlock = videoTrack != nil && block.trackNumber == videoTrack?.number
                                    if !hasSeenStartKeyframe {
                                        if isVideoBlock && block.isKeyframe {
                                            hasSeenStartKeyframe = true
                                        } else {
                                            if subEnd <= subStart { break }
                                            try handle.seek(toOffset: subEnd)
                                            continue
                                        }
                                    }

                                    let clampedPTSSeconds = max(0, ptsSeconds)
                                    let pts = CMTime(seconds: clampedPTSSeconds, preferredTimescale: 90_000)
                                    if !sessionStarted {
                                        writer.startSession(atSourceTime: pts)
                                        sessionStarted = true
                                        sessionStartSeconds = clampedPTSSeconds
                                    }

                                    if let vTrack = videoTrack, block.trackNumber == vTrack.number,
                                       let videoReceiver, let videoFormatDesc {
                                        for frameData in block.frames {
                                            let normalized = nalLengthSize == 4
                                                ? frameData
                                                : convertNALLengthSize(frameData, from: nalLengthSize)
                                            if let sb = createSampleBuffer(
                                                data: normalized,
                                                formatDescription: videoFormatDesc,
                                                pts: pts,
                                                duration: defaultVideoDuration,
                                                isSync: block.isKeyframe
                                            ) {
                                                try await videoReceiver.append(CMReadySampleBuffer(unsafeBuffer: sb))
                                            }
                                        }
                                    } else if let aTrack = audioTrack, block.trackNumber == aTrack.number,
                                              let audioReceiver, let audioFormatDesc {
                                        let frameDur = CMTime(value: 1024, timescale: CMTimeScale(max(8000, Int(aTrack.sampleRate))))
                                        for (fIdx, frameData) in block.frames.enumerated() {
                                            let framePTS = CMTimeAdd(pts, CMTimeMultiply(frameDur, multiplier: Int32(fIdx)))
                                            if let sb = createSampleBuffer(
                                                data: frameData,
                                                formatDescription: audioFormatDesc,
                                                pts: framePTS,
                                                duration: frameDur,
                                                isSync: true
                                            ) {
                                                try await audioReceiver.append(CMReadySampleBuffer(unsafeBuffer: sb))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if subEnd <= subStart { break }
                        try handle.seek(toOffset: subEnd)
                    }

                    if reachedTrimEnd {
                        break
                    }
                }
                if nextOffset <= clusterElementStart { break }
                try handle.seek(toOffset: nextOffset)
            }
        } catch {
            writer.cancelWriting()
            throw error
        }

        if !sessionStarted {
            writer.startSession(atSourceTime: .zero)
        }
        videoReceiver?.finish()
        audioReceiver?.finish()
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw writer.error ?? RemuxClipError.remuxFailed("MKV to MP4 writer ended with status \(writer.status.rawValue).")
        }
        return sessionStartSeconds
    }

    private static func boundedEnd(dataOffset: UInt64, size: UInt64, limit: UInt64) -> UInt64 {
        let (sum, overflow) = dataOffset.addingReportingOverflow(size)
        return overflow ? limit : min(limit, sum)
    }

    // MARK: - CoreMedia Format Description Builders

    private static func buildVideoFormatDescription(track: MKVTrackInfo) throws -> (CMVideoFormatDescription, Int) {
        let priv = [UInt8](track.codecPrivate)
        if track.codecID == "V_MPEG4/ISO/AVC" {
            // AVCDecoderConfigurationRecord (ISO 14496-15)
            guard priv.count >= 7 else {
                throw RemuxClipError.remuxFailed("Truncated H.264 avcC configuration in MKV.")
            }
            let lengthSize = Int((priv[4] & 0x03) + 1)
            let numSPS = Int(priv[5] & 0x1F)
            var cursor = 6
            var paramSets: [Data] = []

            for _ in 0..<numSPS {
                guard cursor + 2 <= priv.count else { break }
                let len = (Int(priv[cursor]) << 8) | Int(priv[cursor + 1])
                cursor += 2
                guard len > 0, cursor + len <= priv.count else { break }
                paramSets.append(Data(priv[cursor..<(cursor + len)]))
                cursor += len
            }
            if cursor < priv.count {
                let numPPS = Int(priv[cursor])
                cursor += 1
                for _ in 0..<numPPS {
                    guard cursor + 2 <= priv.count else { break }
                    let len = (Int(priv[cursor]) << 8) | Int(priv[cursor + 1])
                    cursor += 2
                    guard len > 0, cursor + len <= priv.count else { break }
                    paramSets.append(Data(priv[cursor..<(cursor + len)]))
                    cursor += len
                }
            }

            guard paramSets.count >= 2 else {
                throw RemuxClipError.remuxFailed("Missing H.264 SPS/PPS parameter sets.")
            }
            let desc = try createH264Description(parameterSets: paramSets)
            return (desc, lengthSize)
        } else {
            // HEVCDecoderConfigurationRecord (ISO 14496-15 hvcC)
            guard priv.count >= 23 else {
                throw RemuxClipError.remuxFailed("Truncated HEVC hvcC configuration in MKV.")
            }
            let lengthSize = Int((priv[21] & 0x03) + 1)
            let numArrays = Int(priv[22])
            var cursor = 23
            var paramSets: [Data] = []

            for _ in 0..<numArrays {
                guard cursor + 3 <= priv.count else { break }
                let numNalus = (Int(priv[cursor + 1]) << 8) | Int(priv[cursor + 2])
                cursor += 3
                for _ in 0..<numNalus {
                    guard cursor + 2 <= priv.count else { break }
                    let len = (Int(priv[cursor]) << 8) | Int(priv[cursor + 1])
                    cursor += 2
                    guard len > 0, cursor + len <= priv.count else { break }
                    paramSets.append(Data(priv[cursor..<(cursor + len)]))
                    cursor += len
                }
            }
            guard !paramSets.isEmpty else {
                throw RemuxClipError.remuxFailed("Missing HEVC VPS/SPS/PPS parameter sets.")
            }
            let desc = try createHEVCDescription(parameterSets: paramSets)
            return (desc, lengthSize)
        }
    }

    private static func createH264Description(parameterSets: [Data]) throws -> CMVideoFormatDescription {
        var formatDesc: CMFormatDescription?
        let sizes = parameterSets.map(\.count)
        let status: OSStatus = parameterSets.withContiguousPointers { pointers in
            guard pointers.count == parameterSets.count else {
                return kCMFormatDescriptionError_InvalidParameter
            }
            return sizes.withUnsafeBufferPointer { sizesBuf in
                pointers.withUnsafeBufferPointer { ptrsBuf in
                    guard let ptrsBase = ptrsBuf.baseAddress, let sizesBase = sizesBuf.baseAddress else {
                        return kCMFormatDescriptionError_InvalidParameter
                    }
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: parameterSets.count,
                        parameterSetPointers: ptrsBase,
                        parameterSetSizes: sizesBase,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }
        guard status == noErr, let formatDesc else {
            throw RemuxClipError.remuxFailed("Could not create H.264 CMVideoFormatDescription (\(status)).")
        }
        return formatDesc
    }

    private static func createHEVCDescription(parameterSets: [Data]) throws -> CMVideoFormatDescription {
        var formatDesc: CMFormatDescription?
        let sizes = parameterSets.map(\.count)
        let status: OSStatus = parameterSets.withContiguousPointers { pointers in
            guard pointers.count == parameterSets.count else {
                return kCMFormatDescriptionError_InvalidParameter
            }
            return sizes.withUnsafeBufferPointer { sizesBuf in
                pointers.withUnsafeBufferPointer { ptrsBuf in
                    guard let ptrsBase = ptrsBuf.baseAddress, let sizesBase = sizesBuf.baseAddress else {
                        return kCMFormatDescriptionError_InvalidParameter
                    }
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: parameterSets.count,
                        parameterSetPointers: ptrsBase,
                        parameterSetSizes: sizesBase,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }
        guard status == noErr, let formatDesc else {
            throw RemuxClipError.remuxFailed("Could not create HEVC CMVideoFormatDescription (\(status)).")
        }
        return formatDesc
    }

    private static func buildAACFormatDescription(track: MKVTrackInfo) -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: track.sampleRate > 0 ? track.sampleRate : 48_000,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(max(1, track.channels)),
            mBitsPerChannel: 0,
            mReserved: 0
        )

        // Wrap AudioSpecificConfig in an Elementary Stream Descriptor (esds) magic cookie for CoreMedia AAC.
        let asc = [UInt8](track.codecPrivate)
        guard !asc.isEmpty else { return nil }
        let ascLen = UInt8(min(127, asc.count))
        let decConfigLen = UInt8(13 + 2 + Int(ascLen))
        let esLen = UInt8(3 + 2 + Int(decConfigLen) + 3)
        var cookie: [UInt8] = [
            0x03, esLen, 0x00, 0x00, 0x00,
            0x04, decConfigLen, 0x40, 0x15, 0x00, 0x00, 0x00, 0x00, 0x02, 0xEE, 0x00, 0x00, 0x02, 0xEE, 0x00,
            0x05, ascLen
        ]
        cookie.append(contentsOf: asc.prefix(Int(ascLen)))
        cookie.append(contentsOf: [0x06, 0x01, 0x02])

        var desc: CMAudioFormatDescription?
        let status = cookie.withUnsafeBytes { ptr in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: cookie.count,
                magicCookie: ptr.baseAddress,
                extensions: nil,
                formatDescriptionOut: &desc
            )
        }
        return status == noErr ? desc : nil
    }

    private static func createSampleBuffer(
        data: Data,
        formatDescription: CMFormatDescription,
        pts: CMTime,
        duration: CMTime,
        isSync: Bool
    ) -> CMSampleBuffer? {
        guard !data.isEmpty else { return nil }
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus = data.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = data.count
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else { return nil }

        if !isSync,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    private static func convertNALLengthSize(_ input: Data, from lengthSize: Int) -> Data {
        guard lengthSize == 1 || lengthSize == 2 else { return input }
        let bytes = [UInt8](input)
        var out = Data()
        var i = 0
        while i + lengthSize <= bytes.count {
            let len: Int
            if lengthSize == 1 {
                len = Int(bytes[i])
            } else {
                len = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
            }
            i += lengthSize
            guard i + len <= bytes.count else { break }
            var bigLen = UInt32(len).bigEndian
            withUnsafeBytes(of: &bigLen) { out.append(contentsOf: $0) }
            out.append(contentsOf: bytes[i..<(i + len)])
            i += len
        }
        return out
    }

    // MARK: - EBML Parsing Primitives

    private struct EBMLHeader {
        let id: UInt64
        let size: UInt64
        let dataOffset: UInt64
        let isUnknownSize: Bool
    }

    private static func readElementHeader(from handle: FileHandle, limit: UInt64) throws -> EBMLHeader? {
        let start = try handle.offset()
        guard start < limit else { return nil }
        guard let idRes = try readVIntFromHandle(handle, maskLengthBit: false, limit: limit) else { return nil }
        guard let sizeRes = try readVIntFromHandle(handle, maskLengthBit: true, limit: limit) else { return nil }
        let dataOffset = try handle.offset()
        let allOnesMask: UInt64 = (1 << (7 * sizeRes.byteCount)) - 1
        let unknown = sizeRes.value == allOnesMask
        return EBMLHeader(id: idRes.value, size: sizeRes.value, dataOffset: dataOffset, isUnknownSize: unknown)
    }

    private static func readVIntFromHandle(_ handle: FileHandle, maskLengthBit: Bool, limit: UInt64) throws -> (value: UInt64, byteCount: Int)? {
        guard try handle.offset() < limit,
              let firstData = try handle.read(upToCount: 1),
              let first = firstData.first,
              first != 0 else {
            return nil
        }
        var length = 1
        var mask: UInt8 = 0x80
        while (first & mask) == 0 && length < 8 {
            mask >>= 1
            length += 1
        }
        var value = UInt64(maskLengthBit ? (first & ~mask) : first)
        if length > 1 {
            let rest = try readExact(from: handle, count: length - 1)
            for b in rest {
                value = (value << 8) | UInt64(b)
            }
        }
        return (value, length)
    }

    private static func readExact(from handle: FileHandle, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw RemuxClipError.remuxFailed("Unexpected end of MKV file.")
        }
        return data
    }

    private static func readVInt(in bytes: [UInt8], at cursor: inout Int, maskLengthBit: Bool) -> (value: UInt64, byteCount: Int)? {
        guard cursor < bytes.count else { return nil }
        let first = bytes[cursor]
        guard first != 0 else { return nil }
        var length = 1
        var mask: UInt8 = 0x80
        while (first & mask) == 0 && length < 8 {
            mask >>= 1
            length += 1
        }
        guard cursor + length <= bytes.count else { return nil }
        var value = UInt64(maskLengthBit ? (first & ~mask) : first)
        for i in 1..<length {
            value = (value << 8) | UInt64(bytes[cursor + i])
        }
        cursor += length
        return (value, length)
    }

    private static func parseTimestampScale(_ data: Data) -> UInt64? {
        let bytes = [UInt8](data)
        var cursor = 0
        while cursor < bytes.count {
            guard let id = readVInt(in: bytes, at: &cursor, maskLengthBit: false),
                  let size = readVInt(in: bytes, at: &cursor, maskLengthBit: true) else { break }
            let end = min(bytes.count, cursor + Int(size.value))
            if id.value == 0x2AD7B1 {
                return parseUInt(Data(bytes[cursor..<end]))
            }
            cursor = end
        }
        return nil
    }

    private static func parseTracks(_ data: Data) -> [MKVTrackInfo] {
        let bytes = [UInt8](data)
        var cursor = 0
        var tracks: [MKVTrackInfo] = []
        while cursor < bytes.count {
            guard let id = readVInt(in: bytes, at: &cursor, maskLengthBit: false),
                  let size = readVInt(in: bytes, at: &cursor, maskLengthBit: true) else { break }
            let end = min(bytes.count, cursor + Int(size.value))
            if id.value == 0xAE { // TrackEntry
                tracks.append(parseTrackEntry(Array(bytes[cursor..<end])))
            }
            cursor = end
        }
        return tracks
    }

    private static func parseTrackEntry(_ bytes: [UInt8]) -> MKVTrackInfo {
        var info = MKVTrackInfo()
        var cursor = 0
        while cursor < bytes.count {
            guard let id = readVInt(in: bytes, at: &cursor, maskLengthBit: false),
                  let size = readVInt(in: bytes, at: &cursor, maskLengthBit: true) else { break }
            let end = min(bytes.count, cursor + Int(size.value))
            let slice = Data(bytes[cursor..<end])
            switch id.value {
            case 0xD7:
                info.number = parseUInt(slice)
            case 0x83:
                info.trackType = parseUInt(slice)
            case 0x86:
                info.codecID = String(data: slice, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
            case 0x63A2:
                info.codecPrivate = slice
            case 0x23E383:
                info.defaultDurationNS = parseUInt(slice)
            case 0xE0: // Video sub-element
                var vc = 0
                let vb = [UInt8](slice)
                while vc < vb.count {
                    guard let vid = readVInt(in: vb, at: &vc, maskLengthBit: false),
                          let vsz = readVInt(in: vb, at: &vc, maskLengthBit: true) else { break }
                    let vend = min(vb.count, vc + Int(vsz.value))
                    if vid.value == 0xB0 { info.pixelWidth = Int(parseUInt(Data(vb[vc..<vend]))) }
                    if vid.value == 0xBA { info.pixelHeight = Int(parseUInt(Data(vb[vc..<vend]))) }
                    vc = vend
                }
            case 0xE1: // Audio sub-element
                var ac = 0
                let ab = [UInt8](slice)
                while ac < ab.count {
                    guard let aid = readVInt(in: ab, at: &ac, maskLengthBit: false),
                          let asz = readVInt(in: ab, at: &ac, maskLengthBit: true) else { break }
                    let aend = min(ab.count, ac + Int(asz.value))
                    if aid.value == 0xB5 { info.sampleRate = parseFloat(Data(ab[ac..<aend])) }
                    if aid.value == 0x9F { info.channels = Int(parseUInt(Data(ab[ac..<aend]))) }
                    ac = aend
                }
            default:
                break
            }
            cursor = end
        }
        return info
    }

    private static func extractBlockFromGroup(_ data: Data) -> (block: Data?, hasReferenceBlock: Bool) {
        let bytes = [UInt8](data)
        var cursor = 0
        var blockData: Data?
        var hasReferenceBlock = false
        while cursor < bytes.count {
            guard let id = readVInt(in: bytes, at: &cursor, maskLengthBit: false),
                  let size = readVInt(in: bytes, at: &cursor, maskLengthBit: true) else { break }
            let clampedSize = Int(min(size.value, UInt64(bytes.count - cursor)))
            let end = cursor + clampedSize
            if id.value == 0xA1 { // Block
                blockData = Data(bytes[cursor..<end])
            } else if id.value == 0xFB { // ReferenceBlock (non-keyframe indicator in Matroska BlockGroup)
                hasReferenceBlock = true
            }
            cursor = end
        }
        return (blockData, hasReferenceBlock)
    }

    private struct ParsedBlock {
        let trackNumber: UInt64
        let relativeTimecode: Int16
        let isKeyframe: Bool
        let frames: [Data]
    }

    private static func parseBlock(_ data: Data, overrideKeyframe: Bool? = nil) -> ParsedBlock? {
        let bytes = [UInt8](data)
        var cursor = 0
        guard let trackNum = readVInt(in: bytes, at: &cursor, maskLengthBit: true),
              cursor + 3 <= bytes.count else {
            return nil
        }
        let tcRaw = (UInt16(bytes[cursor]) << 8) | UInt16(bytes[cursor + 1])
        let relativeTC = Int16(bitPattern: tcRaw)
        let flags = bytes[cursor + 2]
        cursor += 3

        let isKeyframe = overrideKeyframe ?? ((flags & 0x80) != 0)
        let lacing = (flags >> 1) & 0x03
        guard cursor <= bytes.count else { return nil }

        if lacing == 0 {
            return ParsedBlock(
                trackNumber: trackNum.value,
                relativeTimecode: relativeTC,
                isKeyframe: isKeyframe,
                frames: [Data(bytes[cursor..<bytes.count])]
            )
        }

        guard cursor < bytes.count else { return nil }
        let frameCount = Int(bytes[cursor]) + 1
        cursor += 1
        var frameSizes: [Int] = []

        if lacing == 1 { // Xiph lacing
            var used = 0
            for _ in 0..<(frameCount - 1) {
                var sz = 0
                while cursor < bytes.count {
                    let b = Int(bytes[cursor])
                    cursor += 1
                    sz += b
                    if b < 255 { break }
                }
                frameSizes.append(sz)
                used += sz
            }
            frameSizes.append(max(0, (bytes.count - cursor) - used))
        } else if lacing == 2 { // Fixed-size lacing
            let remaining = bytes.count - cursor
            let per = frameCount > 0 ? remaining / frameCount : remaining
            frameSizes = Array(repeating: per, count: frameCount)
        } else { // EBML lacing
            var used = 0
            if let firstSize = readVInt(in: bytes, at: &cursor, maskLengthBit: true) {
                var prev = Int(firstSize.value)
                frameSizes.append(prev)
                used += prev
                for _ in 1..<(frameCount - 1) {
                    guard let deltaVInt = readVInt(in: bytes, at: &cursor, maskLengthBit: true) else { break }
                    let bias = (1 << (7 * deltaVInt.byteCount - 1)) - 1
                    let delta = Int(deltaVInt.value) - bias
                    prev += delta
                    frameSizes.append(max(0, prev))
                    used += max(0, prev)
                }
                frameSizes.append(max(0, (bytes.count - cursor) - used))
            }
        }

        var frames: [Data] = []
        for sz in frameSizes where sz > 0 && cursor + sz <= bytes.count {
            frames.append(Data(bytes[cursor..<(cursor + sz)]))
            cursor += sz
        }
        return ParsedBlock(
            trackNumber: trackNum.value,
            relativeTimecode: relativeTC,
            isKeyframe: isKeyframe,
            frames: frames
        )
    }

    private static func parseUInt(_ data: Data) -> UInt64 {
        var val: UInt64 = 0
        for b in data {
            val = (val << 8) | UInt64(b)
        }
        return val
    }

    private static func parseFloat(_ data: Data) -> Double {
        if data.count == 4 {
            let bits = UInt32(parseUInt(data))
            return Double(Float(bitPattern: bits))
        } else if data.count == 8 {
            let bits = parseUInt(data)
            return Double(bitPattern: bits)
        }
        return 48_000
    }
}

private extension Array where Element == Data {
    nonisolated func withContiguousPointers<R>(_ body: ([UnsafePointer<UInt8>]) throws -> R) rethrows -> R {
        var pointers: [UnsafePointer<UInt8>] = []
        pointers.reserveCapacity(count)
        func recurse(_ index: Int) throws -> R {
            if index == count {
                return try body(pointers)
            }
            return try self[index].withUnsafeBytes { rawBuf in
                if let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress {
                    pointers.append(ptr)
                }
                return try recurse(index + 1)
            }
        }
        return try recurse(0)
    }
}
