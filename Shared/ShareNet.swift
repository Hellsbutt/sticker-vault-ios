import Foundation

/// Wi-Fi sticker sharing protocol, identical on iOS and Android (v3.1.6). Pure, unit-tested on Linux.
///
/// Sender advertises `_stickervault._tcp` with TXT `v=1`, `name=<device>`, `count=<n>`, serves an HTTP server
/// (preferred port 8770) and a backup-format zip. Receiver downloads `/share.zip` (Range / resume) and merges
/// with `MergePolicy.share` (never overwrite, keep the receiver's tags and Favourites).
public enum ShareNet {
    public static let proto = 1
    public static let app = "stickervault"
    public static let serviceType = "_stickervault._tcp"
    public static let defaultPort: UInt16 = 8770
    public static let codeHeader = "X-SV-Code"
    public static let zipPath = "/share.zip"
    public static let infoPath = "/info"
    public static let chunk = 64 * 1024

    public struct Info: Equatable, Codable {
        public var app: String
        public var proto: Int
        public var platform: String
        public var version: String
        public var name: String
        public var count: Int
        public var bytes: Int64
        public init(app: String = ShareNet.app, proto: Int = ShareNet.proto, platform: String, version: String, name: String, count: Int, bytes: Int64) {
            self.app = app; self.proto = proto; self.platform = platform; self.version = version
            self.name = name; self.count = count; self.bytes = bytes
        }
    }

    /// 6-digit code, 100000…999999 (no leading zero, easier to read off a screen / type).
    public static func randomCode(_ rng: () -> Int = { Int.random(in: 0...9) }) -> String {
        var d = [Int](repeating: 0, count: 6)
        d[0] = 1 + (abs(rng()) % 9)
        for i in 1..<6 { d[i] = abs(rng()) % 10 }
        return d.map(String.init).joined()
    }
    public static func isCode(_ s: String) -> Bool { s.count == 6 && s.allSatisfy(\.isNumber) }

    public static func authorized(code: String, header: String?, query: [String: String]) -> Bool {
        let got = (header?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? query["code"]
        return got == code && isCode(code)
    }

    public static func infoJSON(_ i: Info) throws -> Data {
        let o: [String: Any] = ["app": i.app, "proto": i.proto, "platform": i.platform, "version": i.version,
                                "name": i.name, "count": i.count, "bytes": i.bytes]
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }
    public static func parseInfo(_ data: Data) -> Info? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = o["app"] as? String, app == ShareNet.app,
              let proto = o["proto"] as? Int, proto == ShareNet.proto,
              let platform = o["platform"] as? String,
              let version = o["version"] as? String,
              let name = o["name"] as? String,
              let count = o["count"] as? Int else { return nil }
        let bytes: Int64
        if let n = o["bytes"] as? Int64 { bytes = n }
        else if let n = o["bytes"] as? Int { bytes = Int64(n) }
        else if let n = o["bytes"] as? Double { bytes = Int64(n) }
        else { return nil }
        return Info(app: app, proto: proto, platform: platform, version: version, name: name, count: count, bytes: bytes)
    }

