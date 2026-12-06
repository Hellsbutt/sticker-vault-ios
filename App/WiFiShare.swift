import SwiftUI
import UIKit
import Network
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation

// MARK: - Send

struct WiFiSendScreen: View {
    var initial: SharePick? = nil
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var pick: SharePick?
    @State private var choosing = false
    @State private var building = false
    @State private var progress = (0, 0)
    @State private var server: ShareServer?
    @State private var zipURL: URL?
    @State private var error: String?
    @State private var code = ShareNet.randomCode()

    var body: some View {
        Form {
            if let s = server, s.ready {
                serving(s)
            } else if building {
                Section { ProgressView(value: progress.1 == 0 ? 0 : Double(progress.0) / Double(progress.1)) {
                    Text("Preparing \(progress.0) of \(progress.1)")
                } } footer: { Text("Building a backup-format zip to send. This stays on the phone until you stop.") }
            } else {
                Section {
                    Button("All stickers") { start(.all) }
                    Button("Favourites") { start(.favourites) }.disabled(model.index.items.filter(\.favourite).isEmpty)
                    Button("Selected stickers…") { choosing = true }
                } header: { Text("What to send") } footer: { Text("Your friend merges what you send into their vault. Stickers they already have are left alone, including their tags and Favourites.") }
                if let error { Section { Text(error).foregroundColor(.danger) } }
            }
        }
        .navigationTitle("Share over Wi-Fi")
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if let initial, server == nil, !building { start(initial) }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; stop() }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                StickerPickSheet(chosen: []) { ids in choosing = false; if !ids.isEmpty { start(.selected(ids)) } }
                    .navigationTitle("Select stickers")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
        }
    }

    @ViewBuilder func serving(_ s: ShareServer) -> some View {
        Section {
            if let url = s.url, let img = QRCode.image(url.absoluteString) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                    .frame(maxHeight: 240).frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code for the share link")
            }
            HStack {
                Text("Code").foregroundColor(.secondary)
                Spacer()
                Text(code).font(.largeTitle.monospacedDigit().weight(.bold))
                    .textSelection(.enabled)
            }
            if let url = s.url {
                Text(url.absoluteString).font(.footnote.monospaced()).textSelection(.enabled).foregroundColor(.secondary)
            }
            if s.hosts.count > 1 {
                Text("Also at: " + s.hosts.dropFirst().map { ShareNet.shareURL(host: $0, port: s.port, code: code).absoluteString }.joined(separator: "\n"))
                    .font(.caption.monospaced()).foregroundColor(.secondary)
            }
        } header: { Text("Your friend scans this") } footer: { Text("They can also type the code after picking you from the nearby list, or paste the link. Stay on this screen until they're done.") }
        Section {
            LabeledContent("Stickers", value: "\(s.info.count)")
            LabeledContent("Size", value: BackupPlanner.formatSize(s.info.bytes))
            LabeledContent("Sent", value: BackupPlanner.formatSize(s.bytesSent))
            if s.clients > 0 { LabeledContent("Connected", value: "\(s.clients)") }
            if let e = s.error ?? error { Text(e).foregroundColor(.danger) }
            Button("Stop sharing", role: .destructive) { stop(); dismiss() }
        }
    }

    func start(_ p: SharePick) {
        pick = p; error = nil; building = true; progress = (0, 1)
        let index = model.index
        let job = p.job(index)
        guard !job.itemIds.isEmpty else { building = false; error = "Nothing to send."; return }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sv-share-\(UUID().uuidString).zip")
        zipURL = dest
        let store = model.store
        Task.detached(priority: .userInitiated) {
            do {
                let sink = try FileSink(url: dest)
                defer { try? sink.close() }
                _ = try BackupWriter.write(job: job, index: index, settings: nil, fileURL: { store.url($0) },
                                           encode: { try VaultStore.encode($0) }, to: sink) { done, total in
                    Task { @MainActor in progress = (done, total) }
                    return true
                }
                let size = ((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
                let name = UIDevice.current.name
                let ver = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "3.1.6"
                let info = ShareNet.Info(platform: "ios", version: ver, name: name, count: job.itemIds.count, bytes: size)
                await MainActor.run {
                    let srv = ShareServer(code: code, info: info, zipURL: dest)
                    server = srv; building = false; srv.start()
                }
            } catch {
                await MainActor.run { building = false; self.error = error.localizedDescription }
            }
        }
    }

    func stop() {
        server?.stop(); server = nil
        if let u = zipURL { try? FileManager.default.removeItem(at: u); zipURL = nil }
    }
}

// MARK: - Receive

struct NearbyPeer: Identifiable, Equatable {
    var id: String { "\(name)|\(host)|\(port)" }
    var name: String
    var count: Int
    var host: String
    var port: Int
}

struct WiFiReceiveScreen: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var browser = ShareBrowser()
    @State private var address = ""
    @State private var code = ""
    @State private var scanning = false
    @State private var running = false
    @State private var progress: (Int64, Int64) = (0, 0)
    @State private var status = ""
    @State private var error: String?
    @State private var added: Int?

    var body: some View {
        Form {
            Section {
                if browser.peers.isEmpty { Text(browser.ready ? "No one is sharing on this Wi-Fi right now." : "Looking for nearby shares…").foregroundColor(.secondary) }
                ForEach(browser.peers) { p in
                    Button { start(host: p.host, port: p.port, code: code) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text(p.count == 1 ? "1 sticker · port \(p.port)" : "\(p.count) stickers · port \(p.port)")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }.disabled(running || !ShareNet.isCode(code))
                }
            } header: { Text("Nearby") } footer: { Text("Type the sender's 6-digit code, then tap their name. Or scan the QR, which includes the code.") }

            Section {
                TextField("Code", text: $code).keyboardType(.numberPad).font(.title2.monospacedDigit()).disabled(running)
                TextField("Or address (host:port or full link)", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(running)
                Button("Scan QR code") { scanning = true }.disabled(running)
                Button("Receive") { goTyped() }.disabled(running || (address.isEmpty && !browser.peers.isEmpty && !ShareNet.isCode(code)))
            }

            if running || added != nil || error != nil {
                Section {
                    if running {
                        ProgressView(value: progress.1 == 0 ? 0 : Double(progress.0) / Double(max(progress.1, 1))) { Text(status) }
                        Text(progress.1 > 0 ? "\(BackupPlanner.formatSize(progress.0)) of \(BackupPlanner.formatSize(progress.1))" : BackupPlanner.formatSize(progress.0))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if let added { Text("Added \(added) sticker\(added == 1 ? "" : "s"). Ones you already had were kept, including your tags and Favourites.") }
                    if let error { Text(error).foregroundColor(.danger) }
                }
            }
        }
        .navigationTitle("Receive over Wi-Fi")
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
        .sheet(isPresented: $scanning) { QRScanSheet { scanning = false; if let u = $0 { goURL(u) } } }
    }

    func goTyped() {
        if let p = ShareNet.parseAddress(address, code: code) { start(host: p.host, port: p.port, code: p.code); return }
        if let u = URL(string: address), let p = ShareNet.parseShareURL(u) { start(host: p.host, port: p.port, code: p.code); return }
        error = "Need a 6-digit code and a host, or the full link from the QR."
    }
    func goURL(_ url: URL) {
        if let p = ShareNet.parseShareURL(url) { code = p.code; start(host: p.host, port: p.port, code: p.code) }
        else { error = "That QR isn't a Sticker Vault share link." }
    }

    func start(host: String, port: Int, code: String) {
        guard ShareNet.isCode(code) else { error = "Enter the 6-digit code first."; return }
        error = nil; added = nil; running = true; status = "Connecting…"; progress = (0, 0)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sv-recv-\(UUID().uuidString).zip")
        Task.detached(priority: .userInitiated) {
            do {
                let infoURL = ShareNet.shareURL(host: host, port: port, code: code)
                    .deletingLastPathComponent().appendingPathComponent("info")
                var ic = URLComponents(url: infoURL, resolvingAgainstBaseURL: false)!
                ic.queryItems = [URLQueryItem(name: "code", value: code)]
                var ireq = URLRequest(url: ic.url!, timeoutInterval: 20)
                ireq.setValue(code, forHTTPHeaderField: ShareNet.codeHeader)
                let (idata, iresp) = try await URLSession.shared.data(for: ireq)
                if (iresp as? HTTPURLResponse)?.statusCode == 403 { throw ShareFail.forbidden }
                let info = ShareNet.parseInfo(idata)
                let total = info?.bytes ?? 0
                await MainActor.run { status = "Downloading \(info?.name ?? host)…"; progress = (0, total) }
                try await ShareDownload.file(from: ShareNet.shareURL(host: host, port: port, code: code), code: code, to: dest) { got, exp in
                    Task { @MainActor in progress = (got, exp > 0 ? exp : total) }
                }
                await MainActor.run { status = "Merging into your vault…" }
                let result = try VaultStore.shared.restoreBackup(from: dest, policy: .share) { done, tot in
                    Task { @MainActor in status = "Merging…"; progress = (Int64(done), Int64(tot)) }
                    return true
                }
                try? FileManager.default.removeItem(at: dest)
                await MainActor.run {
                    running = false; added = result.added
                    status = result.skipped > 0 ? "Finished, \(result.skipped) file\(result.skipped == 1 ? "" : "s") skipped." : "Finished."
                    AppModel.shared.show("Received \(result.added) sticker\(result.added == 1 ? "" : "s")")
                    AppModel.shared.runOfflineTags()
                }
            } catch {
                try? FileManager.default.removeItem(at: dest)
                await MainActor.run {
                    running = false
                    self.error = (error as? ShareFail)?.message ?? error.localizedDescription
                }
            }
        }
    }
}

enum ShareFail: Error {
    case forbidden, badResponse(Int)
    var message: String {
        switch self {
        case .forbidden: return "Wrong code, or the sender stopped."
        case .badResponse(let c): return "The sender answered with error \(c)."
        }
    }
}

/// Streams `/share.zip` to disk and resumes with HTTP Range when a partial file is already there.
enum ShareDownload {
    static func file(from url: URL, code: String, to dest: URL, progress: @escaping (Int64, Int64) -> Void) async throws {
        let fm = FileManager.default
        var have: Int64 = ((try? fm.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue(code, forHTTPHeaderField: ShareNet.codeHeader)
        if have > 0 { req.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 403 { throw ShareFail.forbidden }
        if status != 200 && status != 206 { throw ShareFail.badResponse(status) }
        if status == 200, have > 0 { try? fm.removeItem(at: dest); have = 0 }
        if !fm.fileExists(atPath: dest.path) { fm.createFile(atPath: dest.path, contents: nil) }
        let h = try FileHandle(forWritingTo: dest)
        defer { try? h.close() }
        if have > 0 { try h.seekToEnd() }
        let expected: Int64 = {
            if status == 206, let r = http?.value(forHTTPHeaderField: "Content-Range"),
               let slash = r.lastIndex(of: "/"), let t = Int64(r[r.index(after: slash)...]) { return t }
            let n = resp.expectedContentLength
            return n > 0 ? have + n : 0
        }()
        var got = have, buf = Data()
        buf.reserveCapacity(ShareNet.chunk)
        for try await b in bytes {
            buf.append(b)
            if buf.count >= ShareNet.chunk {
                try h.write(contentsOf: buf); got += Int64(buf.count); buf.removeAll(keepingCapacity: true)
                progress(got, expected)
            }
        }
        if !buf.isEmpty { try h.write(contentsOf: buf); got += Int64(buf.count) }
        progress(got, expected > 0 ? expected : got)
    }
}

// MARK: - Bonjour browser

@MainActor
final class ShareBrowser: ObservableObject {
    @Published var peers: [NearbyPeer] = []
    @Published var ready = false
    private var browser: NWBrowser?

    func start() {
        stop()
        let b = NWBrowser(for: .bonjour(type: ShareNet.serviceType, domain: nil), using: .tcp)
        b.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in if case .ready = st { self?.ready = true } }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.apply(results) }
        }
        browser = b
        b.start(queue: .main)
    }
    func stop() { browser?.cancel(); browser = nil }

    private func apply(_ results: Set<NWBrowser.Result>) {
        // Resolve each service to a host:port in the background; keep the last known list meanwhile.
        for r in results { resolve(r) }
        let names = Set(results.compactMap { name(of: $0) })
        peers = peers.filter { names.contains($0.name) || names.contains("\($0.host)") }
    }
    private func name(of r: NWBrowser.Result) -> String? {
        if case .service(let n, _, _, _) = r.endpoint { return n }
        return nil
    }
    private func applyTXT(_ r: NWBrowser.Result) -> (String, Int) {
        var name = name(of: r) ?? "Friend"
        var count = 0
        if case .bonjour(let txt) = r.metadata {
            if let n = txt["name"], !n.isEmpty { name = n }
            if let c = txt["count"], let n = Int(c) { count = n }
        }
        return (name, count)
    }
    private func resolve(_ r: NWBrowser.Result) {
        let (nm, count) = applyTXT(r)
        let conn = NWConnection(to: r.endpoint, using: .tcp)
        conn.stateUpdateHandler = { [weak self] st in
            if case .ready = st {
                if case .hostPort(let host, let port) = conn.currentPath?.remoteEndpoint {
                    let h: String
                    switch host {
                    case .ipv4, .ipv6, .name: h = "\(host)"
                    @unknown default: h = "\(host)"
                    }
                    // NWEndpoint.Host description may be "x.x.x.x" or "%en0" scoped IPv6 — trim a trailing interface for IPv4.
                    let hostStr = h.contains("%") && !h.contains(":") ? h.split(separator: "%").first.map(String.init) ?? h : h
                    let p = Int(port.rawValue)
                    Task { @MainActor in
                        guard let self else { return }
                        let peer = NearbyPeer(name: nm, count: count, host: hostStr, port: p)
                        self.peers.removeAll { $0.host == peer.host && $0.port == peer.port }
                        self.peers.append(peer)
                        self.peers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    }
                }
                conn.cancel()
            } else if case .failed = st { conn.cancel() }
        }
        conn.start(queue: .main)
    }
}

// MARK: - QR

enum QRCode {
    static func image(_ text: String, scale: CGFloat = 10) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage else { return nil }
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct QRScanSheet: View {
    var onCode: (URL?) -> Void
    var body: some View {
        NavigationStack {
            QRScanner { onCode($0) }
                .ignoresSafeArea()
                .navigationTitle("Scan QR")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onCode(nil) } } }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    var onCode: (URL?) -> Void
    func makeUIViewController(context: Context) -> QRScanController {
        let c = QRScanController(); c.onCode = onCode; return c
    }
    func updateUIViewController(_ ui: QRScanController, context: Context) { ui.onCode = onCode }
}

final class QRScanController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((URL?) -> Void)?
    private let session = AVCaptureSession()
    private var started = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        if out.availableMetadataObjectTypes.contains(.qr) { out.metadataObjectTypes = [.qr] }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        preview.name = "sv.qr.preview"
        view.layer.addSublayer(preview)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.layer.sublayers?.first { $0.name == "sv.qr.preview" }?.frame = view.bounds
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning() }
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let o = objects.first as? AVMetadataMachineReadableCodeObject, let s = o.stringValue, let u = URL(string: s) else { return }
        session.stopRunning()
        onCode?(u)
    }
}

