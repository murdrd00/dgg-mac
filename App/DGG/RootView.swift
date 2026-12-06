import SwiftUI
import AppKit
import DGGKit

@main
struct DGGApp: App {
    @State private var vm: BigscreenViewModel
    @State private var emotes = EmoteImageStore()

    init() {
        // Emotes rarely change, and the default cache is too small to hold them,
        // so every launch would fetch them all again.
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        WhisperAlerts.shared.setUp()
        // Built here rather than on first draw, so chat's socket is already
        // opening while the window comes up.
        let vm = BigscreenViewModel()
        ChatText.size = vm.chatFontSize
        vm.start()
        _vm = State(initialValue: vm)
    }

    var body: some Scene {
        Window("DGG", id: "main") {
            RootView(vm: vm, emotes: emotes)
                .glorpLook(vm.glorp.theme)
                .onOpenURL { url in
                    // dgg://watch?ref=%23kick/destiny
                    let ref = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first { $0.name == "ref" }?.value
                    if let ref = ref.flatMap({ EmbedRef.scan($0).first }) {
                        vm.isWatching = true
                        vm.select(ref)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .commands { StreamCommands(vm: vm) }

        // Its own window, like Settings, so a conversation stays open beside
        // the stream rather than covering it.
        Window("Whispers", id: "whispers") {
            WhispersView(vm: vm, emotes: emotes, onLink: { word in
                guard let ref = EmbedRef.scan(word).first else { return }
                vm.isWatching = true
                vm.select(ref)
            }, startWith: vm.whispersStart)
            .frame(minWidth: 380, idealWidth: 480, minHeight: 420, idealHeight: 620)
            .glorpLook(vm.glorp.theme)
        }
        .defaultSize(width: 480, height: 620)
        .windowResizability(.contentMinSize)

        Window("Mentions", id: "mentions") {
            MentionsView(vm: vm, emotes: emotes)
                .frame(minWidth: 360, idealWidth: 460, minHeight: 360, idealHeight: 620)
                .glorpLook(vm.glorp.theme)
        }
        .defaultSize(width: 460, height: 620)
        .windowResizability(.contentMinSize)

        // A user's card, one window each, so it moves and closes like any
        // other: the red button or Cmd-W. As a sheet it trapped the main window.
        WindowGroup("Profile", id: "user", for: String.self) { $nick in
            if let nick {
                UserCard(nick: nick, vm: vm, emotes: emotes)
                    .frame(minWidth: 360, idealWidth: 400, minHeight: 440, idealHeight: 660)
                    .navigationTitle(nick)
                    .glorpLook(vm.glorp.theme)
            }
        }
        .defaultSize(width: 400, height: 660)
        .windowResizability(.contentMinSize)

        Window("Sign in to destiny.gg", id: "site-signin") {
            SiteSignInWindow(vm: vm)
        }
        .windowResizability(.contentMinSize)

        Window("Glorp sync", id: "glorp-signin") {
            GlorpSignInWindow(vm: vm)
        }
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView(vm: vm)
                .glorpLook(vm.glorp.theme)
        }
    }
}

/// destiny.gg's login in a window of its own, closed once it's done.
struct SiteSignInWindow: View {
    var vm: BigscreenViewModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        SiteSignInView { cookies in
            vm.signInOnSite(cookies)
            dismissWindow(id: "site-signin")
        }
    }
}

/// Glorp sync's sign-in. Closed before it finished, it stops waiting for it.
struct GlorpSignInWindow: View {
    var vm: BigscreenViewModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let url = vm.glorp.signInURL {
                SiteSignInView(start: url, title: "Glorp sync")
            } else {
                Color.clear.frame(minWidth: 480, minHeight: 620)
            }
        }
        // Reopened by macOS at launch with nothing to sign in to: go away.
        .onAppear { if vm.glorp.signInURL == nil { dismissWindow(id: "glorp-signin") } }
        .onChange(of: vm.glorp.nick) { _, nick in
            if nick != nil { dismissWindow(id: "glorp-signin") }
        }
        .onDisappear { if vm.glorp.nick == nil { vm.glorp.cancelConnect() } }
    }
}

