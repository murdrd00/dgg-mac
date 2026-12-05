import AppKit
import SwiftUI

extension NSColor {
    /// A colour that follows light and dark, resolved when it's drawn.
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDark ? dark : light
        }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight]) == .darkAqua
        || bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight]) == .vibrantDark }
}

extension NSImage {
    /// Drawn top-down, like a UIKit renderer.
    static func drawn(_ size: CGSize, _ draw: @escaping (CGContext) -> Void) -> NSImage {
        NSImage(size: size, flipped: true) { _ in
            if let ctx = NSGraphicsContext.current?.cgContext { draw(ctx) }
            return true
        }
    }

    /// Pixels at the screen's scale, for a layer's contents.
    var layerContents: CGImage? {
        var rect = CGRect(origin: .zero, size: size)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int(size.width * scale)),
                                   pixelsHigh: max(1, Int(size.height * scale)), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return cgImage(forProposedRect: &rect, context: nil, hints: nil) }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

enum Screen {
    static var scale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }
}

/// Puts whatever has the keyboard down, the way tapping away does on a phone.
@MainActor
func endEditing() {
    NSApp.keyWindow?.makeFirstResponder(nil)
}

extension View {
    /// Shows or hides the window's close, minimize and zoom buttons, as video
    /// players do: they come and go with the picture's controls.
    func windowButtons(visible: Bool) -> some View {
        background(WindowButtons(visible: visible))
    }
}

private struct WindowButtons: NSViewRepresentable {
    let visible: Bool

    /// Puts the buttons back when the picture goes, whatever they were.
    final class Watcher: NSView {
        weak var host: NSWindow?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { WindowButtons.set(host, true) }
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { host = window }
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }

    func updateNSView(_ v: Watcher, context: Context) {
        let visible = visible
        DispatchQueue.main.async { Self.set(v.window, visible) }
    }

    static func set(_ window: NSWindow?, _ visible: Bool) {
        guard let window else { return }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(kind) else { continue }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                b.animator().alphaValue = visible ? 1 : 0
            }
        }
    }
}
