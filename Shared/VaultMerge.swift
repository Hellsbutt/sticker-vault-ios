import Foundation

/// Backup-restore merge rules (ported from the Android Drive sync planner). Pure, unit-tested on Linux.
/// - Items: newest modifiedAt wins; deletes travel as tombstones (kept 180 days) and win over older edits.
/// - Favourite flag has its own clock: newest favouriteAt wins; a tie keeps it a favourite.
/// - Folders: union by id, newest name wins. Recent: merged, local first, max 40.
public enum MergePolicy: String, Equatable {
    /// Backup restore: newest modifiedAt wins (existing behaviour).
    case backup
    /// Wi-Fi share from a friend: never overwrite a sticker the receiver already has (by id or hash), so their
    /// manual tags and Favourites stay put. Remote tombstones are ignored.
    case share
}

public enum VaultMerge {
    public static let tombstoneDays = 180.0
    public static let recentMax = 40

    /// v3.1: a backup folder whose id is unknown here but whose name matches a local folder (case-insensitive)
    /// lands in that local folder instead of creating a duplicate. Android per-folder zips use the folder name as
    /// its id, so this keeps restores across platforms tidy.
    public static func mapFoldersByName(local: VaultIndex, remote: VaultIndex) -> VaultIndex {
        let localIds = Set(local.folders.map(\.id))
        var byName: [String: String] = [:]
        for f in local.folders { byName[f.name.lowercased()] = byName[f.name.lowercased()] ?? f.id }
        var map: [String: String] = [:]
        for f in remote.folders where !localIds.contains(f.id) {
            if let lid = byName[f.name.lowercased()] { map[f.id] = lid }
        }
        if map.isEmpty { return remote }
        var r = remote
        r.folders = remote.folders.filter { map[$0.id] == nil }
        r.items = remote.items.map { s in
            var s = s
            if let fid = s.folderId, let lid = map[fid] { s.folderId = lid }
            return s
        }
        return r
    }

    public static func merge(local: VaultIndex, remote incoming: VaultIndex, now: Date = Date(), policy: MergePolicy = .backup) -> (index: VaultIndex, newIds: [String]) {
        let remote = mapFoldersByName(local: local, remote: incoming)
        var out = local
        var tombs = local.tombstones
        if policy == .backup {
            for (k, v) in remote.tombstones { if let l = tombs[k] { tombs[k] = max(l, v) } else { tombs[k] = v } }
        }
        tombs = tombs.filter { now.timeIntervalSince($0.value) < tombstoneDays * 86400 }

        var byId = Dictionary(uniqueKeysWithValues: local.items.map { ($0.id, $0) })
        var newIds: [String] = []
        let localHashes = Set(local.items.map(\.hash))
        for r in remote.items {
            if policy == .backup, let t = tombs[r.id], t >= r.modifiedAt { continue }
            if var l = byId[r.id] {
                if policy == .share { continue }          // keep the receiver's tags, Favourites, everything
                let fav: (Bool, Date)
                if r.favouriteAt > l.favouriteAt { fav = (r.favourite, r.favouriteAt) }
                else if r.favouriteAt < l.favouriteAt { fav = (l.favourite, l.favouriteAt) }
                else { fav = (l.favourite || r.favourite, l.favouriteAt) }
                if r.modifiedAt > l.modifiedAt { l = r }
                l.favourite = fav.0; l.favouriteAt = fav.1
                byId[r.id] = l
            } else if !localHashes.contains(r.hash) {
                byId[r.id] = r; newIds.append(r.id)
            }
        }
        for (id, t) in tombs { if let l = byId[id], t >= l.modifiedAt { byId[id] = nil } }
        let order = local.items.map(\.id) + newIds
        out.items = order.compactMap { byId[$0] }
        out.tombstones = tombs

        var folders = Dictionary(uniqueKeysWithValues: local.folders.map { ($0.id, $0) })
        for f in remote.folders {
            if folders[f.id] != nil { if policy == .backup, let l = folders[f.id], (f.modifiedAt ?? f.createdAt) > (l.modifiedAt ?? l.createdAt) { folders[f.id] = f } }
            else { folders[f.id] = f }
        }
        out.folders = (local.folders.map(\.id) + remote.folders.map(\.id).filter { id in !local.folders.contains { $0.id == id } }).compactMap { folders[$0] }

        var seen = Set<String>()
        out.recent = (local.recent + remote.recent).filter { byId[$0] != nil && seen.insert($0).inserted }.prefix(recentMax).map { $0 }
        return (out, newIds)
    }
}
