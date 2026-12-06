import UIKit

/// Design tokens from /workspace/stickervault-design/DESIGN.md (shared with Android v3).
public enum SVColor {
    static func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: da) : UIColor(hex: light, alpha: la) }
    }
    // Theme colours follow Settings › Appearance (cached in SVTheme; call SVTheme.reload() after a change). With no custom colour
    // these are exactly the original olive / burgundy values.
    public static let brand = UIColor { t in let b = SVTheme.brand; return UIColor(hex: t.userInterfaceStyle == .dark ? b.dark : b.light) }
    public static let brandDeep = UIColor { t in let b = SVTheme.brand; return UIColor(hex: t.userInterfaceStyle == .dark ? b.deepDark : b.deepLight) }
    public static let brandSoft = UIColor { t in let b = SVTheme.brand; return UIColor(hex: t.userInterfaceStyle == .dark ? b.softDark : b.softLight) }
    /// The hold-to-copy halo / Favourite star accent is burgundy (iPhone 18 Pro Max Burgundy) unless "Halo uses theme colour" is on.
    /// Burgundy: light #6D1A2C ring, #8E2A3F highlight; dark #B5475F / #D46A80.
    public static let accent = UIColor { t in let h = SVTheme.halo; return UIColor(hex: t.userInterfaceStyle == .dark ? h.ring.dark : h.ring.light) }
    public static let accentHighlight = UIColor { t in let h = SVTheme.halo; return UIColor(hex: t.userInterfaceStyle == .dark ? h.highlight.dark : h.highlight.light) }
    public static let bg = dyn(0xF4F5EE, 0x0E100B)
    public static let surface = dyn(0xFFFFFF, 0x181B14)
    public static let surface2 = dyn(0xECEEE4, 0x22261C)
    public static let textPrimary = dyn(0x1B1E15, 0xF1F3EA)
    public static let textSecondary = dyn(0x5E6455, 0xA3A996)
    public static let separator = dyn(0x1B1E15, 0xF1F3EA, 0.08, 0.10)
    public static let danger = dyn(0xC0392B, 0xFF6B5B)
    public static let success = dyn(0x2E8B57, 0x5BD38E)
    /// Text on brand fill.
    public static let onBrand = UIColor { t in let b = SVTheme.brand; return UIColor(hex: t.userInterfaceStyle == .dark ? b.onBrandDark : b.onBrandLight) }
}

/// Cached theme derived from the app-group settings (re-read with reload()).
public enum SVTheme {
    nonisolated(unsafe) private static var cachedBrand = ThemeMath.brand(custom: SVSettings.themeHex)
    nonisolated(unsafe) private static var cachedHalo = ThemeMath.halo(custom: SVSettings.themeHex, follow: SVSettings.haloTheme)
    public static var brand: ThemeMath.Brand { cachedBrand }
    public static var halo: ThemeMath.Halo { cachedHalo }
    public static func reload() {
        cachedBrand = ThemeMath.brand(custom: SVSettings.themeHex)
        cachedHalo = ThemeMath.halo(custom: SVSettings.themeHex, follow: SVSettings.haloTheme)
    }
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
