import UIKit
import UniformTypeIdentifiers
import Photos

/// "Share → Sticker Vault" from any app (Photos, Files, WhatsApp, Safari, Telegram…): pick a folder and import.
@objc(ShareViewController)
final class ShareViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let store = VaultStore.shared
    private var folders: [Folder] = []
    private var payload: [Item] = []
    private var selected: String?? = .some(nil)
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let preview = UIStackView()
    private let status = UILabel()
    private let addButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SVColor.bg
        folders = store.index().folders
        let title = UILabel(); title.text = "Add to Sticker Vault"; title.font = .systemFont(ofSize: 17, weight: .semibold); title.textColor = SVColor.textPrimary
        let cancel = UIButton(type: .system); cancel.setTitle("Cancel", for: .normal); cancel.tintColor = SVColor.brand
        cancel.addAction(UIAction { [weak self] _ in self?.extensionContext?.cancelRequest(withError: NSError(domain: "cancel", code: 0)) }, for: .touchUpInside)
        var cfg = UIButton.Configuration.filled(); cfg.cornerStyle = .capsule; cfg.baseBackgroundColor = SVColor.brand; cfg.baseForegroundColor = SVColor.onBrand
        cfg.title = "Add"; addButton.configuration = cfg; addButton.isEnabled = false
        addButton.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)
        preview.axis = .horizontal; preview.spacing = 8; preview.alignment = .center
        status.font = .systemFont(ofSize: 13); status.textColor = SVColor.textSecondary; status.text = "Loading…"
        table.dataSource = self; table.delegate = self; table.backgroundColor = .clear
        for v in [title, cancel, addButton, preview, status, table] as [UIView] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            cancel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), cancel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            title.centerXAnchor.constraint(equalTo: view.centerXAnchor), title.centerYAnchor.constraint(equalTo: cancel.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), addButton.centerYAnchor.constraint(equalTo: cancel.centerYAnchor),
            preview.topAnchor.constraint(equalTo: cancel.bottomAnchor, constant: 16), preview.centerXAnchor.constraint(equalTo: view.centerXAnchor), preview.heightAnchor.constraint(equalToConstant: 88),
            status.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 8), status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            table.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8), table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor), table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        load()
    }

    /// One shared attachment, loaded but not yet converted (videos convert at Add time, one at a time, to stay in memory).
    enum Item {
        case data(Data, String?)
        case video(URL, String?, webm: Bool)
        case live(still: Data?, video: URL?, String?)
        case failed(String)
    }

    private func load() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { @MainActor in
            var got: [Item] = []
            for p in providers { got.append(await self.loadOne(p)) }        // sequential: big videos never overlap in memory
            self.loaded(got)
        }
    }

    private func loadOne(_ p: NSItemProvider) async -> Item {
        let kind = ShareIntake.classify(p.registeredTypeIdentifiers) { a, b in UTType(a)?.conforms(to: UTType(b) ?? .data) ?? false }
        let name = p.suggestedName
        switch kind {
        case .livePhoto:
            if p.canLoadObject(ofClass: PHLivePhoto.self), let live = await loadObject(p, PHLivePhoto.self) {
                let parts = await MediaConvert.liveParts(live)
                if parts.still != nil || parts.video != nil { return .live(still: parts.still, video: parts.video, name) }
            }
            // No motion available: fall back to the still image.
            for t in [UTType.heic, .jpeg, .png, .image] where p.hasItemConformingToTypeIdentifier(t.identifier) {
                if let d = await loadData(p, t.identifier) { return .data(d, name) }
            }
            return .failed("Couldn't read that Live Photo.")
        case .movie, .webm:
            let t = kind == .webm ? ShareIntake.webmType : (ShareIntake.movieTypes.first { p.hasItemConformingToTypeIdentifier($0) } ?? "public.movie")
            if let u = await loadFile(p, t) { return .video(u, name, webm: kind == .webm) }
            return .failed("Couldn't read that video.")
        case .webLink:
            guard let u = await loadObject(p, NSURL.self) as URL? else { return .failed("Couldn't read that link.") }
            switch await MediaConvert.download(u) {
            case .success(let (d, n)): return .data(d, n)
            case .failure(.undecodable(let why)): return .failed(why)
            case .failure(.tooBig): return .failed("That image is over 25 MB.")
            case .failure: return .failed("Couldn't import that link.")
            }
        case .gif, .webp, .image, .zip, .fileURL, .data:
            // Prefer the original bytes (keeps GIF/WebP animation) over a re-encoded UIImage.
            let types = [UTType.gif, UTType("org.webmproject.webp"), UTType.png, UTType.heic, UTType.jpeg, UTType.image, UTType.zip, UTType.fileURL, UTType.data].compactMap { $0 }
            guard let t = types.first(where: { p.hasItemConformingToTypeIdentifier($0.identifier) }), var d = await loadData(p, t.identifier) else { return .failed("Couldn't read an item.") }
            var n = name
            if t == .fileURL, let s = String(data: d, encoding: .utf8), let u = URL(string: s) {
                let ext = u.pathExtension.lowercased()
                if ["mp4", "mov", "m4v", "webm"].contains(ext) { return .video(u, u.lastPathComponent, webm: ext == "webm") }
                if let fd = try? Data(contentsOf: u) { d = fd; n = u.lastPathComponent }
            }
            if ImageSniff.isWebM(d) {           // a WebM that arrived as plain data
                let u = MediaConvert.tmpDir.appendingPathComponent(UUID().uuidString + ".webm"); try? d.write(to: u)
                return .video(u, n, webm: true)
            }
            return .data(d, n)
        case nil:
            return .failed("Nothing here Sticker Vault can import.")
        }
    }

    // NSItemProvider → async helpers
    private func loadData(_ p: NSItemProvider, _ t: String) async -> Data? {
        await withCheckedContinuation { c in _ = p.loadDataRepresentation(forTypeIdentifier: t) { d, _ in c.resume(returning: d) } }
    }
    /// Provider files only live during the callback: copy into our temp folder.
    private func loadFile(_ p: NSItemProvider, _ t: String) async -> URL? {
        await withCheckedContinuation { c in
            _ = p.loadFileRepresentation(forTypeIdentifier: t) { u, _ in
                guard let u else { c.resume(returning: nil); return }
                let dest = MediaConvert.tmpDir.appendingPathComponent(UUID().uuidString + "-" + u.lastPathComponent)
                do { try FileManager.default.copyItem(at: u, to: dest); c.resume(returning: dest) } catch { c.resume(returning: nil) }
            }
        }
    }
    private func loadObject<T: NSItemProviderReading>(_ p: NSItemProvider, _ cls: T.Type) async -> T? {
        await withCheckedContinuation { c in _ = p.loadObject(ofClass: cls) { o, _ in c.resume(returning: o as? T) } }
    }

    private var liveAnimated = true
    private func loaded(_ got: [Item]) {
        payload = got
        let usable = got.filter { if case .failed = $0 { return false }; return true }.count
        let firstWhy = got.compactMap { if case .failed(let w) = $0 { return w }; return nil }.first
        status.numberOfLines = 3; status.textAlignment = .center
        status.text = usable == 0 ? (firstWhy ?? "Nothing here Sticker Vault can import.")
            : "\(usable) item\(usable == 1 ? "" : "s") · choose a folder" + (usable < got.count ? " · \(got.count - usable) can't be imported" : "")
        addButton.isEnabled = usable > 0
        // Live Photos: animated (motion) or still.
        if got.contains(where: { if case .live(_, let v, _) = $0 { return v != nil }; return false }) {
            let seg = UISegmentedControl(items: ["Live Photos animated", "Still"]); seg.selectedSegmentIndex = 0
            seg.addAction(UIAction { [weak self] a in self?.liveAnimated = (a.sender as? UISegmentedControl)?.selectedSegmentIndex == 0 }, for: .valueChanged)
            let wrap = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 48))
            seg.frame = wrap.bounds.insetBy(dx: 20, dy: 8); seg.autoresizingMask = [.flexibleWidth]
            wrap.addSubview(seg); table.tableHeaderView = wrap
        }
        for item in got.prefix(4) {
            let iv = UIImageView(); iv.contentMode = .scaleAspectFit; iv.backgroundColor = SVColor.surface2; iv.layer.cornerRadius = 14; iv.clipsToBounds = true
            switch item {
            case .data(let d, _):
                if SVSettings.animatePreviews, let src = ImageKit.source(d), CGImageSourceGetCount(src) > 1, d.count < 8 << 20,
                   let anim = ImageKit.animatedImage(src, maxPixel: 176, maxFrames: 24) { iv.image = anim; iv.startAnimating() }   // ≤ 24 frames × 176² px ≈ 3 MB per preview
                else if let src = ImageKit.source(d), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240] as [CFString: Any] as CFDictionary) { iv.image = UIImage(cgImage: cg) }
                else { iv.image = UIImage(systemName: "doc.zipper"); iv.tintColor = SVColor.brand }
            case .video(let u, _, _):
                iv.image = MediaConvert.thumbnail(video: u) ?? UIImage(systemName: "film"); iv.tintColor = SVColor.brand
            case .live(let still, let v, _):
                if let d = still, let src = ImageKit.source(d), let cg = ImageKit.downsampled(src, 0, maxPixel: 240) { iv.image = UIImage(cgImage: cg) }
                else if let v { iv.image = MediaConvert.thumbnail(video: v) }
            case .failed:
                iv.image = UIImage(systemName: "exclamationmark.triangle"); iv.tintColor = SVColor.textSecondary
            }
            iv.widthAnchor.constraint(equalToConstant: 88).isActive = true; iv.heightAnchor.constraint(equalToConstant: 88).isActive = true
            preview.addArrangedSubview(iv)
        }
        if !AppGroup.isShared { status.text = "App Group missing — reinstall with SideStore/iloader so the keyboard can see imports." }
    }

    private func save() {
        addButton.isEnabled = false; status.text = "Importing…"
        var folderId: String?
        if case .some(let f) = selected { folderId = f }
        let items = payload, animatedLive = liveAnimated
        Task.detached(priority: .userInitiated) { [store] in
            var a = 0, d = 0, f = 0
            var why: String?
            func put(_ data: Data, _ name: String?) {
                if data.prefix(2) == Data([0x50, 0x4B]) { let r = store.importPack(data, name: name ?? "Pack"); a += r.added; d += r.dup; f += r.failed; return }
                switch store.importData(data, name: name, folderId: folderId) { case .added: a += 1; case .duplicate: d += 1; case .failed(let w): f += 1; why = why ?? w }
            }
            let videos = items.filter { switch $0 { case .video: return true; case .live(_, let v, _): return animatedLive && v != nil; default: return false } }.count
            var vi = 0
            for item in items {
                switch item {
                case .data(let data, let name): put(data, name)
                case .video(let u, let name, let webm):
                    vi += 1
                    let n = vi
                    await MainActor.run { self.status.text = "Making an animated sticker \(n) of \(videos)…" }
                    switch await MediaConvert.gif(fromVideo: u, isWebM: webm) {
                    case .success(let g): put(g, ((name ?? "video") as NSString).deletingPathExtension + ".gif")
                    case .failure(.undecodable(let w)): f += 1; why = why ?? w
                    case .failure: f += 1; why = why ?? "That video is too detailed to fit a sticker."
                    }
                    try? FileManager.default.removeItem(at: u)
                case .live(let still, let v, let name):
                    if animatedLive, let v {
                        vi += 1
                        let n = vi
                        await MainActor.run { self.status.text = "Making an animated sticker \(n) of \(videos)…" }
                        if case .success(let g) = await MediaConvert.gif(fromVideo: v) { put(g, ((name ?? "live") as NSString).deletingPathExtension + ".gif") }
                        else if let s = still { put(s, name) } else { f += 1 }
                    } else if let s = still { put(s, name) } else { f += 1 }
                    if let v { try? FileManager.default.removeItem(at: v) }
                case .failed(let w): f += 1; why = why ?? w
                }
            }
            let (added, dup, failed, reason) = (a, d, f, why)
            await MainActor.run {
                self.status.text = "\(added) added" + (dup > 0 ? " · \(dup) already in vault" : "") + (failed > 0 ? " · \(failed) not imported" : "") + (failed > 0 && reason != nil ? "\n" + reason! : "")
                UINotificationFeedbackGenerator().notificationOccurred(added > 0 ? .success : .warning)
                DispatchQueue.main.asyncAfter(deadline: .now() + (failed > 0 ? 2.2 : 0.8)) { self.extensionContext?.completeRequest(returningItems: nil) }
            }
        }
    }

    // MARK: folders
    func numberOfSections(in t: UITableView) -> Int { 2 }
    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { s == 0 ? 1 + folders.count : 1 }
    func tableView(_ t: UITableView, titleForHeaderInSection s: Int) -> String? { s == 0 ? "Folder" : nil }
    func tableView(_ t: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .default, reuseIdentifier: nil)
        var cfg = c.defaultContentConfiguration()
        if ip.section == 1 {
            cfg.text = "New folder…"; cfg.image = UIImage(systemName: "folder.badge.plus"); cfg.textProperties.color = SVColor.brand
        } else {
            let id: String? = ip.row == 0 ? nil : folders[ip.row - 1].id
            cfg.text = ip.row == 0 ? "Default" : folders[ip.row - 1].name
            cfg.image = UIImage(systemName: "folder")
            c.accessoryType = selected == .some(id) ? .checkmark : .none
        }
        cfg.imageProperties.tintColor = SVColor.brand
        c.contentConfiguration = cfg; c.tintColor = SVColor.brand
        return c
    }
    func tableView(_ t: UITableView, didSelectRowAt ip: IndexPath) {
        t.deselectRow(at: ip, animated: true)
        if ip.section == 1 {
            let a = UIAlertController(title: "New folder", message: nil, preferredStyle: .alert)
            a.addTextField { $0.placeholder = "Name" }
            a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            a.addAction(UIAlertAction(title: "Create", style: .default) { [weak self] _ in
                guard let self = self, let n = a.textFields?.first?.text, !n.isEmpty else { return }
                let f = self.store.createFolder(name: n); self.folders = self.store.index().folders; self.selected = .some(f.id); t.reloadData()
            })
            present(a, animated: true); return
        }
        selected = .some(ip.row == 0 ? nil : folders[ip.row - 1].id)
        t.reloadData()
    }
}
