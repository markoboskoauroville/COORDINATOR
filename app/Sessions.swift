// Sessions.swift (v6, 21.12.2026, queue item 186 step 4): Claude Control (Mantra) lives on in Coordinator.
// Marko 20.12.2026: "I don't need anymore this app ... to pause everything. The coordinator can do this."
// The logic is Core.swift + Registry.swift, copied from CLAUDE_CONTROL v16 (only the never-stopped word and the hook check
// added). This file is CLAUDE_CONTROL's AppDelegate menu and 3-second look, moved: RESUME SESSIONS, each session with
// Pause / Freeze / Resume, Pause all / Freeze all / Resume all, stop and keep, closed sessions, the watchdog, the shutdown mark.
// Coordinator starts with the Mac and never quits by itself, so the "quit 60 s after the last session" rule is gone.
import AppKit

final class Sessions: NSObject {
    static let shared = Sessions()
    private(set) var sessions: [Session] = []
    private(set) var registry: [Entry] = []
    private(set) var notices: [String] = []
    private var busy = false
    private var refreshing = false
    private var noticeAge = 0
    private var timer: Timer?
    var changed: (() -> Void)?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: nil) { _ in
            Reg.markShutdown()
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    var anyStopped: Bool { sessions.contains { $0.isPaused } }
    var pending: [Entry] { Reg.resumable(registry) }
    var summary: String { Core.summary(sessions) }

    // ------------------------------------------------------------ actions (the same calls Claude Control made)
    func pauseAll() { work { if Reg.hookInstalled { Reg.softSet(nil) } else { _ = Core.pauseAll(by: "marko") } } }
    @objc func cleanPauseAll() { work { Reg.softSet(nil) } }
    @objc func freezeAll() { work { _ = Core.pauseAll(by: "marko") } }
    @objc func doResume() { work { Reg.softClear(nil); self.say(Core.resumeSessions().1); _ = Core.toolsDo(false)() } }
    private func session(_ m: NSMenuItem) -> Session? { sessions.first { $0.pid == Int32(m.tag) } }
    private func entry(_ m: NSMenuItem) -> Entry? { registry.first { $0.id == (m.representedObject as? String) } }
    @objc func cleanPauseOne(_ m: NSMenuItem) { guard let s = session(m), !s.sid.isEmpty else { return }; work { Reg.softSet(s.sid) } }
    @objc func freezeOne(_ m: NSMenuItem) { guard let s = session(m) else { return }; work { _ = Core.pauseSessions(only: [s.pid], by: "marko") } }
    @objc func resumeOne(_ m: NSMenuItem) { guard let s = session(m) else { return }; work { self.resume(s) } }
    private func resume(_ s: Session) {
        if !s.sid.isEmpty { Reg.softClear(s.sid) }
        if Reg.softState(s.sid) == "holding" || Reg.softState(s.sid) == "asked" { Reg.softClear(nil) }     // it was held by "pause all"
        say(Core.resumeSessions(only: [s.pid]).1)
    }
    @objc func reopenOne(_ m: NSMenuItem) { guard let e = entry(m) else { return }; work { self.say(Reg.reopen([e])) } }
    @objc func reopenAll() {
        let l = pending.filter { e in !sessions.contains { $0.sid == e.id } }
        work { self.say(Reg.reopen(l)); if !l.isEmpty { self.say(["RESUME SESSIONS: \(l.count) sent to iTerm: " + l.map { $0.name }.joined(separator: ", ")]) } }
    }
    @objc func forgetOne(_ m: NSMenuItem) { guard let e = entry(m) else { return }; work { Reg.setState([e.id], nil) } }
    @objc func forgetAll() { let ids = Set(registry.filter { $0.state != "live" }.map { $0.id }); work { Reg.setState(ids, nil) } }

    /// "Stop all sessions and shut down": every session is kept to be continued, ended, and then the Mac is shut down.
    @objc func stopAll(_ m: NSMenuItem) {
        let shutdown = m.tag == 1
        NSApp.activate(ignoringOtherApps: true)
        let al = NSAlert()
        al.messageText = shutdown ? "Stop all \(sessions.count) Claude sessions and shut down the Mac?" : "Stop all \(sessions.count) Claude sessions and keep them for later?"
        al.informativeText = "Each session is ended; its conversation is already saved. Next time, open Coordinator's menu and choose RESUME SESSIONS: each one continues in iTerm. A step that is running right now is cut off and will be checked again when the session continues."
        al.addButton(withTitle: shutdown ? "Stop and shut down" : "Stop and keep")
        al.addButton(withTitle: "Cancel")
        guard al.runModal() == .alertFirstButtonReturn else { return }
        work {
            let (_, left) = Reg.park()
            if !left.isEmpty { self.say(["Still running, the Mac was NOT shut down: " + left.joined(separator: ", ")]); return }
            if shutdown {
                let (rc, _) = Core.sh("/usr/bin/osascript", ["-e", "tell application \"System Events\" to shut down"], timeout: 30)
                if rc != 0 { self.say(["The sessions are stopped and kept, but macOS did not accept the shut down. Shut down from the Apple menu."]) }
            } else { self.say(["All sessions are stopped and kept. Bring them back from this menu."]) }
        }
    }

    // ------------------------------------------------------------ the API (Api.swift): pid or name, as claudectl takes them
    /// POST /pause {"target": pid|name, "clean": true}  ·  no target = every session
    func apiPause(_ target: String?, clean: Bool, by: String) -> (Bool, String) {
        if clean && !Reg.hookInstalled { return (false, "the clean pause needs the PreToolUse hook in ~/.claude/settings.json") }
        guard let t = target, !t.isEmpty else {
            if clean { Reg.softSet(nil); kick(); return (true, "clean pause asked for every session") }
            let r = Core.pauseAll(by: by); kick(); return (true, r)
        }
        let (s, err) = Core.find(t)
        guard let s else { return (false, err) }
        if clean {
            guard !s.sid.isEmpty else { return (false, "\(s.name): no session id known") }
            Reg.softSet(s.sid); kick(); return (true, "\(s.name): clean pause asked, it holds at its next step")
        }
        let n = Core.pauseSessions(only: [s.pid], by: by); kick()
        return (true, "\(s.name) (pid \(s.pid)): \(n) process(es) stopped")
    }
    /// POST /resume {"target": pid|name}  ·  no target = every session and the tools
    func apiResume(_ target: String?) -> (Bool, String) {
        guard let t = target, !t.isEmpty else { Reg.softClear(nil); let r = Core.resumeAll(); kick(); return (true, r) }
        let (s, err) = Core.find(t)
        guard let s else { return (false, err) }
        if !s.sid.isEmpty { Reg.softClear(s.sid) }
        let (n, notes) = Core.resumeSessions(only: [s.pid]); kick()
        return (true, (["\(s.name) (pid \(s.pid)): \(n) process(es) continued"] + notes).joined(separator: "\n"))
    }
    /// POST /reopen {"target": "all" | part of a name | session id}
    func apiReopen(_ target: String?) -> (Bool, String) {
        let reg = Core.scan().map { Reg.sync($0) } ?? Reg.load()
        var list = Reg.resumable(reg)
        if let t = target, !t.isEmpty, t != "all" {
            let w = t.lowercased()
            list = reg.filter { $0.state != "live" && ($0.id == t || $0.name.lowercased().contains(w)) }
        }
        if list.isEmpty { return (false, "nothing to bring back") }
        let notes = Reg.reopen(list); kick()
        return (true, (notes + ["\(list.count) session(s) sent to iTerm"]).joined(separator: "\n"))
    }
    private func kick() { DispatchQueue.main.async { self.refresh() } }

    private func work(_ f: @escaping () -> Void) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global().async { f(); DispatchQueue.main.async { self.busy = false; self.refresh() } }
    }

    /// A notice: kept for the menu and the hover card, and shown as a macOS notification.
    private func say(_ notes: [String]) {
        guard !notes.isEmpty else { return }
        DispatchQueue.main.async { self.notices = Array((notes + self.notices).prefix(3)) }
        if Core.testDir != nil { return }
        for n in notes {
            Log.line("[sessions] " + n)
            let text = n.replacingOccurrences(of: "\\", with: " ").replacingOccurrences(of: "\"", with: "'")
            Core.sh("/usr/bin/osascript", ["-e", "display notification \"\(text)\" with title \"Coordinator (Mantra)\""], timeout: 5)
        }
    }

    // ------------------------------------------------------------ words
    func word(_ s: Session) -> String {
        let now = Date().timeIntervalSince1970
        switch s.state {
        case "paused":
            var l = "FROZEN"
            if let t = s.since { l += " \(Int((now - t) / 60)) min" }
            if s.by == "agent" { l += " (by an agent)" }
            return l
        case "stopped": return "STOPPED, not paused here"
        default:
            if s.soft == "holding" { return "PAUSED at a step" }
            if s.soft == "asked" { return "PAUSE ASKED, holds at its next step" }
            return s.status == "busy" ? "WORKING" : (s.status == "idle" ? "WAITING FOR YOU" : (s.status.isEmpty ? "RUNNING" : s.status.uppercased()))
        }
    }
    func label(_ s: Session) -> String {
        var l = s.name + "  ·  " + (s.folder as NSString).lastPathComponent + "  ·  " + word(s)
        if s.detached { l += "  ·  needs fg in its tab" }
        if s.typing { l += "  ·  YOU LAST TYPED HERE" }
        return l
    }
    func label(_ e: Entry) -> String {
        let how = e.state == "interrupted" ? "cut off by a restart" : (e.state == "parked" ? "stopped and kept" : (e.state == "reopening" ? "opening in iTerm" : "closed"))
        return e.name + "  ·  " + (e.cwd as NSString).lastPathComponent + "  ·  " + how + " " + Core.clock(e.seen) + (e.status == "busy" ? "  ·  was working" : "")
    }
    func stateLines() -> [String] {
        var l = [summary]
        for s in sessions.prefix(6) { l.append((s.isPaused ? "❚❚ " : "▶ ") + label(s)) }
        for e in pending.prefix(4) { l.append("⟲ " + label(e)) }
        l += notices.prefix(1)
        return l
    }

    // ------------------------------------------------------------ the menu part (Coordinator's right-click menu)
    private func add(_ m: NSMenu, _ title: String, _ sel: Selector?, tag: Int = 0, obj: String? = nil, on: Bool = true) {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self; i.tag = tag; i.representedObject = obj; i.isEnabled = on && sel != nil
        m.addItem(i)
    }
    func addItems(to m: NSMenu) {
        let hook = Reg.hookInstalled
        // Claude Control v11 (Marko, 13.12.2026): RESUME SESSIONS opens every session that was open before the restart.
        let back = pending.filter { e in !sessions.contains { $0.sid == e.id } }
        let rs = NSMenuItem(title: back.isEmpty ? "RESUME SESSIONS  (nothing to reopen)" : "RESUME SESSIONS  (\(back.count) to reopen in iTerm)",
                            action: #selector(reopenAll), keyEquivalent: "")
        rs.target = self; rs.isEnabled = !back.isEmpty
        rs.attributedTitle = NSAttributedString(string: rs.title, attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        m.addItem(rs)
        for e in back.prefix(12) { add(m, "      " + e.name + "  ·  " + (e.cwd as NSString).lastPathComponent, nil) }
        let day = Date().timeIntervalSince1970 - 12 * 3600
        let done = registry.filter { ($0.reopened ?? 0) > day && ($0.state == "live" || $0.state == "reopening") }
        if !done.isEmpty { add(m, "Reopened " + Core.clock(done.map { $0.reopened! }.max()!) + ": " + done.map { $0.name }.joined(separator: ", "), nil) }
        m.addItem(.separator())
        add(m, summary + (pending.isEmpty ? "" : " · \(pending.count) to bring back"), nil)
        for s in sessions {
            let i = NSMenuItem(title: (s.isPaused ? "❚❚  " : "▶  ") + label(s), action: nil, keyEquivalent: "")
            let sub = NSMenu(); sub.autoenablesItems = false
            let tag = Int(s.pid)
            if s.isPaused { add(sub, "Resume", #selector(resumeOne(_:)), tag: tag) }
            add(sub, hook ? "Pause (finishes its step, then holds)" : "Pause (needs the hook, not installed)", #selector(cleanPauseOne(_:)), tag: tag, on: hook && s.soft.isEmpty && !s.isStopped && !s.sid.isEmpty)
            add(sub, "Freeze now (stops in the middle)", #selector(freezeOne(_:)), tag: tag, on: !s.isStopped)
            sub.addItem(.separator())
            add(sub, "\(s.procs) process\(s.procs == 1 ? "" : "es")  ·  pid \(s.pid)", nil)
            if let p = registry.first(where: { $0.id == s.sid })?.lastPrompt { add(sub, "Last prompt: " + String(p.prefix(90)), nil) }
            i.submenu = sub; m.addItem(i)
        }
        if !sessions.isEmpty {
            m.addItem(.separator())
            add(m, hook ? "Pause all sessions (each finishes its step, then holds)" : "Pause all sessions (needs the hook, not installed)", #selector(cleanPauseAll), on: hook && sessions.contains { !$0.isPaused })
            add(m, "Freeze all now", #selector(freezeAll), on: sessions.contains { !$0.isStopped })
            add(m, "Resume all", #selector(doResume), on: anyStopped)
        }
        if !back.isEmpty {
            m.addItem(.separator())
            add(m, "TO BRING BACK one by one (stopped by a restart, or kept)", nil)
            for e in back { addEntry(m, e) }
        }
        let old = Reg.closed(registry) + registry.filter { $0.state == "reopening" }
        if !old.isEmpty {
            let i = NSMenuItem(title: "Closed sessions", action: nil, keyEquivalent: "")
            let sub = NSMenu(); sub.autoenablesItems = false
            for e in old { addEntry(sub, e) }
            sub.addItem(.separator())
            add(sub, "Forget all closed and kept sessions", #selector(forgetAll))
            i.submenu = sub; m.addItem(.separator()); m.addItem(i)
        }
        if !sessions.isEmpty {
            m.addItem(.separator())
            add(m, "Stop all sessions and keep them for later…", #selector(stopAll(_:)), tag: 0)
            add(m, "Stop all sessions and shut down the Mac…", #selector(stopAll(_:)), tag: 1)
        }
        if !notices.isEmpty {
            m.addItem(.separator())
            for n in notices { add(m, n, nil) }
        }
    }
    private func addEntry(_ m: NSMenu, _ e: Entry) {
        let i = NSMenuItem(title: "⟲  " + label(e), action: nil, keyEquivalent: "")
        let sub = NSMenu(); sub.autoenablesItems = false
        add(sub, e.status == "busy" && e.state != "ended" ? "Bring back in iTerm and continue the work" : "Bring back in iTerm", #selector(reopenOne(_:)), obj: e.id, on: e.state != "reopening")
        add(sub, "Forget", #selector(forgetOne(_:)), obj: e.id)
        if let p = e.lastPrompt { sub.addItem(.separator()); add(sub, "Last prompt: " + String(p.prefix(90)), nil) }
        i.submenu = sub; m.addItem(i)
    }

    // ------------------------------------------------------------ every 3 s, in the background: the watchdog, then ps
    func refresh() {
        if refreshing { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            let look = Core.scan()
            let notes = self.busy || look == nil ? [] : Core.watchdog(look)
            let now = notes.isEmpty ? look : Core.scan()
            let s = now.flatMap { Core.sessions($0) }
            let reg = now.map { Reg.sync($0) }
            self.say(notes)
            DispatchQueue.main.async {
                self.refreshing = false
                guard let s, !self.busy else { return }
                self.sessions = s
                if let reg { self.registry = reg }
                if !s.contains(where: { $0.isStopped }) && notes.isEmpty && !self.notices.isEmpty && self.noticeAge > 20 { self.notices = [] }
                self.noticeAge = notes.isEmpty ? self.noticeAge + 1 : 0
                self.changed?()
            }
        }
    }
}