/// The Stream menu. Plain arrows and space work on the picture once it's
/// clicked; these are for anywhere, including while typing.
struct StreamCommands: Commands {
    var vm: BigscreenViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Stream") {
            Button("Next Embed") { vm.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(vm.selected == nil)
            Button("Previous Embed") { vm.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(vm.selected == nil)
            Divider()
            Button(vm.userPaused ? "Play" : "Pause") { vm.togglePause() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(vm.selected == nil)
            Toggle("Audio Only", isOn: Bindable(vm).audioOnly)
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Picture in Picture") { vm.pipRequest += 1 }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(vm.selected == nil || vm.audioMode)
            Toggle("Show Chat", isOn: Bindable(vm).chatShown)
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Toggle("Chat on Left", isOn: Binding(get: { vm.chatSide == .left },
                                                 set: { vm.chatSide = $0 ? .left : .right }))
            Divider()
            Button("Whispers") { vm.openWhispers() }
                .keyboardShortcut("w", modifiers: [.command, .option])
            Button("Mentions") { openWindow(id: "mentions") }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Close Stream") {
                vm.isWatching = false
                vm.stopPlayback()
            }
            .keyboardShortcut(.escape, modifiers: [.command])
            .disabled(vm.selected == nil)
        }
        CommandGroup(after: .textFormatting) {
            Button("Bigger Chat Text") { vm.chatFontSize = min(22, vm.chatFontSize + 1) }
                .keyboardShortcut("+", modifiers: .command)
            Button("Smaller Chat Text") { vm.chatFontSize = max(12, vm.chatFontSize - 1) }
                .keyboardShortcut("-", modifiers: .command)
        }
    }
}

extension Color {
    /// The page behind chat.
    static var page: Color {
        Color(nsColor: Look.theme?.bg ?? .dynamic(light: .windowBackgroundColor,
                                                   dark: NSColor(white: 0.06, alpha: 1)))
    }
    /// Pills, cards and fields, a step off the page in either mode.
    static var raised: Color { Look.theme.map { Color(nsColor: $0.raised) } ?? Color.primary.opacity(0.08) }
}

/// Who the user card is open for.
struct ChatUserRef: Identifiable {
    let nick: String
    var id: String { nick }
}

struct RootView: View {
    var vm: BigscreenViewModel
    var emotes: EmoteImageStore
    @State private var card: ChatUserRef?
    @State private var awake: NSObjectProtocol?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage("chatWidth") private var chatWidth: Double = 380

    private let rank = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    private let liveness = Timer.publish(every: 25, on: .main, in: .common).autoconnect()
    /// New emotes and flairs go live on the site whenever, and the app can sit
    /// open for days.
    private let catalogs = Timer.publish(every: 600, on: .main, in: .common).autoconnect()

    private var hasPicture: Bool { vm.selected != nil || vm.streamURL != nil }

    var body: some View {
        GeometryReader { box in
            let showsChat = vm.chatShown || !hasPicture
            HStack(spacing: 0) {
                if vm.audioMode, vm.selected != nil {
                    // No picture to sit beside: a bar over chat, which gets the room.
                    VStack(spacing: 0) {
                        AudioBar(vm: vm, onClose: close)
                            .padding(.leading, 70)
                        Divider()
                        chatColumn(topInset: false)
                    }
                } else {
                    let left = vm.chatSide == .left && hasPicture
                    if showsChat, left {
                        chatColumn(topInset: true)
                            .frame(width: min(chatWidth, box.size.width - 320))
                        divider(box.size.width, left: true)
                    }
                    if hasPicture {
                        PlayerArea(vm: vm, onClose: close, leadsWindow: !(showsChat && left))
                            .ignoresSafeArea()
                    }
                    if showsChat, !left {
                        if hasPicture { divider(box.size.width, left: false) }
                        chatColumn(topInset: !hasPicture)
                            .frame(width: hasPicture ? min(chatWidth, box.size.width - 320) : nil)
                    }
                }
            }
            .animation(.snappy(duration: 0.25), value: showsChat)
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(Color.page.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .task {
            #if DEBUG
            runTestHooks()
            #endif
            await emotes.load()
            vm.emotePrefixes = emotes.allPrefixes
            #if DEBUG
            vm.stageChat()
            #endif
        }
        .onReceive(rank) { _ in vm.tick() }
        .onReceive(NotificationCenter.default.publisher(for: WhisperAlerts.opened)) { n in
            vm.openWhispers(with: n.object as? String)
        }
        .onChange(of: vm.whispers.unread, initial: true) { _, n in WhisperAlerts.setBadge(n) }
        .onReceive(liveness) { _ in vm.refreshLiveness() }
        // Video keeps the display awake, as any player does. Audio only doesn't.
        .onChange(of: (vm.isPlaying && !vm.audioMode) || vm.selected?.platform == .youtube,
                  initial: true) { _, on in
            if on, awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(
                    options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Playing a stream")
            } else if !on, let a = awake {
                ProcessInfo.processInfo.endActivity(a)
                awake = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                vm.enteredForeground()
                refreshCatalogs()
            }
        }
        .onReceive(catalogs) { _ in refreshCatalogs() }
        .onChange(of: vm.whispersShown) { _, shown in
            guard shown else { return }
            vm.whispersShown = false
            openWindow(id: "whispers")
        }
        .onChange(of: card?.nick) { _, nick in
            guard let nick else { return }
            card = nil
            openWindow(id: "user", value: nick)
        }
    }

    /// Drag to give chat more or less room. Remembered.
    private func divider(_ total: CGFloat, left: Bool) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1)
            .overlay {
                // Wider than the line, reaching into both sides, so it's easy
                // to catch from either one.
                ChatDivider { x in
                    let w = left ? x : total - x
                    chatWidth = min(max(w, 280), max(280, total - 320))
                }
                .frame(width: 11)
            }
            .zIndex(1)
    }

