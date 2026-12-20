import AppKit
import AVFoundation
import AVKit
import Observation
import SwiftUI

/// Bridges native macOS Picture-in-Picture (`AVPictureInPictureController`) to SwiftUI controls.
@MainActor
@Observable
final class PiPControllerBridge: NSObject, AVPictureInPictureControllerDelegate {
    private(set) var isPiPPossible = false
    private(set) var isPiPActive = false

    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var possibilityObservation: NSKeyValueObservation?
    @ObservationIgnored private var activeObservation: NSKeyValueObservation?
    @ObservationIgnored private weak var attachedLayer: AVPlayerLayer?

    func attach(to playerLayer: AVPlayerLayer) {
        guard attachedLayer !== playerLayer else { return }
        attachedLayer = playerLayer
        possibilityObservation?.invalidate()
        activeObservation?.invalidate()
        possibilityObservation = nil
        activeObservation = nil
        controller?.delegate = nil
        controller = nil

        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let pip = AVPictureInPictureController(playerLayer: playerLayer) else {
            Task { @MainActor [weak self] in
                guard let self, self.attachedLayer === playerLayer else { return }
                self.isPiPPossible = false
                self.isPiPActive = false
            }
            return
        }

        pip.delegate = self
        self.controller = pip

        possibilityObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            let possible = ctrl.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                self?.isPiPPossible = possible
            }
        }
        activeObservation = pip.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] ctrl, _ in
            let active = ctrl.isPictureInPictureActive
            Task { @MainActor [weak self] in
                self?.isPiPActive = active
            }
        }
    }

    func detach(from playerLayer: AVPlayerLayer) {
        guard attachedLayer === playerLayer else { return }
        stopPiPIfActive()
        possibilityObservation?.invalidate()
        activeObservation?.invalidate()
        possibilityObservation = nil
        activeObservation = nil
        controller?.delegate = nil
        controller = nil
        attachedLayer = nil
        Task { @MainActor [weak self] in
            guard let self, self.attachedLayer == nil else { return }
            self.isPiPPossible = false
            self.isPiPActive = false
        }
    }

    func togglePiP() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    func stopPiPIfActive() {
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = true
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = false
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.isPiPActive = false
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
            completionHandler(true)
        }
    }
}

/// Layer-backed `AVPlayerLayer` host view supporting Apple Silicon hardware decoding, HDR/EDR, and native macOS Picture-in-Picture.
final class AVPlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer = playerLayer
        wantsLayer = true
        playerLayer.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Wraps `AVPlayerLayerHostView` for hardware-accelerated playback and Picture-in-Picture integration.
struct PlayerVideoView: NSViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspect
    var pipBridge: PiPControllerBridge?

    func makeNSView(context: Context) -> AVPlayerLayerHostView {
        let view = AVPlayerLayerHostView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        pipBridge?.attach(to: view.playerLayer)
        return view
    }

    func updateNSView(_ view: AVPlayerLayerHostView, context: Context) {
        if view.playerLayer.player !== player {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.playerLayer.player = player
            CATransaction.commit()
        }
        if view.playerLayer.videoGravity != gravity {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.playerLayer.videoGravity = gravity
            CATransaction.commit()
        }
        pipBridge?.attach(to: view.playerLayer)
    }

    static func dismantleNSView(_ view: AVPlayerLayerHostView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}
