import Foundation

/// Tag normalisation and search matching (pure; unit-tested on Linux).
public enum TagText {
    public static let stopwords: Set<String> = ["the","and","for","you","your","are","was","with","this","that","not","but","have","has","had","from","they","them","his","her","she","him","our","out","all","can","its","it's","just","get","got","too","very","what","when","who","why","how","yes","no","a","an","of","to","in","on","at","is","it","be","by","or","as","if","so","do","me","my","we","up","i"]

    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Words from OCR text that are worth keeping as tags.
    public static func ocrWords(_ text: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for w in normalize(text).split(separator: " ").map(String.init) where w.count >= 3 && !stopwords.contains(w) && !w.allSatisfy(\.isNumber) {
            if seen.insert(w).inserted { out.append(w) }
        }
        return Array(out.prefix(12))
    }

    /// Effective tags = (offline ∪ online ∪ manual ∪ folder) − removed, normalised and de-duplicated, stable order.
    public static func effective(offline: [String], online: [String], manual: [String], removed: [String], folder: String?) -> [String] {
        let rm = Set(removed.map(normalize))
        var seen = Set<String>(), out: [String] = []
        for t in manual + offline + online + (folder.map { [$0] } ?? []) {
            let n = normalize(t)
            if n.isEmpty || rm.contains(n) { continue }
            if seen.insert(n).inserted { out.append(n) }
        }
        return out
    }

    /// Every query word must prefix-match some word of some tag. Empty query matches everything.
    public static func matches(query: String, tags: [String]) -> Bool {
        let q = normalize(query).split(separator: " ")
        if q.isEmpty { return true }
        let words = tags.flatMap { $0.split(separator: " ") }
        return q.allSatisfy { qw in words.contains { $0.hasPrefix(qw) } }
    }

    /// Score for ranking: exact tag word matches beat prefix matches.
    public static func score(query: String, tags: [String]) -> Int {
        let q = normalize(query).split(separator: " ")
        let words = tags.flatMap { $0.split(separator: " ") }
        var s = 0
        for qw in q { for w in words { if w == qw { s += 3 } else if w.hasPrefix(qw) { s += 1 } } }
        return s
    }
}
