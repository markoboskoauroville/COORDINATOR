// ITerm.swift (v2): the hand. Types into an iTerm2 session found by its tty, in process (NSAppleScript on iTerm's scripting
// interface), no paste, no Python, no Macro Recorder. Marko, 19.12.2026: "it was typing the prompt to continue, but
// unfortunately no enter ... through API type the prompt and press enter."
// Text and Return are two writes: 'write text <line> newline NO', 0.6 s, then 'write text ""' (Return alone). One write with
// the newline reaches Claude Code as a paste and the line stays unsent.
// One typist per tab: the same lock file as claude-code/tools/other_sessions.py (/tmp/iterm_type_<tty>.lock, flock), held
// for text + Return, so a Python typist and this app never interleave ("/exit/exit", 19.12.2026).
import AppKit

enum ITerm {
    static func validTTY(_ t: String) -> Bool {
        t.range(of: #"^/dev/ttys[0-9]+$"#, options: .regularExpression) != nil
    }

    /// An AppleScript string expression for any text: quotes and backslashes escaped, control codes dropped, new lines kept.
    static func literal(_ text: String) -> String {
        let clean = String(text.replacingOccurrences(of: "\r", with: "").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.value >= 32 }
                            .map(Character.init))
        let parts = clean.components(separatedBy: "\n").map {
            "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return parts.joined(separator: " & linefeed & ")
    }

    /// Runs `body` inside `tell s` for the session with this tty. "ok", "none" (no such tab) or "error: ...".
    static func inSession(_ tty: String, _ body: String) -> String {
        let src = """
        tell application "iTerm2"
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                if tty of s is "\(tty)" then
                  tell s
                    \(body)
                  end tell
                  return "ok"
                end if
              end repeat
            end repeat
          end repeat
          return "none"
        end tell
        """
        var out = "error"
        let work = {
            var err: NSDictionary?
            let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
            if let err { out = "error: " + ((err[NSAppleScript.errorMessage] as? String) ?? "\(err)") }
            else { out = r?.stringValue ?? "error: no answer" }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        return out
    }

    /// The tab lock shared with other_sessions.py.
    static func withLock<T>(_ tty: String, _ f: () -> T) -> T {
        let path = "/tmp/iterm_type_" + tty.replacingOccurrences(of: "/", with: "_") + ".lock"
        let fd = open(path, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return f()
    }

    /// Types `text` (may be empty) and, when `enter`, presses Return as its own write 0.6 s later. Never call on the main thread.
    @discardableResult
    static func type(_ tty: String, _ text: String, enter: Bool = true) -> String {
        guard validTTY(tty) else { return "error: bad tty" }
        return withLock(tty) {
            if !text.isEmpty {
                let r = inSession(tty, "write text \(literal(text)) newline NO")
                if r != "ok" { return r }
                if enter { usleep(600_000) }
            }
            return enter ? inSession(tty, "write text \"\"") : "ok"
        }
    }

    /// Return alone (the second chance when a turn did not start).
    static func enter(_ tty: String) -> String {
        guard validTTY(tty) else { return "error: bad tty" }
        return withLock(tty) { inSession(tty, "write text \"\"") }
    }
}

/// The Claude Code session that lives in a tab: read from ~/.claude/sessions/<pid>.json, the pid's tty from ps.
struct ClaudeSession {
    let pid: Int32
    let sid: String
    let status: String
    let name: String

    static var dir: String { NSHomeDirectory() + "/.claude/sessions" }

    static func tty(ofPid pid: Int32) -> String {
        let (_, out) = AppDelegate.sh("/bin/ps", ["-o", "tty=", "-p", String(pid)], timeout: 5)
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "??" ? "" : "/dev/" + t
    }

    static func all() -> [ClaudeSession] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var l: [ClaudeSession] = []
        for n in names where n.hasSuffix(".json") {
            guard let d = fm.contents(atPath: dir + "/" + n),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = (j["pid"] as? NSNumber)?.int32Value, kill(pid, 0) == 0 else { continue }
            l.append(ClaudeSession(pid: pid, sid: (j["sessionId"] as? String) ?? "", status: (j["status"] as? String) ?? "",
                                   name: (j["name"] as? String) ?? ""))
        }
        return l
    }

    static func inTab(_ tty: String) -> ClaudeSession? { all().first { ClaudeSession.tty(ofPid: $0.pid) == tty } }
    static func byPid(_ pid: Int32) -> ClaudeSession? { all().first { $0.pid == pid } }

    /// Size of the session's transcript, to see a turn begin.
    static func transcriptSize(_ sid: String) -> UInt64 {
        guard !sid.isEmpty else { return 0 }
        let root = NSHomeDirectory() + "/.claude/projects"
        let fm = FileManager.default
        for p in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let f = root + "/" + p + "/" + sid + ".jsonl"
            if let a = try? fm.attributesOfItem(atPath: f), let s = a[.size] as? NSNumber { return s.uint64Value }
        }
        return 0
    }
}

enum Log {
    static let path = "/tmp/coordinator.log"
    static func line(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm:ss "
        let l = f.string(from: Date()) + s + "\n"
        NSLog("[Coordinator] %@", s)
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(l.utf8)); h.closeFile() }
        else { try? l.write(toFile: path, atomically: true, encoding: .utf8) }
        DispatchQueue.main.async { Activity.shared.add(l.trimmingCharacters(in: .newlines)) }
    }
}

