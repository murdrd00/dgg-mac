import SwiftUI
import AVFoundation

/// Where an `AV1Player`'s pictures show. Sits in the same place as the
/// AVPlayer's surface for that slot, and is empty unless an AV1 stream plays.
struct AV1VideoView: NSViewRepresentable {
    let player: AV1Player

    final class Surface: NSView {
        var hosted: CALayer?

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
        return v
    }

    func updateNSView(_ v: Surface, context: Context) {}
}
