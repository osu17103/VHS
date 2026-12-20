import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

nonisolated enum VideoFilterPipeline {
    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false
    ])

    /// Builds a GPU-accelerated `AVVideoComposition` applying Core Image video EQ & presets,
    /// and optionally baking flip/rotation orientation for exports.
    /// Returns `nil` when no requested adjustments are active so native hardware overlay path is used.
    static func buildComposition(
        for asset: AVAsset,
        adjustments: VideoAdjustments,
        includeOrientation: Bool = false
    ) async throws -> AVVideoComposition? {
        let normalizedRotation = ((adjustments.rotationDegrees % 360) + 360) % 360
        let hasOrientation = includeOrientation && (
            normalizedRotation != 0 || adjustments.flipHorizontal || adjustments.flipVertical
        )
        guard adjustments.hasColorFilterChanges || hasOrientation else {
            return nil
        }

        let snapshot = adjustments
        let context = sharedCIContext

        let baseComposition = try await AVVideoComposition(applyingFiltersTo: asset) { parameters in
            var result = parameters.sourceImage
            if snapshot.hasColorFilterChanges {
                result = applyFilters(to: result, adjustments: snapshot)
                    .cropped(to: parameters.sourceImage.extent)
            }
            if hasOrientation {
                result = applyOrientation(to: result, adjustments: snapshot)
                // Re-anchor origin to (0, 0) for export renderSize alignment
                let extent = result.extent
                if extent.origin.x != 0 || extent.origin.y != 0 {
                    result = result.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                }
            }
            return AVCIImageFilteringResult(resultImage: result, ciContext: context)
        }

        if hasOrientation && (normalizedRotation == 90 || normalizedRotation == 270),
           let mutable = baseComposition.mutableCopy() as? AVMutableVideoComposition {
            mutable.renderSize = CGSize(width: baseComposition.renderSize.height, height: baseComposition.renderSize.width)
            return mutable
        }

        return baseComposition
    }

    /// Applies the active Core Image filter chain to a single `CIImage` frame (used by both live video and snapshots).
    static func applyFilters(to sourceImage: CIImage, adjustments: VideoAdjustments) -> CIImage {
        var working = sourceImage

        // 1. Preset Look
        switch adjustments.preset {
        case .none:
            break
        case .cinemaWarm:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = working
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5400, y: -8)
            if let out = temp.outputImage {
                working = out
            }
            let vignette = CIFilter.vignette()
            vignette.inputImage = working
            vignette.intensity = 0.45
            vignette.radius = 1.4
            if let out = vignette.outputImage {
                working = out
            }
        case .coolNoir:
            let noir = CIFilter.photoEffectNoir()
            noir.inputImage = working
            if let out = noir.outputImage {
                working = out
            }
        case .vividHDR:
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = working
            vibrance.amount = 0.55
            if let out = vibrance.outputImage {
                working = out
            }
        case .monoContrast:
            let mono = CIFilter.photoEffectMono()
            mono.inputImage = working
            if let out = mono.outputImage {
                working = out
            }
            let controls = CIFilter.colorControls()
            controls.inputImage = working
            controls.contrast = 1.18
            if let out = controls.outputImage {
                working = out
            }
        case .nightComfort:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = working
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 4500, y: 0)
            if let out = temp.outputImage {
                working = out
            }
        }

        // 2. Exposure
        if abs(adjustments.exposureEV) > 0.001 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = working
            exposure.ev = Float(adjustments.exposureEV)
            if let out = exposure.outputImage {
                working = out
            }
        }

        // 3. Color Controls (Brightness, Contrast, Saturation)
        if abs(adjustments.brightness) > 0.001 ||
            abs(adjustments.contrast - 1.0) > 0.001 ||
            abs(adjustments.saturation - 1.0) > 0.001 {
            let controls = CIFilter.colorControls()
            controls.inputImage = working
            controls.brightness = Float(adjustments.brightness)
            controls.contrast = Float(adjustments.contrast)
            controls.saturation = Float(adjustments.saturation)
            if let out = controls.outputImage {
                working = out
            }
        }

        // 4. Gamma
        if abs(adjustments.gamma - 1.0) > 0.001 {
            let gamma = CIFilter.gammaAdjust()
            gamma.inputImage = working
            // Invert perception so higher gamma slider brightens midtones like IINA
            gamma.power = Float(1.0 / max(0.2, adjustments.gamma))
            if let out = gamma.outputImage {
                working = out
            }
        }

        // 5. Hue Rotation
        if abs(adjustments.hueDegrees) > 0.1 {
            let hue = CIFilter.hueAdjust()
            hue.inputImage = working
            hue.angle = Float(adjustments.hueDegrees * .pi / 180.0)
            if let out = hue.outputImage {
                working = out
            }
        }

        // 6. Sharpness (clamped to extent to avoid dark 1px border artifacts)
        if adjustments.sharpness > 0.001 {
            let originalExtent = working.extent
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = working.clampedToExtent()
            sharpen.sharpness = Float(adjustments.sharpness)
            if let out = sharpen.outputImage {
                working = out.cropped(to: originalExtent)
            }
        }

        return working
    }

    static func applyOrientation(to sourceImage: CIImage, adjustments: VideoAdjustments) -> CIImage {
        var ciImage = sourceImage
        if adjustments.flipHorizontal {
            let extent = ciImage.extent
            ciImage = ciImage
                .transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.maxX + extent.minX, y: 0))
        }
        if adjustments.flipVertical {
            let extent = ciImage.extent
            ciImage = ciImage
                .transformed(by: CGAffineTransform(scaleX: 1, y: -1))
                .transformed(by: CGAffineTransform(translationX: 0, y: extent.maxY + extent.minY))
        }

        let normalizedRotation = ((adjustments.rotationDegrees % 360) + 360) % 360
        switch normalizedRotation {
        case 90:
            ciImage = ciImage.oriented(.right)
        case 180:
            ciImage = ciImage.oriented(.down)
        case 270:
            ciImage = ciImage.oriented(.left)
        default:
            break
        }
        return ciImage
    }

    static func renderCGImage(from cgImage: CGImage, adjustments: VideoAdjustments) -> CGImage {
        var ciImage = CIImage(cgImage: cgImage)
        if adjustments.hasColorFilterChanges {
            ciImage = applyFilters(to: ciImage, adjustments: adjustments)
                .cropped(to: ciImage.extent)
        }
        ciImage = applyOrientation(to: ciImage, adjustments: adjustments)
        return sharedCIContext.createCGImage(ciImage, from: ciImage.extent) ?? cgImage
    }
}
