import Foundation

/// v3.1 — what goes into an offline backup (parity with Android 3.2.1 BackupScope).
/// A partial backup (anything other than one "Everything" zip) holds only the chosen stickers, their folders,
/// tags and favourite flags — never tombstones and never settings — so restoring it can't delete or reset anything.
/// Foundation-only so the Linux test host can exercise it.
public struct BackupScope: Codable, Equatable {
    public var favourites = false
    public var defaultFolder = false
    public var folderIds: [String] = []
    public var everything = false
    public var onePerFolder = false

    public init() {}
    public static func favouritesOnly() -> BackupScope { var s = BackupScope(); s.favourites = true; return s }
    public static func everythingScope() -> BackupScope { var s = BackupScope(); s.everything = true; return s }
    /// nil = the Default folder.
    public static func folder(_ id: String?) -> BackupScope {
        var s = BackupScope()
        if let id = id { s.folderIds = [id] } else { s.defaultFolder = true }
        return s
    }
    public var isEmpty: Bool { !everything && !favourites && !defaultFolder && folderIds.isEmpty }
}

/// One zip to write.
public struct BackupJob: Equatable {
    public var label: String
    public var fileName: String
    public var itemIds: [String]
    /// Full "Everything" single zip: carries tombstones and settings.
    public var full: Bool
}

/// One row in the export picker.
public struct BackupRow: Identifiable, Equatable {
    public var id: String        // "fav" | "default" | "all" | folder id
    public var label: String
    public var count: Int
    public var bytes: Int64
}

public enum BackupPlanner {
    public static let defaultName = "Default"

    public static func day(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = "yyyyMMdd"
        return f.string(from: d)
    }

