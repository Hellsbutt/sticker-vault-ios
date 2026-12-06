import Foundation

/// Pure theme + glass maths (Foundation only, unit-tested on Linux). The default theme is the original olive brand with the
/// burgundy halo; a custom theme colour derives every brand shade from one base colour with the same ratios the olive uses.
public struct RGB: Equatable {
    public var r: Double, g: Double, b: Double       // 0...1
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) { self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255) }
    public var hex: UInt32 {
        func c(_ v: Double) -> UInt32 { UInt32((max(0, min(1, v)) * 255).rounded()) }
        return c(r) << 16 | c(g) << 8 | c(b)
    }
    public func mixed(with o: RGB, _ t: Double) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
    public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// HSB (all 0...1).
    public init(h: Double, s: Double, v: Double) {
        let h6 = (h - floor(h)) * 6, i = Int(h6) % 6, f = h6 - floor(h6)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i { case 0: self.init(v, t, p); case 1: self.init(q, v, p); case 2: self.init(p, v, t)
                   case 3: self.init(p, q, v); case 4: self.init(t, p, v); default: self.init(v, p, q) }
    }
    public var hsb: (h: Double, s: Double, v: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6; if h < 0 { h += 1 }
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }
}

public enum ThemeMath {
    public static let defaultBrandHex: UInt32 = 0x6B7A3E          // the olive that shipped in 3.0
    /// Name, hex. First is the default olive; the burgundy preset matches the halo.
    public static let presets: [(name: String, hex: UInt32)] = [
        ("Olive (default)", 0x6B7A3E), ("Burgundy", 0x6D1A2C), ("Ocean", 0x1F6FA8), ("Teal", 0x147D79), ("Violet", 0x6B4BB8),
        ("Rose", 0xC2477A), ("Orange", 0xD9702B), ("Gold", 0xB38A1D), ("Slate", 0x4A5568), ("Graphite", 0x2B2B2B)]
    public static let burgundyHex: UInt32 = 0x6D1A2C

    /// "#6D1A2C", "6d1a2c", "#abc" → 0x6D1A2C; nil when not valid.
    public static func parseHex(_ s: String) -> UInt32? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        return v
    }
    public static func hexString(_ v: UInt32) -> String { String(format: "#%06X", v) }

    public struct Brand: Equatable {
        public var light: UInt32, dark: UInt32            // brand
        public var deepLight: UInt32, deepDark: UInt32    // brandDeep (text on soft fill)
        public var softLight: UInt32, softDark: UInt32    // brandSoft (chips, icon backdrops)
        public var onBrandLight: UInt32, onBrandDark: UInt32
    }

    /// nil custom → the original olive values, untouched.
    public static func brand(custom: UInt32?) -> Brand {
        guard let c = custom, c != defaultBrandHex else {
            return Brand(light: 0x6B7A3E, dark: 0xA9B97A, deepLight: 0x4E5A2E, deepDark: 0xC9D59E, softLight: 0xE4E9D3, softDark: 0x2A3120,
                         onBrandLight: 0xFFFFFF, onBrandDark: 0x0E100B)
        }
        let base = RGB(hex: c), white = RGB(1, 1, 1), black = RGB(0, 0, 0)
        let dark = base.mixed(with: white, 0.42)
        return Brand(light: c, dark: dark.hex,
                     deepLight: base.mixed(with: black, 0.27).hex, deepDark: base.mixed(with: white, 0.68).hex,
                     softLight: base.mixed(with: white, 0.82).hex, softDark: base.mixed(with: black, 0.60).hex,
                     onBrandLight: base.luminance > 0.62 ? 0x1B1E15 : 0xFFFFFF, onBrandDark: dark.luminance > 0.5 ? 0x0E100B : 0xFFFFFF)
    }

    public struct Halo: Equatable { public var ring: (light: UInt32, dark: UInt32); public var highlight: (light: UInt32, dark: UInt32)
        public static func == (a: Halo, b: Halo) -> Bool { a.ring == b.ring && a.highlight == b.highlight } }

    /// Burgundy unless "Halo uses theme colour" is on and a custom colour is set.
    public static func halo(custom: UInt32?, follow: Bool) -> Halo {
        guard follow, let c = custom else { return Halo(ring: (0x6D1A2C, 0xB5475F), highlight: (0x8E2A3F, 0xD46A80)) }
        let base = RGB(hex: c), white = RGB(1, 1, 1)
        return Halo(ring: (c, base.mixed(with: white, 0.38).hex), highlight: (base.mixed(with: white, 0.18).hex, base.mixed(with: white, 0.55).hex))
    }
}

/// Liquid Glass intensity: 0 … 1, default 0.5 = the look shipped in 3.1 (regular glass, 0.22 tint on older iOS). Pure mapping
/// so the SwiftUI helpers, the keyboard and the tests share one rule.
public enum GlassLevel {
    public static let normal = 0.5
    public static let clearThreshold = 0.75

    public enum Style: Equatable { case regular, clear }

    /// iOS 26+: regular glass up to the threshold, clear glass beyond it.
    public static func style(_ v: Double) -> Style { v >= clearThreshold ? .clear : .regular }
    /// iOS 26+: extra frosted backing under the glass when below normal (0 = none, 1 = nearly solid frosted material).
    public static func frost(_ v: Double) -> Double { v >= normal ? 0 : min(1, (normal - v) / normal) }
    /// Multiplier for the tint opacity: 1 at normal, down to 0.35 at the clearest, up to 1.6 when frosted.
    public static func tintScale(_ v: Double) -> Double { v >= normal ? 1 - (v - normal) / normal * 0.65 : 1 + (normal - v) / normal * 0.6 }
    public enum Thick: Equatable { case thick, regular, ultraThin, clearer }
    /// iOS 17–25 fallback material.
    public static func material(_ v: Double) -> Thick { v < 0.2 ? .thick : v < normal ? .regular : v < 0.85 ? .ultraThin : .clearer }
    public static func clamp(_ v: Double) -> Double { max(0, min(1, v)) }
}