    private func chatColumn(topInset: Bool) -> some View {
        VStack(spacing: 0) {
            // Room for the window's buttons when chat runs to the left edge.
            EmbedStrip(vm: vm, onPick: watch)
                .padding(.leading, topInset ? 70 : 0)
                .padding(.top, 2)
            if let post = vm.shownXPost {
                XPostCard(post: post, size: vm.chatFontSize) {
                    if let url = post.url { openLink(url) }
                }
            }
            if let pin = vm.shownPin { PinCard(pin: pin, vm: vm, emotes: emotes) }
            PollCard(vm: vm)
            ChatList(vm: vm, emotes: emotes, onLink: follow,
                     onUser: { card = ChatUserRef(nick: $0) })
            Composer(vm: vm, emotes: emotes, onSignIn: { openSettings() })
        }
        .background(vm.oledBlack ? Color.black : Color.page)
    }

    private func refreshCatalogs() {
        Task {
            if await emotes.refresh() { vm.emotePrefixes = emotes.allPrefixes }
            await vm.refreshFlairs()
        }
    }

    #if DEBUG
    private func runTestHooks() {
        let env = ProcessInfo.processInfo.environment
        if let nick = env["DGG_TEST_SIGNED_IN"] { vm.pretendToSignIn(as: nick) }
        if env["DGG_TEST_POLL"] != nil { vm.runFakePoll() }
        if let theme = env["DGG_TEST_THEME"] { vm.glorp.pretendTheme(theme) }
        if let id = env["DGG_TEST_YOUTUBE"] { watch(EmbedRef(platform: .youtube, path: id)) }
        if let host = env["DGG_TEST_PRIMETIME"].flatMap({ EmbedRef.scan($0).first }) { vm.runFakePrimetime(host) }
        if let ref = env["DGG_TEST_WATCH"].flatMap({ EmbedRef.scan($0).first }) { watch(ref) }
        if let path = env["DGG_STAGE_SHOT"] { StageShot.take(to: path, size: env["DGG_STAGE_SIZE"]) }
    }
    #endif

    private func watch(_ ref: EmbedRef) {
        vm.isWatching = true
        vm.select(ref)
    }

    private func close() {
        vm.isWatching = false
        vm.stopPlayback()
    }

    /// An embed link plays here. Anything else opens in the browser.
    private func follow(_ word: String) {
        if let ref = EmbedRef.scan(word).first, ref.playsInApp || ref.platform == .youtube {
            watch(ref)
            return
        }
        let text = word.contains("://") ? word : "https://\(word)"
        guard let url = URL(string: text) else { return }
        openLink(url)
    }

    private func openLink(_ url: URL) {
        WebPage.open(url)
    }
}

