// Api.swift (v2): the local API on 127.0.0.1:8872 (loopback only). The Python engine decides, this app types.
//   POST /type           {"tty": "/dev/ttys012", "text": "...", "enter": true}     -> {"ok": true, "result": "ok"}
//   POST /enter          {"tty": "/dev/ttys012"}                                     -> Return alone
//   POST /clear-and-run  {"tty": "/dev/ttys012", "prompt": "run", "clear": true}    -> {"ok": true, "steps": [...], "sid": "..."}
//   GET  /state          what `coord --json` prints
//   GET  /health         {"ok": true, "version": N}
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
            let res = ClearAndRun.run(tty: tty, prompt: prompt, clear: (r.json["clear"] as? Bool) ?? true)
            return (200, ["ok": res.ok, "steps": res.steps, "sid": res.newSid])
        default:
            return (404, ["ok": false, "error": "GET /health, GET /state, POST /type, POST /enter, POST /clear-and-run"])
        }
    }
}