    public static func shareURL(host: String, port: Int, code: String) -> URL {
        var c = URLComponents()
        c.scheme = "http"; c.host = host; c.port = port; c.path = zipPath
        c.queryItems = [URLQueryItem(name: "code", value: code)]
        return c.url ?? URL(string: "http://\(host):\(port)\(zipPath)?code=\(code)")!
    }
    /// Accepts `http://host:port/share.zip?code=…` or `host:port` plus a separate code.
    public static func parseShareURL(_ url: URL) -> (host: String, port: Int, code: String)? {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = c?.host ?? url.host
        let port = c?.port ?? url.port ?? Int(defaultPort)
        let code = (c?.queryItems ?? []).first { $0.name == "code" }?.value ?? ""
        guard let host, !host.isEmpty, isCode(code) else { return nil }
        return (host, port, code)
    }
    public static func parseAddress(_ text: String, code: String) -> (host: String, port: Int, code: String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: t), let p = parseShareURL(u) { return p }
        if t.contains("://"), let u = URL(string: t) { return parseShareURL(u) }
        // host:port or host
        var host = t, port = Int(defaultPort)
        if let u = URL(string: "http://\(t)") {
            if let h = u.host, !h.isEmpty { host = h }
            if let p = u.port { port = p }
        }
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, isCode(c) else { return nil }
        return (host, port, c)
    }

    // MARK: HTTP

    public struct Request: Equatable {
        public var method: String
        public var path: String
        public var query: [String: String]
        public var headers: [String: String]          // lowercased names
        public var headerEnd: Int                     // byte offset after \r\n\r\n
    }

    /// Returns nil until the header block is complete (`\r\n\r\n`).
    public static func parseRequest(_ data: Data) -> Request? {
        guard let end = findHeaderEnd(data) else { return nil }
        let text = String(data: data.subdata(in: 0..<end), encoding: .utf8) ?? ""
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let raw = String(parts[1])
        let (path, query) = splitQuery(raw)
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        return Request(method: method, path: path, query: query, headers: headers, headerEnd: end)
    }

    static func findHeaderEnd(_ data: Data) -> Int? {
        let crlf = Data([13, 10, 13, 10])
        var i = 0
        while i + 4 <= data.count {
            if data[i..<i+4] == crlf { return i + 4 }
            i += 1
        }
        return nil
    }
    static func splitQuery(_ raw: String) -> (String, [String: String]) {
        guard let q = raw.firstIndex(of: "?") else { return (raw, [:]) }
        let path = String(raw[..<q])
        var out: [String: String] = [:]
        for pair in raw[raw.index(after: q)...].split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1)
            guard let k = bits.first else { continue }
            let v = bits.count > 1 ? String(bits[1]) : ""
            out[k.removingPercentEncoding ?? String(k)] = v.removingPercentEncoding ?? v
        }
        return (path, out)
    }

    public enum RangeSpec: Equatable {
        case all
        case part(start: Int64, end: Int64)           // inclusive end
        case unsatisfiable
    }
    /// `Range: bytes=start-end` / `bytes=start-` / `bytes=-suffix`. A missing or empty header is `.all`.
    public static func parseRange(_ header: String?, total: Int64) -> RangeSpec {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .all }
        guard raw.lowercased().hasPrefix("bytes=") else { return .unsatisfiable }
        let spec = String(raw.dropFirst(6)).split(separator: ",")[0].trimmingCharacters(in: .whitespaces)
        if spec.hasPrefix("-"), let suffix = Int64(spec.dropFirst()), suffix > 0, total > 0 {
            let start = max(0, total - suffix)
            return .part(start: start, end: total - 1)
        }
        let bits = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard bits.count == 2, let start = Int64(bits[0]), start >= 0, start < total else { return .unsatisfiable }
        let end: Int64
        if bits[1].isEmpty { end = total - 1 }
        else if let e = Int64(bits[1]), e >= start, e < total { end = e }
        else { return .unsatisfiable }
        return .part(start: start, end: end)
    }

    public struct Response {
        public var status: Int
        public var reason: String
        public var headers: [(String, String)]
        public var body: Data?
        public var fileOffset: Int64 = 0
        public var fileLength: Int64 = 0              // 0 = no file body (or HEAD)
        public var data: Data {
            var s = "HTTP/1.1 \(status) \(reason)\r\n"
            for (k, v) in headers { s += "\(k): \(v)\r\n" }
            s += "\r\n"
            var d = Data(s.utf8)
            if let b = body { d.append(b) }
            return d
        }
    }

    public static func handle(request: Request, code: String, info: Info, zipBytes: Int64, allowBody: Bool) -> Response {
        let hdr = request.headers[codeHeader.lowercased()]
        guard authorized(code: code, header: hdr, query: request.query) else {
            return error(403, "Forbidden")
        }
        switch (request.method, request.path) {
        case ("GET", infoPath), ("HEAD", infoPath):
            let body = (try? infoJSON(info)) ?? Data("{}".utf8)
            var h = baseHeaders()
            h.append(("Content-Type", "application/json"))
            h.append(("Content-Length", "\(body.count)"))
            return Response(status: 200, reason: "OK", headers: h, body: request.method == "HEAD" ? nil : body)
        case ("GET", zipPath), ("HEAD", zipPath):
            return zipResponse(range: request.headers["range"], total: zipBytes, head: request.method == "HEAD" || !allowBody)
        default:
            return error(request.method == "GET" || request.method == "HEAD" ? 404 : 405,
                         request.method == "GET" || request.method == "HEAD" ? "Not Found" : "Method Not Allowed")
        }
    }

    public static func zipResponse(range: String?, total: Int64, head: Bool) -> Response {
        var h = baseHeaders()
        h.append(("Content-Type", "application/zip"))
        h.append(("Accept-Ranges", "bytes"))
        switch parseRange(range, total: total) {
        case .all:
            h.append(("Content-Length", "\(total)"))
            return Response(status: 200, reason: "OK", headers: h, body: nil, fileOffset: 0, fileLength: head ? 0 : total)
        case .part(let start, let end):
            let n = end - start + 1
            h.append(("Content-Length", "\(n)"))
            h.append(("Content-Range", "bytes \(start)-\(end)/\(total)"))
            return Response(status: 206, reason: "Partial Content", headers: h, body: nil, fileOffset: start, fileLength: head ? 0 : n)
        case .unsatisfiable:
            h.append(("Content-Range", "bytes */\(total)"))
            h.append(("Content-Length", "0"))
            return Response(status: 416, reason: "Range Not Satisfiable", headers: h, body: nil)
        }
    }

    static func error(_ status: Int, _ reason: String) -> Response {
        let body = Data("\(reason)\n".utf8)
        var h = baseHeaders()
        h.append(("Content-Type", "text/plain; charset=utf-8"))
        h.append(("Content-Length", "\(body.count)"))
        return Response(status: status, reason: reason, headers: h, body: body)
    }
    static func baseHeaders() -> [(String, String)] {
        [("Server", "StickerVault"), ("Connection", "close"), ("Cache-Control", "no-store")]
    }
}

/// What the sender is offering: All, Favourites, or a hand-picked set (same zip format as a partial backup).
public enum SharePick: Equatable {
    case all, favourites, selected([String])
    public var label: String {
        switch self {
        case .all: return "All stickers"
        case .favourites: return "Favourites"
        case .selected(let ids): return "\(ids.count) selected"
        }
    }
    public func itemIds(_ index: VaultIndex) -> [String] {
        switch self {
        case .all: return index.items.map(\.id)
        case .favourites: return index.items.filter(\.favourite).map(\.id)
        case .selected(let ids):
            let have = Set(index.items.map(\.id))
            return ids.filter { have.contains($0) }
        }
    }
    public func job(_ index: VaultIndex, date: Date = Date()) -> BackupJob {
        let ids = itemIds(index)
        let d = BackupPlanner.day(date)
        let name: String
        switch self {
        case .all: name = "sticker-vault-share-\(d).zip"
        case .favourites: name = "sticker-vault-favourites-\(d).zip"
        case .selected: name = "sticker-vault-selected-\(d).zip"
        }
        return BackupJob(label: label, fileName: name, itemIds: ids, full: false)
    }
}