/// What's on, as a row of pills, with the connection state and Settings at the end.
struct EmbedStrip: View {
    var vm: BigscreenViewModel
    var onPick: (EmbedRef) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(vm.switchableEmbeds) { entry in
                            pill(entry).id(entry.ref)
                        }
                    }
                    .padding(.leading, 10)
                }
                .scrollIndicators(.hidden)
                // Pills fade out at the end instead of being cut off.
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading,
                                       endPoint: .trailing).frame(width: 18)
                    }
                }
                .onChange(of: vm.selected) { _, ref in
                    guard let ref else { return }
                    withAnimation(.snappy(duration: 0.28)) {
                        proxy.scrollTo(ref, anchor: .center)
                    }
                }
            }
            if vm.pinIsHidden {
                Button { vm.togglePin() } label: {
                    Image(systemName: "pin").foregroundStyle(Color.primary.opacity(0.65))
                }
            }
            ConnectionBadge(vm: vm)
            Button { vm.openWhispers() } label: {
                Image(systemName: "envelope.fill")
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .frame(width: 30, height: 34)
                    .overlay(alignment: .topTrailing) {
                        if vm.whispers.unread > 0 {
                            Text("\(min(vm.whispers.unread, 99))")
                                .font(.system(size: 10, weight: .bold)).monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(.red, in: .capsule)
                                .offset(x: 4, y: 2)
                        }
                    }
            }
            .buttonStyle(.plain)
            .help("Whispers")
            .accessibilityLabel(vm.whispers.unread > 0 ? "Whispers, \(vm.whispers.unread) unread" : "Whispers")
            .padding(.trailing, 6)
        }
        .frame(height: 44)
    }

    private func pill(_ entry: EmbedTracker.Entry) -> some View {
        let on = entry.ref == vm.selected
        return Button { onPick(entry.ref) } label: {
            HStack(spacing: 5) {
                PlatformIcon(platform: entry.ref.platform).frame(width: 13, height: 13)
                Text(vm.name(for: entry.ref))
                    .font(.footnote.weight(on ? .semibold : .regular))
                    .lineLimit(1)
                Text("\(entry.viewers)")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(on ? AnyShapeStyle(Color.page.opacity(0.65)) : AnyShapeStyle(.secondary))
            }
            .foregroundStyle(on ? Color.page : Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(on ? Color.primary : Color.raised, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// The dot and the connected count. Its own view because the count follows
/// people joining and leaving, and that shouldn't redraw every pill with it.
private struct ConnectionBadge: View {
    var vm: BigscreenViewModel

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(vm.connected ? .green : .red).frame(width: 7, height: 7)
            if vm.connected {
                Text(vm.viewerCount.formatted())
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(vm.connected ? "\(vm.viewerCount) connected" : vm.link.label)
    }
}

private struct PinHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Tap to read the whole pin, and the cross hides it, as on the site.
/// A post on X at the top of chat while it's up, as the site shows when
/// Destiny posts: who, the post, and a bar running down to when it goes.
/// Tapping opens the post.
struct XPostCard: View {
    let post: XPost
    let size: CGFloat
    var onOpen: () -> Void
    @State private var shownAt = Date()

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("@\(post.handle) posted on X").font(.caption.weight(.semibold))
                    Spacer(minLength: 0)
                    if post.url != nil {
                        Image(systemName: "arrow.up.forward").font(.caption2.weight(.bold))
                    }
                }
                .foregroundStyle(.secondary)
                Text(post.text)
                    .font(.system(size: size))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let total = max(1, post.expires.timeIntervalSince(shownAt))
                    let share = min(max(post.expires.timeIntervalSince(context.date) / total, 0), 1)
                    GeometryReader { box in
                        Capsule().fill(Color.primary.opacity(0.35))
                            .frame(width: box.size.width * share)
                    }
                }
                .frame(height: 3)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.raised)
        }
        .buttonStyle(.plain)
        .id(post.id)
    }
}

struct PinCard: View {
    let pin: DisplayLine
    var vm: BigscreenViewModel
    var emotes: EmoteImageStore
    /// The same text object each redraw, or its emotes would restart.
    @State private var cache = LineCache()
    @State private var open = false
    @State private var fullHeight: CGFloat = 0

    /// Two whole lines, so a long pin never stops halfway through one.
    private var collapsed: CGFloat { (vm.chatFontSize * 1.62).rounded() * 2 }

    /// A line puts its spare height above the letters, so equal padding left
    /// the text sitting low. These measure from the tops of the capitals and
    /// the baseline instead, so the gap looks the same above and below.
    private var inset: (top: CGFloat, bottom: CGFloat, mark: CGFloat) {
        let f = NSFont.systemFont(ofSize: vm.chatFontSize)
        let line = (vm.chatFontSize * 1.62).rounded()
        let above = line - (f.ascender - f.descender) + (f.ascender - f.capHeight)
        let below = -f.descender
        let gap = (vm.chatFontSize * 0.65).rounded()
        let top = max(0, gap - above)
        // The ✕ centred on the first line's capitals.
        return (top, max(0, gap - below), max(0, top + above + f.capHeight / 2 - 11))
    }

