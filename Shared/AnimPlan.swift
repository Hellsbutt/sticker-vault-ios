import Foundation

/// Pure rules for animating sticker previews inside the keyboard extension (tight memory limit, ~48-60 MB).
/// Foundation-only so the Linux test host checks the same numbers the extension uses.
public enum AnimPlan {
    /// Cells animating at once. Further visible cells keep their still thumbnail until a slot frees up.
    public static let maxPlayers = 8
    /// Decoded frames kept ahead of the one on screen, per player.
    public static let ringFrames = 3
    /// Total estimated bytes all players may hold together.
    public static let budgetBytes = 22 << 20
    /// Sources bigger than this (width × height) stay still: ImageIO needs a full-size canvas per decoder.
    public static let maxSourcePixels = 1_600_000
    public static let maxFileBytes = 12 << 20

    public struct Decision: Equatable { public var animate: Bool; public var bytes: Int }

    /// - cellPixels: decode size (longest side) in pixels.
    public static func decide(width: Int, height: Int, frameCount: Int, fileBytes: Int, cellPixels: Int) -> Decision {
        guard frameCount > 1, width > 0, height > 0, fileBytes <= maxFileBytes, width * height <= maxSourcePixels else { return Decision(animate: false, bytes: 0) }
        let cell = max(16, min(cellPixels, 512))
        // ring of downsampled frames + the frame on screen + ImageIO's working canvas (≈2 full-size frames)
        let bytes = (ringFrames + 1) * cell * cell * 4 + 2 * width * height * 4
        return Decision(animate: true, bytes: bytes)
    }

    public static func canStart(activePlayers: Int, usedBytes: Int, adding: Int) -> Bool {
        activePlayers < maxPlayers && usedBytes + adding <= budgetBytes
    }

    /// Index of the frame that should be showing `t` seconds after the animation started (looping).
    public static func frame(at t: Double, delays: [Double]) -> Int {
        let total = delays.reduce(0, +)
        guard total > 0, !delays.isEmpty else { return 0 }
        var r = t.truncatingRemainder(dividingBy: total)
        for (i, d) in delays.enumerated() { if r < d { return i }; r -= d }
        return delays.count - 1
    }
}
