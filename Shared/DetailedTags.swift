import Foundation

/// Rules for the detailed on-device taggers (JoyTag + WD tagger v3): thresholds, rating, readable words and the
/// minor-safety blocklist. Pure, so every rule is unit-tested on Linux.
///
/// Hard rule: a tag that implies a minor is never emitted. If any minor signal fires on a sticker (from either model,
/// or Vision's own labels), *no* detailed tags and no rating are emitted for that sticker at all.
public enum DetailedTags {
    public static let joyThreshold: Float = 0.4
    public static let wdThreshold: Float = 0.35
    /// Minor signals are checked at a much lower confidence than tags are emitted (err on the side of suppressing).
    public static let signalThreshold: Float = 0.2
    public static let schoolThreshold: Float = 0.3
    /// Explicit/suggestive tags that upgrade the rating need this much confidence.
    public static let upgradeThreshold: Float = 0.5
    public static let maxTags = 20

    public enum Rating: String, CaseIterable { case safe, suggestive, explicit
        var rank: Int { self == .safe ? 0 : self == .suggestive ? 1 : 2 }
    }

    public struct Candidate: Equatable {
        public var tag: String; public var p: Float; public var fromWD: Bool; public var category: Int
        public init(_ tag: String, _ p: Float, wd: Bool = false, category: Int = 0) { self.tag = tag; self.p = p; fromWD = wd; self.category = category }
    }

    public struct Result: Equatable {
        public var rating: Rating?
        public var tags: [String]          // readable, rating word first
        public var suppressed: Bool        // a minor signal fired: nothing detailed was emitted
    }

    // MARK: blocklist

    /// Words that on their own imply a minor. Matched against tag tokens (split on _ - space ( ) ' etc.).
    static let minorTokens: Set<String> = ["loli", "lolis", "lolicon", "shota", "shotas", "shotacon", "child", "children", "childs", "kid", "kids",
        "toddler", "toddlers", "infant", "infants", "baby", "babies", "newborn", "young", "younger", "youth", "teen", "teens", "teenage", "teenager",
        "preteen", "underage", "minor", "minors", "kindergarten", "elementary", "grade-schooler", "randoseru", "diaper", "diapers", "pacifier",
        "juvenile", "pubescent", "prepubescent", "jailbait", "cub", "boyhood", "girlhood", "schoolchild", "kodomo", "chuugakusei", "shougakusei"]
    /// Whole tags (Danbooru form) that imply a minor even though no single token does.
    static let minorTags: Set<String> = ["aged_down", "age_regression", "child_on_child", "onee-loli", "onee-shota", "onii-shota", "oppai_loli",
        "lolidom", "kono_lolicon_domome", "middle_school_student", "elementary_school_student", "baby_bottle", "child_carry",
        "kindergarten_uniform", "toddlercon", "age_progression"]
    /// Phrases inside a tag that imply a minor (middle/elementary school uniforms etc.).
    static let minorPhrases = ["middle_school", "elementary_school", "grade_school", "junior_high", "little_girl", "little_boy", "loli", "shota"]
    /// Never emitted, but not a signal by themselves.
    static let stripTokens: Set<String> = ["lolita", "petite", "flat", "daughter", "son", "aged", "age", "girlish", "boyish"]

    static func tokens(_ raw: String) -> [String] {
        raw.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-") }).map(String.init)
    }

    /// The tag implies a minor (suppresses everything for the sticker).
    public static func isMinorSignal(_ raw: String) -> Bool {
        let l = raw.lowercased().replacingOccurrences(of: " ", with: "_")
        if minorTags.contains(l) { return true }
        if minorPhrases.contains(where: { l.contains($0) }) { return true }
        return tokens(l).contains { minorTokens.contains($0) }
    }
    /// School-related (signal only together with suggestive/explicit content).
    public static func isSchoolAdjacent(_ raw: String) -> Bool {
        let l = raw.lowercased().replacingOccurrences(of: " ", with: "_")
        if l.contains("school") || l.contains("serafuku") || l == "teacher_and_student" || l == "gym_uniform" { return true }
        let t = tokens(l)
        return t.contains { ["school", "schoolgirl", "schoolboy", "serafuku", "student", "students", "gakuran", "sukumizu", "bloomers", "classroom", "highschool"].contains($0) }
    }
    /// Never emit this tag (minor signal, school-adjacent or ambiguous-age wording).
    public static func isBlocked(_ raw: String) -> Bool {
        if isMinorSignal(raw) || isSchoolAdjacent(raw) { return true }
        let l = raw.lowercased().replacingOccurrences(of: " ", with: "_")
        if ["flat_chest", "flat_chest_grab", "petite", "mother_and_daughter", "father_and_son", "age_difference", "gym_uniform"].contains(l) { return true }
        return tokens(l).contains { stripTokens.contains($0) }
    }