    private var text: NSAttributedString {
        cache.string(id: pin.id, generation: emotes.generation + vm.glorp.looks, size: vm.chatFontSize) {
            ChatFormat.attributed(.message(pin), emotes: emotes)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            GeometryReader { box in
                let full = ceil(text.boundingRect(
                    with: CGSize(width: box.size.width, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin], context: nil).height)
                ChatLineLabel(attributed: text, width: box.size.width)
                    .preference(key: PinHeight.self, value: full)
            }
            .onPreferenceChange(PinHeight.self) { fullHeight = $0 }
            .frame(height: open ? max(collapsed, fullHeight) : min(collapsed, max(fullHeight, 1)))
            .clipped()
            Button { vm.togglePin() } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold))
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .offset(y: inset.mark)
            .help("Unpin")
            .accessibilityLabel("Unpin")
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .padding(.top, inset.top).padding(.bottom, inset.bottom)
        .background(Color.raised)
        .contentShape(.rect)
        // A long pin was cut off with no way to read the rest.
        .onTapGesture {
            guard fullHeight > collapsed else { return }
            withAnimation(.snappy(duration: 0.25)) { open.toggle() }
        }
    }
}

struct PollCard: View {
    var vm: BigscreenViewModel
    private static let rowHeight: CGFloat = 40
    private static let gap: CGFloat = 6
    // The site's `$color-darkred` and `$color-blue`.
    private static let bar = Color(red: 0x85 / 255, green: 0, blue: 0)
    private static let timer = Color(red: 0, green: 0x79 / 255, blue: 0xbf / 255)

