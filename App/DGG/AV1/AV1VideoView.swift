import SwiftUI
import AVFoundation

/// Where an `AV1Player`'s pictures show. Sits in the same place as the
/// AVPlayer's surface for that slot, and is empty unless an AV1 stream plays.
struct AV1VideoView: NSViewRepresentable {
    let player: AV1Player
    var cropsBars = false
    var onCrop: (CGRect?, CGSize) -> Void = { _, _ in }

    final class Surface: NSView {
        var hosted: CALayer?
        let bars = BarDetector()
        var onCrop: (CGRect?, CGSize) -> Void = { _, _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        player.displayLayer.removeFromSuperlayer()
        v.layer?.addSublayer(player.displayLayer)
        v.hosted = player.displayLayer
        v.onCrop = onCrop
        v.bars.onChange = { [weak v] in
            guard let v else { return }
            v.onCrop(v.bars.crop, v.bars.frameSize)
        }
        v.bars.watch(av1: player, enabled: cropsBars)
        return v
    }

    func updateNSView(_ v: Surface, context: Context) {
        v.onCrop = onCrop
        v.bars.watch(av1: player, enabled: cropsBars)
    }

    static func dismantleNSView(_ v: Surface, coordinator: ()) {
        v.bars.watch(av1: nil, enabled: false)
    }
}
