import SwiftUI
import AppKit
import DGGKit

/// A chat line drawn with TextKit, for places outside the chat table.
struct ChatLineLabel: NSViewRepresentable {
    let attributed: NSAttributedString
    let width: CGFloat

    func makeNSView(context: Context) -> ChatTextView { ChatTextView(width: width) }

    func updateNSView(_ v: ChatTextView, context: Context) {
        v.setWidth(width)
        v.apply(attributed)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChatTextView, context: Context) -> CGSize? {
        // Never wider than asked for, or the text can wrap at one width here and
        // another once it's on screen.
        let w = min(proposal.width ?? width, width)
        return CGSize(width: w, height: nsView.height(forWidth: w))
    }
}

extension NSAttributedString.Key {
    static let emote = NSAttributedString.Key("dggEmote")
    static let rainbow = NSAttributedString.Key("dggRainbow")
    static let chatLink = NSAttributedString.Key("dggLink")
    static let chatUser = NSAttributedString.Key("dggUser")
}

/// What to draw in the space left for an emote.
final class EmoteRun: NSObject {
    let look: EmoteLook
    let scale: CGFloat
    let store: EmoteImageStore

    init(look: EmoteLook, scale: CGFloat, store: EmoteImageStore) {
        self.look = look
        self.scale = scale
        self.store = store
    }
}

/// Text with emotes and rainbow names laid over it. Draws its own glyphs
/// with TextKit 1, which reports where each one landed so emote layers can be
/// placed over them, and is far lighter than a text view per row.
final class ChatTextView: NSView {
    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    let textContainer: NSTextContainer
    private var overlays: [(range: NSRange, layer: CALayer)] = []
    private var applied: NSAttributedString?
    private var measured: (width: CGFloat, height: CGFloat)?

    init(width: CGFloat = 100) {
        textContainer = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 0
        super.init(frame: .zero)
        textStorage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(textContainer)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    /// Clicks belong to whatever holds this, which works out what was hit.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setWidth(_ w: CGFloat) {
        guard textContainer.size.width != w else { return }
        textContainer.size = CGSize(width: w, height: .greatestFiniteMagnitude)
        needsLayout = true
        needsDisplay = true
    }

    /// The text always wraps at the view's own width.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        setWidth(newSize.width)
    }

    /// Measured on a copy, so asking about a width never changes where the
    /// drawn text wraps. SwiftUI asks at several trial widths, and when the
    /// last one wasn't the one it settled on, the words ran past the bubble.
    func height(forWidth w: CGFloat) -> CGFloat {
        if let measured, measured.width == w { return measured.height }
        let storage = NSTextStorage(attributedString: textStorage)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: w, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        let h = ceil(manager.usedRect(for: container).height)
        measured = (w, h)
        return h
    }

    func apply(_ s: NSAttributedString) {
        // Identity check: rebuilding the layers would restart their animations.
        guard applied !== s else { return }
        applied = s
        measured = nil
        textStorage.setAttributedString(s)

        overlays.forEach { $0.layer.removeFromSuperlayer() }
        overlays = []
        let all = NSRange(location: 0, length: s.length)
        s.enumerateAttribute(.emote, in: all) { value, range, _ in
            guard let run = value as? EmoteRun else { return }
            let l = EmoteLayer(look: run.look, scale: run.scale, store: run.store)
            overlays.append((range, l))
        }
        s.enumerateAttribute(.rainbow, in: all) { value, range, _ in
            guard value != nil else { return }
            let l = RainbowNameLayer(text: s.attributedSubstring(from: range))
            overlays.append((range, l))
        }
        if let host = layer {
            overlays.forEach { host.addSublayer($0.layer) }
        }
        needsLayout = true
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let host = layer {
            overlays.forEach { if $0.layer.superlayer == nil { host.addSublayer($0.layer) } }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let glyphs = layoutManager.glyphRange(for: textContainer)
        layoutManager.drawBackground(forGlyphRange: glyphs, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }

    override func layout() {
        super.layout()
        // Every time, not only when the width changes: the text can settle into
        // new lines at the same width, and an emote left behind sits on top of it.
        guard !overlays.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutManager.ensureLayout(for: textContainer)
        for (range, l) in overlays {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let r = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            l.position = CGPoint(x: r.midX, y: r.midY)
        }
        CATransaction.commit()
    }

    enum Target { case link(String), user(String) }

    /// What's under a point in this view. Asks about the glyph actually there,
    /// because the layout manager otherwise answers with the nearest one, and a
    /// click in the empty end of a line would count as hitting its last word.
    func target(at p: CGPoint) -> Target? {
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let glyph = layoutManager.glyphIndex(for: p, in: textContainer)
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                             in: textContainer)
        guard box.insetBy(dx: -4, dy: -2).contains(p) else { return nil }
        let i = layoutManager.characterIndexForGlyph(at: glyph)
        guard i < textStorage.length else { return nil }
        if let link = textStorage.attribute(.chatLink, at: i, effectiveRange: nil) as? String {
            return .link(link)
        }
        if let nick = textStorage.attribute(.chatUser, at: i, effectiveRange: nil) as? String {
            return .user(nick)
        }
        return nil
    }
}

