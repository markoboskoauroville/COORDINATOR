// Coordinator.swift (copied from CLAUDE_CONTROL v15; Coordinator (Mantra) v1 adds the honeycomb and the login switch): the Coordinator window. It only SHOWS what `coord` prints (the whole queue, every tab, the last
// decisions) and has three buttons. No queue logic here: the engine is Python (claude-code/tools/coord.py, workq.py,
// smartzone_autoopener.py). Marko, 19.12.2026: "pure mechanical force to run things", no credits for what is linear.
// Look: HONEYCOMB (MANTRA_PRODUCTION_DESIGN_GUIDE kit/mantra.css tokens; the faint honeycomb tiled behind; on is green #33D17A).
import AppKit

/// The faint honeycomb drawn as a tiled background, glow not shadow.
final class HoneyView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Look.bg.setFill(); bounds.fill()
        let r: CGFloat = 22, w = CGFloat(3).squareRoot() * r
        Look.copper.withAlphaComponent(0.09).setStroke()
        var row = -1
        while CGFloat(row) * 1.5 * r < bounds.height + r {
            var col = -1
            while CGFloat(col) * w < bounds.width + w {
                let cx = CGFloat(col) * w + (row % 2 != 0 ? w / 2 : 0), cy = CGFloat(row) * 1.5 * r
                let h = Look.hexagon(NSPoint(x: cx, y: cy), r - 2)
                h.lineWidth = 1
                h.stroke()
                col += 1
            }
            row += 1
        }
    }
}

final class CoordinatorWindow: NSObject, NSWindowDelegate {
    static let shared = CoordinatorWindow()
    var pauseAll: (() -> Void)?                       // set by the app: the same pause the menu has

    private var win: NSWindow?
    private let text = NSTextView()
    private let tabs = TabRowsView(frame: .zero)
    private let note = NSTextField(labelWithString: "")
    private let head = NSTextField(labelWithString: "Coordinator")
    private let sub = NSTextField(labelWithString: "TABS · RESTARTS · QUEUE")
    private var login: NSButton?
    private var timer: Timer?
    private var last = ""
    private var loading = false

    private static let bg = NSColor(red: 0x17 / 255, green: 0x14 / 255, blue: 0x11 / 255, alpha: 1)      // --bg #171411
    private static let ink = NSColor(red: 0xf3 / 255, green: 0xec / 255, blue: 0xdf / 255, alpha: 1)     // --ink
    private static let copper = NSColor(red: 0xe9 / 255, green: 0x85 / 255, blue: 0x3b / 255, alpha: 1)  // --ac
    private static let muted = NSColor(red: 0xa5 / 255, green: 0x99 / 255, blue: 0x8a / 255, alpha: 1)   // --mu
    private static let green = NSColor(red: 0x33 / 255, green: 0xd1 / 255, blue: 0x7a / 255, alpha: 1)   // --on

    static var script: String {
        NSHomeDirectory() + "/Developer/claude-code/tools/coord.py"
    }

    func show() {
        if win == nil { build() }
        if let w = win { Screens.beforeShow(w) }        // v12: where he put it, it stays
        NSApp.activate(ignoringOtherApps: true)
        win?.makeKeyAndOrderFront(nil)
        reload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.reload() }
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Coordinator (Mantra)"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = CoordinatorWindow.bg
        w.center()
        let content = HoneyView(frame: w.contentRect(forFrameRect: w.frame))
        w.contentView = content
        w.minSize = NSSize(width: 820, height: 520)

