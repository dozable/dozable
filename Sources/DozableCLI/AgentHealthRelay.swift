import Darwin
import Foundation
import DozableHost

/// 791m: a manager's health verbs, from its own shell, with its OWN token — `doz worker status`, `worker ls --health`,
/// `sessions status`, `sessions restart|end|keep|unkeep|find-conversation`. When the environment carries an agent's chat
/// token (`CHAT_TOKEN_FILE`, else `CHAT_TOKEN`) and `CHAT_URL`, these go to the chat server's `/agent/health` (the token
/// proves who it is; the daemon decides with `agent.health`, as for `--as`) instead of the owner's socket — so a manager is
/// held to its grant even where it could reach the socket, and a Fenced one (which cannot) can look after its helpers at
/// all. `DOZ_AS_OWNER=1` in that environment uses the socket anyway (a person in such a shell). Only to this Mac's loopback.
enum AgentHealthRelay {
    struct Target { let host: String; let port: Int; let token: String }

    static func target(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Target? {
        guard env["DOZ_AS_OWNER"] != "1", let url = env["CHAT_URL"].flatMap(URL.init(string:)), url.scheme == "http",
              let host = url.host, ["127.0.0.1", "localhost"].contains(host) else { return nil }
        var token = env["CHAT_TOKEN"]
        if let f = env["CHAT_TOKEN_FILE"], f.hasPrefix("/"), let t = try? String(contentsOfFile: f, encoding: .utf8) { token = t }
        guard let t = token?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.contains("\n") else { return nil }
        return Target(host: "127.0.0.1", port: url.port ?? 80, token: t)
    }

    /// One HTTP/1.1 request to the loopback chat server: the status and the body.
    static func http(_ t: Target, method: String, path: String, body: Data?) throws -> (Int, Data) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HostError(.unavailable, "no socket") }
        defer { close(fd) }
        var tv = timeval(tv_sec: 120, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(t.port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { throw HostError(.unavailable, "the chat server at CHAT_URL does not answer (\(String(cString: strerror(errno))))") }
        var req = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(t.port)\r\nAuthorization: Bearer \(t.token)\r\nConnection: close\r\n"
        if let body { req += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        req += "\r\n"
        var out = Data(req.utf8)
        if let body { out.append(body) }
        _ = out.withUnsafeBytes { UnixSocket.writeAll(fd, Data($0)) }
        var got = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
            if got.count > 8 << 20 { break }
        }
        guard let sep = got.range(of: Data("\r\n\r\n".utf8)), let head = String(data: got[..<sep.lowerBound], encoding: .utf8),
              let status = head.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else {
            throw HostError(.failed, "the chat server's answer does not read")
        }
        var payload = Data(got[sep.upperBound...])
        if head.lowercased().contains("transfer-encoding: chunked") { payload = dechunk(payload) }
        return (status, payload)
    }

    static func dechunk(_ d: Data) -> Data {
        var out = Data(), i = d.startIndex
        while let crlf = d[i...].range(of: Data("\r\n".utf8)) {
            guard let n = Int(String(decoding: d[i..<crlf.lowerBound], as: UTF8.self), radix: 16), n > 0 else { break }
            let start = crlf.upperBound
            guard d.distance(from: start, to: d.endIndex) >= n else { break }
            out.append(d[start..<d.index(start, offsetBy: n)])
            i = d.index(start, offsetBy: n + 2, limitedBy: d.endIndex) ?? d.endIndex
        }
        return out
    }

    /// A call: the daemon's result, or its refusal as doz's own error (the exit code it carries).
    static func call(_ t: Target, _ method: String, _ path: String, _ body: [String: Any]?, _ g: GlobalOptions) throws -> JSONValue {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let (status, payload) = try http(t, method: method, path: path, body: data)
        if status == 200 { return (try? HostWire.decoder.decode(JSONValue.self, from: payload)) ?? .null }
        let o = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
        let e = o?["error"] as? [String: Any]
        let msg = (e?["message"] as? String) ?? String(decoding: payload.prefix(300), as: UTF8.self)
        let code = HostError.Code(rawValue: (e?["code"] as? String) ?? "") ?? (status == 403 ? .notPermitted : .failed)
        throw fail(HostError(code, msg), g)
    }

    static func query(_ items: [String: String?]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let parts = items.compactMap { k, v in v.map { k + "=" + ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") } }.sorted()
        return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    }

    // MARK: the verbs

    static func status(_ q: AgentStatusQuery, _ g: GlobalOptions) throws -> AgentStatusList? {
        guard let t = target() else { return nil }
        let v = try call(t, "GET", "/agent/health" + query(["workspace": q.workspace, "agent": q.agent, "session": q.session]), nil, g)
        return try decode(v, AgentStatusList.self, g)
    }

    static func act(_ action: String, session: String, extra: [String: Any] = [:], _ g: GlobalOptions) throws -> JSONValue? {
        guard let t = target() else { return nil }
        var b: [String: Any] = ["action": action, "session": session]
        for (k, v) in extra { b[k] = v }
        return try call(t, "POST", "/agent/health", b, g)
    }

    static func restart(_ place: String, _ session: String, _ r: HostRequest, _ g: GlobalOptions) throws -> SessionRestarted? {
        guard MacPlace.isPlace(place) else { return nil }
        var extra: [String: Any] = [:]
        if let c = r.conversation { extra["conversation"] = c }
        if let f = r.folder { extra["folder"] = f }
        if r.fresh == true { extra["fresh"] = true }
        guard let v = try act("restart", session: session, extra: extra, g) else { return nil }
        return try decode(v, SessionRestarted.self, g)
    }

    static func findConversation(_ r: HostRequest, _ g: GlobalOptions) throws -> ClaudeConversations.Listing? {
        guard let s = r.session else { return nil }
        guard let v = try act("find-conversation", session: s, extra: r.folder.map { ["folder": $0] } ?? [:], g) else { return nil }
        return try decode(v, ClaudeConversations.Listing.self, g)
    }
}