/// A T5 name: a rainbow sliding along behind the letters.
final class RainbowNameLayer: CALayer {
    private static let period: CGFloat = 260

    init(text: NSAttributedString) {
        super.init()
        let opaque = NSMutableAttributedString(attributedString: text)
        opaque.addAttribute(.foregroundColor, value: NSColor.white,
                            range: NSRange(location: 0, length: opaque.length))
        let size = opaque.size()
        bounds = CGRect(origin: .zero, size: size)

        let mask = CALayer()
        mask.frame = bounds
        mask.contents = NSImage(size: size, flipped: true) { _ in
            opaque.draw(at: .zero)
            return true
        }.layerContents
        mask.contentsScale = Screen.scale
        self.mask = mask

        // Drawn once into a strip that repeats every period, so sliding it by
        // exactly one period loops with no visible seam.
        let cycles = Int(ceil(size.width / Self.period)) + 1
        let stripSize = CGSize(width: CGFloat(cycles) * Self.period, height: max(1, size.height))
        let colors = [(1.0, 0.25, 0.25), (1.0, 0.65, 0.1), (1.0, 0.95, 0.2),
                      (0.3, 0.9, 0.35), (0.3, 0.6, 1.0), (0.75, 0.35, 1.0), (1.0, 0.25, 0.25)]
            .map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        let strip = NSImage.drawn(stripSize) { cg in
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                            colors: colors as CFArray, locations: nil) else { return }
            for i in 0..<cycles {
                let x = CGFloat(i) * Self.period
                cg.saveGState()
                cg.clip(to: CGRect(x: x, y: 0, width: Self.period, height: stripSize.height))
                cg.drawLinearGradient(gradient, start: CGPoint(x: x, y: 0),
                                                 end: CGPoint(x: x + Self.period, y: 0), options: [])
                cg.restoreGState()
            }
        }
        let band = CALayer()
        band.contents = strip.layerContents
        band.anchorPoint = .zero
        band.bounds = CGRect(origin: .zero, size: stripSize)
        band.position = .zero
        addSublayer(band)

        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -Self.period
        slide.toValue = 0
        slide.duration = 3
        slide.repeatCount = .infinity
        band.add(slide, forKey: "flow")
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not supported") }
}

