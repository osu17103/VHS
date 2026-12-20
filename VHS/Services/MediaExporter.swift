import Foundation
import AppKit
import AVFoundation
import CoreMedia
import UniformTypeIdentifiers

enum MediaExportError: LocalizedError {
    case noActiveAsset
    case exportSessionCreationFailed
    case emptyPlaylistForMerge
    case imageEncodingFailed
    case unsupportedChapterContainer(String)
    case chapterWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .noActiveAsset:
            return "No active video asset is loaded."
        case .exportSessionCreationFailed:
            return "Could not create an AVAssetExportSession for the selected preset."
        case .emptyPlaylistForMerge:
            return "Add at least two local video files to the playlist to merge clips."
        case .imageEncodingFailed:
            return "Could not encode the captured video frame as a PNG image."
        case .unsupportedChapterContainer(let ext):
            return "Direct embedded chapter tracks are not supported for .\(ext) containers."
        case .chapterWriteFailed(let reason):
            return "Could not write chapters into the video file: \(reason)"
        }
    }
}

enum MediaExporter {
    /// Captures a full-resolution `NSImage` at the specified playback time, applying active color/rotation filters.
    static func captureFrameImage(
        from asset: AVAsset,
        at time: Double,
        adjustments: VideoAdjustments
    ) async throws -> NSImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let targetTime = CMTime(seconds: max(0, time), preferredTimescale: 600)
        let rawCGImage = try await generator.image(at: targetTime).image
        let processedCGImage = VideoFilterPipeline.renderCGImage(from: rawCGImage, adjustments: adjustments)
        return NSImage(
            cgImage: processedCGImage,
            size: NSSize(width: processedCGImage.width, height: processedCGImage.height)
        )
    }

    /// Saves a captured `NSImage` as a PNG file to disk.
    static func writePNG(image: NSImage, to destinationURL: URL) throws {
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw MediaExportError.imageEncodingFailed
        }
        try pngData.write(to: destinationURL, options: .atomic)
    }

    /// Exports an asset (optionally trimmed to `timeRange` and optionally filtered) to `destinationURL`.
    static func exportMedia(
        asset: AVAsset,
        to destinationURL: URL,
        quality: ExportQualityOption,
        timeRange: CMTimeRange? = nil,
        adjustments: VideoAdjustments? = nil
    ) async throws {
        let hasVisualChanges: Bool = {
            guard let adjustments else { return false }
            let rot = ((adjustments.rotationDegrees % 360) + 360) % 360
            return adjustments.hasColorFilterChanges || rot != 0 || adjustments.flipHorizontal || adjustments.flipVertical
        }()

        // Note: Passthrough cannot apply Core Image video compositions; upgrade preset if filters or orientation are active
        let effectivePreset: String
        if hasVisualChanges && (quality == .losslessPassthrough || quality == .losslessMP4Remux) {
            effectivePreset = AVAssetExportPresetHighestQuality
        } else {
            effectivePreset = quality.avPresetName
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: effectivePreset) else {
            throw MediaExportError.exportSessionCreationFailed
        }

        if let timeRange {
            session.timeRange = timeRange
        }

        if quality != .audioOnlyM4A,
           let adjustments,
           hasVisualChanges,
           let composition = try await VideoFilterPipeline.buildComposition(
               for: asset,
               adjustments: adjustments,
               includeOrientation: true
           ) {
            session.videoComposition = composition
        }

        let supportedTypes = session.supportedFileTypes
        let targetType: AVFileType
        if supportedTypes.contains(quality.preferredFileType) {
            targetType = quality.preferredFileType
        } else if let firstSupported = supportedTypes.first {
            targetType = firstSupported
        } else {
            targetType = quality.preferredFileType
        }

        let ext = destinationURL.pathExtension.isEmpty ? quality.fileExtension : destinationURL.pathExtension
        let (tempDir, tempURL) = makeSameVolumeTempURL(for: destinationURL, fileExtension: ext)
        defer {
            try? FileManager.default.removeItem(at: tempURL)
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        try await session.export(to: tempURL, as: targetType)
        try replaceOrMoveTempFile(from: tempURL, to: destinationURL)
    }

    /// QuickTime-style "Combine / Append Clips": concatenates multiple playlist items sequentially into one movie.
    static func mergeClips(
        urls: [URL],
        to destinationURL: URL
    ) async throws {
        let localURLs = urls.filter { $0.isFileURL }
        guard localURLs.count >= 2 else {
            throw MediaExportError.emptyPlaylistForMerge
        }

        var accessedURLs: [URL] = []
        defer {
            for url in accessedURLs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaExportError.exportSessionCreationFailed
        }
        let compAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var cursorTime = CMTime.zero
        var appliedTransform = false

        for url in localURLs {
            if url.startAccessingSecurityScopedResource() {
                accessedURLs.append(url)
            }

            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric && duration.seconds > 0 else { continue }
            let fullRange = CMTimeRange(start: .zero, duration: duration)

            if let sourceVideo = try await asset.loadTracks(withMediaType: .video).first {
                try compVideoTrack.insertTimeRange(fullRange, of: sourceVideo, at: cursorTime)
                if !appliedTransform {
                    compVideoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)
                    appliedTransform = true
                }
            }

            if let compAudioTrack,
               let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first {
                try? compAudioTrack.insertTimeRange(fullRange, of: sourceAudio, at: cursorTime)
            }

            cursorTime = CMTimeAdd(cursorTime, duration)
        }

        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw MediaExportError.exportSessionCreationFailed
        }

        let ext = destinationURL.pathExtension.isEmpty ? "mov" : destinationURL.pathExtension
        let (tempDir, tempURL) = makeSameVolumeTempURL(for: destinationURL, fileExtension: ext)
        defer {
            try? FileManager.default.removeItem(at: tempURL)
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        try await session.export(to: tempURL, as: .mov)
        try replaceOrMoveTempFile(from: tempURL, to: destinationURL)
    }

    nonisolated static func makeSameVolumeTempURL(
        for destinationURL: URL,
        fileExtension: String
    ) -> (tempDir: URL?, fileURL: URL) {
        let ext = fileExtension.isEmpty ? "tmp" : fileExtension
        let fileName = "vhs-out-\(UUID().uuidString).\(ext)"
        if let replacementDir = try? FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destinationURL,
            create: true
        ) {
            return (replacementDir, replacementDir.appendingPathComponent(fileName))
        }
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        return (nil, fallback)
    }

    nonisolated static func replaceOrMoveTempFile(from tempURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            do {
                try fm.moveItem(at: tempURL, to: destinationURL)
            } catch {
                // Cross-volume fallback when itemReplacementDirectory wasn't available
                try fm.copyItem(at: tempURL, to: destinationURL)
                try? fm.removeItem(at: tempURL)
            }
        }
    }

    // MARK: - Lossless In-Place Chapter Track Embedding (MP4 / M4V / MOV / 3GP)

    nonisolated static func supportsInPlaceChapterEmbedding(for url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return containerFileType(for: url) != nil
    }

    nonisolated static func containerFileType(for url: URL) -> AVFileType? {
        switch url.pathExtension.lowercased() {
        case "mov", "qt":
            return .mov
        case "mp4":
            return .mp4
        case "m4v":
            return .m4v
        case "3gp", "3gpp":
            return .mobile3GPP
        case "3g2":
            return .mobile3GPP2
        default:
            return nil
        }
    }

    /// Writes `chapters` directly into `fileURL` as a standard QuickTime / ISO chapter text track
    /// associated via `.chapterList` (`chap` atom), using 100% lossless bitstream passthrough (`outputSettings: nil`)
    /// so video and audio tracks are never re-encoded and existing chapter tracks are cleanly replaced.
    nonisolated static func writeChapters(
        _ chapters: [ChapterMarker],
        into fileURL: URL
    ) async throws {
        guard let fileType = containerFileType(for: fileURL) else {
            throw MediaExportError.unsupportedChapterContainer(fileURL.pathExtension)
        }

        let sourceAsset = AVURLAsset(url: fileURL)
        let assetDuration = try await sourceAsset.load(.duration)
        let allTracks = try await sourceAsset.load(.tracks)
        guard !allTracks.isEmpty else {
            throw MediaExportError.noActiveAsset
        }

        // Collect any existing chapter-associated track IDs so re-saving replaces rather than duplicates them.
        var existingChapterTrackIDs = Set<CMPersistentTrackID>()
        for track in allTracks {
            if let associated = try? await track.loadAssociatedTracks(ofType: .chapterList) {
                for chapterTrack in associated {
                    existingChapterTrackIDs.insert(chapterTrack.trackID)
                }
            }
        }

        let mediaTracks = allTracks.filter { !existingChapterTrackIDs.contains($0.trackID) }
        guard !mediaTracks.isEmpty else {
            throw MediaExportError.noActiveAsset
        }

        let ext = fileURL.pathExtension.isEmpty ? "mp4" : fileURL.pathExtension
        let (tempDir, tempOutputURL) = makeSameVolumeTempURL(for: fileURL, fileExtension: ext)
        defer {
            try? FileManager.default.removeItem(at: tempOutputURL)
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        struct PassthroughChannel: @unchecked Sendable {
            let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            let receiver: AVAssetWriterInput.SampleBufferReceiver
        }

        let reader = try AVAssetReader(asset: sourceAsset)
        let writer = try AVAssetWriter(outputURL: tempOutputURL, fileType: fileType)
        writer.metadata = (try? await sourceAsset.load(.metadata)) ?? []

        var passthroughChannels: [PassthroughChannel] = []
        var primaryAssociationInput: AVAssetWriterInput?
        var firstAddedWriterInput: AVAssetWriterInput?
        var minTrackStart: CMTime?

        for track in mediaTracks {
            let formatDescriptions = try await track.load(.formatDescriptions)
            let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(readerOutput) else { continue }

            let writerInput = AVAssetWriterInput(
                mediaType: track.mediaType,
                outputSettings: nil,
                sourceFormatHint: formatDescriptions.first
            )

            if let timeRange = try? await track.load(.timeRange),
               timeRange.start.isNumeric,
               timeRange.start.seconds.isFinite,
               timeRange.start.seconds >= 0 {
                if let currentMin = minTrackStart {
                    if CMTimeCompare(timeRange.start, currentMin) < 0 {
                        minTrackStart = timeRange.start
                    }
                } else {
                    minTrackStart = timeRange.start
                }
            }
            if let transform = try? await track.load(.preferredTransform) {
                writerInput.transform = transform
            }
            if let timescale = try? await track.load(.naturalTimeScale), timescale > 0 {
                writerInput.mediaTimeScale = timescale
            }
            if let languageCode = try? await track.load(.languageCode) {
                writerInput.languageCode = languageCode
            }
            if let extendedTag = try? await track.load(.extendedLanguageTag) {
                writerInput.extendedLanguageTag = extendedTag
            }
            if let isEnabled = try? await track.load(.isEnabled) {
                writerInput.marksOutputTrackAsEnabled = isEnabled
            }

            guard writer.canAdd(writerInput) else { continue }
            let provider = reader.outputProvider(for: readerOutput)
            let receiver = writer.inputReceiver(for: writerInput)
            passthroughChannels.append(PassthroughChannel(provider: provider, receiver: receiver))

            if firstAddedWriterInput == nil {
                firstAddedWriterInput = writerInput
            }
            if track.mediaType == .video && primaryAssociationInput?.mediaType != .video {
                primaryAssociationInput = writerInput
            } else if primaryAssociationInput == nil && track.mediaType == .audio {
                primaryAssociationInput = writerInput
            }
        }

        guard !passthroughChannels.isEmpty else {
            throw MediaExportError.chapterWriteFailed("No compatible media tracks could be copied.")
        }

        struct ChapterChannel: @unchecked Sendable {
            let receiver: AVAssetWriterInput.SampleBufferReceiver
            let formatDescription: CMTextFormatDescription
        }

        var chapterChannel: ChapterChannel?

        if !chapters.isEmpty {
            guard let baseInput = primaryAssociationInput ?? firstAddedWriterInput,
                  let textFormat = createChapterTextFormatDescription() else {
                throw MediaExportError.chapterWriteFailed("Could not initialize QuickTime/ISO chapter track format.")
            }
            let input = AVAssetWriterInput(
                mediaType: .text,
                outputSettings: nil,
                sourceFormatHint: textFormat
            )
            input.marksOutputTrackAsEnabled = false
            input.languageCode = "eng"
            input.extendedLanguageTag = "en"

            guard writer.canAdd(input) else {
                throw MediaExportError.unsupportedChapterContainer(fileURL.pathExtension)
            }
            let receiver = writer.inputReceiver(for: input)
            if baseInput.canAddTrackAssociation(
                withTrackOf: input,
                type: AVAssetTrack.AssociationType.chapterList.rawValue
            ) {
                baseInput.addTrackAssociation(
                    withTrackOf: input,
                    type: AVAssetTrack.AssociationType.chapterList.rawValue
                )
            }
            chapterChannel = ChapterChannel(receiver: receiver, formatDescription: textFormat)
        }

        let sessionStart = minTrackStart ?? .zero
        let sessionStartSeconds = (sessionStart.isNumeric && sessionStart.seconds.isFinite) ? max(0, sessionStart.seconds) : 0

        try reader.start()
        try writer.start()
        writer.startSession(atSourceTime: sessionStart)

        // Interleave all media tracks AND the chapter track concurrently so AVAssetWriter never stalls waiting on another track.
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for channel in passthroughChannels {
                    group.addTask {
                        while let sample = try await channel.provider.next() {
                            try Task.checkCancellation()
                            try await channel.receiver.append(sample)
                        }
                        channel.receiver.finish()
                    }
                }

                if let chapterChannel {
                    let sorted = chapters.sorted { $0.startTime < $1.startTime }
                    let rawTotal = (assetDuration.isNumeric && assetDuration.seconds > 0) ? assetDuration.seconds : 0
                    let totalDuration = max(rawTotal, (sorted.last?.startTime ?? 0) + 1.0)

                    group.addTask {
                        var minAllowedStart = sessionStartSeconds
                        for index in sorted.indices {
                            try Task.checkCancellation()
                            let title = sorted[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
                            let resolvedTitle = title.isEmpty ? "Chapter \(index + 1)" : title
                            let start = max(minAllowedStart, sessionStartSeconds + max(0, sorted[index].startTime))
                            let nextStart: Double
                            if index + 1 < sorted.count {
                                nextStart = max(start + 0.05, sessionStartSeconds + sorted[index + 1].startTime)
                            } else {
                                nextStart = max(start + 0.05, sessionStartSeconds + totalDuration)
                            }
                            let sampleDuration = max(0.05, nextStart - start)
                            minAllowedStart = start + 0.05

                            if let sampleBuffer = createChapterSampleBuffer(
                                title: resolvedTitle,
                                startSeconds: start,
                                durationSeconds: sampleDuration,
                                formatDescription: chapterChannel.formatDescription
                            ) {
                                try await chapterChannel.receiver.append(CMReadySampleBuffer(unsafeBuffer: sampleBuffer))
                            }
                        }
                        chapterChannel.receiver.finish()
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
            throw reader.error ?? MediaExportError.chapterWriteFailed("Failed while reading video stream.")
        }
        guard writer.status == .completed else {
            throw writer.error ?? MediaExportError.chapterWriteFailed("Asset writer ended with status \(writer.status.rawValue).")
        }

        try replaceOrStreamCopy(from: tempOutputURL, to: fileURL)
    }

    nonisolated private static func createChapterTextFormatDescription() -> CMTextFormatDescription? {
        // Standard 60-byte big-endian QuickTime / ISO TextDescription header ('text', dataRefIndex = 1).
        var descBytes = [UInt8](repeating: 0, count: 60)
        descBytes[3] = 60
        descBytes[4] = 0x74 // 't'
        descBytes[5] = 0x65 // 'e'
        descBytes[6] = 0x78 // 'x'
        descBytes[7] = 0x74 // 't'
        descBytes[15] = 1

        var formatDescription: CMTextFormatDescription?
        let status = descBytes.withUnsafeBufferPointer { ptr -> OSStatus in
            guard let baseAddress = ptr.baseAddress else { return -1 }
            return CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: kCFAllocatorDefault,
                bigEndianTextDescriptionData: baseAddress,
                size: descBytes.count,
                flavor: nil,
                mediaType: kCMMediaType_Text,
                formatDescriptionOut: &formatDescription
            )
        }
        return status == noErr ? formatDescription : nil
    }

    nonisolated private static func createChapterSampleBuffer(
        title: String,
        startSeconds: Double,
        durationSeconds: Double,
        formatDescription: CMTextFormatDescription
    ) -> CMSampleBuffer? {
        let utf8 = Array(title.utf8.prefix(4096))
        var payload = [UInt8]()
        payload.reserveCapacity(2 + utf8.count)
        payload.append(UInt8((utf8.count >> 8) & 0xFF))
        payload.append(UInt8(utf8.count & 0xFF))
        payload.append(contentsOf: utf8)

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payload.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payload.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            return nil
        }

        let copyStatus = payload.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: payload.count
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            return nil
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: durationSeconds, preferredTimescale: 600),
            presentationTimeStamp: CMTime(seconds: startSeconds, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleSize = payload.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return sampleStatus == noErr ? sampleBuffer : nil
    }

    /// Replaces `destinationURL` with `sourceTempURL`. Uses atomic `replaceItemAt` when parent folder access
    /// is granted, and seamlessly falls back to chunked `FileHandle` overwrite under single-file App Sandbox scope.
    nonisolated private static func replaceOrStreamCopy(from sourceTempURL: URL, to destinationURL: URL) throws {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceTempURL.path(percentEncoded: false)),
              let size = attrs[.size] as? Int64,
              size > 0 else {
            throw MediaExportError.chapterWriteFailed("Generated temporary file was empty.")
        }

        do {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: sourceTempURL)
            return
        } catch {
            let readerHandle = try FileHandle(forReadingFrom: sourceTempURL)
            defer { try? readerHandle.close() }

            let writerHandle = try FileHandle(forWritingTo: destinationURL)
            defer { try? writerHandle.close() }

            try writerHandle.truncate(atOffset: 0)
            let chunkSize = 1_048_576
            while let chunk = try readerHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                try writerHandle.write(contentsOf: chunk)
            }
            try writerHandle.synchronize()
            try? FileManager.default.removeItem(at: sourceTempURL)
        }
    }

    /// Extracts rich technical metadata for QuickTime's Movie Inspector (`⌘I`).
    static func inspectAsset(_ asset: AVAsset, url: URL) async -> MediaTechnicalInfo {
        var info = MediaTechnicalInfo()
        info.fileName = url.isFileURL ? url.lastPathComponent : url.absoluteString
        info.formatContainer = url.pathExtension.isEmpty
            ? (url.isFileURL ? "Media Container" : "Network Stream")
            : url.pathExtension.uppercased()

        if url.isFileURL,
           let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let bytes = values.fileSize {
            info.fileSizeDescription = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        } else if !url.isFileURL {
            info.fileSizeDescription = "Live / Remote Stream"
        }

        if let duration = try? await asset.load(.duration), duration.isNumeric {
            info.durationDescription = TimeFormatter.string(from: duration.seconds)
        }

        // Video Track Inspection
        if let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first {
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
            let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
            let displayWidth = abs(transformedRect.width)
            let displayHeight = abs(transformedRect.height)
            info.naturalSize = CGSize(width: displayWidth, height: displayHeight)
            if displayWidth > 0 && displayHeight > 0 {
                info.resolutionDescription = "\(Int(displayWidth.rounded())) × \(Int(displayHeight.rounded()))"
            }

            if let fps = try? await videoTrack.load(.nominalFrameRate), fps > 0 {
                info.nominalFPS = Double(fps)
            }

            if let dataRate = try? await videoTrack.load(.estimatedDataRate), dataRate > 0 {
                let mbps = Double(dataRate) / 1_000_000.0
                if mbps >= 1.0 {
                    info.videoBitrateDescription = String(format: "%.2f Mbps", mbps)
                } else {
                    info.videoBitrateDescription = String(format: "%.0f kbps", Double(dataRate) / 1000.0)
                }
            }

            if let descriptions = try? await videoTrack.load(.formatDescriptions),
               let firstDesc = descriptions.first {
                let subType = CMFormatDescriptionGetMediaSubType(firstDesc)
                info.videoCodec = humanReadableCodecName(fourCC: subType)

                let characteristics = (try? await videoTrack.load(.mediaCharacteristics)) ?? []
                let hasHDR = characteristics.contains(.containsHDRVideo)
                info.isHDR = hasHDR
                if let extensions = CMFormatDescriptionGetExtensions(firstDesc) as? [String: Any] {
                    let primaries = extensions[kCVImageBufferColorPrimariesKey as String] as? String
                    let transfer = extensions[kCVImageBufferTransferFunctionKey as String] as? String
                    if let primaries {
                        info.colorProfileDescription = hasHDR ? "\(primaries) (HDR)" : primaries
                    } else if let transfer {
                        info.colorProfileDescription = transfer
                    } else {
                        info.colorProfileDescription = hasHDR ? "HDR" : "SDR (Rec.709)"
                    }
                } else {
                    info.colorProfileDescription = hasHDR ? "HDR" : "Standard Dynamic Range"
                }
            }
        }

        // Audio Track Inspection
        if let audioTrack = (try? await asset.loadTracks(withMediaType: .audio))?.first,
           let descriptions = try? await audioTrack.load(.formatDescriptions),
           let firstAudioDesc = descriptions.first {
            let subType = CMFormatDescriptionGetMediaSubType(firstAudioDesc)
            info.audioCodec = humanReadableCodecName(fourCC: subType)

            if let basicDesc = CMAudioFormatDescriptionGetStreamBasicDescription(firstAudioDesc)?.pointee {
                if basicDesc.mSampleRate > 0 {
                    info.audioSampleRateDescription = String(format: "%.1f kHz", basicDesc.mSampleRate / 1000.0)
                }
                let channels = basicDesc.mChannelsPerFrame
                switch channels {
                case 1:
                    info.audioChannelsDescription = "Mono (1.0)"
                case 2:
                    info.audioChannelsDescription = "Stereo (2.0)"
                case 6:
                    info.audioChannelsDescription = "5.1 Surround"
                case 8:
                    info.audioChannelsDescription = "7.1 Surround"
                default:
                    info.audioChannelsDescription = "\(channels) Channels"
                }
            }
        }

        return info
    }

    private static func humanReadableCodecName(fourCC: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((fourCC >> 24) & 0xFF),
            UInt8((fourCC >> 16) & 0xFF),
            UInt8((fourCC >> 8) & 0xFF),
            UInt8(fourCC & 0xFF)
        ]
        let code = (String(bytes: bytes, encoding: .macOSRoman) ?? String(bytes: bytes, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch code {
        case "avc1", "avc3":
            return "H.264 (AVC)"
        case "hvc1", "hev1":
            return "HEVC (H.265)"
        case "av01":
            return "AV1"
        case "vp09":
            return "VP9"
        case "ap4h":
            return "Apple ProRes 4444"
        case "apch":
            return "Apple ProRes 422 HQ"
        case "apcn":
            return "Apple ProRes 422"
        case "apcs":
            return "Apple ProRes 422 LT"
        case "apco":
            return "Apple ProRes 422 Proxy"
        case "mp4a":
            return "AAC"
        case "alac":
            return "Apple Lossless (ALAC)"
        case "flac":
            return "FLAC"
        case "ac-3":
            return "Dolby Digital (AC-3)"
        case "ec-3":
            return "Dolby Digital Plus (E-AC-3)"
        case "Opus", "opus":
            return "Opus"
        case "lpcm":
            return "Linear PCM"
        default:
            return code.isEmpty ? "Unknown" : code
        }
    }
}
