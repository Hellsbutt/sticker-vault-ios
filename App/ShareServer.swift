import Foundation
import Network
import UIKit

/// Serves a share zip over HTTP (port 8770, or any free port) and advertises `_stickervault._tcp`.
@MainActor
final class ShareServer: ObservableObject {
    @Published var port: Int = 0
    @Published var hosts: [String] = []
    @Published var bytesSent: Int64 = 0
    @Published var clients = 0
    @Published var ready = false
    @Published var error: String?

    let code: String
    let info: ShareNet.Info
    let zipURL: URL
    private var listener: NWListener?
    private var conns: [ObjectIdentifier: NWConnection] = [:]

    init(code: String, info: ShareNet.Info, zipURL: URL) {
        self.code = code; self.info = info; self.zipURL = zipURL
    }

    var url: URL? { hosts.first.map { ShareNet.shareURL(host: $0, port: port, code: code) } }

    func start() {
        error = nil
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = true
        var txt = NWTXTRecord()
        txt["v"] = "\(ShareNet.proto)"; txt["name"] = info.name; txt["count"] = "\(info.count)"
        func listen(on port: NWEndpoint.Port?) throws -> NWListener {
            let l = port != nil ? try NWListener(using: params, on: port!) : try NWListener(using: params)
            l.service = NWListener.Service(name: info.name, type: ShareNet.serviceType, domain: nil, txtRecord: txt)
            return l
        }
        do {
            listener = try listen(on: NWEndpoint.Port(rawValue: ShareNet.defaultPort))
        } catch {
            do { listener = try listen(on: nil) } catch { self.error = error.localizedDescription; return }
        }
        listener?.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                guard let self else { return }
                switch st {
                case .ready:
                    self.port = Int(self.listener?.port?.rawValue ?? ShareNet.defaultPort)
                    self.hosts = Self.localIPv4()
                    self.ready = true
                case .failed(let e):
                    self.error = e.localizedDescription; self.ready = false
                default: break
                }
            }
        }
        listener?.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
        listener?.start(queue: .main)
    }

    func stop() {
        listener?.cancel(); listener = nil
        for c in conns.values { c.cancel() }
        conns.removeAll()
        ready = false
    }

    private func accept(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        conns[id] = c
        clients += 1
        c.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: Task { @MainActor in self?.drop(id) }
            default: break
            }
        }
        c.start(queue: .main)
        receive(c, buf: Data())
    }
    private func drop(_ id: ObjectIdentifier) { if let c = conns.removeValue(forKey: id) { c.cancel() } }

    private func receive(_ c: NWConnection, buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, err in
            Task { @MainActor in
                guard let self else { return }
                if err != nil || (done && data?.isEmpty != false && buf.isEmpty) { c.cancel(); return }
                var next = buf
                if let data { next.append(data) }
                if let req = ShareNet.parseRequest(next) { self.serve(c, req: req); return }
                if next.count > 64 * 1024 { c.cancel(); return }
                self.receive(c, buf: next)
            }
        }
    }

    private func serve(_ c: NWConnection, req: ShareNet.Request) {
        let res = ShareNet.handle(request: req, code: code, info: info, zipBytes: info.bytes, allowBody: true)
        var head = res.data
        // res.data already includes body for info/errors; for zip, body is nil and we stream the file.
        if res.fileLength <= 0 {
            c.send(content: head, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        // Strip isn't needed — zip responses have no body in `data`.
        c.send(content: head, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.sendFile(c, offset: res.fileOffset, left: res.fileLength) }
        })
    }

    private func sendFile(_ c: NWConnection, offset: Int64, left: Int64) {
        guard left > 0 else { c.cancel(); return }
        let n = Int(min(left, Int64(ShareNet.chunk)))
        guard let h = try? FileHandle(forReadingFrom: zipURL) else { c.cancel(); return }
        defer { try? h.close() }
        do {
            try h.seek(toOffset: UInt64(offset))
            let data = try h.read(upToCount: n) ?? Data()
            guard !data.isEmpty else { c.cancel(); return }
            bytesSent += Int64(data.count)
            let rest = left - Int64(data.count), next = offset + Int64(data.count)
            c.send(content: data, completion: .contentProcessed { [weak self] _ in
                Task { @MainActor in
                    if rest > 0 { self?.sendFile(c, offset: next, left: rest) } else { c.cancel() }
                }
            })
        } catch { c.cancel() }
    }

    /// IPv4 addresses on this phone, loopback last, link-local dropped. Used in the QR.
    nonisolated static func localIPv4() -> [String] {
        var out: [String] = [], lo: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let q = p {
            defer { p = q.pointee.ifa_next }
            guard let sa = q.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: buf)
            if ip.hasPrefix("169.254.") { continue }
            if ip.hasPrefix("127.") { lo.append(ip) } else { out.append(ip) }
        }
        return out + lo
    }
}
