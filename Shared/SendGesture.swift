import Foundation

/// Pure timing rules for sending (copying) a sticker; ported 1:1 from Android SendGesture.java.
public enum SendMode: String, CaseIterable, Codable {
    case hold, doubleTap, tap
    public var title: String {
        switch self {
        case .hold: return "Hold to send"
        case .doubleTap: return "Double-tap to send"
        case .tap: return "Tap to send"
        }
    }
}

public enum SendGesture {
    public static let holdArm: TimeInterval = 1.0      // haptic + halo appears
    public static let holdSend: TimeInterval = 1.5     // copy if still held
    public static let doubleTapGap: TimeInterval = 0.4

    /// Halo progress 0...1 at `elapsed` seconds since finger down; nil = no halo yet.
    public static func holdProgress(_ elapsed: TimeInterval) -> Double? {
        if elapsed < holdArm { return nil }
        if elapsed >= holdSend { return 1 }
        return (elapsed - holdArm) / (holdSend - holdArm)
    }

    public struct DoubleTap {
        private var lastItem: String?
        private var lastTime: TimeInterval = -.greatestFiniteMagnitude
        public init() {}
        /// Returns true when this tap completes a double-tap on the same item.
        public mutating func tap(_ item: String?, at now: TimeInterval) -> Bool {
            let send = item != nil && item == lastItem && now - lastTime <= SendGesture.doubleTapGap && now >= lastTime
            if send { reset() } else { lastItem = item; lastTime = now }
            return send
        }
        public mutating func reset() { lastItem = nil; lastTime = -.greatestFiniteMagnitude }
    }
}
