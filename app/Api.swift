// Api.swift (v2): the local API on 127.0.0.1:8872 (loopback only). The Python engine decides, this app types.
//   POST /type           {"tty": "/dev/ttys012", "text": "...", "enter": true}     -> {"ok": true, "result": "ok"}
//   POST /enter          {"tty": "/dev/ttys012"}                                     -> Return alone
//   POST /clear-and-run  {"tty": "/dev/ttys012", "prompt": "run", "clear": true}    -> {"ok": true, "steps": [...], "sid": "..."}
//                        v7: waits up to 30 s for an idle tab with an empty input box; optional "reason" for the record
//   POST /restart        {"pid": 123, "reason": "..."}   the Restart button of that tab; answers at once
//   GET  /restarts       the last restarts, newest first (~/.mantra/workq/restarts.jsonl)
//   GET  /state          what `coord --json` prints
//   GET  /health         {"ok": true, "version": N}
//   v5, the Delivery Board (127.0.0.1:8838), thin calls into the same `delivery` tool:
//   GET  /deliveries                      every delivery (JSON list)
//   POST /delivery/start  {"title": "...", "steps": "a|b|c", "who": "tab name", "pid": 123}
//   POST /delivery/close  {"id": "..."}   hide the tab (the worker goes on)     POST /delivery/open {"id": "..."}
//   POST /board                           open the board window (starts the server when it is down)
//   v6, Claude Control moved in (Core.swift + Registry.swift), target = pid or name as claudectl takes it:
//   GET  /sessions                        Claude Control's `list --json`
//   POST /pause   {"target": "123", "clean": false, "by": "marko"}   no target = every session
//   POST /resume  {"target": "123"}       no target = every session (and the tools)
//   POST /reopen  {"target": "all"}       RESUME SESSIONS: each kept session in a new iTerm tab
import Foundation
import Network

final class Api {
    static let port: UInt16 = 8872
    static let shared = Api()
    private var listener: NWListener?
    private let q = DispatchQueue(label: "coordinator.api", attributes: .concurrent)

