import SwiftUI
import AVKit

/// A bare video surface: no scrubber, no transport controls, no Now Playing UI.
///
/// `VideoPlayer` always brings AVKit's playback controls, which are meaningless
/// for a live stream — there is nothing to seek to. This wraps an
/// `AVPlayerLayer` directly so the picture is all you get.
struct LivePlayerView: NSViewRepresentable {

    let player: AVPlayer
    /// The one on screen, and so the one Picture in Picture should take.
    var isCurrent = true
    /// Whether minimizing the window or hiding the app should float the video.
    var pipOnLeave = false
    /// Each increase toggles Picture in Picture on the current player.
    var pipRequest = 0
    var onPipChange: (Bool) -> Void = { _ in }
    /// Look for black bars burned into the stream, like 4:3 sent as 16:9.
    var cropsBars = false
    /// The picture inside any bars, as a fraction of the frame, and the frame's size.
    var onCrop: (CGRect?, CGSize) -> Void = { _, _ in }
    /// Whether a frame is actually ready to show. "Playing" can come first,
    /// and swapping to a player at that point shows nothing.
    var onDisplayReady: (Bool) -> Void = { _ in }

    final class Surface: NSView, AVPictureInPictureControllerDelegate {
        let playerLayer = AVPlayerLayer()
        var onDisplayReady: (Bool) -> Void = { _ in }
        var onPipChange: (Bool) -> Void = { _ in }
        var pip: AVPictureInPictureController?
        var seenRequest = 0
        var floatsOnLeave = false
        var isCurrent = true
        let bars = BarDetector()
        var onCrop: (CGRect?, CGSize) -> Void = { _, _ in }
        private var readyObserver: NSKeyValueObservation?
        private var leaveObservers: [NSObjectProtocol] = []

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("not supported") }

        override func makeBackingLayer() -> CALayer { playerLayer }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func setUpPip() {
            guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
            let controller = AVPictureInPictureController(
                contentSource: .init(playerLayer: playerLayer))
            // Live: there's nowhere to seek to, so no skip buttons either.
            controller.requiresLinearPlayback = true
            controller.delegate = self
            pip = controller
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
            onPipChange(true)
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
            floatedOnLeave = false
            onPipChange(false)
        }

        func pictureInPictureController(_ c: AVPictureInPictureController,
                                        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
                                        completion: @escaping (Bool) -> Void) {
            // Coming back from the floating picture brings the window back too.
            window?.deminiaturize(nil)
            NSApp.activate()
            completion(true)
        }

        /// AVPlayer picks its quality to suit the layer, going by this scale. Left
        /// alone it counts points as pixels and settles on a soft picture.
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            playerLayer.contentsScale = window?.backingScaleFactor ?? 2
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            playerLayer.contentsScale = window?.backingScaleFactor ?? 2
            leaveObservers.forEach(NotificationCenter.default.removeObserver)
            leaveObservers = []
            guard let window else { return }
            let nc = NotificationCenter.default
            let float: (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.floatIfLeaving() }
            }
            let back: (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.landIfBack() }
            }
            leaveObservers = [
                nc.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window, queue: .main, using: float),
                nc.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main, using: float),
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main, using: back),
                nc.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main, using: back),
            ]
        }

        /// Floated by itself on leaving, rather than by the button. Only that
        /// kind closes again on coming back, so leaving and returning is seamless.
        private var floatedOnLeave = false

        private func floatIfLeaving() {
            guard floatsOnLeave, isCurrent, let pip, !pip.isPictureInPictureActive,
                  playerLayer.player?.timeControlStatus == .playing else { return }
            floatedOnLeave = true
            pip.startPictureInPicture()
        }

        private func landIfBack() {
            guard floatedOnLeave else { return }
            floatedOnLeave = false
            pip?.stopPictureInPicture()
        }

        func watchReadiness() {
            readyObserver = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] l, _ in
                let ready = l.isReadyForDisplay
                DispatchQueue.main.async { self?.onDisplayReady(ready) }
            }
        }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.backgroundColor = .clear
        v.onDisplayReady = onDisplayReady
        v.onPipChange = onPipChange
        v.seenRequest = pipRequest
        v.watchReadiness()
        v.setUpPip()
        v.onCrop = onCrop
        v.bars.onChange = { [weak v] in
            guard let v else { return }
            v.onCrop(v.bars.crop, v.playerLayer.player?.currentItem?.presentationSize ?? .zero)
        }
        v.bars.watch(player, enabled: cropsBars)
        return v
    }

    /// Going to audio only or closing the player takes the view away with a
    /// floating picture still up. Its "stopped" message then never arrives.
    static func dismantleNSView(_ v: Surface, coordinator: ()) {
        v.pip?.stopPictureInPicture()
        v.bars.watch(nil, enabled: false)
        let stopped = v.onPipChange
        DispatchQueue.main.async { stopped(false) }
    }

    func updateNSView(_ v: Surface, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
        v.onDisplayReady = onDisplayReady
        v.onPipChange = onPipChange
        v.floatsOnLeave = pipOnLeave
        v.isCurrent = isCurrent
        v.onCrop = onCrop
        v.bars.watch(player, enabled: cropsBars)
        guard v.seenRequest != pipRequest else { return }
        v.seenRequest = pipRequest
        guard isCurrent, let pip = v.pip else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }
}

/// How far behind live the picture is, like an FPS counter.
///
/// `currentDate()` is the wall-clock time of the frame on screen, taken from
/// the stream's `EXT-X-PROGRAM-DATE-TIME` tags, so this is real delay rather
/// than distance from the end of the playlist. Shows a dash while buffering,
/// when the playhead isn't moving and the figure means nothing, and for a
/// stream without those tags.
struct LatencyBadge: View {
    let player: AVPlayer

    // Held in state so chat redraws of the parent don't restart the timer.
    @State private var tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    /// Nothing until there's a reading: some streams never give one.
    @State private var label: String?

    var body: some View {
        ZStack {
            if let label {
                Text(label)
                    // Reads like the connected count at the top of chat.
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.5), in: .capsule)
            }
        }
            .onReceive(tick) { now in
                guard player.timeControlStatus == .playing,
                      let frame = player.currentItem?.currentDate() else {
                    label = nil
                    return
                }
                label = String(format: "%.1fs", max(0, now.timeIntervalSince(frame)))
            }
    }
}
