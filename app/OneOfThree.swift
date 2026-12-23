// OneOfThree.swift: only ONE dictation program alive at a time (Marko, 23.12.2026, spoken: "the Wispr Flow should be in the
// exclude list when I start Speechify, Wispr Flow going out, and all other combinations. Only one of three can be active at a
// time."). Lives in Coordinator because Coordinator starts with the Mac and stays; quitting Vox does not switch the rule off.
// The list is one file, ~/.mantra/dictation-apps.txt (made at the first start): a fourth program is one more line.
// The newest started stays. The others are asked to quit; one still there after 5 s is forced, and the log says so.
// NOT didLaunchApplicationNotification: macOS does not post it for menu-bar (LSUIElement) apps, which Vox and Wispr Flow are.
import AppKit

enum OneOfThree {
    static let dir = NSHomeDirectory() + "/.mantra"
    static let listPath = dir + "/dictation-apps.txt"
    static let logPath = dir + "/one-of-three.log"
    static let offKey = "oneDictationOff"
    static let defaultList = """
    # Only one of these runs at a time (Marko, 23.12.2026). The newest started stays, the others are quit.
    # One line per app: its bundle id, then a name. A fourth app is one more line.
    com.mantra.voicetotext Vox to Txt
    com.electron.wispr-flow Wispr Flow
    com.cliffweitzman.speechifymacagent Speechify
    """

    static var on: Bool {
        get { !UserDefaults.standard.bool(forKey: offKey) }
        set { UserDefaults.standard.set(!newValue, forKey: offKey); if newValue { enforce() } }
    }

    static func ids(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).compactMap { l in
            let w = l.split(whereSeparator: \.isWhitespace).first.map(String.init)
            return w?.hasPrefix("#") == false && w != "together" ? w : nil
        })
    }

    /// v11: a line "together <id> <id>": these may live side by side (Vox writes it only while its English engine is Wispr Flow).
    static func together(_ text: String) -> [Set<String>] {
        text.split(whereSeparator: \.isNewline).compactMap { l in
            let w = l.split(whereSeparator: \.isWhitespace).map(String.init)
            return w.first == "together" && w.count > 2 ? Set(w.dropFirst()) : nil
        }
    }

    /// The processes to quit: all of every listed app except the one started last (and those it may live together with).
    static func losers(_ alive: [(pid: Int32, id: String, started: Double)], together: [Set<String>] = []) -> [Int32] {
        guard let winner = alive.max(by: { $0.started < $1.started }) else { return [] }
        let friends = together.filter { $0.contains(winner.id) }.reduce(into: Set([winner.id])) { $0.formUnion($1) }
        return alive.filter { !friends.contains($0.id) }.map(\.pid)
    }

    private static var watch: NSKeyValueObservation?
    private static var quitting = Set<Int32>()

    static func start() {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: listPath) {
            try? (defaultList + "\n").write(toFile: listPath, atomically: true, encoding: .utf8)
        }
        watch = NSWorkspace.shared.observe(\.runningApplications, options: [.initial]) { _, _ in
            DispatchQueue.main.async { enforce() }
        }
    }

    static func enforce() {
        guard on else { return }
        let text = (try? String(contentsOfFile: listPath, encoding: .utf8)) ?? defaultList, listed = ids(text)
        let apps = NSWorkspace.shared.runningApplications.filter {
            listed.contains($0.bundleIdentifier ?? "") && !$0.isTerminated && !quitting.contains($0.processIdentifier)
        }
        let alive = apps.map { (pid: $0.processIdentifier, id: $0.bundleIdentifier!, started: startTime($0.processIdentifier)) }
        let out = losers(alive, together: together(text))
        guard !out.isEmpty, let winner = alive.max(by: { $0.started < $1.started }) else { return }
        let by = apps.first { $0.processIdentifier == winner.pid }?.localizedName ?? winner.id
        for a in apps where out.contains(a.processIdentifier) { quit(a, because: by) }
    }

    private static func quit(_ a: NSRunningApplication, because winner: String) {
        let pid = a.processIdentifier, name = a.localizedName ?? a.bundleIdentifier ?? "?", bundle = a.bundleURL?.path
        quitting.insert(pid)
        note("quit \(name) (\(pid)) because \(winner) started" + (a.terminate() ? "" : " (the quit request was refused)"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if kill(pid, 0) == 0 { note("FORCED \(name) (\(pid)): still there 5 s after the quit"); a.forceTerminate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                quitting.remove(pid)
                sweep(name, bundle)
                enforce()
            }
        }
    }

    /// Helpers a quit app left running: processes from inside its bundle, when its main program is not back.
    /// Squirrel (the app's own updater) is left alone.
    private static func sweep(_ name: String, _ bundle: String?) {
        guard let bundle, !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == bundle && !$0.isTerminated })
        else { return }
        let (rc, out) = AppDelegate.sh("/bin/ps", ["-axww", "-o", "pid=,command="])
        guard rc == 0 else { return }
        for l in out.split(separator: "\n") where l.contains(bundle + "/") && !l.contains("/Squirrel.framework/") {
            let w = l.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard w.count == 2, let pid = Int32(w[0]), w[1].drop(while: { $0 == " " }).hasPrefix(bundle + "/") || w[1].hasPrefix("/usr/bin/perl " + bundle + "/")
            else { continue }
            note("helper of \(name) left running, ended (\(pid))")
            kill(pid, SIGTERM)
        }
    }

    /// When the process started (launchDate is empty for a program not started by LaunchServices).
    private static func startTime(_ pid: Int32) -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
    }

    private static func note(_ s: String) {
        Log.line("one dictation app: " + s)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss "
        let l = f.string(from: Date()) + s + "\n"
        if let h = FileHandle(forWritingAtPath: logPath) { h.seekToEndOfFile(); h.write(Data(l.utf8)); h.closeFile() }
        else { try? l.write(toFile: logPath, atomically: true, encoding: .utf8) }
    }
}
