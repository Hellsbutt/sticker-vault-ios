import Foundation

public struct Folder: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var createdAt: Date
    public var modifiedAt: Date?
}

public struct Sticker: Codable, Identifiable, Hashable {
    public var id: String
    public var folderId: String?          // nil = Default
    public var file: String               // original, relative to files/
    public var companion: String?         // GIF copy of animated WebP/APNG/HEICS, PNG copy of still WebP/HEIC
    public var kind: String               // gif | webp | png | jpeg | heic
    public var animated: Bool
    public var hash: String
    public var width: Int
    public var height: Int
    public var addedAt: Date
    public var modifiedAt: Date
    public var favourite: Bool
    public var favouriteAt: Date          // own clock for the favourite flag (sync rule from Android)
    public var offlineTags: [String]
    public var onlineTags: [String]
    public var manualTags: [String]
    public var removedTags: [String]
    public var offlineTagged: Bool
    public var onlineTaggedAt: Date?
    public var sourceName: String?

    /// The file that gets pasted / shared / exported: always Snapchat-friendly (GIF for animated, PNG/JPEG for still).
    public var shareFile: String { companion ?? file }
    public var isWebPWithGIF: Bool { kind == "webp" && companion?.hasSuffix(".gif") == true }
}

public struct PendingTagChange: Codable, Identifiable, Hashable {
    public var id: String { stickerId }
    public var stickerId: String
    public var before: [String]
    public var after: [String]
    public var createdAt: Date
}

public struct VaultIndex: Codable {
    public var version: Int = 1
    public var folders: [Folder] = []
    public var items: [Sticker] = []
    public var recent: [String] = []
    public var tombstones: [String: Date] = [:]
    public var pendingReview: [PendingTagChange] = []
    public init() {}
}

public enum ImportResult {
    case added(Sticker), duplicate(Sticker), failed(String)
}

public enum VaultScope: Hashable {
    case all, folder(String?), favourites, recent
}
