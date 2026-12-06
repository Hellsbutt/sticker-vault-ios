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
         "autoCap": autoCapitalize, "animGIF": animatedAsGIF, "animatePreviews": animatePreviews, "onlineTags": onlineTags, "wifiOnly": wifiOnly, "learnWords": learnWords]
    }
    public static func importDict(_ x: [String: Any]) {
        for (k, v) in x where ["sendMode", "haptics", "keySound", "autocorrect", "autoCap", "animGIF", "animatePreviews", "onlineTags", "wifiOnly", "learnWords"].contains(k) { d.set(v, forKey: k) }
    }
}
