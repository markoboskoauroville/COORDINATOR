// Restarts.swift (v7): the Restart button of a tab, the record of every restart, and the tab rows of the window.
// Marko, 22.12.2026: "If this app (Coordinator) needs to be updated to the next level, you do it." The rules are Python
// (claude-code/tools/coord_restart.py): who may be restarted, the limits, the empty-box guard. This app shows, types and
// keeps the record: one line per /clear in ~/.mantra/workq/restarts.jsonl, whoever asked for it (button, strategist, watcher).
import AppKit

enum Coord {
    static func run(_ args: [String], timeout: Double) -> (Int32, String) {
        AppDelegate.sh("/usr/bin/env", ["python3", CoordinatorWindow.script] + args, timeout: timeout)
    }
    static func json(_ args: [String], timeout: Double = 30) -> [String: Any]? {
        let (rc, out) = run(args, timeout: timeout)
        return rc == 0 ? (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] : nil
    }
}

enum RestartLog {
    static let path = NSHomeDirectory() + "/.mantra/workq/restarts.jsonl"
    private static let q = DispatchQueue(label: "coordinator.restarts")

    /// `facts` were read before the /clear; the result is added here.
    static func add(_ facts: [String: Any], ok: Bool, result: String, newSid: String, seconds: Int) {
        var l = facts
        l["ok"] = ok; l["result"] = result; l["new_sid"] = String(newSid.prefix(8)); l["seconds"] = seconds
        guard var d = try? JSONSerialization.data(withJSONObject: l, options: [.sortedKeys]) else { return }
        d.append(0x0a)
        q.sync {
            let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            guard fd >= 0 else { Log.line("restarts.jsonl could not be written"); return }
            _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
        }
    }

    /// The last n lines, newest first; a torn line is skipped.
    static func last(_ n: Int = 20) -> [[String: Any]] {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Array(s.split(separator: "\n").reversed().lazy
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }.prefix(n))
    }
}

/// `coord restart <pid>`: it waits up to ten minutes for the empty box, so a second click takes it back.
final class RestartJobs {
    static let shared = RestartJobs()
    private var running: [Int: Process] = [:]
    private var takenBack: Set<Int> = []              // the second click came before the process had started (v8)
    private let lock = NSLock()

    func isRunning(_ pid: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return running[pid] != nil }

    func cancel(_ pid: Int) {
        lock.lock(); defer { lock.unlock() }
        guard let p = running[pid] else { return }
        if p.isRunning { p.terminate() } else { takenBack.insert(pid) }     // terminate() raises on a process not started
    }

    /// false = one is already waiting for this tab.
    @discardableResult
    func start(_ pid: Int, reason: String, done: @escaping (String) -> Void) -> Bool {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", CoordinatorWindow.script, "restart", String(pid), reason]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin"
        p.environment = env
        lock.lock()
        guard running[pid] == nil else { lock.unlock(); return false }
        running[pid] = p
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            var line = "the restart could not start"
            self.lock.lock()                          // started or taken back, never both
            let back = self.takenBack.contains(pid)
            let started = !back && (try? p.run()) != nil
            self.lock.unlock()
            if back { line = "restart taken back" }
            if started {
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                line = p.terminationReason == .uncaughtSignal ? "restart taken back"
                    : String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            self.lock.lock(); self.running[pid] = nil; self.takenBack.remove(pid); self.lock.unlock()
            Log.line("restart \(pid) (\(reason)): \(line)")
            DispatchQueue.main.async { done(line) }
        }
        return true
    }
}

/// One row per tab (name, step, token bar with a mark at the notice and at the stop, unread messages, Restart) and the
/// list of restarts under it.
final class TabRowsView: NSView {
    var say: ((String) -> Void)?
    private var rows: [[String: Any]] = []
    private var restarts: [[String: Any]] = []
    private var buttons: [Int: NSButton] = [:]
    private static let rowH: CGFloat = 46, lineH: CGFloat = 18, left: CGFloat = 20
    private static let red = NSColor(red: 0xe5 / 255, green: 0x4b / 255, blue: 0x3f / 255, alpha: 1)