        // the headline: thin and large; the label under it mono and wide
        head.font = NSFont.systemFont(ofSize: 30, weight: .ultraLight)
        head.textColor = CoordinatorWindow.ink
        head.frame = NSRect(x: 18, y: content.bounds.height - 52, width: 400, height: 40)
        head.autoresizingMask = [.minYMargin]
        content.addSubview(head)
        sub.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        sub.attributedStringValue = NSAttributedString(string: sub.stringValue, attributes: [
            .kern: 3.0, .foregroundColor: CoordinatorWindow.copper, .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)])
        sub.frame = NSRect(x: 20, y: content.bounds.height - 70, width: 400, height: 16)
        sub.autoresizingMask = [.minYMargin]
        content.addSubview(sub)
        let lb = NSButton(frame: NSRect(x: content.bounds.width - 230, y: content.bounds.height - 56, width: 212, height: 34))
        lb.autoresizingMask = [.minXMargin, .minYMargin]
        lb.isBordered = false
        lb.wantsLayer = true
        lb.layer?.cornerRadius = 17
        lb.layer?.borderWidth = 1
        lb.target = self
        lb.action = #selector(toggleLogin)
        content.addSubview(lb)
        login = lb
        refreshLogin()

        // v7: the tab rows and the restarts above (they grow with the window), the queue text below
        let textH: CGFloat = 220
        let top = NSScrollView(frame: NSRect(x: 0, y: 64 + textH, width: content.bounds.width, height: content.bounds.height - 64 - textH - 82))
        top.autoresizingMask = [.width, .height]
        top.hasVerticalScroller = true
        top.drawsBackground = false
        top.contentView.drawsBackground = false
        tabs.frame = NSRect(origin: .zero, size: top.contentSize)
        tabs.autoresizingMask = [.width]
        tabs.say = { [weak self] s in self?.say(s); self?.reload() }
        top.documentView = tabs
        content.addSubview(top)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 64, width: content.bounds.width, height: textH))
        scroll.autoresizingMask = [.width]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textColor = CoordinatorWindow.ink
        text.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 14, height: 12)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: 4000, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = text
        content.addSubview(scroll)

        content.addSubview(button("Wake", #selector(wake), x: 14))
        content.addSubview(button("Close dead tabs", #selector(closeDead), x: 176))
        content.addSubview(button("Pause all", #selector(pause), x: 338))
        note.frame = NSRect(x: 510, y: 22, width: content.bounds.width - 524, height: 20)
        note.autoresizingMask = [.width]
        note.textColor = CoordinatorWindow.muted
        note.font = NSFont.systemFont(ofSize: 12)
        content.addSubview(note)
        Screens.open(w, name: "Coordinator")            // v12: size and place remembered; last, so the views grow with it
        win = w
    }

    private func button(_ title: String, _ sel: Selector, x: CGFloat) -> NSButton {
        let b = NSButton(frame: NSRect(x: x, y: 14, width: 150, height: 36))
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(red: 0x28 / 255, green: 0x22 / 255, blue: 0x1c / 255, alpha: 1).cgColor   // --rs
        b.layer?.borderColor = CoordinatorWindow.copper.cgColor
        b.layer?.borderWidth = 1
        b.layer?.cornerRadius = 10
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: CoordinatorWindow.ink, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        b.target = self
        b.action = sel
        return b
    }

    /// Runs coord.py off the main thread and hands back what it printed.
    private func run(_ args: [String], _ done: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", CoordinatorWindow.script] + args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin"
            p.environment = env
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            var out = ""
            do {
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                out = String(data: data, encoding: .utf8) ?? ""
            } catch {
                out = "coord could not start: \(error.localizedDescription)"
            }
            DispatchQueue.main.async { done(out) }
        }
    }

    private func reload() {
        if loading { return }
        loading = true
        run(["window"]) { [weak self] out in
            guard let self = self else { return }
            self.loading = false
            let j = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
            if let j { self.tabs.update(rows: j["rows"] as? [[String: Any]] ?? [], restarts: j["restarts"] as? [[String: Any]] ?? []) }
            let s = j?["text"] as? String ?? out       // no JSON: the error is shown as it came
            if s != self.last {                        // the scroll position stays when nothing changed
                self.last = s
                self.text.string = s
            }
        }
    }

    private func say(_ s: String) {
        note.stringValue = s
        note.textColor = CoordinatorWindow.green
    }

    @objc private func wake() {
        say("waking ...")
        run(["wake"]) { [weak self] out in self?.say("wake: " + String(out.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120))); self?.reload() }
    }

    @objc private func closeDead() {
        say("closing dead tabs ...")
        run(["close-dead", "--do"]) { [weak self] out in self?.say(String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))); self?.reload() }
    }

    @objc private func pause() {
        pauseAll?()
        say("pause all: asked (see the menu bar band)")
    }

    /// The switch "Starts with the Mac": on is green, off is white.
    func refreshLogin() {
        guard let b = login else { return }
        let on = Login.on
        let col = on ? CoordinatorWindow.green : NSColor.white
        b.layer?.borderColor = col.cgColor
        b.layer?.backgroundColor = (on ? CoordinatorWindow.green.withAlphaComponent(0.14) : NSColor.clear).cgColor
        b.layer?.shadowColor = col.cgColor
        b.layer?.shadowOpacity = on ? 0.6 : 0
        b.layer?.shadowRadius = 8
        b.layer?.shadowOffset = .zero
        b.attributedTitle = NSAttributedString(string: (on ? "●  " : "○  ") + "STARTS WITH THE MAC", attributes: [
            .foregroundColor: col, .kern: 1.5, .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)])
    }

    @objc private func toggleLogin() {
        if let e = Login.set(!Login.on) { say("login item: " + e) }
        refreshLogin()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}
