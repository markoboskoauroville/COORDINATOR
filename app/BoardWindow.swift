// BoardWindow.swift (v5, Marko 20.12.2026, queue item 186): "We need to have our custom web browser ... the rest of the UI
// I don't need. I just need to switch between tabs and see what's going on." One window, one WKWebView on the Delivery Board
// (127.0.0.1:8838, DELIVERY_BOARD_PRIVATE): no address bar, no toolbar; a normal title bar. Size and place remembered.
// When the board server does not answer, the window starts it (launchctl kickstart com.mantra.delivery-board) and retries.
import AppKit
import WebKit

final class BoardWindow: NSObject, NSWindowDelegate, WKNavigationDelegate {
    static let shared = BoardWindow()
    static let url = URL(string: "http://127.0.0.1:8838/")!
    private var win: NSWindow?
    private var web: WKWebView?
    private var tries = 0

    func show() {
        if win == nil { build() }
        if let w = win { Screens.place(w) }             // v9: the MacBook Pro screen, never the BenQ
        NSApp.activate(ignoringOtherApps: true)
        win?.makeKeyAndOrderFront(nil)
        if web?.url == nil { load() } else { web?.reload() }      // v6: each show gets the page as it is now
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Delivery Board"
        w.isReleasedWhenClosed = false
        w.backgroundColor = NSColor(red: 0x14 / 255, green: 0x12 / 255, blue: 0x10 / 255, alpha: 1)
        w.minSize = NSSize(width: 520, height: 360)
        w.delegate = self
        if !w.setFrameUsingName("DeliveryBoard") { w.center() }
        w.setFrameAutosaveName("DeliveryBoard")
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                       // localStorage kept between launches
        let v = WKWebView(frame: w.contentView!.bounds, configuration: cfg)
        v.autoresizingMask = [.width, .height]
        v.navigationDelegate = self
        v.setValue(false, forKey: "drawsBackground")
        w.contentView?.addSubview(v)
        win = w; web = v
    }

    private func load() { web?.load(URLRequest(url: BoardWindow.url, cachePolicy: .reloadIgnoringLocalCacheData)) }

    /// A link to anything but the board opens in the default browser; the board itself stays in this window.
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = a.request.url, u.host != "127.0.0.1" || u.port != 8838 || a.targetFrame == nil {
            NSWorkspace.shared.open(u); decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { tries = 0 }

    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        tries += 1
        if tries == 1 { BoardWindow.kickstart() }
        if tries < 6 { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.load() } }
    }

    static func kickstart() {
        Activity.shared.add("Delivery Board server started (launchctl kickstart)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["kickstart", "gui/\(getuid())/com.mantra.delivery-board"]
        try? p.run()
    }
}
