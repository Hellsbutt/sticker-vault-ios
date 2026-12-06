import Foundation

/// Pure rules that turn on-device Vision / Apple Intelligence output into sticker tags (unit-tested on Linux).
/// Tags land in `Sticker.offlineTags` (Android's "auto" tags): manual tags, removed tags and the folder name are never touched.
public enum TagMap {
    public static let minConfidence: Float = 0.6
    public static let relaxedConfidence: Float = 0.35
    public static let maxTags = 18

    /// Vision's taxonomy contains broad parent nodes that make poor search tags.
    static let generic: Set<String> = ["others", "other", "object", "objects", "material", "structure", "item", "thing", "things",
                                       "consumer goods", "container", "indoor", "outdoor", "product", "artwork", "illustration", "graphic", "pattern", "design"]
    /// Friendlier names for Vision identifiers.
    static let rename: [String: String] = ["people": "person", "adult": "person", "baby": "baby", "child": "kid", "toddler": "kid",
                                           "crowd": "people", "cat": "cat", "feline": "cat", "canine": "dog", "puppy": "dog", "kitten": "cat",
                                           "text": "text", "font": "text", "handwriting": "text", "document": "text", "screenshot": "screenshot",
                                           "cartoon": "cartoon", "anime": "anime", "emoji": "emoji", "face": "face", "smile": "smile",
                                           "laughter": "laughing", "tears": "crying", "happiness": "happy", "love": "love", "heart": "heart"]

    /// A single Vision identifier ("cat", "water_bottle", "consumer_goods") → friendly tag, or nil to drop it.
    public static func friendly(_ identifier: String) -> String? {
        let n = TagText.normalize(identifier.replacingOccurrences(of: "_", with: " "))
        guard n.count >= 2, !generic.contains(n) else { return nil }
        return rename[n] ?? n
    }

    public struct Evidence {
        public var labels: [String: Float] = [:]      // Vision classification, max confidence over the analysed frames
        public var animals: [String: Float] = [:]     // VNRecognizeAnimalsRequest
        public var faces = 0                          // largest face count over frames
        public var text = ""                          // OCR text of all frames
        public init() {}
        public mutating func addLabel(_ id: String, _ c: Float) { labels[id] = max(labels[id] ?? 0, c) }
        public mutating func addAnimal(_ id: String, _ c: Float) { animals[id] = max(animals[id] ?? 0, c) }
    }

    /// Ordered, de-duplicated tags: animals, faces/people, Vision labels, OCR words.
    public static func tags(_ e: Evidence) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func add(_ t: String?) { if let t = t, !t.isEmpty, seen.insert(t).inserted { out.append(t) } }
        for (a, c) in e.animals.sorted(by: { $0.value > $1.value }) where c >= minConfidence { add(friendly(a)) }
        if e.faces == 1 { add("face"); add("person") } else if e.faces > 1 { add("faces"); add("group"); add("people") }
        var ranked = e.labels.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        var kept = ranked.filter { $0.value >= minConfidence }
        if kept.isEmpty { ranked = ranked.filter { $0.value >= relaxedConfidence }; kept = Array(ranked.prefix(3)) }   // stickers are often low-confidence
        for (l, _) in kept.prefix(8) { add(friendly(l)) }
        for w in TagText.ocrWords(e.text) { add(w) }
        return Array(out.prefix(maxTags))
    }

    /// What the stored auto tags become: new auto tags replace the old auto tags, everything else is untouched.
    /// (Removed tags still hide a tag because `TagText.effective` subtracts them.)
    public static func apply(_ s: Sticker, auto: [String], now: Date = Date()) -> Sticker {
        var s = s
        var seen = Set<String>()
        s.offlineTags = auto.map(TagText.normalize).filter { !$0.isEmpty && seen.insert($0).inserted }
        s.offlineTagged = true
        s.modifiedAt = now
        return s
    }

    /// Adds emotion tags to the existing auto tags (keeps them, appends, de-duplicates).
    public static func adding(_ extra: [String], to s: Sticker, now: Date = Date()) -> Sticker {
        apply(s, auto: s.offlineTags + extra, now: now)
    }
}

/// Prompt + reply parsing for the optional Apple Intelligence step (FoundationModels). Pure, so it's testable anywhere.
public enum EmotionPrompt {
    public static let instructions = "You label chat stickers. Reply with only a comma-separated list of up to 6 short lowercase tags (one or two words each) for the emotion, mood or meme the sticker expresses, for example: laughing, sarcastic, love, facepalm. No sentences, no numbering."

    public static func prompt(tags: [String], text: String) -> String {
        let t = TagText.ocrWords(text).joined(separator: " ")
        return "Sticker contents: " + tags.prefix(12).joined(separator: ", ") + (t.isEmpty ? "" : ". Words on the sticker: " + t) + ".\nEmotion and meme tags:"
    }

    static let banned: Set<String> = ["sticker", "stickers", "tag", "tags", "emotion", "mood", "meme", "image", "picture", "photo", "none", "n a"]

    /// Free text → up to 6 clean tags.
    public static func parse(_ reply: String) -> [String] {
        var out: [String] = [], seen = Set<String>()
        // "Sure! Here are the tags: happy, sad" → keep what follows the colon on each line.
        let lines = reply.split(separator: "\n").map { l -> String in l.contains(":") ? String(l[l.index(after: l.lastIndex(of: ":")!)...]) : String(l) }
        for part in lines.joined(separator: ",").split(whereSeparator: { ",;•·".contains($0) }) {
            let n = TagText.normalize(String(part))
            let words = n.split(separator: " ")
            guard n.count >= 3, words.count <= 2, n.count <= 20, !banned.contains(n), !TagText.stopwords.contains(n), !n.allSatisfy(\.isNumber) else { continue }
            if seen.insert(n).inserted { out.append(n) }
            if out.count == 6 { break }
        }
        return out
    }
}

/// Plan for a batch: which stickers to tag, and how many run at once (cores, fewer when hot or in Low Power Mode).
public enum TagBatch {
    public static func todo(_ items: [Sticker], retagAll: Bool) -> [Sticker] { retagAll ? items : items.filter { !$0.offlineTagged } }

    /// thermal: 0 nominal, 1 fair, 2 serious, 3 critical (ProcessInfo.ThermalState raw values).
    public static func concurrency(cores: Int, thermal: Int, lowPower: Bool) -> Int {
        if thermal >= 3 { return 0 }
        var n = max(2, cores / 2)
        if thermal == 2 || lowPower { n = 1 } else if thermal == 1 { n = max(1, n - 1) }
        return n
    }
}
