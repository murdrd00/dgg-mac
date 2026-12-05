import SwiftUI
import AppKit
import WebKit

/// A web page opened from the app. On a Mac every link goes to the browser the
/// user chose, which has their sign-ins, except a DinkDonk movie poll
/// (dinkdonk.mov), which opens in a small window that floats beside chat so a
/// new poll link from the caster can still be seen and clicked.
struct WebPage: Identifiable, Equatable {
    let url: URL
    var id: URL { url }

    var isPoll: Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "dinkdonk.mov" || host.hasSuffix(".dinkdonk.mov")
    }

    @MainActor
    static func open(_ url: URL, inApp: @escaping (WebPage) -> Void = { _ in }) {
        let page = WebPage(url: url)
        if page.isPoll {
            PollWindow.show(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

extension View {
    /// Kept so shared code reads the same; on a Mac pages open in the browser.
    func webSheet(_ page: Binding<WebPage?>) -> some View { self }
}

/// The floating window for DinkDonk polls. One at a time.
@MainActor
enum PollWindow {
    private static var window: NSPanel?

    static func show(_ url: URL) {
        let panel = window ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.title = "DinkDonk"
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.contentView = WKWebView(frame: p.contentRect(forFrameRect: p.frame))
            p.center()
            window = p
            return p
        }()
        (panel.contentView as? WKWebView)?.load(URLRequest(url: url))
        panel.makeKeyAndOrderFront(nil)
    }
}

/// A link that opens in the browser.
struct WebLink: View {
    let title: String
    let destination: URL

    init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    var body: some View {
        Link(title, destination: destination)
    }
}