/// The last things the hand did, for the menu and the hover card.
final class Activity {
    static let shared = Activity()
    private(set) var lines: [String] = []
    func add(_ s: String) { lines = Array(([s] + lines).prefix(6)) }
}

/// Wait for an idle tab with an empty input box (v7), /clear, wait for the new session, the prompt, Return, then make sure the turn started.
enum ClearAndRun {
    private static var running = Set<String>()
    private static let guardQ = DispatchQueue(label: "coordinator.clear-and-run")

    struct Result { var ok: Bool; var steps: [String]; var newSid: String }

    /// Blocking; call off the main thread.
    static func run(tty: String, prompt: String, clear: Bool = true, reason: String = "") -> Result {
        var r = Result(ok: false, steps: [], newSid: "")
        var facts: [String: Any]?
        let begun = Date()
        defer {                                      // one line per restart, also when it failed
            if let facts {
                RestartLog.add(facts, ok: r.ok, result: r.steps.last ?? "", newSid: r.newSid, seconds: Int(Date().timeIntervalSince(begun)))
            }
        }
        func step(_ s: String) { r.steps.append(s); Log.line("\(tty): \(s)") }
        guard ITerm.validTTY(tty) else { step("bad tty"); return r }
        let taken: Bool = guardQ.sync { running.insert(tty).inserted }
        guard taken else { step("a clear-and-run is already running in this tab"); return r }
        defer { guardQ.sync { _ = running.remove(tty) } }

        guard let before = ClaudeSession.inTab(tty) else { step("no Claude session in this tab"); return r }
        step("session \(before.name.isEmpty ? String(before.pid) : before.name) pid \(before.pid) sid \(before.sid.prefix(8)) status \(before.status)")
        var sid = before.sid
        if clear {
            let why = reason.isEmpty ? "API call" : reason
            facts = Coord.json(["restart-facts", String(before.pid), why])
                ?? ["time": ISO8601DateFormatter().string(from: Date()), "tab": before.name, "pid": Int(before.pid),
                    "sid": String(before.sid.prefix(8)), "reason": why, "error": "coord restart-facts failed"]
            // "/clear" typed behind Marko's own text does not clear: the guard of strategy_refresh.py decides, nothing is typed without it
            guard Coord.run(["ready", String(before.pid), "30"], timeout: 45).0 == 0 else {
                step("NOT CLEARED: the tab was not idle with an empty input box within 30 s, nothing typed"); return r
            }
            let t = ITerm.type(tty, "/clear")
            step("/clear typed: \(t)")
            guard t == "ok" else { return r }
            let until = Date().addingTimeInterval(20)
            var seen = false
            while Date() < until {
                usleep(500_000)
                if let s = ClaudeSession.byPid(before.pid), !s.sid.isEmpty, s.sid != before.sid { sid = s.sid; seen = true; break }
            }
            guard seen else {
                step("NOT CLEARED: no new session id within 20 s, the prompt was not typed")
                AppDelegate.sh(NSHomeDirectory() + "/.local/bin/whatsapp",
                               ["Coordinator: the tab \(before.name.isEmpty ? tty : before.name) did not clear. Look at it."], timeout: 30)
                return r
            }
            step("new session \(sid.prefix(8))")
            usleep(1_000_000)                       // the fresh prompt box settles
        }
        let size0 = ClaudeSession.transcriptSize(sid)
        let t = ITerm.type(tty, prompt)
        step("prompt typed (\(prompt.count) characters) + Return: \(t)")
        guard t == "ok" else { return r }
        for attempt in 1...2 {
            let until = Date().addingTimeInterval(10)
            while Date() < until {
                usleep(500_000)
                let s = ClaudeSession.byPid(before.pid)
                if let s, !s.sid.isEmpty { sid = s.sid }
                if s?.status == "busy" || ClaudeSession.transcriptSize(sid) > size0 {
                    r.ok = true; r.newSid = sid
                    step("TURN STARTED (session \(sid.prefix(8)), status \(s?.status ?? "?"))")
                    return r
                }
            }
            if attempt == 1 { step("no turn after 10 s, Return once more: " + ITerm.enter(tty)) }
        }
        r.newSid = sid
        step("FAILED: the turn did not start")
        AppDelegate.sh(NSHomeDirectory() + "/.local/bin/whatsapp",
                       ["Coordinator: the tab \(before.name.isEmpty ? tty : before.name) was cleared but did not continue. Look at it."], timeout: 30)
        return r
    }
}
