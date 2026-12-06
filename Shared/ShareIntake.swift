import Foundation

/// Magic-number sniffing for the image formats the vault stores (pure; ImageKit.sniff uses it).
public enum ImageSniff {
    public static func kind(_ d: Data) -> (kind: String, ext: String)? {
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
    /// EBML header (WebM / Matroska).
    public static func isWebM(_ d: Data) -> Bool { [UInt8](d.prefix(4)) == [0x1A, 0x45, 0xDF, 0xA3] }
}

/// What a shared attachment is and how the Share extension should load it (pure, unit-tested).
public enum ShareIntake {
    public enum Kind: String, Equatable { case livePhoto, gif, webp, webm, movie, image, zip, webLink, fileURL, data }

    public static let liveType = "com.apple.live-photo"
    public static let webmType = "org.webmproject.webm"
    public static let movieTypes = ["public.mpeg-4", "com.apple.quicktime-movie", "public.movie", "public.video", "public.avi", "com.apple.m4v-video"]

    /// Pick one kind for an attachment from its registered type identifiers. Originals beat re-encodings (GIF/WebP keep
    /// their animation); a Live Photo wins over its own still; a web link only counts when it isn't a local file.
    /// `conforms(type, parent)` answers UTType conformance (UTType on device; a simple table in tests).
    public static func classify(_ types: [String], conforms: (String, String) -> Bool) -> Kind? {
        func has(_ t: String) -> Bool { types.contains { $0 == t || conforms($0, t) } }
        if types.contains(where: { $0.hasPrefix(liveType) }) { return .livePhoto }      // com.apple.live-photo(-bundle)
        if has("com.compuserve.gif") { return .gif }
        if has("org.webmproject.webp") { return .webp }
        if has(webmType) { return .webm }
        if movieTypes.contains(where: has) { return .movie }
        if has("public.image") { return .image }
        if has("public.zip-archive") { return .zip }
        if has("public.file-url") { return .fileURL }
        if has("public.url") { return .webLink }
        if has("public.data") { return .data }
        return nil
    }

    // MARK: web links

    public static let maxDownloadBytes = 25 << 20
    public static func isDownloadable(_ url: URL) -> Bool {
        guard let s = url.scheme?.lowercased(), s == "https" || s == "http", let h = url.host, !h.isEmpty else { return false }
        return true
    }

    public enum Download: Equatable { case ok(kind: String), notImage(String), tooBig, httpError(Int) }
    /// Accept only real images: HTTP 2xx, within the size cap, and bytes that sniff as an image (the MIME type alone
    /// isn't trusted, and a web page is rejected even if it is served as image/*).
    public static func judge(status: Int, mime: String?, bytes: Data) -> Download {
        guard (200..<300).contains(status) else { return .httpError(status) }
        guard bytes.count <= maxDownloadBytes else { return .tooBig }
        if let k = ImageSniff.kind(bytes) { return .ok(kind: k.kind) }
        let m = (mime ?? "").lowercased()
        if m.hasPrefix("text/html") || m.hasPrefix("application/xhtml") { return .notImage("That link is a web page, not an image. Long-press the picture and share it instead.") }
        if m.hasPrefix("video/") { return .notImage("That link is a video; save it first, then share the video.") }
        return .notImage("That link isn't an image (\(m.isEmpty ? "unknown type" : m)).")
    }
}

/// How a shared video / Live Photo motion becomes an animated sticker: first ≤ 6 s, sticker-sized GIF, within the share
/// extension's memory (~120 MB; ImageIO keeps every frame until the GIF is finalised) and the keyboard's 12 MB file cap.
public enum VideoPlan {
    public static let maxSeconds = 6.0
    public static let frameBudgetBytes = 40 << 20
    public static let maxFileBytes = 8 << 20          // under AnimPlan.maxFileBytes (12 MB) so the keyboard animates it
    static let sides = [512, 448, 384, 320, 256, 192]

    public struct Attempt: Equatable { public var side: Int; public var fps: Int; public var frames: Int
        public var frameBytes: Int { frames * side * side * 4 }
    }

    /// Ordered attempts, best quality first; each fits the frame budget. Encoding tries the next if the GIF is too big.
    public static func attempts(duration: Double) -> [Attempt] {
        let d = max(0.1, min(duration.isFinite ? duration : maxSeconds, maxSeconds))
        var out: [Attempt] = []
        for fps in [15, 12, 10, 8] {
            let frames = max(2, Int((d * Double(fps)).rounded(.up)))
            if let side = sides.first(where: { frames * $0 * $0 * 4 <= frameBudgetBytes }) {
                let a = Attempt(side: side, fps: fps, frames: frames)
                if !out.contains(a) { out.append(a) }
            }
        }
        // Smaller fallbacks so a busy clip still fits the file cap.
        let last = out.last ?? Attempt(side: 256, fps: 8, frames: max(2, Int(d * 8)))
        for side in sides where side < last.side { out.append(Attempt(side: side, fps: last.fps, frames: last.frames)) }
        return out
    }

    /// Frame sample times (seconds) for an attempt, starting at 0.
    public static func times(_ a: Attempt) -> [Double] { (0..<a.frames).map { Double($0) / Double(a.fps) } }
    /// GIF delay per frame (centisecond resolution, as GIF stores it).
    public static func delay(fps: Int) -> Double { (100.0 / Double(fps)).rounded() / 100 }
}
