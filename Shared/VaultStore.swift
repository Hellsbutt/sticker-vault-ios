import UIKit
import CryptoKit

/// The sticker vault on disk, shared by the app, the keyboard and the share extension through the App Group.
/// Layout: Vault/index.json, Vault/files/<id>.<ext>, Vault/thumbs/<id>.png, Vault/.lock
public final class VaultStore {
    public static let shared = VaultStore()
    public static let changedNotification = "com.bright.stickervault.changed"
    public static let localChange = Notification.Name("SVVaultChanged")

    public let root: URL
    public let filesDir: URL
    public let thumbsDir: URL
    let indexURL: URL
    let lockURL: URL
    private var cached: VaultIndex?
    private var cachedStamp: Date?
    private let q = DispatchQueue(label: "vault.store")

    public init(root: URL = AppGroup.containerURL.appendingPathComponent("Vault", isDirectory: true)) {
        self.root = root
        filesDir = root.appendingPathComponent("files", isDirectory: true)
        thumbsDir = root.appendingPathComponent("thumbs", isDirectory: true)
        indexURL = root.appendingPathComponent("index.json")
        lockURL = root.appendingPathComponent(".lock")
        for d in [root, filesDir, thumbsDir] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        observeDarwin()
    }

    // MARK: index I/O
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()

    public static func decode(_ d: Data) throws -> VaultIndex { try decoder.decode(VaultIndex.self, from: d) }
    public static func encode(_ i: VaultIndex) throws -> Data { try encoder.encode(i) }

    private func stamp() -> Date? { (try? FileManager.default.attributesOfItem(atPath: indexURL.path))?[.modificationDate] as? Date }

    /// Current index (re-read only when another process changed the file).
    public func index() -> VaultIndex {
        q.sync {
            let s = stamp()
            if let c = cached, s == cachedStamp { return c }
            let i = (try? Data(contentsOf: indexURL)).flatMap { try? Self.decode($0) } ?? VaultIndex()
            cached = i; cachedStamp = s
            return i
        }
    }

    /// Cross-process safe read-modify-write (flock on Vault/.lock).
    @discardableResult
    public func mutate<T>(_ body: (inout VaultIndex) -> T) -> T {
        q.sync {
            let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            if fd >= 0 { flock(fd, LOCK_EX) }
            defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
            var i = (try? Data(contentsOf: indexURL)).flatMap { try? Self.decode($0) } ?? VaultIndex()
            let r = body(&i)
            if let d = try? Self.encode(i) { try? d.write(to: indexURL, options: .atomic) }
            cached = i; cachedStamp = stamp()
            return r
        }
    }

