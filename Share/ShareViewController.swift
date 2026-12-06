import UIKit
import UniformTypeIdentifiers

/// "Share → Sticker Vault" from any app (Photos, Files, WhatsApp, Safari, Telegram…): pick a folder and import.
@objc(ShareViewController)
final class ShareViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let store = VaultStore.shared
    private var folders: [Folder] = []
    private var payload: [(Data, String?)] = []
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

    private func load() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let group = DispatchGroup()
        var got: [(Data, String?)] = []
        let lock = NSLock()
        for p in providers {
            // Prefer the original bytes (keeps GIF/WebP animation) over a re-encoded UIImage.
            let types = [UTType.gif, UTType("org.webmproject.webp"), UTType.png, UTType.heic, UTType.jpeg, UTType.image, UTType.zip, UTType.fileURL, UTType.data].compactMap { $0 }
            guard let t = types.first(where: { p.hasItemConformingToTypeIdentifier($0.identifier) }) else { continue }
            group.enter()
            p.loadDataRepresentation(forTypeIdentifier: t.identifier) { data, _ in
                defer { group.leave() }
                guard var d = data else { return }
                var name = p.suggestedName
                if t == .fileURL, let s = String(data: d, encoding: .utf8), let u = URL(string: s), let fd = try? Data(contentsOf: u) { d = fd; name = u.lastPathComponent }
                lock.lock(); got.append((d, name)); lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            self.payload = got
            self.status.text = got.isEmpty ? "Nothing here Sticker Vault can import." : "\(got.count) item\(got.count == 1 ? "" : "s") · choose a folder"
            self.addButton.isEnabled = !got.isEmpty
            for (d, _) in got.prefix(4) {
                let iv = UIImageView(); iv.contentMode = .scaleAspectFit; iv.backgroundColor = SVColor.surface2; iv.layer.cornerRadius = 14; iv.clipsToBounds = true
                if SVSettings.animatePreviews, let src = ImageKit.source(d), CGImageSourceGetCount(src) > 1, d.count < 8 << 20,
                   let anim = ImageKit.animatedImage(src, maxPixel: 176, maxFrames: 24) { iv.image = anim; iv.startAnimating() }   // ≤ 24 frames × 176² px ≈ 3 MB per preview
                else if let src = ImageKit.source(d), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240] as [CFString: Any] as CFDictionary) { iv.image = UIImage(cgImage: cg) }
                else { iv.image = UIImage(systemName: "doc.zipper"); iv.tintColor = SVColor.brand }
                iv.widthAnchor.constraint(equalToConstant: 88).isActive = true; iv.heightAnchor.constraint(equalToConstant: 88).isActive = true
                self.preview.addArrangedSubview(iv)
            }
            if !AppGroup.isShared { self.status.text = "App Group missing — reinstall with SideStore/iloader so the keyboard can see imports." }
        }
    }

    private func save() {
        addButton.isEnabled = false; status.text = "Importing…"
        var folderId: String?
        if case .some(let f) = selected { folderId = f }
        let items = payload
        DispatchQueue.global(qos: .userInitiated).async {
            var a = 0, d = 0, f = 0
            for (data, name) in items {
                if data.prefix(2) == Data([0x50, 0x4B]) { let r = self.store.importPack(data, name: name ?? "Pack"); a += r.added; d += r.dup; f += r.failed; continue }
                switch self.store.importData(data, name: name, folderId: folderId) { case .added: a += 1; case .duplicate: d += 1; case .failed: f += 1 }
            }
            DispatchQueue.main.async {
                self.status.text = "\(a) added" + (d > 0 ? " · \(d) already in vault" : "") + (f > 0 ? " · \(f) not supported" : "")
                UINotificationFeedbackGenerator().notificationOccurred(a > 0 ? .success : .warning)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.extensionContext?.completeRequest(returningItems: nil) }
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
