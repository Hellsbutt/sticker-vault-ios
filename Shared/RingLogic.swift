import Foundation

/// Clipboard lifetime for copied stickers (Settings › Clipboard timer). Shared through the app group.
public enum ClipTimer: Int, CaseIterable, Codable {
    case s15 = 15, s30 = 30, m1 = 60, m2 = 120, m5 = 300
    public static let `default` = ClipTimer.s30
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var title: String { rawValue < 60 ? "\(rawValue) s" : "\(rawValue / 60) min" }
}

/// Pure rules for the keyboard selection ring and the zoomed-sticker countdown (unit-tested on Linux).
public enum SelectionRing {
    /// Hold mode: the ring draws from the moment the finger lands and completes at SendGesture.holdSend.
    public static func holdProgress(_ elapsed: TimeInterval, duration: TimeInterval = SendGesture.holdSend) -> Double {
        guard duration > 0 else { return 1 }
        return max(0, min(1, elapsed / duration))
    }

    /// Double-tap mode: first tap draws half the ring, the second completes it.
    public static let firstTapProgress = 0.5
    /// How long the half ring waits for the second tap before unwinding.
    public static var doubleTapWindow: TimeInterval { SendGesture.doubleTapGap }

    /// Seconds left on the clipboard countdown.
    public static func remaining(now: TimeInterval, expiry: TimeInterval) -> TimeInterval { max(0, expiry - now) }
    /// Ring fill while draining (1 = full right after the copy, 0 = expired).
    public static func drainFraction(now: TimeInterval, start: TimeInterval, expiry: TimeInterval) -> Double {
        let total = expiry - start
        guard total > 0 else { return 0 }
        return max(0, min(1, (expiry - now) / total))
    }
    /// The corner counter: whole seconds, rounded up (shows "30" right after copying, "1" in the last second).
    public static func counterText(remaining: TimeInterval) -> String { String(Int(remaining.rounded(.up))) }

    public enum ZoomEnd: Equatable { case keep, expired(clearClipboard: Bool), replaced, tapped }
    /// What the zoom does on a tick. Clipboard is only cleared when it still holds our item.
    public static func check(now: TimeInterval, expiry: TimeInterval, changeCount: Int, ours: Int, tapped: Bool = false) -> ZoomEnd {
        if tapped { return .tapped }
        if changeCount != ours { return .replaced }
        if now >= expiry { return .expired(clearClipboard: true) }
        return .keep
    }

    /// Point on a rounded square at fraction `p` of its perimeter, starting where UIBezierPath(roundedRect:) starts
    /// (top edge, just right of the top-left corner) and running clockwise — so sparks sit on the stroke's head.
    public static func point(at p: Double, width w: Double, height h: Double, radius r0: Double) -> (x: Double, y: Double) {
        let r = max(0, min(r0, min(w, h) / 2))
        let top = w - 2 * r, side = h - 2 * r, arc = Double.pi * r / 2
        let total = 2 * top + 2 * side + 4 * arc
        guard total > 0 else { return (0, 0) }
        var d = (p - floor(p)) * total
        if p >= 1 { d = total }
        func arcPt(_ cx: Double, _ cy: Double, _ start: Double, _ t: Double) -> (Double, Double) {
            let a = start + t * Double.pi / 2
            return (cx + r * cos(a), cy + r * sin(a))
        }
        if d <= top { return (r + d, 0) }; d -= top
        if d <= arc { return arcPt(w - r, r, -Double.pi / 2, d / max(arc, 1e-9)) }; d -= arc
        if d <= side { return (w, r + d) }; d -= side
        if d <= arc { return arcPt(w - r, h - r, 0, d / max(arc, 1e-9)) }; d -= arc
        if d <= top { return (w - r - d, h) }; d -= top
        if d <= arc { return arcPt(r, h - r, Double.pi / 2, d / max(arc, 1e-9)) }; d -= arc
        if d <= side { return (0, h - r - d) }; d -= side
        return arcPt(r, r, Double.pi, min(1, d / max(arc, 1e-9)))
    }
}
