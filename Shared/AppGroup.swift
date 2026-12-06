import Foundation

/// Finds the App Group shared by the app and its extensions.
/// SideStore / iloader / AltStore re-sign with a team-suffixed bundle id (com.bright.stickervault.TEAMID) and
/// a matching group (group.com.bright.stickervault.TEAMID), and write the real group(s) into Info.plist "ALTAppGroups".
public enum AppGroup {
    public static let baseGroup = "group.com.bright.stickervault"

    public static var isExtension: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

    /// Bundle id of the containing app (extensions drop their last component).
    public static var mainBundleID: String {
        let id = Bundle.main.bundleIdentifier ?? "com.bright.stickervault"
        guard isExtension, let dot = id.lastIndex(of: ".") else { return id }
        return String(id[..<dot])
    }

    public static var candidates: [String] {
        var c = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
        c += ["group." + mainBundleID, baseGroup]
        var seen = Set<String>()
        return c.filter { seen.insert($0).inserted }
    }

    public static let identifier: String? = candidates.first {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
    }

    /// True when the keyboard / share extension can see the same vault as the app.
    public static var isShared: Bool { identifier != nil }

    public static let containerURL: URL = {
        if let id = identifier, let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return u }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }()

    public static let defaults: UserDefaults = identifier.flatMap { UserDefaults(suiteName: $0) } ?? .standard
}

/// Settings shared by app + keyboard (UserDefaults in the App Group).
public enum SVSettings {
    static var d: UserDefaults { AppGroup.defaults }
    public static var sendMode: SendMode {
        get { SendMode(rawValue: d.string(forKey: "sendMode") ?? "") ?? .hold }
        set { d.set(newValue.rawValue, forKey: "sendMode") }
    }
    public static var haptics: Bool { get { d.object(forKey: "haptics") as? Bool ?? true } set { d.set(newValue, forKey: "haptics") } }
    public static var keySound: Bool { get { d.bool(forKey: "keySound") } set { d.set(newValue, forKey: "keySound") } }
    public static var autocorrect: Bool { get { d.bool(forKey: "autocorrect") } set { d.set(newValue, forKey: "autocorrect") } }
    public static var autoCapitalize: Bool { get { d.object(forKey: "autoCap") as? Bool ?? true } set { d.set(newValue, forKey: "autoCap") } }
    public static var animatedAsGIF: Bool { get { d.object(forKey: "animGIF") as? Bool ?? true } set { d.set(newValue, forKey: "animGIF") } }
    /// Autoplay animated stickers in the keyboard panel and the app grid (default on).
    public static var animatePreviews: Bool { get { d.object(forKey: "animatePreviews") as? Bool ?? true } set { d.set(newValue, forKey: "animatePreviews") } }
    /// Tag new imports automatically (default on).
    public static var autoTagNew: Bool { get { d.object(forKey: "autoTagNew") as? Bool ?? true } set { d.set(newValue, forKey: "autoTagNew") } }
    /// Ask Apple Intelligence (on-device) for emotion/meme tags when it is available (default on).
    public static var emotionTags: Bool { get { d.object(forKey: "emotionTags") as? Bool ?? true } set { d.set(newValue, forKey: "emotionTags") } }
    /// Custom theme colour (#RRGGBB); nil = the original olive.
    public static var themeHex: UInt32? {
        get { (d.object(forKey: "themeHex") as? Int).flatMap { UInt32(exactly: $0) } }
        set { if let v = newValue { d.set(Int(v), forKey: "themeHex") } else { d.removeObject(forKey: "themeHex") } }
    }
    /// Halo / favourite star follow the theme colour instead of burgundy (default off).
    public static var haloTheme: Bool { get { d.bool(forKey: "haloTheme") } set { d.set(newValue, forKey: "haloTheme") } }
    /// Liquid Glass intensity 0…1 (0.5 = the original look).
    public static var glass: Double { get { GlassLevel.clamp(d.object(forKey: "glassLevel") as? Double ?? GlassLevel.normal) } set { d.set(GlassLevel.clamp(newValue), forKey: "glassLevel") } }
    /// Bumped on every appearance change so the keyboard and share extension know to refresh.
    public static var themeStamp: Double { get { d.double(forKey: "themeStamp") } set { d.set(newValue, forKey: "themeStamp") } }
    /// Clipboard lifetime in seconds (0 = no zoom countdown, no auto-clear, no pasteboard expiry). Missing key = 30 s.
    public static var clipSeconds: Int {
        get { d.object(forKey: "clipTimer") == nil ? ClipTimer.defaultSeconds : ClipTimer.clamp(d.integer(forKey: "clipTimer")) }
        set { d.set(ClipTimer.clamp(newValue), forKey: "clipTimer") }
    }
    public static var clipTimer: ClipTimer {
        get { ClipTimer.preset(for: clipSeconds) ?? .default }
        set { clipSeconds = newValue.rawValue }
    }
    /// Hold-to-send duration (default 1.5 s). The haptic/halo arm point scales with it.
    public static var holdSend: TimeInterval {
        get { SendGesture.clampHold(d.object(forKey: "holdSend") as? Double ?? SendGesture.holdSend) }
        set { d.set(SendGesture.clampHold(newValue), forKey: "holdSend") }
    }
    public static var holdArm: TimeInterval { SendGesture.holdArm(for: holdSend) }
    /// Window for the second tap in double-tap mode (default 0.4 s).
    public static var doubleTapGap: TimeInterval {
        get { SendGesture.clampGap(d.object(forKey: "doubleTapGap") as? Double ?? SendGesture.doubleTapGap) }
        set { d.set(SendGesture.clampGap(newValue), forKey: "doubleTapGap") }
    }
    /// Apple Intelligence emotion-tag cap, in minutes (default 8).
    public static var emotionBudgetMin: Int {
        get { d.object(forKey: "emotionBudgetMin") == nil ? EmotionBudget.default : EmotionBudget.clamp(d.integer(forKey: "emotionBudgetMin")) }
        set { d.set(EmotionBudget.clamp(newValue), forKey: "emotionBudgetMin") }
    }
    public static var emotionBudget: TimeInterval { EmotionBudget.seconds(emotionBudgetMin) }
    /// Detailed explicit/style tags from the on-device JoyTag / WD models (default on).
    public static var detailedTags: Bool { get { d.object(forKey: "detailedTags") as? Bool ?? true } set { d.set(newValue, forKey: "detailedTags") } }
    public static var onlineTags: Bool { get { d.bool(forKey: "onlineTags") } set { d.set(newValue, forKey: "onlineTags") } }
    public static var wifiOnly: Bool { get { d.object(forKey: "wifiOnly") as? Bool ?? true } set { d.set(newValue, forKey: "wifiOnly") } }
    public static var onlineBackoffUntil: Date? { get { d.object(forKey: "onlineBackoff") as? Date } set { d.set(newValue, forKey: "onlineBackoff") } }
    public static var onlineStatus: String { get { d.string(forKey: "onlineStatus") ?? "" } set { d.set(newValue, forKey: "onlineStatus") } }
    public static var lastBackup: Date? { get { d.object(forKey: "lastBackup") as? Date } set { d.set(newValue, forKey: "lastBackup") } }
    public static var learnWords: Bool { get { d.object(forKey: "learnWords") as? Bool ?? true } set { d.set(newValue, forKey: "learnWords") } }
    public static var keyboardTabHint: Bool { get { d.bool(forKey: "kbHintShown") } set { d.set(newValue, forKey: "kbHintShown") } }