    /// File-name-safe folder slug (same idea as Android: strip path/odd characters, spaces → dashes).
    public static func slug(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var s = String(String.UnicodeScalarView(name.unicodeScalars.filter { !bad.contains($0) }))
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = "folder" }
        return s.replacingOccurrences(of: " ", with: "-")
    }

    static func ids(_ i: VaultIndex, folder: String?) -> [String] { i.items.filter { $0.folderId == folder }.map(\.id) }
    static func favIds(_ i: VaultIndex) -> [String] { i.items.filter(\.favourite).map(\.id) }

    public static func jobs(_ s: BackupScope, index i: VaultIndex, date: Date = Date()) -> [BackupJob] {
        let d = day(date)
        func name(_ id: String) -> String { i.folders.first { $0.id == id }?.name ?? id }
        var out: [BackupJob] = []
        if s.onePerFolder {
            if s.favourites { out.append(BackupJob(label: "Favourites", fileName: "sticker-vault-favourites-\(d).zip", itemIds: favIds(i), full: false)) }
            let folderList: [String?] = s.everything ? [nil] + i.folders.map(\.id) : (s.defaultFolder ? [nil] : []) + s.folderIds.map { Optional($0) }
            for f in folderList {
                let label = f.map(name) ?? defaultName
                let sl = f.map { slug(name($0)) } ?? "default"
                out.append(BackupJob(label: label, fileName: "sticker-vault-\(sl)-\(d).zip", itemIds: ids(i, folder: f), full: false))
            }
        } else if s.everything {
            out.append(BackupJob(label: "Everything", fileName: "sticker-vault-backup-\(d).zip", itemIds: i.items.map(\.id), full: true))
        } else {
            var chosen = Set<String>(), bits: [(String, String)] = []
            if s.favourites { chosen.formUnion(favIds(i)); bits.append(("favourites", "Favourites")) }
            if s.defaultFolder { chosen.formUnion(ids(i, folder: nil)); bits.append(("default", defaultName)) }
            for f in s.folderIds { chosen.formUnion(ids(i, folder: f)); bits.append((slug(name(f)), name(f))) }
            let ordered = i.items.map(\.id).filter { chosen.contains($0) }
            let file = bits.count == 1 ? "sticker-vault-\(bits[0].0)-\(d).zip" : "sticker-vault-backup-\(d).zip"
            out.append(BackupJob(label: bits.count == 1 ? bits[0].1 : "Backup", fileName: file, itemIds: ordered, full: false))
        }
        // De-duplicate file names (two folders with the same slug) and drop empty jobs.
        var used = Set<String>()
        return out.filter { $0.full || !$0.itemIds.isEmpty }.map { j in
            var j = j, n = 2
            let base = j.fileName.replacingOccurrences(of: ".zip", with: "")
            while !used.insert(j.fileName).inserted { j.fileName = "\(base)-\(n).zip"; n += 1 }
            return j
        }
    }

    /// The manifest written into a job's zip.
    public static func manifest(for job: BackupJob, index i: VaultIndex) -> VaultIndex {
        if job.full { return i }
        let keep = Set(job.itemIds)
        var m = VaultIndex()
        m.version = i.version
        m.items = i.items.filter { keep.contains($0.id) }
        let used = Set(m.items.compactMap(\.folderId))
        m.folders = i.folders.filter { used.contains($0.id) }
        m.recent = i.recent.filter { keep.contains($0) }
        m.tombstones = [:]
        m.pendingReview = i.pendingReview.filter { keep.contains($0.stickerId) }
        return m
    }

    public static func rows(_ i: VaultIndex, size: (Sticker) -> Int64) -> [BackupRow] {
        var fav = (0, Int64(0)), def = (0, Int64(0)), all = (0, Int64(0))
        var per: [String: (Int, Int64)] = [:]
        for s in i.items {
            let b = size(s)
            all.0 += 1; all.1 += b
            if s.favourite { fav.0 += 1; fav.1 += b }
            if let f = s.folderId { per[f, default: (0, 0)].0 += 1; per[f, default: (0, 0)].1 += b } else { def.0 += 1; def.1 += b }
        }
        var rows = [BackupRow(id: "fav", label: "Favourites", count: fav.0, bytes: fav.1),
                    BackupRow(id: "default", label: defaultName, count: def.0, bytes: def.1)]
        for f in i.folders { let p = per[f.id] ?? (0, 0); rows.append(BackupRow(id: f.id, label: f.name, count: p.0, bytes: p.1)) }
        rows.append(BackupRow(id: "all", label: "Everything", count: all.0, bytes: all.1))
        return rows
    }

    public static func formatSize(_ b: Int64) -> String {
        if b < 1024 { return "\(b) B" }
        if b < 1024 * 1024 { return String(format: "%.0f KB", Double(b) / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB", Double(b) / 1048576) }
        return String(format: "%.2f GB", Double(b) / 1073741824)
    }
}

/// Streams one backup job into a ZipSink: manifest + (full only) settings deflated, media STORED, one file at a time.
public enum BackupWriter {
    public struct Cancelled: Error, LocalizedError { public init() {}; public var errorDescription: String? { "Backup cancelled" } }
    public struct Result { public var stickers: Int; public var skipped: Int; public var bytes: UInt64 }

    /// - progress: called after each sticker with (done, total); return false to cancel.
    public static func write(job: BackupJob, index: VaultIndex, settings: Data?, fileURL: (String) -> URL,
                             encode: (VaultIndex) throws -> Data, to sink: ZipSink,
                             forceZip64: Bool = false,
                             progress: (Int, Int) -> Bool = { _, _ in true }) throws -> Result {
        var m = BackupPlanner.manifest(for: job, index: index)
        // Leave out stickers whose original is missing so the manifest never points at absent files.
        let fm = FileManager.default
        let present = m.items.filter { fm.fileExists(atPath: fileURL($0.file).path) }
        let skipped = m.items.count - present.count
        if skipped > 0 {
            let keep = Set(present.map(\.id))
            m.items = present; m.recent = m.recent.filter { keep.contains($0) }
            m.pendingReview = m.pendingReview.filter { keep.contains($0.stickerId) }
        }
        let z = ZipStreamWriter(sink: sink, forceZip64: forceZip64)
        try z.addDeflated("sticker-vault-manifest.json", try encode(m))
        if job.full, let s = settings { try z.addDeflated("sticker-vault-settings.json", s) }
        let total = m.items.count
        for (n, s) in m.items.enumerated() {
            try autoreleasepoolIfAvailable {
                for rel in [s.file, s.companion].compactMap({ $0 }) {
                    let u = fileURL(rel)
                    guard let d = try? Data(contentsOf: u, options: .mappedIfSafe) else {
                        if rel == s.file { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: u.path]) }
                        continue
                    }
                    try z.addStored("files/" + rel, d)
                }
            }
            if !progress(n + 1, total) { throw Cancelled() }
        }
        try z.finish()
        return Result(stickers: total, skipped: skipped, bytes: z.bytesWritten)
    }

    static func autoreleasepoolIfAvailable(_ body: () throws -> Void) throws {
        #if canImport(ObjectiveC)
        var err: Error?
        autoreleasepool { do { try body() } catch { err = error } }
        if let e = err { throw e }
        #else
        try body()
        #endif
    }
}
