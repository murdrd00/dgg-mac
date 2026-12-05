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
