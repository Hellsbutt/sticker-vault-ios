import UIKit
import ImageIO
import MobileCoreServices
import UniformTypeIdentifiers

public enum ImageKit {
    /// Detects the format from magic bytes. Returns (kind, file extension) or nil if not an image we keep.
    public static func sniff(_ d: Data) -> (kind: String, ext: String)? {
        let b = [UInt8](d.prefix(32))
        if b.count >= 6, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return ("gif", "gif") }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return ("webp", "webp") }
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return ("png", "png") }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return ("jpeg", "jpg") }
        if b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1", "avif", "avis"].contains(brand) { return ("heic", "heic") }
        }
        return nil
    }

    public static func source(_ d: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
    public static func source(_ u: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    public static func pixelSize(_ src: CGImageSource) -> (Int, Int) {
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        return ((p?[kCGImagePropertyPixelWidth] as? Int) ?? 0, (p?[kCGImagePropertyPixelHeight] as? Int) ?? 0)
    }

    /// Per-frame delay in seconds (GIF / WebP / APNG / HEICS), clamped like browsers do.
    public static func delay(_ src: CGImageSource, _ i: Int) -> Double {
        guard let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] else { return 0.1 }
        let dicts: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dk, uk, k) in dicts {
            if let d = p[dk] as? [CFString: Any] {
                let v = (d[uk] as? Double) ?? (d[k] as? Double) ?? 0.1
                return v < 0.02 ? 0.1 : v
            }
        }
        return 0.1
    }

    static func downsampled(_ src: CGImageSource, _ i: Int, maxPixel: Int) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary)
    }

    /// Animated-anything → looping GIF (frames capped at 512 px, the size chat apps use).
    public static func makeGIF(from src: CGImageSource, maxPixel: Int = 512) -> Data? {
        let n = CGImageSourceGetCount(src)
        guard n > 0 else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, n, nil) else { return nil }
        CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let (w, h) = pixelSize(src)
        let cap = min(maxPixel, max(w, h) > 0 ? max(w, h) : maxPixel)
        for i in 0..<n {
            guard let img = downsampled(src, i, maxPixel: cap) else { continue }
            CGImageDestinationAddImage(dst, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay(src, i)]] as CFDictionary)
        }
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    public static func pngData(from src: CGImageSource, index: Int = 0, maxPixel: Int = 1024) -> Data? {
        guard let img = downsampled(src, index, maxPixel: maxPixel) else { return nil }
        return UIImage(cgImage: img).pngData()
    }

    public static func thumbnail(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let src = source(url), let img = downsampled(src, 0, maxPixel: maxPixel) else { return nil }
        return UIImage(cgImage: img, scale: UIScreen.main.scale, orientation: .up)
    }

    public static func frameImage(_ url: URL, index: Int, maxPixel: Int) -> CGImage? {
        guard let src = source(url) else { return nil }
        return downsampled(src, min(index, max(0, CGImageSourceGetCount(src) - 1)), maxPixel: maxPixel)
    }

    /// Decoded, downsampled animation for on-screen playback (≤ 30 fps, ≤ 60 frames kept in memory).
    public static func animatedImage(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let src = source(url) else { return nil }
        if CGImageSourceGetCount(src) <= 1 { return thumbnail(url, maxPixel: maxPixel) }
        return animatedImage(src, maxPixel: maxPixel, maxFrames: 60)
    }

    /// Same, from any image source, keeping at most `maxFrames` frames (the share extension uses a small cap).
    public static func animatedImage(_ src: CGImageSource, maxPixel: Int, maxFrames: Int) -> UIImage? {
        let n = CGImageSourceGetCount(src)
        let step = max(1, Int((Double(n) / Double(maxFrames)).rounded(.up)))
        var frames: [UIImage] = [], total = 0.0
        var i = 0
        while i < n {
            var d = 0.0
            for j in i..<min(n, i + step) { d += delay(src, j) }
            if let cg = downsampled(src, i, maxPixel: maxPixel) {
                // Repeat frames so every frame lasts a multiple of 1/30 s (UIImage animations use equal frame times).
                let reps = max(1, Int((d * 30).rounded()))
                let ui = UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up)
                for _ in 0..<min(reps, 30) { frames.append(ui) }
                total += Double(min(reps, 30)) / 30
            }
            i += step
        }
        return frames.isEmpty ? nil : UIImage.animatedImage(with: frames, duration: total)
    }
}

/// Puts a sticker on the clipboard the way chat apps (Snapchat, WhatsApp, iMessage) accept it.
public enum StickerClipboard {
    public static func copy(_ url: URL, animated: Bool) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        var item: [String: Any]
        if animated && SVSettings.animatedAsGIF {
            item = [UTType.gif.identifier: data]
        } else if animated, let src = ImageKit.source(data), let png = ImageKit.pngData(from: src) {
            item = [UTType.png.identifier: png]
        } else {
            let kind = ImageKit.sniff(data)?.kind
            item = [kind == "jpeg" ? UTType.jpeg.identifier : UTType.png.identifier: data]
        }
        UIPasteboard.general.setItems([item], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
        return true
    }
}
