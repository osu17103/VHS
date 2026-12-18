import Foundation
import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum MediaExportError: LocalizedError {
    case noActiveAsset
    case exportSessionCreationFailed
    case emptyPlaylistForMerge
    case imageEncodingFailed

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
        // Remove existing file at destination if user confirmed overwrite in NSSavePanel
        if FileManager.default.fileExists(atPath: destinationURL.path()) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        // Note: Passthrough cannot apply Core Image video compositions; upgrade preset if filters are active
        let effectivePreset: String
        if let adjustments, adjustments.hasColorFilterChanges, quality == .losslessPassthrough {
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
           adjustments.hasColorFilterChanges,
           let composition = try await VideoFilterPipeline.buildComposition(for: asset, adjustments: adjustments) {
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

        try await session.export(to: destinationURL, as: targetType)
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
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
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

        if FileManager.default.fileExists(atPath: destinationURL.path()) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw MediaExportError.exportSessionCreationFailed
        }

        try await session.export(to: destinationURL, as: .mov)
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
        let chars: [CChar] = [
            CChar((fourCC >> 24) & 0xFF),
            CChar((fourCC >> 16) & 0xFF),
            CChar((fourCC >> 8) & 0xFF),
            CChar(fourCC & 0xFF),
            0
        ]
        let code = String(cString: chars).trimmingCharacters(in: .whitespaces)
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
