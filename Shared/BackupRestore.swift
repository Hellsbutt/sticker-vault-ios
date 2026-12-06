import Foundation

/// v3.1 streaming restore (any size, ZIP64 included). Foundation-only so the Linux test host runs the same code.
/// 1. Read the central directory and the manifest (the only thing decoded into memory).
/// 2. Work out which stickers the merge would add (VaultMerge rules: newest wins, tombstones only travel in an
///    Everything backup because partial backups never contain any), check free space.
/// 3. Stream just those files from the zip straight into the vault, 1 MB at a time, CRC-checked.
/// 4. Merge the manifest under the vault lock; stickers whose file didn't arrive are left out.
/// Cancel or an error before step 4 removes the extracted files and changes nothing.
public enum BackupRestore {
    public static let manifestName = "sticker-vault-manifest.json"
    public static let settingsName = "sticker-vault-settings.json"

    public struct Result {
        public var added: Int; public var settings: Data?; public var bytes: UInt64; public var zip64: Bool
        /// Files that couldn't be read (damaged entry): their stickers are left out, everything else is restored.
        public var skipped: Int = 0
        /// The first such failure, with entry name and offsets (for bug reports).
        public var firstError: String?
    }
    public struct NotABackup: Error, LocalizedError { public init() {}; public var errorDescription: String? { "That zip isn't a Sticker Vault backup (no sticker-vault-manifest.json)." } }
    public struct NoSpace: Error, LocalizedError {
        public let need: Int64, free: Int64
        public var errorDescription: String? { "Not enough free space: the restore needs about \(BackupPlanner.formatSize(need)), \(BackupPlanner.formatSize(free)) free." }
    }

    /// - progress: (bytes extracted, bytes to extract); return false to cancel.
    /// - freeSpace: available bytes on the vault's volume (nil = don't check).
    public static func restore(zip: ZipReader,
                               decode: (Data) throws -> VaultIndex,
                               current: () -> VaultIndex,
                               commit: ((inout VaultIndex) -> [String]) -> [String],
                               fileURL: (String) -> URL,
                               freeSpace: Int64? = nil,
                               policy: MergePolicy = .backup,
                               progress: (UInt64, UInt64) -> Bool = { _, _ in true }) throws -> Result {
        let byName = Dictionary(zip.entries.filter { !$0.isDirectory }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        guard let me = byName[manifestName] else { throw NotABackup() }
        let remote = try decode(try zip.data(me, limit: 256 << 20))
        let settings = try byName[settingsName].map { try zip.data($0, limit: 16 << 20) }

        // What would be added right now.
        let tentative = VaultMerge.merge(local: current(), remote: remote, policy: policy).newIds
        let remoteById = Dictionary(remote.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var wanted: [(rel: String, entry: ZipReader.Entry)] = []
        for id in tentative {
            guard let s = remoteById[id] else { continue }
            for rel in [s.file, s.companion].compactMap({ $0 }) where ZipReader.isSafe(rel) {
                if let e = byName["files/" + rel] { wanted.append((rel, e)) }
            }
        }
        wanted.sort { $0.entry.localOffset < $1.entry.localOffset }   // sequential reads through the zip
        let total = wanted.reduce(UInt64(0)) { $0 + $1.entry.size }
        if let free = freeSpace, Int64(total) + 50_000_000 > free { throw NoSpace(need: Int64(total) + 50_000_000, free: free) }

        var extracted: [URL] = []
        var done: UInt64 = 0
        var skipped = 0, firstError: String?
        do {
            for w in wanted {
                let u = fileURL(w.rel)
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                let base = done
                do {
                    try zip.extract(w.entry, to: u) { n in progress(base + n, total) }
                    extracted.append(u)
                } catch let c as ZipReader.Cancelled { throw c }
                catch let e as CocoaError where e.code == .fileWriteOutOfSpace { throw e }
                catch {
                    // One damaged file must not sink a 12 GB restore: skip it (extract already removed the partial
                    // file), its sticker is left out of the merge below, and the count is reported.
                    skipped += 1
                    if firstError == nil { firstError = (error as? LocalizedError)?.errorDescription ?? "\(error)" }
                }
                done += w.entry.size
                if !progress(done, total) { throw ZipReader.Cancelled() }
            }
        } catch {
            for u in extracted { try? FileManager.default.removeItem(at: u) }
            throw error
        }

        let fm = FileManager.default
        let paths = Dictionary(remote.items.map { ($0.id, fileURL($0.file).path) }, uniquingKeysWith: { a, _ in a })
        let added = commit { i in
            var r = remote
            let have = Set(i.items.map(\.id))
            r.items = remote.items.filter { have.contains($0.id) || paths[$0.id].map { fm.fileExists(atPath: $0) } == true }
            let keep = Set(r.items.map(\.id))
            r.recent = r.recent.filter { keep.contains($0) }
            r.pendingReview = r.pendingReview.filter { keep.contains($0.stickerId) }
            let (merged, newIds) = VaultMerge.merge(local: i, remote: r, policy: policy)
            i = merged
            return newIds
        }
        // Files extracted for stickers the final merge didn't take (another change raced us) are removed.
        let final = Set(added.compactMap { remoteById[$0] }.flatMap { [$0.file, $0.companion].compactMap { $0 } }.map { fileURL($0).standardizedFileURL.path })
        for u in extracted where !final.contains(u.standardizedFileURL.path) { try? fm.removeItem(at: u) }
        return Result(added: added.count, settings: settings, bytes: done, zip64: zip.isZip64, skipped: skipped, firstError: firstError)
    }
}
