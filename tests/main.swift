// Tests of app/Restarts.swift, run by GitHub Actions before the build (tests/run.sh). The app's other files are not needed:
// the four names Restarts.swift uses from them are stubbed here.
import AppKit

enum Look {
    static let ink = NSColor.white, copper = NSColor.orange, muted = NSColor.gray, green = NSColor.green, raised = NSColor.darkGray
}
enum Log { static func line(_ s: String) {} }
enum AppDelegate { static func sh(_ exe: String, _ args: [String], timeout: Double = 8) -> (Int32, String) { (0, "") } }
enum CoordinatorWindow { static var script = "" }

var failed = 0
func check(_ what: String, _ ok: Bool) {
    print((ok ? "ok    " : "FAIL  ") + what)
    if !ok { failed += 1 }
}
func until(_ seconds: Double, _ ready: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return ready()
}
func row(_ pid: Int, _ restart: String) -> [String: Any] { ["pid": pid, "name": "Q\(pid)_test", "role": "worker", "restart": restart] }
func shown(_ v: NSView) -> [Int] { v.subviews.compactMap { ($0 as? NSButton)?.tag }.sorted() }

setvbuf(stdout, nil, _IONBF, 0)
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("coordtest-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let marker = dir.appendingPathComponent("ran").path
let script = dir.appendingPathComponent("coord.py")
// stands for coord.py: "restart <pid> <reason>" waits like the real one; it leaves a mark when it was not taken back
try! "import sys, time\ntime.sleep(3)\nopen(\(String(reflecting: marker)), 'a').write(sys.argv[2] + '\\n')\nprint('restarted')\n"
    .write(to: script, atomically: true, encoding: .utf8)
CoordinatorWindow.script = script.path

let view = TabRowsView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
view.update(rows: [row(1, "clear"), row(2, "clear"), row(3, "")], restarts: [])
check("a worker with a step has a Restart button, one without has none", shown(view) == [1, 2])
view.update(rows: [row(1, ""), row(2, "clear"), row(3, "")], restarts: [])
check("a worker that finished its step loses its Restart button", shown(view) == [2])
view.update(rows: [row(1, "clear"), row(2, "clear"), row(3, "")], restarts: [])
check("with a new step the button is back", shown(view) == [1, 2])
view.update(rows: [row(1, "clear")], restarts: [])
check("a closed tab loses its button", shown(view) == [1])

var answer: String?
RestartJobs.shared.start(1, reason: "test") { answer = $0 }
view.update(rows: [row(1, "")], restarts: [])
check("while its restart waits, the button stays: it is the way to take it back", shown(view) == [1])
check("a restart that is not taken back runs", until(10) { answer != nil } && answer == "restarted")
view.update(rows: [row(1, "")], restarts: [])
check("after the restart the button of a worker without a step goes", shown(view) == [])

try? FileManager.default.removeItem(atPath: marker)
var answers: [String] = []
for pid in 100..<140 {                 // the second click comes at once, before the process has started
    RestartJobs.shared.start(pid, reason: "test") { answers.append($0) }
    RestartJobs.shared.cancel(pid)
}
check("a restart taken back at once answers", until(20) { answers.count == 40 })
check("and says it was taken back", answers.allSatisfy { $0 == "restart taken back" })
check("and does not run", !FileManager.default.fileExists(atPath: marker))
answer = nil
check("the same tab can be restarted again", RestartJobs.shared.start(100, reason: "test") { answer = $0 })
check("and that one runs", until(10) { answer != nil } && answer == "restarted")

try? FileManager.default.removeItem(at: dir)
print(failed == 0 ? "ALL GREEN" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