/// A lone emote outside a text line, for combos and the emote picker.
struct EmoteView: NSViewRepresentable {
    let look: EmoteLook
    let scale: CGFloat
    let store: EmoteImageStore

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ v: Host, context: Context) {
        v.show(look, scale: scale, store: store)
    }

    final class Host: NSView {
        private var shown: EmoteLayer?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("not supported") }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ look: EmoteLook, scale: CGFloat, store: EmoteImageStore) {
            // Same art: leave it running through count changes.
            if let shown, shown.look.base.image == look.base.image,
               shown.look.base.width == look.base.width, shown.scale == scale { return }
            shown?.removeFromSuperlayer()
            let l = EmoteLayer(look: look, scale: scale, store: store)
            layer?.addSublayer(l)
            shown = l
            needsLayout = true
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shown?.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }
    }
}

enum ChatText {
    /// Driven by the font-size setting; rows are rebuilt on every render so a
    /// change takes effect immediately.
    static var size: CGFloat = 15

    static var font: NSFont { .systemFont(ofSize: size) }
    static var bold: NSFont { .systemFont(ofSize: size, weight: .bold) }
    static var italic: NSFont { NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask) }
    static var emoteHeight: CGFloat { size * 1.25 }

    /// Pinning the line height keeps rows evenly spaced. Without it an emote
    /// attachment is taller than the text and that single line grows, so
    /// messages with emotes sat further apart than plain ones.
    static var paragraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let h = (size * 1.62).rounded()
        p.minimumLineHeight = h
        p.maximumLineHeight = h
        p.lineBreakMode = .byWordWrapping
        return p
    }

    /// Heights in the stylesheet assume about 30px emotes.
    static var emoteScale: CGFloat { emoteHeight / 30 }

    private static let blank = NSImage(size: CGSize(width: 1, height: 1))

    /// Leaves a gap the right size. The emote itself is a layer over the text.
    static func emote(_ look: EmoteLook, store: EmoteImageStore) -> NSAttributedString {
        let a = NSTextAttachment()
        a.image = blank
        let scale = emoteScale
        a.bounds = CGRect(x: 0, y: -emoteHeight * 0.19,
                          width: CGFloat(look.advance) * scale, height: emoteHeight)
        let str = NSMutableAttributedString(attachment: a)
        let all = NSRange(location: 0, length: str.length)
        str.addAttribute(.paragraphStyle, value: Self.paragraph, range: all)
        str.addAttribute(.emote, value: EmoteRun(look: look, scale: scale, store: store), range: all)
        return str
    }

    /// Drawn clear, with the rainbow layer showing through in its place.
    static func rainbowNick(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: Self.bold,
            .foregroundColor: NSColor.clear,
            .paragraphStyle: Self.paragraph,
            .rainbow: true,
        ])
    }

    /// An image sitting on the text baseline, scaled to the line.
    static func attachment(_ image: NSImage, height: CGFloat? = nil) -> NSAttributedString {
        let a = NSTextAttachment()
        a.image = image
        let height = height ?? emoteHeight
        let w = image.size.height > 0 ? image.size.width * (height / image.size.height) : height
        // Nudge down so the glyph sits optically centred on the baseline.
        a.bounds = CGRect(x: 0, y: -height * 0.19, width: w, height: height)
        let str = NSMutableAttributedString(attachment: a)
        str.addAttribute(.paragraphStyle, value: Self.paragraph,
                         range: NSRange(location: 0, length: str.length))
        return str
    }

    static func plain(_ s: String, _ color: NSColor, bold: Bool = false,
                      italic: Bool = false) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: italic ? Self.italic : bold ? Self.bold : Self.font,
            .foregroundColor: color,
            .paragraphStyle: Self.paragraph,
        ])
    }

    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// `#kick/name` and the like, which is how embeds get shared in chat. The
    /// same platforms the site turns into links.
    private static let embedLink = try? NSRegularExpression(
        pattern: "^#(kick|kick-vod|twitch|twitch-vod|twitch-clip|youtube|youtube-live|facebook|rumble|vimeo|angelthump|linkers)/[\\w/?=.-]{3,}$")

    static func isLink(_ word: String) -> Bool {
        if word.hasPrefix("#") {
            let all = NSRange(location: 0, length: (word as NSString).length)
            return embedLink?.firstMatch(in: word, range: all) != nil
        }
        guard word.contains("."), word.count > 3 else { return false }
        let all = NSRange(location: 0, length: (word as NSString).length)
        return links?.firstMatch(in: word, range: all) != nil
            || newerDomain?.firstMatch(in: word, range: all) != nil
    }

    /// Apple's link finder misses newer endings, destiny.gg among them.
    private static let newerDomain = try? NSRegularExpression(
        pattern: "^(https?://)?([a-z0-9-]+\\.)+(gg|tv|io|me|ly|app|dev|so|sh|xyz|co|live|lol|to)(/\\S*)?$",
        options: .caseInsensitive)

    /// Tapping one is handled by `ChatCell`, which finds this attribute.
    static func link(_ s: String) -> NSAttributedString {
        let color = Look.theme?.action ?? NSColor.dynamic(light: NSColor(red: 0.04, green: 0.38, blue: 0.75, alpha: 1),
                                                          dark: NSColor(red: 0.42, green: 0.72, blue: 1, alpha: 1))
        return NSAttributedString(string: s, attributes: [
            .font: Self.font,
            .foregroundColor: color,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: color,
            .paragraphStyle: Self.paragraph,
            .chatLink: s,
        ])
    }

    /// Too faint to see as a shadow. It just keeps white text off a white stream.
    static let lift: NSShadow = {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.5)
        s.shadowBlurRadius = 3
        s.shadowOffset = CGSize(width: 0, height: 1)
        return s
    }()

    static let siteGreentext = NSColor(red: 0x6c / 255, green: 0xa5 / 255, blue: 0x28 / 255, alpha: 1)
    /// The site's, the theme's, or the colour from Glorp's look profile.
    nonisolated(unsafe) static var greentext = readable(siteGreentext)

    /// The site's colours are all chosen for a dark page, and pale ones vanish on
    /// a light one. In light mode this darkens them until they can be read.
    static func readable(_ color: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            guard !appearance.isDark else { return color }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard let rgb = color.usingColorSpace(.sRGB) else { return color }
            rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
            let brightness = 0.3 * r + 0.59 * g + 0.11 * b
            let scale = min(1, 0.42 / max(brightness, 0.01))
            return NSColor(srgbRed: r * scale, green: g * scale, blue: b * scale, alpha: a)
        }
    }

    /// Glorp's look profile's colour for lines that mention you. Picked with
    /// its theme; with no theme it's for a dark page, so light mode keeps its
    /// own pale one.
    nonisolated(unsafe) static var glorpMention: NSColor?

    /// The site's `$color-chat-highlight`, with a pale match for light mode,
    /// or the theme's.
    static let highlight = NSColor(name: nil) { appearance in
        if let theme = Look.theme { return glorpMention ?? theme.mention }
        return appearance.isDark
            ? glorpMention ?? NSColor(red: 0x06 / 255, green: 0x26 / 255, blue: 0x3e / 255, alpha: 1)
            : NSColor(red: 0.83, green: 0.92, blue: 0.99, alpha: 1)
    }

    /// Chat's words, and the quieter parts around them.
    static var ink: NSColor { Look.theme?.text ?? .labelColor }
    static var inkDim: NSColor { Look.theme?.dim ?? .secondaryLabelColor }
    static var inkFaint: NSColor { Look.theme?.dim.withAlphaComponent(0.6) ?? .tertiaryLabelColor }

    static func uiColor(hex: String?) -> NSColor {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), !h.isEmpty else {
            return ink.withAlphaComponent(0.78)
        }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else {
            return ink.withAlphaComponent(0.78)
        }
        return readable(NSColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                                green: CGFloat((v >> 8) & 0xFF) / 255,
                                blue: CGFloat(v & 0xFF) / 255, alpha: 1))
    }
}