    func start() {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Api.port)!)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { s in
                if case .failed(let e) = s { Log.line("API failed on :\(Api.port): \(e)") }
                if case .ready = s { Log.line("API listening on 127.0.0.1:\(Api.port)") }
            }
            l.start(queue: q)
            listener = l
        } catch { Log.line("API could not start: \(error)") }
    }

    private final class Conn {
        let c: NWConnection
        var buf = Data()
        init(_ c: NWConnection) { self.c = c }
    }

    private func accept(_ c: NWConnection) {
        let conn = Conn(c)
        c.start(queue: q)
        read(conn)
    }

    private func read(_ conn: Conn) {
        conn.c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data { conn.buf.append(data) }
            if let req = Request.parse(conn.buf) {
                DispatchQueue.global(qos: .userInitiated).async {
                    let (code, body) = self.route(req)
                    self.reply(conn.c, code, body)
                }
                return
            }
            if done || err != nil || conn.buf.count > (4 << 20) { conn.c.cancel(); return }
            self.read(conn)
        }
    }

    private func reply(_ c: NWConnection, _ code: Int, _ obj: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        let word = code == 200 ? "OK" : (code == 404 ? "Not Found" : (code == 409 ? "Conflict" : "Bad Request"))
        let head = "HTTP/1.1 \(code) \(word)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    struct Request {
        let method: String
        let path: String
        let json: [String: Any]

        static func parse(_ d: Data) -> Request? {
            guard let end = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: d[d.startIndex..<end.lowerBound], as: UTF8.self)
            let lines = head.components(separatedBy: "\r\n")
            let first = (lines.first ?? "").split(separator: " ").map(String.init)
            guard first.count >= 2 else { return Request(method: "", path: "", json: [:]) }
            var length = 0
            for l in lines.dropFirst() {
                let p = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2, p[0].lowercased() == "content-length" { length = Int(p[1]) ?? 0 }
            }
            let body = d[end.upperBound...]
            if body.count < length { return nil }
            let j = (try? JSONSerialization.jsonObject(with: Data(body.prefix(length)))) as? [String: Any] ?? [:]
            return Request(method: first[0], path: String(first[1].split(separator: "?").first ?? ""), json: j)
        }
    }

    private func route(_ r: Request) -> (Int, Any) {
        let tty = (r.json["tty"] as? String) ?? ""
        switch (r.method, r.path) {
        case ("GET", "/health"):
            return (200, ["ok": true, "version": VERSION, "app": APP_NAME])
        case ("GET", "/state"):
            let (rc, out) = AppDelegate.sh("/usr/bin/env", ["python3", CoordinatorWindow.script, "--json"], timeout: 30)
            if rc == 0, let j = try? JSONSerialization.jsonObject(with: Data(out.utf8)) { return (200, j) }
            return (400, ["ok": false, "error": "coord --json failed (\(rc))"])
        case ("POST", "/type"):
            guard ITerm.validTTY(tty) else { return (400, ["ok": false, "error": "tty like /dev/ttys012 needed"]) }
            let text = (r.json["text"] as? String) ?? ""
            let enter = (r.json["enter"] as? Bool) ?? true
            let res = ITerm.type(tty, text, enter: enter)
            Log.line("\(tty): typed \(text.count) characters\(enter ? " + Return" : ""): \(res)")
            return (200, ["ok": res == "ok", "result": res])
        case ("POST", "/enter"):
            guard ITerm.validTTY(tty) else { return (400, ["ok": false, "error": "tty like /dev/ttys012 needed"]) }
            let res = ITerm.enter(tty)
            return (200, ["ok": res == "ok", "result": res])
        case ("POST", "/clear-and-run"):
            guard ITerm.validTTY(tty) else { return (400, ["ok": false, "error": "tty like /dev/ttys012 needed"]) }
            let prompt = (r.json["prompt"] as? String) ?? "run"
            let res = ClearAndRun.run(tty: tty, prompt: prompt, clear: (r.json["clear"] as? Bool) ?? true,
                                      reason: (r.json["reason"] as? String) ?? "")
            return (200, ["ok": res.ok, "steps": res.steps, "sid": res.newSid])
        case ("GET", "/restarts"):
            return (200, RestartLog.last())
        case ("POST", "/restart"):
            guard let pid = r.json["pid"] as? Int else { return (400, ["ok": false, "error": "pid needed"]) }
            let ok = RestartJobs.shared.start(pid, reason: (r.json["reason"] as? String) ?? "API") { _ in }
            return (ok ? 200 : 409, ["ok": ok, "result": ok ? "waiting for the idle tab" : "already waiting"])
        case ("GET", "/deliveries"):
            let (rc, out) = Api.delivery(["list", "--json"])
            if rc == 0, let j = try? JSONSerialization.jsonObject(with: Data(out.utf8)) { return (200, j) }
            return (400, ["ok": false, "error": "delivery list failed (\(rc))"])
        case ("POST", "/delivery/start"):
            guard let title = r.json["title"] as? String, !title.isEmpty else { return (400, ["ok": false, "error": "title needed"]) }
            var args = ["start", title]
            if let s = r.json["steps"] as? String { args += ["--steps", s] }
            if let w = r.json["who"] as? String { args += ["--who", w] }
            if let p = r.json["pid"] as? Int { args += ["--pid", String(p)] }
            let (rc, out) = Api.delivery(args)
            return (rc == 0 ? 200 : 400, ["ok": rc == 0, "result": out.trimmingCharacters(in: .whitespacesAndNewlines)])
        case ("POST", "/delivery/close"), ("POST", "/delivery/open"):
            guard let id = r.json["id"] as? String, !id.isEmpty else { return (400, ["ok": false, "error": "id needed"]) }
            let (rc, out) = Api.delivery([r.path == "/delivery/close" ? "close" : "open", id])
            return (rc == 0 ? 200 : 400, ["ok": rc == 0, "result": out.trimmingCharacters(in: .whitespacesAndNewlines)])
        case ("GET", "/sessions"):
            if let j = try? JSONSerialization.jsonObject(with: Data(Core.listJSON().utf8)) { return (200, j) }
            return (400, ["ok": false, "error": "ps did not answer"])
        case ("POST", "/pause"), ("POST", "/resume"), ("POST", "/reopen"):
            let t: String? = (r.json["target"] as? String) ?? (r.json["pid"] as? Int).map { String($0) }
            let res: (Bool, String)
            switch r.path {
            case "/pause": res = Sessions.shared.apiPause(t, clean: (r.json["clean"] as? Bool) ?? false,
                                                          by: (r.json["by"] as? String) == "agent" ? "agent" : "marko")
            case "/resume": res = Sessions.shared.apiResume(t)
            default: res = Sessions.shared.apiReopen(t)
            }
            Log.line("\(r.path) \(t ?? "all"): \(res.1.prefix(200))")
            return (res.0 ? 200 : 409, ["ok": res.0, "result": res.1])
        case ("POST", "/board"):
            DispatchQueue.main.async { BoardWindow.shared.show() }
            return (200, ["ok": true])
        default:
            return (404, ["ok": false, "error": "GET /health, GET /state, POST /type, POST /enter, POST /clear-and-run, POST /restart, GET /restarts, GET /deliveries, POST /delivery/start|close|open, POST /board, GET /sessions, POST /pause|resume|reopen"])
        }
    }

    /// The worker tool, ~/Developer/claude-code/tools/delivery.py (DELIVERY_BOARD_PRIVATE). A delivery for a worker tab
    /// started by 'run' is made by workq claim itself (delivery hook), so clear-and-run needs no call here.
    static func delivery(_ args: [String]) -> (Int32, String) {
        AppDelegate.sh("/usr/bin/env", ["python3", NSHomeDirectory() + "/Developer/claude-code/tools/delivery.py"] + args, timeout: 20)
    }
}
