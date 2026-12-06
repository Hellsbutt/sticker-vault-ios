import UIKit
import AVFoundation
import Photos
import ImageIO
import UniformTypeIdentifiers

/// Video / Live Photo → animated GIF sticker, inside the share extension's memory limit (see VideoPlan).
enum MediaConvert {
    enum Failure: Error { case undecodable(String), tooBig, empty }

    static var tmpDir: URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("share-media", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// First ≤ 6 s of a video as a looping GIF ≤ 8 MB (tries smaller sizes / lower frame rates until it fits).
    static func gif(fromVideo url: URL, isWebM: Bool = false) async -> Result<Data, Failure> {
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !tracks.isEmpty else {
            return .failure(.undecodable(isWebM ? "iOS can't decode WebM (Telegram video stickers). Save it as GIF or MP4 first." : "That video can't be decoded on this iPhone."))
        }
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? VideoPlan.maxSeconds
        for a in VideoPlan.attempts(duration: duration) {
            if let d = encode(asset, a), !d.isEmpty {
                if d.count <= VideoPlan.maxFileBytes { return .success(d) }
            } else { return .failure(.undecodable(isWebM ? "iOS can't decode WebM (Telegram video stickers). Save it as GIF or MP4 first." : "Couldn't read frames from that video.")) }
        }
        return .failure(.tooBig)
    }

    private static func encode(_ asset: AVAsset, _ a: VideoPlan.Attempt) -> Data? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: a.side, height: a.side)
        let tol = CMTime(seconds: 0.5 / Double(a.fps), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tol; gen.requestedTimeToleranceAfter = tol
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, a.frames, nil) else { return nil }
        CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let delay = VideoPlan.delay(fps: a.fps)
        var added = 0
        for t in VideoPlan.times(a) {
            autoreleasepool {
                // copyCGImage is synchronous and fine off the main thread; frames past the end simply fail.
                if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                    CGImageDestinationAddImage(dst, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
                    added += 1
                }
            }
        }
        guard added >= 1, CGImageDestinationFinalize(dst) else { return nil }
        return out as Data
    }

    /// Still and motion of a Live Photo, written to temporary files.
    static func liveParts(_ live: PHLivePhoto) async -> (still: Data?, video: URL?) {
        var still: Data?, video: URL?
        for r in PHAssetResource.assetResources(for: live) {
            let dest = tmpDir.appendingPathComponent(UUID().uuidString + "-" + r.originalFilename)
            let ok: Bool = await withCheckedContinuation { c in
                PHAssetResourceManager.default().writeData(for: r, toFile: dest, options: nil) { c.resume(returning: $0 == nil) }
            }
            guard ok else { continue }
            if r.type == .pairedVideo || r.type == .fullSizePairedVideo { if video == nil { video = dest } }
            else if r.type == .photo || r.type == .fullSizePhoto { if still == nil { still = try? Data(contentsOf: dest) }; try? FileManager.default.removeItem(at: dest) }
        }
        return (still, video)
    }

    static func thumbnail(video url: URL) -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true; gen.maximumSize = CGSize(width: 240, height: 240)
        return (try? gen.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
    }

    /// Downloads the image behind a web link (http/https only, ≤ 25 MB, must sniff as an image).
    static func download(_ url: URL) async -> Result<(Data, String), Failure> {
        guard ShareIntake.isDownloadable(url) else { return .failure(.undecodable("Only http/https image links can be imported.")) }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.setValue("image/*,*/*;q=0.5", forHTTPHeaderField: "Accept")
        do {
            let (file, resp) = try await URLSession.shared.download(for: req)
            defer { try? FileManager.default.removeItem(at: file) }
            let http = resp as? HTTPURLResponse
            let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
            if size > ShareIntake.maxDownloadBytes { return .failure(.tooBig) }
            let d = try Data(contentsOf: file)
            switch ShareIntake.judge(status: http?.statusCode ?? 200, mime: resp.mimeType, bytes: d) {
            case .ok: return .success((d, url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? (url.host ?? "image") : url.lastPathComponent))
            case .notImage(let why): return .failure(.undecodable(why))
            case .tooBig: return .failure(.tooBig)
            case .httpError(let c): return .failure(.undecodable("The link answered with error \(c)."))
            }
        } catch { return .failure(.undecodable("Couldn't download that link: \(error.localizedDescription)")) }
    }
}