    private func didChange() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(Self.changedNotification as CFString), nil, nil, true)
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.localChange, object: nil) }
    }

    private func observeDarwin() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, Unmanaged.passUnretained(self).toOpaque(), { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: VaultStore.localChange, object: nil) }
        }, Self.changedNotification as CFString, nil, .deliverImmediately)
    }

    // MARK: paths
    public func url(_ rel: String) -> URL { filesDir.appendingPathComponent(rel) }
    public func fileURL(_ s: Sticker) -> URL { url(s.file) }
    public func shareURL(_ s: Sticker) -> URL { url(s.shareFile) }
    public func thumbURL(_ s: Sticker) -> URL { thumbsDir.appendingPathComponent(s.id + ".png") }

    public func thumbnail(_ s: Sticker, maxPixel: Int = 300) -> UIImage? {
        let t = thumbURL(s)
        if let img = UIImage(contentsOfFile: t.path) { return img }
        guard let img = ImageKit.thumbnail(fileURL(s), maxPixel: maxPixel) else { return nil }
        try? img.pngData()?.write(to: t, options: .atomic)
        return img
    }

    // MARK: queries
    public func folderName(_ id: String?, in i: VaultIndex) -> String? {
        guard let id = id else { return "Default" }
        return i.folders.first { $0.id == id }?.name
    }

    public func tags(_ s: Sticker, in i: VaultIndex) -> [String] {
        TagText.effective(offline: s.offlineTags, online: s.onlineTags, manual: s.manualTags, removed: s.removedTags, folder: folderName(s.folderId, in: i))
    }

    public func stickers(_ scope: VaultScope, query: String = "", in i: VaultIndex? = nil) -> [Sticker] {
        let i = i ?? index()
        var list: [Sticker]
        switch scope {
        case .all: list = i.items.reversed()
        case .folder(let f): list = i.items.filter { $0.folderId == f }.reversed()
        case .favourites: list = i.items.filter(\.favourite).sorted { $0.favouriteAt > $1.favouriteAt }
        case .recent:
            let by = Dictionary(uniqueKeysWithValues: i.items.map { ($0.id, $0) })
            list = i.recent.compactMap { by[$0] }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return list }
        return list.map { ($0, tags($0, in: i)) }
            .filter { TagText.matches(query: q, tags: $0.1) }
            .sorted { TagText.score(query: q, tags: $0.1) > TagText.score(query: q, tags: $1.1) }
            .map(\.0)
    }

    /// Tag suggestions for the search box (most used first).
    public func topTags(prefix: String, limit: Int = 8) -> [String] {
        let i = index(), p = TagText.normalize(prefix)
        var counts: [String: Int] = [:]
        for s in i.items { for t in tags(s, in: i) where p.isEmpty || t.hasPrefix(p) || t.contains(" " + p) { counts[t, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }

    // MARK: import
    public func importData(_ data: Data, name: String? = nil, folderId: String? = nil) -> ImportResult {
        guard let (kind, ext) = ImageKit.sniff(data), let src = ImageKit.source(data) else {
            return .failed("\(name ?? "File") isn't a supported image (GIF, WebP, PNG, JPEG, HEIC).")
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let dup = index().items.first(where: { $0.hash == hash }) { return .duplicate(dup) }
        let id = UUID().uuidString.lowercased()
        let frames = CGImageSourceGetCount(src)
        let animated = frames > 1
        let (w, h) = ImageKit.pixelSize(src)
        let file = "\(id).\(ext)"
        do { try data.write(to: url(file), options: .atomic) } catch { return .failed("Couldn't save: \(error.localizedDescription)") }
        var companion: String?
        if animated && kind != "gif", let gif = ImageKit.makeGIF(from: src) {          // keep both: WebP + GIF
            companion = "\(id).gif"; try? gif.write(to: url(companion!), options: .atomic)
        } else if !animated && (kind == "webp" || kind == "heic"), let png = ImageKit.pngData(from: src, maxPixel: 2048) {
            companion = "\(id).png"; try? png.write(to: url(companion!), options: .atomic)
        }
        if let t = ImageKit.downsampled(src, 0, maxPixel: 300) { try? UIImage(cgImage: t).pngData()?.write(to: thumbsDir.appendingPathComponent(id + ".png"), options: .atomic) }
        let now = Date()
        let s = Sticker(id: id, folderId: folderId, file: file, companion: companion, kind: kind, animated: animated, hash: hash,
                        width: w, height: h, addedAt: now, modifiedAt: now, favourite: false, favouriteAt: .distantPast,
                        offlineTags: [], onlineTags: [], manualTags: [], removedTags: [], offlineTagged: false, onlineTaggedAt: nil, sourceName: name)
        let result: ImportResult = mutate { i in
            if let dup = i.items.first(where: { $0.hash == hash }) { return .duplicate(dup) }
            i.items.append(s); return .added(s)
        }
        if case .duplicate = result { removeFiles(s) }
        didChange()
        return result
    }

    /// Imports a .wastickers / .zip sticker pack (WhatsApp sticker-maker export) into a folder named after the pack.
    public func importPack(_ data: Data, name: String) -> (added: Int, dup: Int, failed: Int) {
        guard let entries = try? Zip.read(data) else { return (0, 0, 1) }
        let folder = createFolder(name: (name as NSString).deletingPathExtension)
        var a = 0, d = 0, f = 0
        for e in entries where !e.name.hasPrefix("__MACOSX") && ["webp", "png", "gif", "jpg", "jpeg", "heic"].contains((e.name as NSString).pathExtension.lowercased()) {
            if (e.name as NSString).lastPathComponent.lowercased().hasPrefix("tray") { continue }
            switch importData(e.data, name: (e.name as NSString).lastPathComponent, folderId: folder.id) {
            case .added: a += 1
            case .duplicate: d += 1
            case .failed: f += 1
            }
        }
        return (a, d, f)
    }

    private func removeFiles(_ s: Sticker) {
        for rel in [s.file, s.companion].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url(rel)) }
        try? FileManager.default.removeItem(at: thumbURL(s))
    }

    // MARK: edits
    public func update(_ id: String, _ body: (inout Sticker) -> Void) {
        mutate { i in
            if let k = i.items.firstIndex(where: { $0.id == id }) { body(&i.items[k]); i.items[k].modifiedAt = Date() }
        }
        didChange()
    }

    public func toggleFavourite(_ id: String) {
        mutate { i in
            if let k = i.items.firstIndex(where: { $0.id == id }) { i.items[k].favourite.toggle(); i.items[k].favouriteAt = Date() }
        }
        didChange()
    }

    public func delete(_ ids: [String]) {
        let gone: [Sticker] = mutate { i in
            let g = i.items.filter { ids.contains($0.id) }
            i.items.removeAll { ids.contains($0.id) }
            i.recent.removeAll { ids.contains($0) }
            i.pendingReview.removeAll { ids.contains($0.stickerId) }
            for id in ids { i.tombstones[id] = Date() }
            return g
        }
        gone.forEach(removeFiles)
        didChange()
    }

    public func move(_ ids: [String], to folderId: String?) {
        mutate { i in for k in i.items.indices where ids.contains(i.items[k].id) { i.items[k].folderId = folderId; i.items[k].modifiedAt = Date() } }
        didChange()
    }

    public func markUsed(_ id: String) {
        mutate { i in i.recent.removeAll { $0 == id }; i.recent.insert(id, at: 0); if i.recent.count > 40 { i.recent.removeLast(i.recent.count - 40) } }
        didChange()
    }

    @discardableResult
    public func createFolder(name: String) -> Folder {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let f: Folder = mutate { i in
            if let ex = i.folders.first(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) { return ex }
            let f = Folder(id: UUID().uuidString.lowercased(), name: clean.isEmpty ? "New folder" : clean, createdAt: Date(), modifiedAt: Date())
            i.folders.append(f); return f
        }
        didChange(); return f
    }

    public func renameFolder(_ id: String, to name: String) {
        mutate { i in if let k = i.folders.firstIndex(where: { $0.id == id }) { i.folders[k].name = name; i.folders[k].modifiedAt = Date() } }
        didChange()
    }

    /// Deleting a folder keeps its stickers: they move back to Default.
    public func deleteFolder(_ id: String) {
        mutate { i in
            i.folders.removeAll { $0.id == id }
            for k in i.items.indices where i.items[k].folderId == id { i.items[k].folderId = nil; i.items[k].modifiedAt = Date() }
        }
        didChange()
    }

    public func addManualTag(_ id: String, _ tag: String) {
        let t = TagText.normalize(tag); guard !t.isEmpty else { return }
        update(id) { s in s.removedTags.removeAll { $0 == t }; if !s.manualTags.contains(t) { s.manualTags.append(t) } }
    }

    /// Removed tags never come back on re-tag.
    public func removeTag(_ id: String, _ tag: String) {
        let t = TagText.normalize(tag)
        update(id) { s in s.manualTags.removeAll { $0 == t }; if !s.removedTags.contains(t) { s.removedTags.append(t) } }
    }

    /// Persists many auto-tag results with one index rewrite (batch runs flush every few dozen stickers, so Cancel keeps finished work).
    /// `additive`: append (emotion tags) instead of replacing the on-device tags. Manual and removed tags are never touched.
    public func applyAutoTags(_ results: [String: [String]], additive: Bool = false) {
        guard !results.isEmpty else { return }
        let now = Date()
        mutate { i in
            for k in i.items.indices {
                guard let t = results[i.items[k].id] else { continue }
                i.items[k] = additive ? TagMap.adding(t, to: i.items[k], now: now) : TagMap.apply(i.items[k], auto: t, now: now)
            }
        }
        didChange()
    }

    // MARK: backup / restore
    /// Approximate packed size of a sticker (original + companion; media is stored uncompressed).
    public func backupSize(_ s: Sticker) -> Int64 {
        var b: Int64 = 0
        for rel in [s.file, s.companion].compactMap({ $0 }) {
            b += ((try? FileManager.default.attributesOfItem(atPath: url(rel).path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return b
    }

    /// Picker rows with counts and sizes. Touches the disk for every file: call off the main thread.
    public func backupRows() -> [BackupRow] { BackupPlanner.rows(index()) { backupSize($0) } }

    /// v3.1 streaming export of one job (see BackupPlanner). Never holds more than one sticker in memory.
    public func writeBackup(job: BackupJob, index i: VaultIndex, to sink: ZipSink,
                            progress: (Int, Int) -> Bool) throws -> BackupWriter.Result {
        let settings = job.full ? (try? JSONSerialization.data(withJSONObject: SVSettings.exportDict())) : nil
        return try BackupWriter.write(job: job, index: i, settings: settings, fileURL: { self.url($0) },
                                      encode: Self.encode, to: sink, progress: progress)
    }

    /// Whole vault in one zip (kept for callers that just want a full backup at a URL).
    public func writeBackup(to url: URL) throws {
        let i = index()
        let job = BackupPlanner.jobs(.everythingScope(), index: i).first!
        let sink = try FileSink(url: url)
        _ = try writeBackup(job: job, index: i, to: sink) { _, _ in true }
        try sink.close()
    }

    /// v3.1 streaming restore from a zip on disk (any size, ZIP64). Memory stays at the manifest plus 1 MB chunks.
    /// - progress: (bytes extracted, bytes to extract); return false to cancel (nothing changes then).
    public func restoreBackup(from zipURL: URL, policy: MergePolicy = .backup, progress: (UInt64, UInt64) -> Bool = { _, _ in true }) throws -> BackupRestore.Result {
        let zip = try ZipReader(url: zipURL)
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let r = try BackupRestore.restore(zip: zip, decode: Self.decode, current: { index() },
                                          commit: { body in mutate(body) }, fileURL: { self.url($0) },
                                          freeSpace: free, policy: policy, progress: progress)
        if policy == .backup, let sd = r.settings, let x = try? JSONSerialization.jsonObject(with: sd) as? [String: Any] { SVSettings.importDict(x) }
        didChange()
        return r
    }
}