// MARK: - Sticker picker (for "Selected")

struct StickerPickSheet: View {
    @EnvironmentObject var model: AppModel
    @State var chosen: Set<String>
    var onDone: ([String]) -> Void
    var body: some View {
        let items = model.index.items
        VStack(spacing: 0) {
            HStack {
                Text("\(chosen.count) selected").foregroundColor(.secondary)
                Spacer()
                Button("All") { chosen = Set(items.map(\.id)) }
                Button("None") { chosen = [] }
                Button("Send") { onDone(Array(chosen)) }.disabled(chosen.isEmpty).bold()
            }.padding()
            ScrollView {
                let cols = [GridItem(.adaptive(minimum: 72), spacing: 6)]
                LazyVGrid(columns: cols, spacing: 6) {
                    ForEach(items) { s in
                        StickerPickCell(sticker: s, selected: chosen.contains(s.id))
                            .onTapGesture {
                                if chosen.contains(s.id) { chosen.remove(s.id) } else { chosen.insert(s.id) }
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                    }
                }.padding(8)
            }
        }
    }
}

struct StickerPickCell: View {
    let sticker: Sticker
    let selected: Bool
    @State private var img: UIImage?
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let img { Image(uiImage: img).resizable().scaledToFit() }
                else { Color.surface2 }
            }
            .frame(minHeight: 72).frame(maxWidth: .infinity)
            .background(Color.surface2).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? Color.brand : Color.clear, lineWidth: 3))
            if selected {
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Color.brand).padding(4)
            }
        }
        .onAppear {
            if let hit = ImageCache.shared.cached(sticker, points: 72, animate: false) { img = hit }
            else { ImageCache.shared.load(sticker, points: 72, animate: false) { img = $0 } }
        }
    }
}