    override var isFlipped: Bool { true }

    func update(rows: [[String: Any]], restarts: [[String: Any]]) {
        self.rows = rows
        self.restarts = restarts
        // v8: a worker that finished its step loses its button; while a restart waits it stays, to take it back
        let pids = Set(rows.compactMap { $0["pid"] as? Int }.filter { pid in
            RestartJobs.shared.isRunning(pid) || rows.contains { $0["pid"] as? Int == pid && ($0["restart"] as? String ?? "") != "" }
        })
        for (pid, b) in buttons where !pids.contains(pid) { b.removeFromSuperview(); buttons[pid] = nil }
        for r in rows {
            guard let pid = r["pid"] as? Int, (r["restart"] as? String ?? "") != "" else { continue }
            let b = buttons[pid] ?? make(pid)
            let short = String((r["name"] as? String ?? "").split(separator: "_").first ?? "")
            let busy = RestartJobs.shared.isRunning(pid)
            paint(b, busy ? "Take back" : "Restart", busy)
            b.setAccessibilityLabel((busy ? "Take back restart " : "Restart ") + short)
            b.toolTip = (r["restart"] as? String) == "order"
                ? "The strategist saves its state first, then it clears itself and goes on."
                : "Waits until the tab is idle and its input box is empty, then /clear and run: it goes on with the step it holds."
        }
        let h = CGFloat(rows.count) * Self.rowH + 44 + CGFloat(max(restarts.count, 1)) * Self.lineH + 10
        setFrameSize(NSSize(width: frame.width, height: max(h, enclosingScrollView?.contentSize.height ?? 0)))
        place()
        needsDisplay = true
    }

    private func make(_ pid: Int) -> NSButton {
        let b = NSButton(frame: .zero)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = Look.raised.cgColor
        b.layer?.borderWidth = 1
        b.layer?.cornerRadius = 8
        b.tag = pid
        b.target = self
        b.action = #selector(press(_:))
        addSubview(b)
        buttons[pid] = b
        return b
    }

