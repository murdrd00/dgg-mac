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

    @State private var drag: CGFloat = 0
    /// Hidden until the pointer moves, so a stream opens clean.
    @State private var controls = false
    @State private var hideControls: Task<Void, Never>?
    @State private var overControls = false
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
                .offset(x: stretch)
            PlayerSurface(
                onSwipe: { drag = $0 },
                onSwipeEnd: endSwipe,
                onClick: toggleControls,
                onMove: pokeControls,
                onKey: key)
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
        }
        .clipped()
    }

    @ViewBuilder
    private var picture: some View {
        ZStack {
            ForEach(0..<2, id: \.self) { i in
                ZStack {
                    LivePlayerView(player: vm.players[i], isCurrent: i == vm.active,
                                   pipOnLeave: vm.pipOnLeave, pipRequest: vm.pipRequest,
                                   onPipChange: { vm.pipActive = $0 }) { vm.setDisplayReady($0, player: i) }
                    AV1VideoView(player: vm.av1Players[i])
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
                roundButton("xmark", help: "Close stream", action: onClose)
                if let ref = vm.selected {
                    Text(vm.name(for: ref))
                        .font(.headline).foregroundStyle(.white)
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
            }
            // Clear of the window's own buttons.
            .padding(.leading, 70)
            Spacer()
        }
        .padding(10)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.5), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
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
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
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

    var onSwipe: (CGFloat) -> Void
    var onSwipeEnd: (CGFloat, CGFloat) -> Void
    var onClick: () -> Void
    var onMove: () -> Void
    var onKey: (Key) -> Void

    final class Surface: NSView {
        var parent: PlayerSurface?
        private var total: CGFloat = 0
        private var swiping = false
        private var lastDelta: (CGFloat, TimeInterval) = (0, 0)
        private var area: NSTrackingArea?

        override var acceptsFirstResponder: Bool { true }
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
