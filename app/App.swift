// Coordinator (Mantra): its own menu-bar app. The copper hexagon in the menu bar says the coordination engine is alive;
// a click opens the Coordinator window (what `coord` prints, and three buttons). Starts with the Mac (login item).
// Marko, 19.12.2026: "I want to see its icon in the menu bar when it's running ... run this app with system automatically.
// Plus give it Honeycomb design." v1: the icon, the window, the login item. v2: the hand: typing into iTerm in process
// (ITerm.swift: text, 0.6 s, Return as its own write, one typist per tab), clear-and-run with the check that the turn started,
// and the local API on 127.0.0.1:8872 (Api.swift) that claude-code/tools/other_sessions.py calls first.
// v4 (Marko 20.12.2026, queue item 186): a click on the hexagon opens the Delivery Board (127.0.0.1:8838, one tab per
// running task, DELIVERY_BOARD_PRIVATE); v5: in its own bare window (BoardWindow.swift); right-click or Control/Option-click shows the menu (which also has 'Delivery Board').
// v7: a row per tab (token bar, unread messages, Restart) and the record of restarts (Restarts.swift). v8: the button goes when its worker finishes its step.
// v9: both windows open on the MacBook Pro screen (Screens.swift). v12 (Marko 23.12.2026): only the first time; then where he put them.
// v11 (S 23.12.2026): a "together" line in the list: Wispr Flow may live beside Vox while it is Vox's English engine.
// v10 (Marko 23.12.2026): only one of Vox to Txt, Wispr Flow, Speechify runs at a time (OneOfThree.swift).
// No queue logic here: decisions stay in the Python engine (claude-code/tools/coord.py, smartzone_autoopener.py).
import AppKit
import ServiceManagement

let VERSION = 12
let APP_NAME = "Coordinator (Mantra)"

enum Look {
    static let bg = NSColor(red: 0x17 / 255, green: 0x14 / 255, blue: 0x11 / 255, alpha: 1)       // --bg #171411
    static let ink = NSColor(red: 0xf3 / 255, green: 0xec / 255, blue: 0xdf / 255, alpha: 1)      // --ink
    static let copper = NSColor(red: 0xe9 / 255, green: 0x85 / 255, blue: 0x3b / 255, alpha: 1)   // --ac
    static let muted = NSColor(red: 0xa5 / 255, green: 0x99 / 255, blue: 0x8a / 255, alpha: 1)    // --mu
    static let green = NSColor(red: 0x33 / 255, green: 0xd1 / 255, blue: 0x7a / 255, alpha: 1)    // on is green
    static let raised = NSColor(red: 0x28 / 255, green: 0x22 / 255, blue: 0x1c / 255, alpha: 1)   // --rs

    static func hexagon(_ c: NSPoint, _ r: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        for i in 0..<6 {
            let a = (CGFloat(i) * 60 + 30) * .pi / 180
            let q = NSPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            if i == 0 { p.move(to: q) } else { p.line(to: q) }
        }
        p.close()
        return p
    }