    // MARK: rating

    static let explicitTags: Set<String> = ["sex", "vaginal", "anal", "oral", "fellatio", "irrumatio", "cunnilingus", "penis", "pussy", "vulva", "cum",
        "cum_in_pussy", "cum_on_body", "ejaculation", "erection", "testicles", "masturbation", "fingering", "handjob", "paizuri", "footjob",
        "sex_from_behind", "group_sex", "threesome", "gangbang", "after_sex", "uncensored", "clitoris", "anus", "nipples", "completely_nude",
        "spread_legs", "spread_pussy", "rape", "bestiality", "tentacle_sex", "deepthroat", "doggystyle", "missionary", "cowgirl_position",
        "reverse_cowgirl_position", "69", "sex_toy", "dildo", "vibrator", "penetration", "pubic_hair", "female_masturbation", "male_masturbation"]
    static let suggestiveTags: Set<String> = ["nude", "topless", "bottomless", "underwear", "panties", "bra", "lingerie", "cleavage", "sideboob",
        "underboob", "pantyshot", "panty_shot", "see-through", "bulge", "cameltoe", "ass", "huge_breasts", "large_breasts", "bikini", "micro_bikini",
        "swimsuit", "bdsm", "bondage", "convenient_censoring", "naked_towel", "partially_nude", "strap_gap", "thong", "garter_belt", "nipple_slip",
        "breasts_out", "covering_breasts", "seductive_smile", "bedroom_eyes", "lips", "pole_dancing", "stripper_pole", "erotic", "lewd"]

    /// WD v3 rating probabilities (general, sensitive, questionable, explicit) → rating; nil if absent.
    public static func wdRating(general: Float, sensitive: Float, questionable: Float, explicit: Float) -> Rating {
        let m = max(general, sensitive, questionable, explicit)
        if m == explicit { return .explicit }
        if m == questionable || m == sensitive { return .suggestive }
        return .safe
    }

    static func upgraded(_ r: Rating, by cands: [Candidate]) -> Rating {
        var r = r
        for c in cands where c.p >= upgradeThreshold && c.category == 0 {
            let t = c.tag.lowercased().replacingOccurrences(of: " ", with: "_")
            if explicitTags.contains(t) { r = .explicit }
            else if suggestiveTags.contains(t), r == .safe { r = .suggestive }
        }
        return r
    }

    // MARK: readable words

    static let meta: Set<String> = ["solo", "no_humans", "highres", "absurdres", "lowres", "original", "commentary", "commentary_request",
        "english_commentary", "translated", "translation_request", "signature", "watermark", "artist_name", "web_address", "dated", "twitter_username",
        "patreon_username", "jpeg_artifacts", "bad_id", "bad_pixiv_id", "simple_background", "white_background", "transparent_background",
        "grey_background", "black_background", "blurry", "blurry_background", "depth_of_field", "border", "white_border", "outline",
        "solo_focus", "male_focus", "animal_focus", "general", "sensitive", "questionable", "explicit", "text_focus", "english_text",
        "copyright_name", "character_name", "logo", "sample_watermark", "artist_logo", "photo_(medium)", "photoshop_(medium)",
        "looking_at_viewer", "looking_at_another", "upper_body", "full_body", "cowboy_shot", "portrait", "close-up", "simple_background"]
    static let rename: [String: String] = ["1girl": "female", "2girls": "females", "3girls": "females", "4girls": "females", "5girls": "females",
        "6+girls": "females", "multiple_girls": "females", "1boy": "male", "2boys": "males", "3boys": "males", "4boys": "males", "5boys": "males",
        "6+boys": "males", "multiple_boys": "males", "1other": "person", "yuri": "lesbian", "yaoi": "gay", "pussy": "vagina", "nsfw": "explicit",
        "sex_from_behind": "doggy style", "cowgirl_position": "cowgirl", "reverse_cowgirl_position": "reverse cowgirl", "large_breasts": "big breasts",
        "huge_breasts": "huge breasts", "monochrome": "black and white", "greyscale": "black and white", "3d": "3d render", "realistic": "realistic",
        "photorealistic": "photo", "chibi": "chibi", "furry": "furry", "anthro": "furry", "pixel_art": "pixel art", "meme": "meme", ":d": "grin",
        ":)": "smile", ":o": "surprised", ";)": "wink", ";d": "wink", ":p": "tongue out", "xd": "laughing", "^_^": "happy", "t_t": "crying",
        ">_<": "squinting", "o_o": "staring", "=_=": "unamused", ":3": "cat smile", "+_+": "starry eyes", "@_@": "dizzy"]