    var body: some View {
        if let poll = vm.poll, !vm.pollDismissed {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text(poll.question).font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { vm.pollDismissed = true } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.bold))
                            .foregroundStyle(Color.primary.opacity(0.65))
                            .frame(width: 22, height: 22)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Hide Poll")
                    .accessibilityLabel("Hide Poll")
                }
                HStack {
                    Text(summary(poll)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(poll.votes == 1 ? "1 vote" : "\(poll.votes.formatted()) votes").monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                // Every option, all at once: chat sits beside the video on
                // the Mac, so there's room for the whole poll.
                VStack(spacing: Self.gap) {
                    ForEach(poll.options.indices, id: \.self) { row($0, poll) }
                }
                if !poll.ended { timeLeft(poll) }
            }
            .padding(10)
            .background(Color.raised)
        }
    }

    private func summary(_ poll: ChatPoll) -> String {
        let kind = poll.weighted ? "Sub-weighted poll" : poll.hidden ? "Hidden poll" : "Poll"
        guard !poll.ended else { return "\(kind) ended" }
        let seconds = Int(poll.length.rounded())
        return "\(kind) started by \(poll.startedBy) for \(seconds) second\(seconds == 1 ? "" : "s")."
    }

    /// Runs down with the clock. Its own small view, so only this redraws.
    private func timeLeft(_ poll: ChatPoll) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let left = poll.ends.timeIntervalSince(context.date)
            let share = poll.length > 0 ? min(1, max(0, left / poll.length)) : 0
            GeometryReader { box in
                Self.timer.frame(width: box.size.width * share)
            }
        }
        .frame(height: 4)
        .background(Color.primary.opacity(0.12))
        .clipShape(.capsule)
    }

    private func winner(_ poll: ChatPoll) -> Int? {
        guard poll.ended, !poll.hidden, let top = poll.totals.max(), top > 0 else { return nil }
        return poll.totals.firstIndex(of: top)
    }

    private func row(_ i: Int, _ poll: ChatPoll) -> some View {
        let share = poll.votes > 0 ? Double(poll.totals[i]) / Double(poll.votes) : 0
        let mine = poll.myVote == i + 1 || vm.sentVote == i + 1
        let votes = poll.totals[i]
        return Button { vm.vote(i) } label: {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text("\(i + 1)").font(.footnote.weight(.bold)).monospacedDigit()
                    Text(poll.options[i]).font(.footnote.weight(.semibold)).lineLimit(1)
                    if mine { Image(systemName: "checkmark").font(.caption2.weight(.bold)) }
                    Spacer(minLength: 8)
                    if !poll.hidden {
                        Text("\(Int((share * 100).rounded()))% (\(votes.formatted()) vote\(votes == 1 ? "" : "s"))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                GeometryReader { box in
                    ZStack(alignment: .leading) {
                        Color.primary.opacity(0.12)
                        if !poll.hidden {
                            (winner(poll) == i ? Color.green.opacity(0.7) : Self.bar)
                                .frame(width: box.size.width * share)
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(.capsule)
                .animation(.easeOut(duration: 0.2), value: share)
            }
            .frame(height: Self.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(!vm.pollTakesRemote)
    }
}

/// The message box, with emotes offered as you type.
struct Composer: View {
    var vm: BigscreenViewModel
    var emotes: EmoteImageStore
    var onSignIn: () -> Void
    /// In a whisper conversation: everything sent goes to this person.
    var whisperTo: String? = nil

    @State private var draft = ""
    /// Which sent message ↑ has reached, counting back from the latest.
    @State private var recalled: Int?
    @FocusState private var typing: Bool
    @State private var trayOpen = false
    /// Held emotes, first in the tray. Kept as one comma-separated string.
    @AppStorage("pinnedEmotes") private var pinnedRaw = ""
    private static let longest = 512

    private var lastWord: Substring {
        draft.split(separator: " ", omittingEmptySubsequences: false).last ?? ""
    }

    private var suggestions: [String] {
        guard lastWord.count >= 2 else { return [] }
        let start = lastWord.lowercased()
        return emotes.allPrefixes
            .filter { $0.lowercased().hasPrefix(start) && $0 != lastWord }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .prefix(12).map { $0 }
    }

    var body: some View {
        // Worked out once: it filters and sorts every emote name.
        let offered = typing ? suggestions : []
        VStack(spacing: 0) {
            if let notice = vm.chatNotice {
                Text(notice).font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.top, 4)
            }
            if !offered.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(offered, id: \.self) { name in
                            Button { complete(name) } label: { suggestion(name) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .scrollIndicators(.hidden)
                .padding(.top, 6)
            }
            if vm.accountName != nil {
                field
            } else {
                Button(action: onSignIn) {
                    Text(vm.signedIn ? vm.accountLabel : "Sign in to chat")
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity).frame(height: 38)
                }
            }
        }
    }

    /// The emote itself beside its name, so you can see what you're picking.
    private func suggestion(_ name: String) -> some View {
        HStack(spacing: 5) {
            if let look = emotes.preview(name) {
                let box: CGFloat = 26
                let size = min(box / CGFloat(max(look.base.height, 1)), 64 / CGFloat(look.advance))
                EmoteView(look: look, scale: size, store: emotes)
                    .frame(width: CGFloat(look.advance) * size, height: box)
                    .clipped()
            }
            Text(name).font(.footnote).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Color.raised, in: .capsule)
    }

    private var field: some View {
        HStack(spacing: 8) {
            TextField(whisperTo.map { "Whisper \($0)" } ?? "Message", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($typing)
                // Return sends, as everywhere on a Mac. Tab finishes an emote.
                .onSubmit(send)
                .onKeyPress(.tab) {
                    guard let first = suggestions.first else { return .ignored }
                    complete(first)
                    return .handled
                }
                // ↑ and ↓ step through what you've sent, as in a terminal or
                // Glorp, from an empty field or one already recalled.
                .onKeyPress(.upArrow) { recall(1) }
                .onKeyPress(.downArrow) { recall(-1) }
                .onChange(of: draft) { _, new in
                    if new.count > Self.longest { draft = String(new.prefix(Self.longest)) }
                    // Edited after recalling: it's a new message now.
                    let list = vm.sentDrafts
                    if let r = recalled, r <= list.count, new != list[list.count - r] { recalled = nil }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.raised, in: .rect(cornerRadius: 16))
            Button {
                trayOpen.toggle()
            } label: {
                // Plain grey, like the settings gear.
                Image(systemName: "face.smiling.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.primary.opacity(trayOpen ? 0.9 : 0.55))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Emotes")
            .popover(isPresented: $trayOpen, arrowEdge: .top) {
                emoteTray.frame(width: 380)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .onChange(of: vm.composerPrefill, initial: true) { _, _ in takePrefill() }
    }

    // MARK: - Emote tray

    private var pinned: [String] {
        pinnedRaw.split(separator: ",").map(String.init)
    }

    /// Every emote on the site: held ones first, the rest A to Z.
    private var trayEmotes: [String] {
        let all = emotes.allPrefixes
        let held = pinned.filter(all.contains)
        let rest = all.subtracting(held)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return held + rest
    }

    private var emoteTray: some View {
        let held = Set(pinned)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 4)], spacing: 4) {
                ForEach(trayEmotes, id: \.self) { name in
                    trayCell(name, held: held.contains(name))
                }
            }
            .padding(10)
        }
        .frame(height: 250)
        .background(Color.raised.opacity(0.5))
    }

    private func trayCell(_ name: String, held: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let look = emotes.preview(name) {
                    let box: CGFloat = 34
                    let size = min(box / CGFloat(max(look.base.height, 1)), 50 / CGFloat(look.advance))
                    EmoteView(look: look, scale: size, store: emotes)
                        .frame(width: CGFloat(look.advance) * size, height: box)
                        .clipped()
                } else {
                    Text(name).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            .frame(width: 54, height: 46)
            if held {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tint)
                    .padding(3)
            }
        }
        .contentShape(.rect)
        // A click adds it, with a space after, so clicking again adds another.
        .onTapGesture { insert(name) }
        // Pinned ones come first in the tray.
        .contextMenu {
            Button(held ? "Unpin" : "Pin to Front") { togglePin(name) }
        }
        .help(name)
        .accessibilityLabel(name)
    }

    private func insert(_ name: String) {
        var text = draft
        if !text.isEmpty, !text.hasSuffix(" ") { text += " " }
        text += name + " "
        guard text.count <= Self.longest else { return }
        draft = text
    }

    private func togglePin(_ name: String) {
        var list = pinned
        if let i = list.firstIndex(of: name) { list.remove(at: i) } else { list.insert(name, at: 0) }
        pinnedRaw = list.joined(separator: ",")
    }

    /// Whisper, from the user card, fills the box and hands over the keyboard.
    private func takePrefill() {
        guard whisperTo == nil, let text = vm.composerPrefill else { return }
        vm.composerPrefill = nil
        draft = text
        typing = true
    }

    private func complete(_ name: String) {
        draft = String(draft.dropLast(lastWord.count)) + name + " "
    }

    private func send() {
        let text = whisperTo.map { "/w \($0) \(draft)" } ?? draft
        let sent = draft
        if vm.send(text) {
            if vm.sentDrafts.last != sent { vm.sentDrafts.append(sent) }
            if vm.sentDrafts.count > 50 { vm.sentDrafts.removeFirst() }
            draft = ""
            recalled = nil
        }
    }

    private func recall(_ step: Int) -> KeyPress.Result {
        let list = vm.sentDrafts
        guard !list.isEmpty, recalled != nil || draft.isEmpty, step > 0 || recalled != nil else { return .ignored }
        let next = (recalled ?? 0) + step
        if next <= 0 {
            recalled = nil
            draft = ""
        } else {
            let at = min(next, list.count)
            recalled = at
            draft = list[list.count - at]
        }
        return .handled
    }
}

struct SettingsView: View {
    @Bindable var vm: BigscreenViewModel
    @State private var key = ""
    @Environment(\.openWindow) private var openWindow

    private static let keyPage = URL(string: "https://www.destiny.gg/profile/developer")!

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if vm.signedIn || vm.accountName != nil {
                        // One row: the card, the account and signing out are inside.
                        NavigationLink {
                            ProfileView(vm: vm)
                        } label: {
                            LabeledContent("Profile", value: vm.accountLabel)
                        }
                    } else {
                        Button("Sign in on destiny.gg") { openWindow(id: "site-signin") }
                        DisclosureGroup("Use a Login Key instead") {
                            SecureField("Login Key", text: $key)
                                .autocorrectionDisabled()
                            HStack {
                                Button("Sign in with Key") {
                                    vm.setLoginKey(key)
                                    key = ""
                                }
                                .disabled(key.isEmpty)
                                Spacer()
                                Link("Get a Login Key", destination: Self.keyPage)
                            }
                        }
                    }
                } header: {
                    Text("Account")
                } footer: {
                    if !(vm.signedIn || vm.accountName != nil) {
                        Text("Signs in on the site's own page, so whispers come from your destiny.gg inbox. Kept in the Keychain.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    if let nick = vm.glorp.nick {
                        LabeledContent("Syncing as", value: nick)
                        HStack {
                            Button(vm.glorp.syncing ? "Syncing…" : "Sync Now") { Task { await vm.glorp.sync() } }
                                .disabled(vm.glorp.syncing)
                            if vm.glorp.syncing { ProgressView().controlSize(.small) }
                            Button("Disconnect", role: .destructive) { Task { await vm.glorp.disconnect() } }
                        }
                    } else if vm.glorp.signInURL != nil {
                        HStack {
                            Text("Waiting for destiny.gg")
                            Spacer()
                            ProgressView().controlSize(.small)
                            Button("Cancel", role: .cancel) { vm.glorp.cancelConnect() }
                        }
                    } else {
                        Button("Connect") {
                            vm.glorp.connect()
                            if vm.glorp.signInURL != nil { openWindow(id: "glorp-signin") }
                        }
                    }
                } header: {
                    Text("Glorp sync")
                } footer: {
                    Text("Name icons, hidden phrases and flairs, stream rules, your phone's theme and colours, and other embeds' chat, shared with Glorp, the app and userscript by StrawWaffle. Sync runs on his server, used with his permission."
                         + (vm.glorp.nick == nil ? "" : "\n\nEach setting goes whichever way it last changed: change it here and it goes to Glorp, change it in Glorp and it comes here. This syncs by itself every 5 minutes and after a change.")
                         + (vm.glorp.status.map { "\n\n" + $0 } ?? ""))
                        .foregroundStyle(.secondary)
                }

                Section("Chat") {
                    LabeledContent("Text size") {
                        Stepper("\(Int(vm.chatFontSize))", value: $vm.chatFontSize, in: 12...22)
                    }
                    Picker("Chat side", selection: $vm.chatSide) {
                        ForEach(BigscreenViewModel.ChatSide.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Darken other embeds' chat", isOn: $vm.darkensOtherEmbeds)
                    Toggle("Black behind chat", isOn: $vm.oledBlack)
                    Toggle("Crop black bars", isOn: $vm.cropsBars)
                    Toggle("Whisper notifications", isOn: $vm.whisperAlerts)
                }

                Section {
                    Picker("Theme", selection: Binding(
                        get: { vm.glorp.theme?.id ?? "Destiny" },
                        set: { vm.glorp.themeName = $0 })) {
                        ForEach(GlorpTheme.choices, id: \.id) { Text($0.label).tag($0.id) }
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Themes from Glorp, by StrawWaffle. With Glorp sync on, this is Glorp's Phone and tablet look, so it changes there too.")
                }

                Section {
                    Toggle("Latency counter", isOn: $vm.latencyShown)
                    Toggle("Picture in Picture when minimized", isOn: $vm.pipOnLeave)
                    Toggle("Minimize latency", isOn: $vm.minimizesLatency)
                    Toggle("Follow hosts", isOn: $vm.followsHosts)
                    Toggle("Auto volume in audio only", isOn: $vm.autoVolume)
                } header: {
                    Text("Streams")
                } footer: {
                    Text("Minimize latency is Kick only. Auto volume is Kick and Twitch.")
                        .foregroundStyle(.secondary)
                }

                Section("Ignored") {
                    if vm.ignored.isEmpty {
                        Text("No one. Click a name in chat, then Ignore.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(vm.ignored.sorted(), id: \.self) { nick in
                        HStack {
                            Text(nick)
                            Spacer()
                            Button("Unignore") { vm.setIgnored(nick, false) }
                        }
                    }
                }

                Section {
                    LabeledContent("Version", value: version)
                } header: {
                    Text("About")
                } footer: {
                    Text("Unofficial fan app by murdrd. Glorp sync by StrawWaffle, github.com/StrawWaffle/glorp.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .themedForm(vm.glorp.theme)
        }
        .frame(width: 460)
        .frame(minHeight: 520, idealHeight: 640)
    }
}

#if DEBUG
/// README screenshots: `DGG_STAGE_SHOT=<file.png>` sizes the main window
/// (`DGG_STAGE_SIZE=1440x900`), lets the stage settle, and has the window draw
/// itself into that file, which needs no screen recording permission.
enum StageShot {
    @MainActor static func take(to path: String, size: String?) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            if let parts = size?.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                window.center()
            }
            try? await Task.sleep(for: .seconds(10))
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            // A sandboxed build can't write elsewhere: then it's the app's own
            // temporary folder, by that name.
            if (try? png.write(to: URL(fileURLWithPath: path))) == nil {
                try? png.write(to: FileManager.default.temporaryDirectory.appending(path: (path as NSString).lastPathComponent))
            }
        }
    }
}
#endif