    /// The menu-bar mark: a hexagon with a dot. Copper when the engine is alive, grey when it is not.
    static func glyph(alive: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let col = alive ? copper : NSColor(white: 0.62, alpha: 1)
            let h = hexagon(NSPoint(x: 9, y: 9), 7.6)
            h.lineWidth = 1.8
            col.setStroke(); h.stroke()
            col.setFill()
            NSBezierPath(ovalIn: NSRect(x: 9 - 2.6, y: 9 - 2.6, width: 5.2, height: 5.2)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

enum Login {
    static var on: Bool { SMAppService.mainApp.status == .enabled }
    @discardableResult static func set(_ want: Bool) -> String? {
        do {
            if want { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch { NSLog("[Coordinator] login item: %@", error.localizedDescription); return error.localizedDescription }
    }
    /// At the first start the login item is switched on; after that only the switch changes it.
    static func firstStart() {
        let k = "loginItemAskedOnce"
        if !UserDefaults.standard.bool(forKey: k) {
            UserDefaults.standard.set(true, forKey: k)
            if !on { set(true) }
        }
    }
}

@main
struct Main {
    static func main() {
        let a = CommandLine.arguments
        if a.count > 1, a[1] == "version" { print("v\(VERSION)"); exit(0) }
        // v6: Claude Control lives here now. `Coordinator hook` = Claude Code's PreToolUse hook (the clean pause);
        // `claudectl ...` (~/.local/bin/claudectl) runs this binary with the same words as before. No window for either.
        if a.count > 1, a[1] == "hook" { exit(Reg.hook()) }
        if a.count > 1, CLI.words.contains(a[1]) { exit(CLI.run(a)) }
        if a.count > 1, a[1] == "--open" { UserDefaults.standard.set(true, forKey: "openWindowAtStart") }
        let app = NSApplication.shared
        let d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.accessory)          // menu bar only, no Dock icon
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var timer: Timer?
    private var alive = false
    private var aliveKnown = false
    private var visObs: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ n: Notification) {
        let key = "NSStatusItem Preferred Position CoordinatorBar"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(3, forKey: key) }
        UserDefaults.standard.set(true, forKey: "NSStatusItem Visible CoordinatorBar")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "CoordinatorBar"
        item.isVisible = true
        visObs = item.observe(\.isVisible, options: [.new]) { i, _ in if !i.isVisible { DispatchQueue.main.async { i.isVisible = true } } }
        if let b = item.button {
            b.image = Look.glyph(alive: false)
            b.setAccessibilityLabel(APP_NAME)
            b.target = self
            b.action = #selector(clicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        HoverCard.attach(to: item) { [weak self] in
            let a = self?.alive ?? false
            return HoverCard.Content(name: APP_NAME, what: "The hand and the window of the queue: tabs, steps, decisions. Click: the menu.",
                                     state: a ? "ENGINE RUNNING" : "ENGINE STOPPED", stateColor: a ? Look.green : .white,
                                     lines: ["Starts with the Mac: " + (Login.on ? "on" : "off") + " · API 127.0.0.1:\(Api.port) · v\(VERSION)"]
                                        + Sessions.shared.stateLines() + Activity.shared.lines.prefix(3))
        }
        Login.firstStart()
        Api.shared.start()
        CoordinatorWindow.shared.pauseAll = { Sessions.shared.pauseAll() }      // v6: in process, no claudectl round trip
        Sessions.shared.start()
        OneOfThree.start()
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        Updater.checkAtStart()
        if UserDefaults.standard.bool(forKey: "openWindowAtStart") {
            UserDefaults.standard.removeObject(forKey: "openWindowAtStart")
            CoordinatorWindow.shared.show()
        }
    }

    /// Another copy was asked to open (Claude Control's menu line runs `open -a Coordinator (Mantra)`): show the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        CoordinatorWindow.shared.show()
        return false
    }

    /// The engine is alive when the watchdog loop (smartzone_autoopener.py) runs.
    private func check() {
        DispatchQueue.global(qos: .utility).async {
            let (rc, _) = Self.sh("/usr/bin/pgrep", ["-f", "tools/smartzone_autoopener.py$"])
            let a = rc == 0
            DispatchQueue.main.async {
                if a != self.alive || !self.aliveKnown {
                    self.alive = a; self.aliveKnown = true
                    self.item.button?.image = Look.glyph(alive: a)
                    self.item.button?.toolTip = "\(APP_NAME): engine " + (a ? "running" : "stopped")
                }
            }
        }
    }

    @objc func clicked(_ s: NSStatusBarButton) {
        if let e = NSApp.currentEvent, e.type == .leftMouseUp,
           e.modifierFlags.intersection([.control, .option]).isEmpty {
            deliveryBoard(); return
        }
        let m = NSMenu()
        m.autoenablesItems = false
        let head = NSMenuItem(title: alive ? "Engine running" : "Engine stopped", action: nil, keyEquivalent: "")
        head.isEnabled = false
        head.attributedTitle = NSAttributedString(string: head.title, attributes: [
            .foregroundColor: alive ? Look.green : NSColor.secondaryLabelColor, .font: NSFont.boldSystemFont(ofSize: 13)])
        m.addItem(head)
        m.addItem(.separator())
        Sessions.shared.addItems(to: m)          // v6: what Claude Control's menu had (RESUME SESSIONS, pause, resume)
        m.addItem(.separator())
        add(m, "Delivery Board (one tab per running task)", #selector(deliveryBoard), key: "d")
        add(m, "Open Coordinator…", #selector(open), key: "o")
        add(m, "Running sessions", #selector(runningSessions), key: "r")
        // on is green, off is white (the menu is dark so that white can be read)
        m.appearance = NSAppearance(named: .darkAqua)
        let one = add(m, "Only one dictation app", #selector(toggleOne))
        one.attributedTitle = NSAttributedString(string: "Only one dictation app: " + (OneOfThree.on ? "ON" : "OFF"), attributes: [
            .foregroundColor: OneOfThree.on ? Look.green : NSColor.white, .font: NSFont.menuFont(ofSize: 0)])
        let li = add(m, "Start with the Mac", #selector(toggleLogin))
        li.state = Login.on ? .on : .off
        add(m, "API: 127.0.0.1:\(Api.port)  (type, clear-and-run, state)", nil)
        if !Activity.shared.lines.isEmpty {
            m.addItem(.separator())
            add(m, "WHAT THE HAND DID", nil)
            for l in Activity.shared.lines.prefix(5) { add(m, String(l.prefix(110)), nil) }
        }
        m.addItem(.separator())
        add(m, "Check for update", #selector(update))
        add(m, "About: \(APP_NAME) v\(VERSION)", nil)
        m.addItem(.separator())
        add(m, "Quit", #selector(quit), key: "q")
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }

    @discardableResult
    private func add(_ m: NSMenu, _ t: String, _ sel: Selector?, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
        i.target = self; i.isEnabled = sel != nil
        m.addItem(i)
        return i
    }

    @objc func open() { CoordinatorWindow.shared.show() }
    /// The board is served by launchd (com.mantra.delivery-board, DELIVERY_BOARD_PRIVATE/board.py) on 127.0.0.1:8838.
    @objc func deliveryBoard() {
        Activity.shared.add("Delivery Board opened")
        BoardWindow.shared.show()
    }
    /// Marko, 19.12.2026: "if I by mistake close my Claude running sessions website ... there should be menu item called
    /// running sessions and then it will start my claude-web and open the webpage."  The viewer's own command does both:
    /// it starts the server when it is down and shows the page (through a login shell: its python lives in pyenv).
    /// When it did not show the page itself (~/.claude-web/no-open, or no answer), the page is opened here.
    @objc func runningSessions() {
        Activity.shared.add("Running sessions: the viewer started, the page opened")
        DispatchQueue.global().async {
            let r = AppDelegate.sh("/bin/zsh", ["-lic", "claude-web 2>&1"], timeout: 30)
            let shown = r.0 == 0 && r.1.contains("claude-web: http") && !r.1.contains("browser not opened")
            if !shown {
                DispatchQueue.main.async { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8973/")!) }
            }
        }
    }

    @objc func toggleOne() { OneOfThree.on.toggle() }
    @objc func toggleLogin() { Login.set(!Login.on); CoordinatorWindow.shared.refreshLogin() }
    @objc func update() { Updater.checkAtStart(delay: 0, manual: true) }
    @objc func quit() { NSApp.terminate(nil) }

    static func claudectl(_ args: [String]) {
        DispatchQueue.global().async { _ = sh(NSHomeDirectory() + "/.local/bin/claudectl", args, timeout: 30) }
    }

    @discardableResult
    static func sh(_ exe: String, _ args: [String], timeout: Double = 8) -> (Int32, String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin"
        p.environment = env
        do { try p.run() } catch { return (-1, "") }
        var data = Data()
        let got = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { data = out.fileHandleForReading.readDataToEndOfFile(); got.signal() }   // a full pipe never blocks the child
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); _ = got.wait(timeout: .now() + 2); return (-2, "") }
        _ = got.wait(timeout: .now() + 5)
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
