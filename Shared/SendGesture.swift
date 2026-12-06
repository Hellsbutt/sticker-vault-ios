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
    public static let holdArm: TimeInterval = 1.0      // default haptic + halo appears
    public static let holdSend: TimeInterval = 1.5     // default copy if still held
    public static let doubleTapGap: TimeInterval = 0.4
    public static let holdRange: ClosedRange<TimeInterval> = 0.3...3.0
    public static let doubleTapRange: ClosedRange<TimeInterval> = 0.2...1.0
    public static let holdStep: TimeInterval = 0.05
    public static let doubleTapStep: TimeInterval = 0.05
    public static let holdPresets: [TimeInterval] = [0.5, 1.0, 1.5, 2.0, 3.0]
    public static let doubleTapPresets: [TimeInterval] = [0.2, 0.4, 0.6, 1.0]

    public static func clampHold(_ t: TimeInterval) -> TimeInterval {
        let c = min(max(t, holdRange.lowerBound), holdRange.upperBound)
        return (c * 20).rounded() / 20        // 0.05 s steps
    }
    public static func clampGap(_ t: TimeInterval) -> TimeInterval {
        let c = min(max(t, doubleTapRange.lowerBound), doubleTapRange.upperBound)
        return (c * 20).rounded() / 20
    }
    /// Haptic/halo arm point: same 2/3 ratio as the 1.0 s / 1.5 s defaults, always slightly before send.
    public static func holdArm(for send: TimeInterval) -> TimeInterval {
        let s = clampHold(send)
        return min(s * (holdArm / holdSend), max(0, s - 0.05))
    }

    /// Halo progress 0...1 at `elapsed` seconds since finger down; nil = no halo yet.
    public static func holdProgress(_ elapsed: TimeInterval, arm: TimeInterval = holdArm, send: TimeInterval = holdSend) -> Double? {
        if elapsed < arm { return nil }
        if elapsed >= send { return 1 }
        let span = send - arm
        return span > 0 ? (elapsed - arm) / span : 1
    }

    public struct DoubleTap {
        private var lastItem: String?
        private var lastTime: TimeInterval = -.greatestFiniteMagnitude
        public init() {}
        /// Returns true when this tap completes a double-tap on the same item.
        public mutating func tap(_ item: String?, at now: TimeInterval, gap: TimeInterval = SendGesture.doubleTapGap) -> Bool {
            let send = item != nil && item == lastItem && now - lastTime <= gap && now >= lastTime
            if send { reset() } else { lastItem = item; lastTime = now }
            return send
        }
        public mutating func reset() { lastItem = nil; lastTime = -.greatestFiniteMagnitude }
    }
}
