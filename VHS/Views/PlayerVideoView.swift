import SwiftUI
import AVKit

/// Wraps `AVPlayerView` with its built-in controls hidden; all controls are custom SwiftUI.
struct PlayerVideoView: NSViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspect

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.videoGravity = gravity
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
        if view.videoGravity != gravity {
            view.videoGravity = gravity
        }
    }
}
