import UIKit
import Vision
import Security
import ImageIO

/// On-device Vision analysis of one sticker: classification, accurate OCR, faces and animals, on 1–3 representative frames
/// (first / middle / last for animations). Pure mapping to tags lives in TagMap.
enum OfflineTagger {
    static func frameIndexes(_ n: Int) -> [Int] {
        if n <= 1 { return [0] }
        if n < 4 { return [0, n - 1] }
        return [0, n / 2, n - 1]
    }

    static func evidence(for url: URL) -> TagMap.Evidence {
        var ev = TagMap.Evidence()
        guard let src = ImageKit.source(url) else { return ev }
        let n = CGImageSourceGetCount(src)
        for idx in frameIndexes(n) {
            autoreleasepool {
                guard let cg = ImageKit.downsampled(src, idx, maxPixel: 768) else { return }
                let classify = VNClassifyImageRequest()
                let text = VNRecognizeTextRequest(); text.recognitionLevel = .accurate; text.usesLanguageCorrection = true
                let faces = VNDetectFaceRectanglesRequest()
                let animals = VNRecognizeAnimalsRequest()
                try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([classify, text, faces, animals])
                for o in classify.results ?? [] where o.confidence >= TagMap.relaxedConfidence { ev.addLabel(o.identifier, o.confidence) }
                for o in animals.results ?? [] { if let l = o.labels.first { ev.addAnimal(l.identifier, l.confidence) } }
                ev.faces = max(ev.faces, faces.results?.count ?? 0)
                let words = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if !words.isEmpty { ev.text += (ev.text.isEmpty ? "" : " ") + words }
            }
        }
        return ev
    }

    static func tags(for url: URL) -> [String] { TagMap.tags(evidence(for: url)) }
}

enum Keychain {
    private static let account = "cloud-vision-key"
    static var visionKey: String? {
        get {
            var r: CFTypeRef?
            let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
            guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: account]
            SecItemDelete(base as CFDictionary)
            guard let v = newValue, !v.isEmpty else { return }
            var add = base; add[kSecValueData] = Data(v.utf8); add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// Optional online tag upgrade with the user's own Google Cloud Vision key (labels, web entities, OCR).
/// Favourites are never changed automatically: their changes are queued for review.
enum CloudVision {
    struct QuotaError: Error {}

    static func annotate(_ url: URL, key: String) async throws -> [String] {
        guard let cg = ImageKit.frameImage(url, index: 0, maxPixel: 512), let png = UIImage(cgImage: cg).pngData() else { return [] }
        var req = URLRequest(url: URL(string: "https://vision.googleapis.com/v1/images:annotate?key=\(key)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        let features: [[String: Any]] = [["type": "LABEL_DETECTION", "maxResults": 8], ["type": "WEB_DETECTION", "maxResults": 6], ["type": "TEXT_DETECTION"]]
        let request: [String: Any] = ["image": ["content": png.base64EncodedString()], "features": features]
        let body: [String: Any] = ["requests": [request]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 || code == 403 { throw QuotaError() }
        guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let r = (json["responses"] as? [[String: Any]])?.first else { throw URLError(.badServerResponse) }
        var tags: [String] = []
        for l in (r["labelAnnotations"] as? [[String: Any]]) ?? [] where ((l["score"] as? Double) ?? 0) >= 0.6 { tags.append(l["description"] as? String ?? "") }
        for e in ((r["webDetection"] as? [String: Any])?["webEntities"] as? [[String: Any]]) ?? [] where ((e["score"] as? Double) ?? 0) >= 0.5 { tags.append(e["description"] as? String ?? "") }
        if let text = ((r["textAnnotations"] as? [[String: Any]])?.first?["description"] as? String) { tags += TagText.ocrWords(text) }
        var seen = Set<String>()
        return tags.map(TagText.normalize).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Returns a status line for Settings.
    static func upgradeAll() async -> String {
        guard let key = Keychain.visionKey else { return "No API key saved." }
        let store = VaultStore.shared
        let todo = store.index().items.filter { $0.onlineTaggedAt == nil }
        var done = 0, queued = 0
        for s in todo {
            do {
                let tags = try await annotate(store.fileURL(s), key: key)
                if s.favourite {
                    let before = store.tags(s, in: store.index())
                    store.mutate { i in
                        i.pendingReview.removeAll { $0.stickerId == s.id }
                        i.pendingReview.append(PendingTagChange(stickerId: s.id, before: before, after: tags, createdAt: Date()))
                        if let k = i.items.firstIndex(where: { $0.id == s.id }) { i.items[k].onlineTaggedAt = Date() }
                    }
                    queued += 1
                } else {
                    store.update(s.id) { x in x.onlineTags = tags; x.onlineTaggedAt = Date() }
                }
                done += 1
            } catch is QuotaError {
                SVSettings.onlineBackoffUntil = Date().addingTimeInterval(min(6 * 3600, 900 * pow(2, Double(done % 4))))
                return "Quota reached after \(done) — will retry later."
            } catch {
                return "Stopped after \(done): \(error.localizedDescription)"
            }
        }
        SVSettings.onlineBackoffUntil = nil
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return "Updated \(done) sticker\(done == 1 ? "" : "s")\(queued > 0 ? ", \(queued) Favourites waiting for your review" : "") · \(f.string(from: Date()))"
    }
}