    private func paint(_ b: NSButton, _ title: String, _ busy: Bool) {
        b.layer?.borderColor = (busy ? Look.green : Look.copper).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: busy ? Look.green : Look.ink, .font: NSFont.systemFont(ofSize: 12, weight: .semibold)])
    }

    private func place() {
        for (i, r) in rows.enumerated() {
            guard let pid = r["pid"] as? Int, let b = buttons[pid] else { continue }
            b.frame = NSRect(x: bounds.width - 18 - 92, y: CGFloat(i) * Self.rowH + 9, width: 92, height: 28)
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place(); needsDisplay = true }

    @objc private func press(_ b: NSButton) {
        let pid = b.tag
        if RestartJobs.shared.isRunning(pid) { RestartJobs.shared.cancel(pid); return }
        say?("restart: waiting for the idle tab and an empty input box ...")
        RestartJobs.shared.start(pid, reason: "button") { [weak self] line in
            self?.say?(line)
            self.map { $0.update(rows: $0.rows, restarts: $0.restarts) }
        }
        update(rows: rows, restarts: restarts)
    }

    private func put(_ s: String, _ r: NSRect, _ color: NSColor, _ font: NSFont, right: Bool = false) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        p.alignment = right ? .right : .left
        (s as NSString).draw(in: r, withAttributes: [.foregroundColor: color, .font: font, .paragraphStyle: p])
    }

    override func draw(_ dirtyRect: NSRect) {
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let nameW = max(240, bounds.width * 0.36)
        let barX = Self.left + nameW + 16
        let barW = max(80, bounds.width - barX - 18 - 92 - 14 - 76 - 56)
        for (i, r) in rows.enumerated() {
            let y = CGFloat(i) * Self.rowH
            let tok = r["tokens"] as? Int, notice = r["notice"] as? Int ?? 150_000, stop = r["stop"] as? Int ?? 250_000
            let role = r["role"] as? String ?? ""
            put(r["name"] as? String ?? "?", NSRect(x: Self.left, y: y + 6, width: nameW, height: 17),
                role == "strategy" ? Look.copper : Look.ink, NSFont.systemFont(ofSize: 13, weight: .semibold))
            let step = r["step"] as? String ?? (role == "worker" ? "holds no step" : role)
            put("\(r["model"] as? String ?? "?") · \(r["status"] as? String ?? "?") · \(step)",
                NSRect(x: Self.left, y: y + 24, width: nameW, height: 15), Look.muted, NSFont.systemFont(ofSize: 11))

            let track = NSRect(x: barX, y: y + 18, width: barW, height: 10)
            let full = CGFloat(max(stop * 6 / 5, tok ?? 0))
            Look.raised.setFill()
            NSBezierPath(roundedRect: track, xRadius: 5, yRadius: 5).fill()
            let col = (tok ?? 0) >= stop ? Self.red : ((tok ?? 0) >= notice ? Look.copper : Look.green)
            if let tok, tok > 0 {
                col.setFill()
                NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(10, barW * CGFloat(tok) / full), height: 10),
                             xRadius: 5, yRadius: 5).fill()
            }
            for mark in [notice, stop] {
                let x = track.minX + barW * CGFloat(mark) / full
                Look.ink.withAlphaComponent(0.8).setFill()
                NSRect(x: x - 0.75, y: track.minY - 4, width: 1.5, height: 18).fill()
                put("\(mark / 1000)", NSRect(x: x - 20, y: track.maxY + 4, width: 40, height: 12), Look.muted,
                    NSFont.monospacedSystemFont(ofSize: 9, weight: .regular))
            }
            put(tok.map { "\($0 / 1000)K" } ?? "?", NSRect(x: track.maxX + 6, y: y + 15, width: 46, height: 16), tok == nil ? Look.muted : col, mono, right: true)
            let n = r["unread"] as? Int ?? 0
            if n > 0 {
                put("\(n) unread", NSRect(x: track.maxX + 60, y: y + 15, width: 76, height: 16), Look.copper,
                    NSFont.systemFont(ofSize: 12, weight: .semibold))
            }
            Look.copper.withAlphaComponent(0.16).setFill()
            NSRect(x: Self.left, y: y + Self.rowH - 1, width: bounds.width - Self.left - 18, height: 1).fill()
        }
        var y = CGFloat(rows.count) * Self.rowH + 16
        ("RESTARTS" as NSString).draw(at: NSPoint(x: Self.left, y: y), withAttributes: [
            .kern: 3.0, .foregroundColor: Look.copper, .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)])
        y += 22
        if restarts.isEmpty { put("none yet", NSRect(x: Self.left, y: y, width: 300, height: 16), Look.muted, mono) }
        for l in restarts {
            let ok = l["ok"] as? Bool ?? false
            let at = String((l["time"] as? String ?? "").dropFirst(5))
            let name = String((l["tab"] as? String ?? "?").split(separator: "_").first ?? "?")
            let tk = (l["tokens"] as? Int).map { "\($0 / 1000)K" } ?? "?"
            let line = "\(at)  \(name)  \(tk)  \(l["reason"] as? String ?? "")  ·  \(l["step"] as? String ?? "no step held")"
                + "  ·  state \(l["state_commit"] as? String ?? "?")  ·  \(l["messages"] as? Int ?? 0) waiting"
                + (ok ? "" : "  ·  \(l["result"] as? String ?? "failed")")
            put(line, NSRect(x: Self.left, y: y, width: bounds.width - Self.left - 18, height: 16), ok ? Look.ink : Self.red, mono)
            y += Self.lineH
        }
    }
}
