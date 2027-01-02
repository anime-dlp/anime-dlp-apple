import AVFoundation
import SwiftUI

#if os(macOS)
import AppKit

final class ShortsPlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        playerLayer.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct ShortsVideoLayerView: NSViewRepresentable {
    let player: AVPlayer
    let shouldCropToVertical: Bool

    func makeNSView(context: Context) -> ShortsPlayerNSView {
        let view = ShortsPlayerNSView(frame: .zero)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = shouldCropToVertical ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateNSView(_ nsView: ShortsPlayerNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        let targetGravity: AVLayerVideoGravity = shouldCropToVertical ? .resizeAspectFill : .resizeAspect
        if nsView.playerLayer.videoGravity != targetGravity {
            nsView.playerLayer.videoGravity = targetGravity
        }
    }
}
#else
import UIKit

final class ShortsPlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        playerLayer.backgroundColor = UIColor.black.cgColor
        playerLayer.masksToBounds = true
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct ShortsVideoLayerView: UIViewRepresentable {
    let player: AVPlayer
    let shouldCropToVertical: Bool

    func makeUIView(context: Context) -> ShortsPlayerUIView {
        let view = ShortsPlayerUIView(frame: .zero)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = shouldCropToVertical ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: ShortsPlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        let targetGravity: AVLayerVideoGravity = shouldCropToVertical ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != targetGravity {
            uiView.playerLayer.videoGravity = targetGravity
        }
    }
}
#endif
