import SwiftUI
import WebKit
import AVKit
import DGGKit

/// YouTube can't be resolved to a stream on the device, but iOS has a web engine,
/// so its own player does the job. Loaded under the site's address because
/// YouTube refuses to play for a page with no origin.
///
/// It's made to behave like the other player: YouTube's own controls are off and
/// touches pass through, so a tap brings up this app's controls and a swipe
/// changes embed, the same as on Kick or Twitch. Pause and play are sent to it.
/// A web view that can let clicks fall through to what's under it.
final class YouTubeWebView: WKWebView {
    var passesClicks = true
    override func hitTest(_ point: NSPoint) -> NSView? {
        passesClicks ? nil : super.hitTest(point)
    }
}

struct YouTubePlayer: NSViewRepresentable {
    let videoID: String
    var paused = false
    /// Next (+1) or previous (-1), from the lock screen or headphones.
    var onStep: (Int) -> Void = { _ in }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loaded: String?
        var paused = false
        var pausedAt: Date?
        var onStep: (Int) -> Void = { _ in }
        weak var web: YouTubeWebView?
        var unlock: Task<Void, Never>?

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let kind = body["kind"] as? String else { return }
            switch kind {
            case "next": onStep(1)
            case "previous": onStep(-1)
            case "state":
                // 1 is playing. Once it is, touches go to this app's controls.
                if body["value"] as? Int == 1 {
                    unlock?.cancel()
                    web?.passesClicks = true
                }
            case "error":
                web?.passesClicks = false
            default: break
            }
        }

        /// If it never starts by itself, YouTube is showing something that needs
        /// a tap (its play button, or a message), so let touches through to it.
        func watchForStart() {
            unlock?.cancel()
            unlock = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self, !self.paused else { return }
                self.web?.passesClicks = false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The lock screen and Control Center show whatever the page's media session
    /// asks for, and YouTube asks for 15 second skips. This runs in its frame
    /// before it does: skips are refused, and next and previous come here.
    private static let mediaKeys = """
    (function () {
      var ms = navigator.mediaSession;
      if (!ms || ms.dggDone) { return; }
      ms.dggDone = true;
      var post = function (kind) {
        try { window.webkit.messageHandlers.dgg.postMessage({ kind: kind }); } catch (e) {}
      };
      var set = ms.setActionHandler.bind(ms);
      var ours = {
        nexttrack: function () { post('next'); },
        previoustrack: function () { post('previous'); },
        seekbackward: null, seekforward: null, seekto: null
      };
      var apply = function () {
        for (var k in ours) { try { set(k, ours[k]); } catch (e) {} }
      };
      ms.setActionHandler = function (action, handler) {
        if (action in ours) { apply(); return; }
        try { set(action, handler); } catch (e) {}
      };
      apply();
    })();
    """

    func makeNSView(context: Context) -> YouTubeWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "dgg")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.mediaKeys, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = YouTubeWebView(frame: .zero, configuration: config)
        web.underPageBackgroundColor = .black
        web.passesClicks = true
        context.coordinator.web = web
        return web
    }

    static func dismantleNSView(_ web: YouTubeWebView, coordinator: Coordinator) {
        coordinator.unlock?.cancel()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "dgg")
    }

    func updateNSView(_ web: YouTubeWebView, context: Context) {
        let c = context.coordinator
        c.onStep = onStep
        if c.paused != paused {
            c.paused = paused
            if paused {
                c.pausedAt = Date()
                web.evaluateJavaScript("player && player.pauseVideo && player.pauseVideo()")
            } else if let at = c.pausedAt, Date().timeIntervalSince(at) > 5 {
                // Paused for long, a live stream has moved on: start again at live.
                c.loaded = nil
            } else {
                web.evaluateJavaScript("player && player.playVideo && player.playVideo()")
            }
        }
        guard c.loaded != videoID else { return }
        c.loaded = videoID
        // Ids arrive from chat and the site's list, and this one goes into a page.
        let id = videoID.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        let html = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
        #p,iframe{border:0;width:100%;height:100%;display:block}</style>
        </head><body><div id="p"></div><script>
        var player;
        var post = function (m) { try { window.webkit.messageHandlers.dgg.postMessage(m); } catch (e) {} };
        function onYouTubeIframeAPIReady() {
          player = new YT.Player('p', {
            width: '100%', height: '100%', videoId: '\(id)',
            playerVars: { autoplay: 1, playsinline: 1, controls: 0, rel: 0, fs: 0, disablekb: 1,
                          iv_load_policy: 3, origin: 'https://www.destiny.gg' },
            events: {
              onReady: function (e) { e.target.playVideo(); },
              onStateChange: function (e) { post({ kind: 'state', value: e.data }); },
              onError: function (e) { post({ kind: 'error', value: e.data }); }
            }
          });
        }
        </script><script src="https://www.youtube.com/iframe_api"></script></body></html>
        """
        web.passesClicks = true
        web.loadHTMLString(html, baseURL: URL(string: "https://www.destiny.gg"))
        c.watchForStart()
    }
}

/// The picture, and everything done to it by pointer and keyboard. A sideways
/// two-finger swipe follows the fingers and shows what's next; only going far
/// enough changes stream. Moving the pointer shows the controls, a double
/// click goes full screen, and once clicked, the arrows and space work.
struct PlayerArea: View {
    var vm: BigscreenViewModel
    var onClose: () -> Void
    /// At the window's left edge, under its buttons. With chat on the left,
    /// chat has them instead.
    var leadsWindow = true

    @State private var drag: CGFloat = 0
    /// Hidden until the pointer moves, so a stream opens clean.
    @State private var controls = false
    @State private var hideControls: Task<Void, Never>?
    @State private var overControls = false
    /// Pinch zoom: how far in, and where the picture has been moved to while
    /// zoomed. Kept inside the player, so chat beside it is never covered.
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var size: CGSize = .zero
    /// The picture inside black bars burned into the stream, and the frame's size.
    @State private var bars: (crop: CGRect, frame: CGSize)?
    @Environment(\.openURL) private var openURL

    private static let toSwitch: CGFloat = 110

    private var isYouTube: Bool { vm.selected?.platform == .youtube }

    private var neighbour: EmbedTracker.Entry? {
        guard drag != 0 else { return nil }
        let list = vm.switchableEmbeds
        guard let at = list.firstIndex(where: { $0.ref == vm.selected }) else { return nil }
        let next = at + (drag < 0 ? 1 : -1)
        return list.indices.contains(next) ? list[next] : nil
    }

    /// Eases off past the switch point, and sooner if there's nothing that way.
    private var stretch: CGFloat {
        let limit: CGFloat = neighbour == nil ? 40 : 150
        let d = abs(drag)
        return (drag < 0 ? -1 : 1) * limit * (1 - exp(-d / limit))
    }

    var body: some View {
        ZStack {
            Color.black
            picture
                .scaleEffect(barScale)
                .offset(barShift)
                .scaleEffect(zoom)
                .offset(x: pan.width + stretch, y: pan.height)
            PlayerSurface(
                zoomed: zoom > 1,
                onSwipe: { drag = $0 },
                onSwipeEnd: endSwipe,
                onClick: toggleControls,
                onMove: pokeControls,
                onKey: key,
                onZoom: zoom(by:at:),
                onZoomEnd: settleZoom,
                onSmartZoom: smartZoom(at:),
                onPan: panBy)
            if let next = neighbour {
                nextLabel(next)
            }
            if let ref = vm.selected, vm.blockedByPrimetime(ref) {
                primetimeCard
            } else if let error = vm.playerError {
                errorCard(error)
            } else if vm.noPicture, !isYouTube, !vm.userPaused {
                errorCard("No picture from this stream yet.")
            }
            if controls { controlsLayer.transition(.opacity) }
            if zoom > 1 {
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.5), in: .capsule)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // Zoom stays through a change of stream, until it's pinched back out.
        .onChange(of: size) { _, _ in pan = clamped(pan) }
        // A new stream is looked at afresh.
        .onChange(of: vm.selected) { _, _ in bars = nil }
        .onChange(of: vm.cropsBars) { _, on in if !on { withAnimation(.easeInOut(duration: 0.4)) { bars = nil } } }
        .windowButtons(visible: controls || !leadsWindow)
    }

    // MARK: - Zoom

    private static let maxZoom: CGFloat = 5

    /// Follows the pinch, about the point under the fingers.
    private func zoom(by factor: CGFloat, at point: CGPoint) {
        let next = min(max(zoom * factor, 0.85), Self.maxZoom)
        let change = next / zoom
        // `point` is from the top left; the zoom works about the middle.
        let p = CGSize(width: point.x - size.width / 2, height: point.y - size.height / 2)
        pan = CGSize(width: p.width - (p.width - pan.width) * change,
                     height: p.height - (p.height - pan.height) * change)
        zoom = next
        // Past fully out it gives a little, then springs back on letting go.
        if zoom >= 1 { pan = clamped(pan) }
    }

    private func settleZoom() {
        withAnimation(.snappy(duration: 0.25)) {
            if zoom < 1.04 { resetZoom() } else { pan = clamped(pan) }
        }
    }

    /// A two-finger double tap: in to twice, about that point, or back out.
    private func smartZoom(at point: CGPoint) {
        withAnimation(.snappy(duration: 0.3)) {
            if zoom > 1 { resetZoom() } else { zoom(by: 2, at: point) }
        }
    }

    private func panBy(_ dx: CGFloat, _ dy: CGFloat) {
        pan = clamped(CGSize(width: pan.width + dx, height: pan.height + dy))
    }

    /// Never past the picture's edge.
    private func clamped(_ p: CGSize) -> CGSize {
        let x = max(0, (zoom - 1) * size.width / 2)
        let y = max(0, (zoom - 1) * size.height / 2)
        return CGSize(width: min(max(p.width, -x), x), height: min(max(p.height, -y), y))
    }

    /// How much bigger the picture inside the bars fits than the whole frame.
    private var barFit: (scale: CGFloat, fit: CGFloat)? {
        guard let bars, bars.frame.width > 0, bars.frame.height > 0, size.width > 0, size.height > 0,
              bars.crop.width > 0, bars.crop.height > 0 else { return nil }
        let s = bars.frame
        let whole = min(size.width / s.width, size.height / s.height)
        let inner = min(size.width / (s.width * bars.crop.width), size.height / (s.height * bars.crop.height))
        return (inner / whole, inner)
    }

    private var barScale: CGFloat { barFit?.scale ?? 1 }

    /// Moves the picture inside the bars to the middle, for bars that aren't even.
    private var barShift: CGSize {
        guard let bars, let fit = barFit?.fit else { return .zero }
        return CGSize(width: -(bars.crop.midX - 0.5) * bars.frame.width * fit,
                      height: -(bars.crop.midY - 0.5) * bars.frame.height * fit)
    }

    private func noteBars(_ crop: CGRect?, _ frame: CGSize, player i: Int) {
        guard i == vm.active else { return }
        let next = crop.map { (crop: $0, frame: frame) }
        guard next?.crop != bars?.crop || next?.frame != bars?.frame else { return }
        withAnimation(.easeInOut(duration: 0.6)) { bars = next }
    }

    private func resetZoom() {
        zoom = 1
        pan = .zero
    }

    @ViewBuilder
    private var picture: some View {
        ZStack {
            ForEach(0..<2, id: \.self) { i in
                ZStack {
                    LivePlayerView(player: vm.players[i], isCurrent: i == vm.active,
                                   pipOnLeave: vm.pipOnLeave, pipRequest: vm.pipRequest,
                                   onPipChange: { vm.pipActive = $0 },
                                   cropsBars: vm.cropsBars && i == vm.active,
                                   onCrop: { noteBars($0, $1, player: i) }) { vm.setDisplayReady($0, player: i) }
                    AV1VideoView(player: vm.av1Players[i], cropsBars: vm.cropsBars && i == vm.active,
                                 onCrop: { noteBars($0, $1, player: i) })
                }
                .opacity(vm.fadingOut == i ? 0 : 1)
                .zIndex(i == vm.top ? 1 : 0)
            }
            #if DEBUG
            if let poster = vm.stagePoster {
                Image(nsImage: poster).resizable().scaledToFit().zIndex(3)
            }
            #endif
            if vm.pipActive {
                Label("Playing in Picture in Picture", systemImage: "pip")
                    .font(.callout).foregroundStyle(.white.opacity(0.7)).zIndex(2)
            } else if let ref = vm.selected, vm.blockedByPrimetime(ref) {
                EmptyView()
            } else if let ref = vm.selected, ref.platform == .youtube {
                YouTubePlayer(videoID: ref.path, paused: vm.userPaused,
                              onStep: { vm.step($0) }).zIndex(2)
                if vm.userPaused { centerButton("play.fill").zIndex(3) }
            } else if vm.userPaused {
                centerButton("play.fill").zIndex(2)
            } else if vm.selected != nil, !vm.isPlaying, vm.playerError == nil {
                ProgressView().controlSize(.large).tint(.white).zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: vm.fadingOut)
        .allowsHitTesting(vm.userPaused || isYouTube)
    }

    private func nextLabel(_ entry: EmbedTracker.Entry) -> some View {
        let ready = abs(drag) >= Self.toSwitch
        return HStack(spacing: 6) {
            PlatformIcon(platform: entry.ref.platform).frame(width: 14, height: 14)
            Text(vm.name(for: entry.ref)).font(.headline).lineLimit(1)
        }
        .foregroundStyle(ready ? .black : .white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(ready ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.6)), in: .capsule)
        .scaleEffect(ready ? 1.06 : 1)
        .animation(.snappy(duration: 0.16), value: ready)
        .allowsHitTesting(false)
    }

    /// As the site shows it, with a way to the one stream that's allowed.
    private var primetimeCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "nosign")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color(red: 0.86, green: 0.25, blue: 0.47))
            Text("Primetime mode is on").font(.headline).foregroundStyle(.white)
            Text(vm.hostedRef.map { "Everything but the hosted stream, \(vm.name(for: $0)), is blocked." }
                 ?? "Everything but the hosted stream is blocked.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            if let host = vm.hostedRef, host.playsInApp || host.platform == .youtube {
                Button("Watch \(vm.name(for: host))") {
                    vm.isWatching = true
                    vm.select(host)
                }
                .buttonStyle(.glass)
                .padding(.top, 4)
            }
        }
        .padding()
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 10) {
            Text(message).font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center)
            Button("Try Again") { vm.retryStream() }
                .buttonStyle(.glass)
        }
        .padding()
    }

    private var controlsLayer: some View {
        VStack {
            HStack(spacing: 8) {
                if let ref = vm.selected {
                    Text(vm.name(for: ref))
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 4)
                        .lineLimit(1)
                }
                Spacer()
                if vm.latencyShown, vm.selected?.platform != .youtube {
                    LatencyBadge(player: vm.player)
                }
                if let ref = vm.selected, isYouTube,
                   let page = URL(string: "https://www.youtube.com/watch?v=\(ref.path)") {
                    roundButton("arrow.up.forward.app", help: "Open on YouTube") { openURL(page) }
                }
                if !isYouTube {
                    VolumeControl(vm: vm)
                    roundButton("headphones", help: "Audio only") {
                        withAnimation(.snappy(duration: 0.25)) { vm.audioOnly = true }
                    }
                    if AVPictureInPictureController.isPictureInPictureSupported() {
                        roundButton(vm.pipActive ? "pip.exit" : "pip.enter", help: "Picture in Picture") {
                            vm.pipRequest += 1
                        }
                    }
                }
                roundButton(vm.chatShown ? "sidebar.trailing" : "sidebar.right", help: vm.chatShown ? "Hide chat" : "Show chat") {
                    withAnimation(.snappy(duration: 0.25)) { vm.chatShown.toggle() }
                }
                roundButton("xmark", help: "Close stream", action: onClose)
            }
            // On the same line as the window's own buttons, as a title bar:
            // the name just after them, the rest at the far end.
            .frame(height: 28)
            .padding(.leading, leadsWindow ? 78 : 8)
            .padding(.trailing, 8)
            .padding(.top, 2)
            Spacer()
        }
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .allowsHitTesting(false)
        }
        .overlay {
            // Paused, the play button stays up by itself in the picture.
            if vm.isPlaying || isYouTube, !vm.userPaused, !vm.pipActive { centerButton("pause.fill") }
        }
        .onHover { overControls = $0; if !$0 { pokeControls() } }
    }

    /// Play and pause, in the middle of the picture.
    private func centerButton(_ symbol: String) -> some View {
        Button {
            vm.togglePause()
            pokeControls()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(.black.opacity(0.5), in: .circle)
        }
        .buttonStyle(.plain)
    }

    private func roundButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(.black.opacity(0.5), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func endSwipe(_ total: CGFloat, _ velocity: CGFloat) {
        let flicked = abs(velocity) > 900 && abs(total) > Self.toSwitch * 0.5
        if drag != 0, abs(drag) >= Self.toSwitch || flicked {
            vm.step(drag < 0 ? 1 : -1)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(.snappy(duration: 0.24)) { drag = 0 }
    }

    private func key(_ k: PlayerSurface.Key) {
        switch k {
        case .left: vm.step(-1)
        case .right: vm.step(1)
        case .space: vm.togglePause(); pokeControls()
        case .fullScreen: NSApp.keyWindow?.toggleFullScreen(nil)
        }
    }

    private func toggleControls() {
        endEditing()
        withAnimation(.easeOut(duration: 0.18)) { controls.toggle() }
        if controls { pokeControls() }
    }

    private func pokeControls() {
        if !controls { withAnimation(.easeOut(duration: 0.15)) { controls = true } }
        hideControls?.cancel()
        hideControls = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, !overControls else { return }
            withAnimation(.easeOut(duration: 0.25)) { controls = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

/// The picture's volume: the speaker shows it, and hovering opens a slider.
private struct VolumeControl: View {
    @Bindable var vm: BigscreenViewModel
    @State private var open = false

    private var symbol: String {
        vm.volume == 0 ? "speaker.slash.fill" : vm.volume < 0.34 ? "speaker.wave.1.fill"
            : vm.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: 6) {
            if open {
                Slider(value: $vm.volume, in: 0...1)
                    .frame(width: 90)
                    .controlSize(.small)
                    .tint(.white)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            Button {
                vm.volume = vm.volume > 0 ? 0 : 1
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Volume")
        }
        .padding(.leading, open ? 10 : 0)
        .background(.black.opacity(0.5), in: .capsule)
        .onHover { inside in withAnimation(.snappy(duration: 0.2)) { open = inside } }
    }
}

/// Catches the pointer and keyboard over the picture. Two-finger sideways
/// swipes report as they go, so the picture can follow the fingers.
struct PlayerSurface: NSViewRepresentable {
    enum Key { case left, right, space, fullScreen }

    /// Zoomed in, two fingers move the picture rather than switch stream.
    var zoomed: Bool
    var onSwipe: (CGFloat) -> Void
    var onSwipeEnd: (CGFloat, CGFloat) -> Void
    var onClick: () -> Void
    var onMove: () -> Void
    var onKey: (Key) -> Void
    var onZoom: (CGFloat, CGPoint) -> Void
    var onZoomEnd: () -> Void
    var onSmartZoom: (CGPoint) -> Void
    var onPan: (CGFloat, CGFloat) -> Void

    final class Surface: NSView {
        var parent: PlayerSurface?
        private var total: CGFloat = 0
        private var swiping = false
        private var lastDelta: (CGFloat, TimeInterval) = (0, 0)
        private var area: NSTrackingArea?

        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }

        override func magnify(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            parent?.onZoom(1 + event.magnification, p)
            if event.phase == .ended || event.phase == .cancelled { parent?.onZoomEnd() }
        }

        override func smartMagnify(with event: NSEvent) {
            parent?.onSmartZoom(convert(event.locationInWindow, from: nil))
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseMoved(with event: NSEvent) { parent?.onMove() }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if event.clickCount == 2 {
                window?.toggleFullScreen(nil)
            } else {
                parent?.onClick()
            }
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: parent?.onKey(.left)
            case 124: parent?.onKey(.right)
            case 49: parent?.onKey(.space)
            case 3: parent?.onKey(.fullScreen)   // f
            default: super.keyDown(with: event)
            }
        }

        override func scrollWheel(with event: NSEvent) {
            if parent?.zoomed == true {
                // Any scrolling, momentum included, moves the zoomed picture.
                parent?.onPan(event.scrollingDeltaX, event.scrollingDeltaY)
                return
            }
            // Only trackpad gestures, which have phases; a mouse wheel's
            // sideways clicks would switch streams by accident.
            if event.phase == .began {
                total = 0
                swiping = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            }
            guard event.momentumPhase == [], event.phase != [] else { return }
            guard swiping else {
                if event.phase == .ended || event.phase == .cancelled { swiping = false }
                return
            }
            if event.phase == .changed || event.phase == .began {
                total += event.scrollingDeltaX
                lastDelta = (event.scrollingDeltaX, event.timestamp)
                parent?.onSwipe(total)
            } else if event.phase == .ended || event.phase == .cancelled {
                let age = event.timestamp - lastDelta.1
                let velocity = age < 0.05 ? lastDelta.0 / 0.016 : 0
                parent?.onSwipeEnd(total, velocity)
                swiping = false
                total = 0
            }
        }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.parent = self
        return v
    }

    func updateNSView(_ v: Surface, context: Context) { v.parent = self }
}

/// Audio only: a slim bar in place of the picture, so chat gets the room. Drags the
/// same way the picture does, following the finger before it switches.
struct AudioBar: View {
    var vm: BigscreenViewModel
    var onClose: () -> Void

    @State private var drag: CGFloat = 0
    private static let toSwitch: CGFloat = 90

    private var name: String { vm.selected.map(vm.name(for:)) ?? "" }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.raised, in: .circle)
            }
            Button { vm.togglePause() } label: {
                Image(systemName: vm.userPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(Color.raised, in: .circle)
            }
            .buttonStyle(.plain)
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: vm.isPlaying)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(vm.userPaused ? "Paused" : vm.isPlaying ? "Audio only" : "Connecting…")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .offset(x: 60 * (1 - exp(-abs(drag) / 60)) * (drag < 0 ? -1 : 1))
            Spacer(minLength: 8)
            Button {
                withAnimation(.snappy(duration: 0.25)) { vm.audioOnly = false }
            } label: {
                Label("Video", systemImage: "play.rectangle.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Color.raised, in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { drag = $0.translation.width }
                .onEnded { _ in
                    if abs(drag) >= Self.toSwitch {
                        vm.step(drag < 0 ? 1 : -1)
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    withAnimation(.snappy(duration: 0.24)) { drag = 0 }
                })
    }
}
