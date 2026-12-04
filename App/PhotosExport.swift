import Photos

/// "Export to Photos": puts stickers (Snapchat-friendly GIF/PNG) in a "Sticker Vault" album,
/// so they can be added to Snapchat's own sticker drawer (Chat → Stickers → ✂︎ → New Sticker).
enum PhotosExport {
    static func export(_ stickers: [Sticker]) async -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        let canAlbum = status == .authorized || status == .limited
        if !canAlbum {
            let add = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard add == .authorized else { return "Photos access is off. Turn it on in Settings › Sticker Vault › Photos." }
        }
        let store = VaultStore.shared
        do {
            var album: PHAssetCollection?
            if status == .authorized {
                let opts = PHFetchOptions(); opts.predicate = NSPredicate(format: "title == %@", "Sticker Vault")
                album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opts).firstObject
                if album == nil {
                    var ph: String?
                    try await PHPhotoLibrary.shared().performChanges {
                        ph = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "Sticker Vault").placeholderForCreatedAssetCollection.localIdentifier
                    }
                    if let ph = ph { album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [ph], options: nil).firstObject }
                }
            }
            try await PHPhotoLibrary.shared().performChanges {
                var placeholders: [PHObjectPlaceholder] = []
                for s in stickers {
                    let r = PHAssetCreationRequest.forAsset()
                    let o = PHAssetResourceCreationOptions(); o.originalFilename = "sticker-\(s.id.prefix(8)).\((s.shareFile as NSString).pathExtension)"
                    r.addResource(with: .photo, fileURL: store.shareURL(s), options: o)
                    if let p = r.placeholderForCreatedAsset { placeholders.append(p) }
                }
                if let a = album, let req = PHAssetCollectionChangeRequest(for: a) { req.addAssets(placeholders as NSArray) }
            }
            return "Saved \(stickers.count) to Photos\(album != nil ? " › Sticker Vault album" : "")"
        } catch {
            return "Couldn't save to Photos: \(error.localizedDescription)"
        }
    }
}