    /// Settings exported in backups (never the Cloud Vision key, which lives in the Keychain).
    public static func exportDict() -> [String: Any] {
        ["sendMode": sendMode.rawValue, "haptics": haptics, "keySound": keySound, "autocorrect": autocorrect,
         "autoCap": autoCapitalize, "animGIF": animatedAsGIF, "animatePreviews": animatePreviews, "autoTagNew": autoTagNew, "emotionTags": emotionTags, "haloTheme": haloTheme, "glassLevel": glass, "clipTimer": clipSeconds, "holdSend": holdSend, "doubleTapGap": doubleTapGap, "emotionBudgetMin": emotionBudgetMin, "detailedTags": detailedTags, "themeHex": themeHex.map { ThemeMath.hexString($0) } ?? "", "onlineTags": onlineTags, "wifiOnly": wifiOnly, "learnWords": learnWords]
    }
    public static func importDict(_ x: [String: Any]) {
        for (k, v) in x where ["sendMode", "haptics", "keySound", "autocorrect", "autoCap", "animGIF", "animatePreviews", "autoTagNew", "emotionTags", "haloTheme", "glassLevel", "clipTimer", "holdSend", "doubleTapGap", "emotionBudgetMin", "detailedTags", "onlineTags", "wifiOnly", "learnWords"].contains(k) { d.set(v, forKey: k) }
        if let h = x["themeHex"] as? String { themeHex = ThemeMath.parseHex(h) }
    }
}
