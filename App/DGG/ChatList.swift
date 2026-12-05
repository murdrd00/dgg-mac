import SwiftUI
import AppKit
import DGGKit

/// Chat, as a table rather than a SwiftUI list. At ~400 messages a minute this is
/// the hottest thing in the app: rows are reused, each line is measured once, and
/// a batch of new lines is one small update instead of a redraw of the whole list.
struct ChatList: NSViewControllerRepresentable {
    var vm: BigscreenViewModel
    var emotes: EmoteImageStore
    var onLink: (String) -> Void
    var onUser: (String) -> Void

    func makeNSViewController(context: Context) -> ChatListController {
        ChatListController(vm: vm, emotes: emotes, onLink: onLink, onUser: onUser)
    }

    func updateNSViewController(_ c: ChatListController, context: Context) {
        c.onLink = onLink
        c.onUser = onUser
    }
}

/// One message.
final class ChatCell: NSView {
    static let id = NSUserInterfaceItemIdentifier("line")
    let text = ChatTextView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }

    /// The site's yellow-bordered box for an announcement from chat, such as
    /// a mod removing the hosted stream, with its megaphone.
    private lazy var box: CALayer = {
        let l = CALayer()
        l.borderWidth = 2
        l.cornerRadius = 10
        l.cornerCurve = .continuous
        l.borderColor = NSColor(red: 0.95, green: 0.82, blue: 0.10, alpha: 1).cgColor
        layer?.insertSublayer(l, at: 0)
        return l
    }()
    private lazy var megaphone: NSImageView = {
        let v = NSImageView(image: NSImage(systemSymbolName: "megaphone", accessibilityDescription: nil) ?? NSImage())
        v.contentTintColor = .secondaryLabelColor
        v.imageScaling = .scaleProportionallyUpOrDown
        addSubview(v)
        return v
    }()
    private var boxed = false
    static let boxPadding: CGFloat = 9
    private static let icon: CGFloat = 20
    /// What a boxed line loses across: padding both sides, and the megaphone.
    static let boxChrome: CGFloat = boxPadding * 3 + icon

    func showBoxed(_ s: NSAttributedString, width: CGFloat, height: CGFloat, top: CGFloat) {
        let pad = Self.boxPadding
        let inner = width - Self.boxChrome
        text.setWidth(inner)
        text.frame = CGRect(x: ChatListController.inset + pad, y: top + pad, width: inner, height: height - pad * 2)
        text.apply(s)
        alphaValue = 1
        highlighted = false
        needsDisplay = true
        boxed = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        box.isHidden = false
        box.frame = CGRect(x: ChatListController.inset, y: top, width: width, height: height)
        CATransaction.commit()
        megaphone.isHidden = false
        megaphone.frame = CGRect(x: ChatListController.inset + width - pad - Self.icon,
                                 y: top + (height - Self.icon) / 2, width: Self.icon, height: Self.icon)
    }

    private var highlighted = false
    /// Glorp's highlight for the stream this line's sender watches.
    private var stream: NSColor?

    /// The left edge of a line Glorp highlights, or a mention in a Glorp theme.
    private lazy var bar: CALayer = {
        let l = CALayer()
        layer?.addSublayer(l)
        return l
    }()

    /// A line about you from someone watching something else. Still a little
    /// greyed, but at the usual dimming it couldn't be read at all.
    static let dimmedHighlight: CGFloat = 0.72

    func show(_ s: NSAttributedString, width: CGFloat, height: CGFloat, top: CGFloat,
              dimmed: Bool, highlighted: Bool, stream: NSColor? = nil) {
        if boxed {
            box.isHidden = true
            megaphone.isHidden = true
            boxed = false
        }
        text.setWidth(width)
        text.frame = CGRect(x: ChatListController.inset, y: top, width: width, height: height)
        text.apply(s)
        alphaValue = dimmed ? (highlighted ? Self.dimmedHighlight : 0.32) : 1
        if self.highlighted != highlighted || self.stream != stream {
            self.highlighted = highlighted
            self.stream = stream
            needsDisplay = true
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // Resolved here so the highlight follows light and dark.
        layer?.backgroundColor = highlighted ? ChatText.highlight.cgColor
            : stream?.withAlphaComponent(0.18).cgColor
        let edge = stream ?? (highlighted ? Look.theme?.mentionBar : nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.isHidden = edge == nil
        bar.backgroundColor = edge?.cgColor
        bar.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
        CATransaction.commit()
    }

    func target(at point: CGPoint) -> ChatTextView.Target? {
        text.target(at: convert(point, to: text))
    }
}

/// The table, which also watches the pointer: lines hold still while it's on a
/// name or link, or pressed, so what you're about to click doesn't move away.
final class ChatTable: NSTableView {
    var onHold: (Bool) -> Void = { _ in }
    var onClick: (NSEvent) -> Void = { _ in }
    var onHover: (NSEvent?) -> Void = { _ in }
    var menuFor: (NSEvent) -> NSMenu? = { _ in nil }
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero,
                               options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseMoved(with event: NSEvent) { onHover(event) }
    override func mouseExited(with event: NSEvent) { onHover(nil) }

    override func mouseDown(with event: NSEvent) {
        onHold(true)
        // Tracks until the button comes up, and counts it as a click only if
        // the pointer didn't wander off to drag.
        let start = event.locationInWindow
        var moved = false
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseDragged {
                if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4 { moved = true }
                continue
            }
            onHold(false)
            if !moved { onClick(next) }
            break
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuFor(event) }
}

@MainActor
final class ChatListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {

    static let inset: CGFloat = 12
    private static let rowGap: CGFloat = 5
    static let broadcastGap: CGFloat = 4

    private let vm: BigscreenViewModel
    private let emotes: EmoteImageStore
    var onLink: (String) -> Void
    var onUser: (String) -> Void

    private let scroll = NSScrollView()
    private let table = ChatTable()
    private let jump = NSButton(title: "", target: nil, action: nil)
    private var timer: Timer?

    private var byID: [UUID: ChatItem] = [:]
    private var order: [UUID] = []
    private var heights: [UUID: CGFloat] = [:]
    private let lines = LineCache()

    /// False once chat has been scrolled back. New lines then wait in the model,
    /// so what's being read holds still.
    private var following = true
    /// The pointer is pressed on chat, or resting on something it could click.
    private var pressing = false
    private var hovering = false
    private var holding: Bool { pressing || hovering }
    /// Set while the app itself moves chat, so that isn't taken for the reader.
    private var scrollingByCode = false
    private var layoutWidth: CGFloat = 0
    private var generation = -1
    private var looks = 0
    private var fontSize = 0.0
    private var rowStyle = 0

    init(vm: BigscreenViewModel, emotes: EmoteImageStore, onLink: @escaping (String) -> Void,
         onUser: @escaping (String) -> Void) {
        self.vm = vm
        self.emotes = emotes
        self.onLink = onLink
        self.onUser = onUser
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func loadView() {
        let root = NSView()
        view = root

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("chat"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.gridStyleMask = []
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.onHold = { [weak self] down in self?.pressing = down }
        table.onClick = { [weak self] e in self?.clicked(e) }
        table.onHover = { [weak self] e in self?.hovered(e) }
        table.menuFor = { [weak self] e in self?.menu(for: e) }

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        jump.bezelStyle = .glass
        jump.controlSize = .large
        jump.isHidden = true
        jump.target = self
        jump.action = #selector(jumpPressed)
        jump.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(jump)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            jump.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            jump.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        guard timer == nil else { return }
        // In the common modes, so chat doesn't stop dead during a scroll.
        let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        timer?.invalidate()
        timer = nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = scroll.contentView.bounds.width
        guard width != layoutWidth, width > 0 else {
            if following { pinToBottom() }
            return
        }
        // A new width re-wraps everything.
        layoutWidth = width
        heights = [:]
        table.tableColumns.first?.width = width
        table.reloadData()
        if following { pinToBottom() }
    }

    // MARK: - Updates

    private func tick() {
        // A hidden window lays out chat for nobody. Lines wait in the model,
        // which caps them, and arrive together on coming back.
        guard view.window?.occlusionState.contains(.visible) == true else { return }
        if following, !holding { vm.flush() }
        if generation != emotes.generation || fontSize != vm.chatFontSize || rowStyle != vm.rowStyle
            || looks != vm.glorp.looks {
            generation = emotes.generation
            looks = vm.glorp.looks
            fontSize = vm.chatFontSize
            rowStyle = vm.rowStyle
            ChatText.size = fontSize
            heights = [:]
            table.reloadData()
            if following { pinToBottom() }
        }
        sync()
        updateJump()
    }

    /// Applies whatever changed since last time. Only ever touches the rows that
    /// did: new ones at the end, old ones off the top, and any combo that grew.
    private func sync() {
        let items = vm.items
        let ids = items.map(\.id)
        var grew = IndexSet()
        for (i, item) in items.enumerated() {
            if case .combo(_, _, let count, _) = item,
               case .combo(_, _, let old, _)? = byID[item.id], old != count {
                grew.insert(i)
            }
        }
        guard ids != order || !grew.isEmpty else { return }
        let old = order
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        order = ids
        heights = heights.filter { byID[$0.key] != nil }

        // Usually lines only leave from the top and arrive at the bottom.
        let kept = Set(ids)
        let dropped = old.prefix { !kept.contains($0) }.count
        let survivors = Array(old.dropFirst(dropped))
        guard survivors.count <= ids.count, Array(ids.prefix(survivors.count)) == survivors else {
            table.reloadData()
            if following { pinToBottom() }
            return
        }
        let before = scroll.contentView.bounds.origin.y
        let goneHeight = (0..<dropped).reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
        table.beginUpdates()
        if dropped > 0 { table.removeRows(at: IndexSet(0..<dropped), withAnimation: []) }
        if ids.count > survivors.count {
            table.insertRows(at: IndexSet(survivors.count..<ids.count), withAnimation: [])
        }
        table.endUpdates()
        if !grew.isEmpty {
            table.reloadData(forRowIndexes: grew, columnIndexes: [0])
        }
        if following {
            pinToBottom()
        } else if dropped > 0 {
            // Scrolled back: what's being read stays put as old lines go.
            scrollingByCode = true
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, before - goneHeight)))
            scroll.reflectScrolledClipView(scroll.contentView)
            scrollingByCode = false
        }
    }

    private var bottomY: CGFloat {
        max(0, table.frame.height - scroll.contentView.bounds.height)
    }

    private func pinToBottom() {
        scrollingByCode = true
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottomY))
        scroll.reflectScrolledClipView(scroll.contentView)
        scrollingByCode = false
    }

    private var atBottom: Bool {
        scroll.contentView.bounds.origin.y >= bottomY - 24
    }

    @objc private func scrolled() {
        guard !scrollingByCode else { return }
        if atBottom {
            if !following { resume() }
        } else if following {
            following = false
            updateJump()
        }
    }

    @objc private func jumpPressed() { resume() }

    private func resume() {
        following = true
        vm.flush()
        sync()
        pinToBottom()
        updateJump()
    }

    private func updateJump() {
        jump.isHidden = following
        guard !following else { return }
        let n = vm.pendingCount
        let title = n > 0 ? "\(n) new" : "Back to live"
        if jump.title != title { jump.title = title }
    }

    // MARK: - Rows

    /// Glorp's highlight for chat from people watching a stream.
    private func streamColor(_ item: ChatItem) -> NSColor? {
        guard case .message(let dl) = item, let hex = vm.glorp.highlight(dl.line.watching) else { return nil }
        return ChatText.uiColor(hex: hex)
    }

    private func text(_ item: ChatItem) -> NSAttributedString {
        lines.string(id: item.id, generation: emotes.generation + vm.glorp.looks, size: vm.chatFontSize) {
            ChatFormat.attributed(item, emotes: emotes)
        }
    }

    private var textWidth: CGFloat { max(40, layoutWidth - Self.inset * 2) }

    func numberOfRows(in tableView: NSTableView) -> Int { order.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard order.indices.contains(row), let item = byID[order[row]] else { return nil }
        let id = order[row]
        let dimmed = vm.isOffTopic(item)
        if case .combo(_, let emote, let count, _) = item {
            let rowView = AnyView(ComboRow(emote: emote, count: count, height: vm.chatFontSize, store: emotes)
                .opacity(dimmed ? 0.32 : 1)
                .padding(.horizontal, Self.inset))
            let ident = NSUserInterfaceItemIdentifier("combo")
            if let reused = tableView.makeView(withIdentifier: ident, owner: nil) as? NSHostingView<AnyView> {
                reused.rootView = rowView
                return reused
            }
            let host = NSHostingView(rootView: rowView)
            host.identifier = ident
            return host
        }
        let c = (tableView.makeView(withIdentifier: ChatCell.id, owner: nil) as? ChatCell) ?? {
            let c = ChatCell()
            c.identifier = ChatCell.id
            return c
        }()
        if case .message(let dl) = item, dl.broadcast {
            let gap = Self.rowGap / 2 + Self.broadcastGap
            c.showBoxed(text(item), width: textWidth, height: height(id) - gap * 2, top: gap)
        } else {
            c.show(text(item), width: textWidth, height: height(id) - Self.rowGap, top: Self.rowGap / 2,
                   dimmed: dimmed, highlighted: vm.isHighlighted(item), stream: streamColor(item))
        }
        return c
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard order.indices.contains(row) else { return 1 }
        return max(1, height(order[row]))
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    private func measure(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        let box = s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                 options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(box.height)
    }

    private func height(_ id: UUID) -> CGFloat {
        if let known = heights[id] { return known }
        guard let item = byID[id] else { return 0 }
        let h: CGFloat
        if case .message(let dl) = item, dl.broadcast {
            h = measure(text(item), width: textWidth - ChatCell.boxChrome)
                + ChatCell.boxPadding * 2 + Self.rowGap + Self.broadcastGap * 2
        } else if case .combo = item {
            // Room for the biggest the count gets, so a climbing combo never
            // changes the row's height and moves chat under the reader.
            h = ceil(max(ChatText.emoteHeight * 1.2 * 1.22, ChatText.size * 2 * 1.15)) + Self.rowGap
        } else {
            h = measure(text(item), width: textWidth) + Self.rowGap
        }
        heights[id] = h
        return h
    }

    // MARK: - Pointer

    private func target(_ event: NSEvent) -> ChatTextView.Target? {
        let p = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: p)
        guard row >= 0, let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ChatCell
        else { return nil }
        return cell.target(at: cell.convert(p, from: table))
    }

    private func hovered(_ event: NSEvent?) {
        let hit = event.flatMap(target) != nil
        // Only on a change: setting the arrow on every move took the cursor
        // back from the divider beside chat, which wants the resize arrows.
        guard hit != hovering else { return }
        hovering = hit
        (hit ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    private func clicked(_ event: NSEvent) {
        switch target(event) {
        case .link(let word): onLink(word)
        case .user(let nick): onUser(nick)
        case nil: endEditing()
        }
    }

    private func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        switch target(event) {
        case .link(let word):
            menu.addItem(Item("Open") { [weak self] in self?.onLink(word) })
            menu.addItem(Item("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(word, forType: .string)
            })
        case .user(let nick):
            menu.addItem(Item("Show \(nick)") { [weak self] in self?.onUser(nick) })
            if vm.accountName != nil, !vm.isMe(nick) {
                menu.addItem(Item("Whisper") { [weak self] in self?.vm.openWhispers(with: nick) })
                menu.addItem(Item("Mention") { [weak self] in self?.vm.composerPrefill = "\(nick) " })
            }
            menu.addItem(.separator())
            menu.addItem(Item(vm.isHighlighted(nick) ? "Stop Highlighting" : "Highlight") { [weak self] in
                self?.vm.toggleHighlight(nick)
            })
            if !vm.isMe(nick) {
                menu.addItem(Item("Ignore") { [weak self] in self?.vm.setIgnored(nick, true) })
            }
        case nil:
            return nil
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class Item: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func fire() { run() }
}

/// The handle between the picture and chat: the resize cursor from either side,
/// a blue line while it's under the pointer or being dragged, and the window x
/// of the pointer as it moves.
struct ChatDivider: NSViewRepresentable {
    var onDrag: (CGFloat) -> Void

    final class Handle: NSView {
        var onDrag: (CGFloat) -> Void = { _ in }
        private let line = CALayer()
        private var hot = false { didSet { update() } }
        private var dragging = false { didSet { update() } }
        private var area: NSTrackingArea?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            line.opacity = 0
            layer?.addSublayer(line)
        }
        required init?(coder: NSCoder) { fatalError("not supported") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            line.frame = CGRect(x: bounds.midX - 1.5, y: 0, width: 3, height: bounds.height)
            CATransaction.commit()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero,
                                   options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
        override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseEntered(with event: NSEvent) {
            hot = true
            NSCursor.resizeLeftRight.set()
        }
        override func mouseExited(with event: NSEvent) {
            hot = false
            if !dragging { NSCursor.arrow.set() }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            NSCursor.resizeLeftRight.set()
        }
        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            onDrag(event.locationInWindow.x)
        }
        override func mouseUp(with event: NSEvent) {
            dragging = false
            if !hot { NSCursor.arrow.set() }
        }

        private func update() {
            let on = hot || dragging
            effectiveAppearance.performAsCurrentDrawingAppearance {
                line.backgroundColor = NSColor.controlAccentColor.cgColor
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(on ? 0.12 : 0.25)
            line.opacity = on ? 1 : 0
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Handle {
        let v = Handle()
        v.onDrag = onDrag
        return v
    }

    func updateNSView(_ v: Handle, context: Context) { v.onDrag = onDrag }
}