    /// Readable form of a raw model tag, or nil when it is meta/noise/blocked.
    public static func readable(_ raw: String) -> String? {
        let l = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if l.isEmpty || meta.contains(l) || isBlocked(l) { return nil }
        if l.hasSuffix("_background") || l.contains("(medium)") || l.contains("commentary") || l.contains("username") || l.contains("_request") { return nil }
        if let r = rename[l] { return r }
        var t = l
        if let open = t.firstIndex(of: "("), t.hasSuffix(")") { t = String(t[..<open]) }       // hat_(object) -> hat
        t = t.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letters >= 2, t.count <= 32 else { return nil }
        return isBlocked(t) ? nil : t
    }

    // MARK: combine

    /// Everything both models produced for one sticker (candidates ≥ signalThreshold), WD rating probabilities (nil
    /// when the WD model isn't available) and the sticker's Vision tags → final detailed tags.
    /// `characters`: JoyTag tags that WD knows as character names (dropped, like WD's own character/copyright tags).
    public static func combine(_ cands: [Candidate], wdRating ratingProbs: (Float, Float, Float, Float)?, vision: [String] = [],
                               characters: Set<String> = []) -> Result {
        let none = Result(rating: nil, tags: [], suppressed: true)
        // 1. Minor signals, at low confidence, from either model or Vision → emit nothing.
        if cands.contains(where: { $0.p >= signalThreshold && isMinorSignal($0.tag) }) { return none }
        if vision.contains(where: isMinorSignal) { return none }
        // 2. Rating.
        var rating = ratingProbs.map { wdRating(general: $0.0, sensitive: $0.1, questionable: $0.2, explicit: $0.3) } ?? .safe
        rating = upgraded(rating, by: cands)
        // 3. School-adjacent + not safe → treat as a minor signal.
        if rating != .safe, cands.contains(where: { $0.p >= schoolThreshold && isSchoolAdjacent($0.tag) }) { return none }
        if rating != .safe, vision.contains(where: isSchoolAdjacent) { return none }
        // 4. Tags above each model's threshold, general category only, readable, de-duplicated, best first.
        var best: [String: Float] = [:]
        for c in cands {
            let th = c.fromWD ? wdThreshold : joyThreshold
            guard c.p >= th, c.category == 0, !characters.contains(c.tag.lowercased()), let r = readable(c.tag) else { continue }
            best[r] = max(best[r] ?? 0, c.p)
        }
        let ranked = best.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
        var out = [rating.rawValue]
        for t in ranked where t != rating.rawValue && out.count < maxTags + 1 { out.append(t) }
        // 5. Final guard: nothing that reads as a minor term survives, whatever the mapping produced.
        out = out.filter { !isBlocked($0) }
        return Result(rating: rating, tags: out, suppressed: false)
    }

    /// Parse WD's selected_tags.csv (tag_id,name,category,count) → (names, categories).
    public static func parseWDCSV(_ text: String) -> (names: [String], categories: [Int]) {
        var names: [String] = [], cats: [Int] = []
        for (i, line) in text.split(whereSeparator: \.isNewline).enumerated() {
            if i == 0 && line.hasPrefix("tag_id") { continue }
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 3 else { continue }
            // Names never contain commas in v3, but stay safe: category is the second-to-last field.
            names.append(f[1...(f.count - 3)].joined(separator: ",")); cats.append(Int(f[f.count - 2]) ?? 0)
        }
        return (names, cats)
    }
}
