import Foundation

/// Word suggestions: bundled ranked English list (SCOWL-derived, same source as Android) + words you use, kept on the phone.
final class Suggester {
    private(set) var words: [String] = []          // sorted alphabetically
    private var freq: [String: Int] = [:]
    private var learned: [String: Int] = [:]
    private let learnedURL = AppGroup.containerURL.appendingPathComponent("Vault/learned.tsv")
    private var dirty = false

    init() {
        if let url = Bundle.main.url(forResource: "words", withExtension: "txt"), let s = try? String(contentsOf: url) {
            for line in s.split(separator: "\n") {
                let p = line.split(separator: "\t")
                guard p.count == 2, let f = Int(p[1]) else { continue }
                freq[String(p[0])] = f
            }
        }
        if let s = try? String(contentsOf: learnedURL) {
            for line in s.split(separator: "\n") { let p = line.split(separator: "\t"); if p.count == 2, let n = Int(p[1]) { learned[String(p[0])] = n } }
        }
        words = Array(Set(freq.keys).union(learned.keys)).sorted()
    }

    func isKnown(_ w: String) -> Bool { let l = w.lowercased(); return freq[l] != nil || (learned[l] ?? 0) >= 2 }

    private func score(_ w: String) -> Int { (freq[w] ?? 0) + (learned[w] ?? 0) * 400 }

    /// Up to 3 suggestions for the word being typed (case follows what was typed).
    func suggest(_ typed: String) -> [String] {
        let p = typed.lowercased()
        guard !p.isEmpty else { return [] }
        var lo = 0, hi = words.count
        while lo < hi { let m = (lo + hi) / 2; if words[m] < p { lo = m + 1 } else { hi = m } }
        var cands: [(String, Int)] = []
        var i = lo
        while i < words.count, words[i].hasPrefix(p), cands.count < 4000 {
            let w = words[i]
            if freq[w] != nil || (learned[w] ?? 0) >= 2 { cands.append((w, score(w))) }
            i += 1
        }
        var out = cands.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
        if out.count < 3, let fix = correction(p), !out.contains(fix) { out.append(fix) }
        return out.map { match(case: typed, $0) }
    }

    /// Best known word at edit distance 1 (used by autocorrect and as a fallback suggestion).
    func correction(_ w: String) -> String? {
        let l = w.lowercased()
        guard l.count >= 3, !isKnown(l) else { return nil }
        let letters = "abcdefghijklmnopqrstuvwxyz"
        let chars = Array(l)
        var best: (String, Int)?
        func consider(_ c: [Character]) { let s = String(c); if let f = freq[s], f > (best?.1 ?? 0) { best = (s, f) } }
        for i in 0...chars.count {
            if i < chars.count { var c = chars; c.remove(at: i); consider(c) }
            if i + 1 < chars.count { var c = chars; c.swapAt(i, i + 1); consider(c) }
            for ch in letters {
                if i < chars.count { var c = chars; c[i] = ch; consider(c) }
                var c = chars; c.insert(ch, at: i); consider(c)
            }
        }
        return best.map { match(case: w, $0.0) }
    }

    func match(case typed: String, _ w: String) -> String {
        if typed.count > 1 && typed == typed.uppercased() { return w.uppercased() }
        if let f = typed.first, f.isUppercase { return w.prefix(1).uppercased() + w.dropFirst() }
        return w
    }

    func learn(_ w: String) {
        guard SVSettings.learnWords else { return }
        let l = w.lowercased()
        guard l.count >= 2, l.count <= 24, l.allSatisfy({ $0.isLetter || $0 == "'" }), freq[l] == nil else { return }
        let had = learned[l] != nil
        learned[l, default: 0] += 1
        if !had { let i = words.firstIndex { $0 > l } ?? words.count; words.insert(l, at: i) }
        dirty = true
    }

    func forget(_ w: String) {
        let l = w.lowercased()
        guard learned[l] != nil else { return }
        learned[l] = nil
        if freq[l] == nil { words.removeAll { $0 == l } }
        dirty = true; save()
    }

    func isLearned(_ w: String) -> Bool { learned[w.lowercased()] != nil }

    func save() {
        guard dirty else { return }
        dirty = false
        let s = learned.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n")
        try? s.write(to: learnedURL, atomically: true, encoding: .utf8)
    }
}
