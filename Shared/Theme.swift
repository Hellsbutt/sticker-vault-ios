import UIKit

/// Design tokens from /workspace/stickervault-design/DESIGN.md (shared with Android v3).
public enum SVColor {
    static func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: da) : UIColor(hex: light, alpha: la) }
    }
    public static let brand = dyn(0x6B7A3E, 0xA9B97A)
    public static let brandDeep = dyn(0x4E5A2E, 0xC9D59E)
    public static let brandSoft = dyn(0xE4E9D3, 0x2A3120)
    /// v3.1: the hold-to-copy halo / Favourite star accent is burgundy (iPhone 18 Pro Max Burgundy), replacing gold.
    /// Light: #6D1A2C ring, #8E2A3F highlight. Dark: lifted to #B5475F / #D46A80 so it reads on the near-black background.
    public static let accent = dyn(0x6D1A2C, 0xB5475F)
    public static let accentHighlight = dyn(0x8E2A3F, 0xD46A80)
    public static let bg = dyn(0xF4F5EE, 0x0E100B)
    public static let surface = dyn(0xFFFFFF, 0x181B14)
    public static let surface2 = dyn(0xECEEE4, 0x22261C)
    public static let textPrimary = dyn(0x1B1E15, 0xF1F3EA)
    public static let textSecondary = dyn(0x5E6455, 0xA3A996)
    public static let separator = dyn(0x1B1E15, 0xF1F3EA, 0.08, 0.10)
    public static let danger = dyn(0xC0392B, 0xFF6B5B)
    public static let success = dyn(0x2E8B57, 0x5BD38E)
    /// Text on brand fill.
    public static let onBrand = dyn(0xFFFFFF, 0x0E100B)
}

public enum SVMetrics {
    public static let cellRadius: CGFloat = 14
    public static let cardRadius: CGFloat = 20
    public static let keyRadius: CGFloat = 8
    public static let gap: CGFloat = 8
    public static let minCell: CGFloat = 92
    public static func margin(for width: CGFloat) -> CGFloat { width >= 430 ? 20 : 16 }
    /// Spring from the spec: response 0.35 s, damping 0.82.
    public static let springDuration: TimeInterval = 0.35
    public static let springDamping: CGFloat = 0.82
}

public extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

public enum SVAnim {
    /// Spring animation honouring Reduce Motion (falls back to a short cross-fade timing).
    public static func spring(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: animations, completion: completion)
        } else {
            UIView.animate(withDuration: SVMetrics.springDuration, delay: 0, usingSpringWithDamping: SVMetrics.springDamping,
                           initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: animations, completion: completion)
        }
    }
}
