import AppKit
import AVFoundation
import Foundation
import Observation
import os

/// Generates and caches YouTube-style scrub-bar hover thumbnails with low latency and zero main-thread stalls.
@Observable
final class TimelineThumbnailService {
    private(set) var currentPreviewImage: NSImage?
    private(set) var currentPreviewBucket: Int?
    private(set) var isGeneratingPreview = false

    @ObservationIgnored private var activeMediaKey: String?
    @ObservationIgnored private var generator: AVAssetImageGenerator?
    @ObservationIgnored private var activeMediaURL: URL?
    @ObservationIgnored private var cache: [Int: NSImage] = [:]
    @ObservationIgnored private var cacheOrder: [Int] = []
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var pendingBucket: Int?

    private let maxCachedFrames = 160

    func configure(asset: AVAsset?, mediaURL: URL?) {
        let newKey = mediaURL.map { MediaProfileStore.canonicalKey(for: $0) }
        guard newKey != activeMediaKey || ((asset == nil) != (generator == nil)) else { return }

        reset()
        activeMediaKey = newKey
        activeMediaURL = mediaURL

        if let asset {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 260, height: 148)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.45, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.45, preferredTimescale: 600)
            self.generator = gen
        }
    }

    func reset() {
        requestTask?.cancel()
        requestTask = nil
        pendingBucket = nil
        generator?.cancelAllCGImageGeneration()
        generator = nil
        activeMediaKey = nil
        activeMediaURL = nil
        cache.removeAll()
        cacheOrder.removeAll()
        currentPreviewImage = nil
        currentPreviewBucket = nil
        isGeneratingPreview = false
    }

    func clearHover() {
        requestTask?.cancel()
        requestTask = nil
        pendingBucket = nil
        isGeneratingPreview = false
    }

    /// Requests a preview frame near `seconds`, returning immediately from cache when available.
    func requestThumbnail(at seconds: Double, duration: Double, customFFmpegPath: String = "") {
        guard duration > 0, seconds.isFinite else { return }
        let clamped = min(max(0, seconds), max(0, duration - 0.05))
        // Quantize to ~0.5s buckets for short clips, or ~2s buckets for feature-length videos.
        let bucketStep: Double = duration > 1800 ? 2.0 : (duration > 300 ? 1.0 : 0.5)
        let bucket = Int((clamped / bucketStep).rounded())
        let targetSeconds = min(max(0, Double(bucket) * bucketStep), max(0, duration - 0.05))

        if let cached = cache[bucket] {
            requestTask?.cancel()
            requestTask = nil
            pendingBucket = nil
            touchLRU(bucket: bucket)
            currentPreviewImage = cached
            currentPreviewBucket = bucket
            isGeneratingPreview = false
            return
        }

        // Keep scrubbing visually fluid by showing the nearest cached frame while decoding.
        if let nearby = nearestCachedImage(to: bucket, maxDistance: 4) {
            currentPreviewImage = nearby.image
            currentPreviewBucket = nearby.bucket
        }

        guard pendingBucket != bucket else { return }
        requestTask?.cancel()
        pendingBucket = bucket
        isGeneratingPreview = true

        let gen = generator
        let url = activeMediaURL
        let mediaKey = activeMediaKey

        requestTask = Task { [weak self] in
            // Tiny debounce so whipping the cursor across the bar doesn't queue dozens of decodes.
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }

            var produced: NSImage?
            if let gen {
                let cmTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
                if let cgImage = try? await gen.image(at: cmTime).image {
                    produced = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    )
                }
            } else if let url, url.isFileURL,
                      let ffmpegURL = RemuxAndClipService.resolveFFmpegBinary(customPath: customFFmpegPath) {
                produced = await Self.extractFFmpegThumbnail(
                    ffmpegURL: ffmpegURL,
                    mediaURL: url,
                    seconds: targetSeconds
                )
            }

            guard !Task.isCancelled, let self, self.activeMediaKey == mediaKey else { return }
            self.pendingBucket = nil
            self.isGeneratingPreview = false
            if let produced {
                self.storeInCache(image: produced, bucket: bucket)
                self.currentPreviewImage = produced
                self.currentPreviewBucket = bucket
            }
        }
    }

    private func touchLRU(bucket: Int) {
        if let idx = cacheOrder.firstIndex(of: bucket) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(bucket)
    }

    private func nearestCachedImage(to bucket: Int, maxDistance: Int) -> (bucket: Int, image: NSImage)? {
        for delta in 1...maxDistance {
            if let img = cache[bucket - delta] {
                return (bucket - delta, img)
            }
            if let img = cache[bucket + delta] {
                return (bucket + delta, img)
            }
        }
        return nil
    }

    private func storeInCache(image: NSImage, bucket: Int) {
        touchLRU(bucket: bucket)
        if cacheOrder.count > maxCachedFrames, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cache[bucket] = image
    }

    nonisolated private static func extractFFmpegThumbnail(
        ffmpegURL: URL,
        mediaURL: URL,
        seconds: Double
    ) async -> NSImage? {
        let activeProcess = OSAllocatedUnfairLock<Process?>(initialState: nil)

        let worker = Task.detached(priority: .utility) { () -> NSImage? in
            guard !Task.isCancelled else { return nil }
            let accessed = mediaURL.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    mediaURL.stopAccessingSecurityScopedResource()
                }
            }

            let process = Process()
            process.executableURL = ffmpegURL
            process.arguments = [
                "-nostdin",
                "-ss", String(format: "%.2f", seconds),
                "-i", mediaURL.path(percentEncoded: false),
                "-frames:v", "1",
                "-vf", "scale=256:-2",
                "-f", "image2pipe",
                "-vcodec", "mjpeg",
                "-q:v", "5",
                "-"
            ]
            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                activeProcess.withLock { $0 = process }
                if Task.isCancelled {
                    process.terminate()
                }
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                activeProcess.withLock { $0 = nil }
                guard !Task.isCancelled, process.terminationStatus == 0, !data.isEmpty else { return nil }
                return NSImage(data: data)
            } catch {
                activeProcess.withLock { $0 = nil }
                return nil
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
