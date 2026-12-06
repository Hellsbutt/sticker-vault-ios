import UIKit
import CoreML
import ImageIO

/// Detailed explicit/style tags on device: JoyTag (≈5.8k tags, fp16) + WD tagger v3 (ViT, ≈10.9k tags incl. rating, int8).
/// The .mlpackage files ship in the app bundle and are compiled on first use (MLModel.compileModel), cached in
/// Application Support/Models. Runs in the app only (never in the keyboard), one inference at a time, Neural Engine first.
/// All tag rules (thresholds, rating, minor blocklist) live in DetailedTags (unit-tested).
actor DetailedTagger {
    static let shared = DetailedTagger()

    private var joy: MLModel?, wd: MLModel?
    private var joyLabels: [String] = [], wdLabels: [String] = [], wdCats: [Int] = []
    private var characters = Set<String>()
    private var ratingIdx: [Int] = []            // general, sensitive, questionable, explicit
    private var loaded = false
    private(set) var lastError: String?

    /// Shipped in this build (files present), regardless of the setting.
    nonisolated static var isBundled: Bool {
        Bundle.main.url(forResource: "JoyTag", withExtension: "mlpackage") != nil || Bundle.main.url(forResource: "WDTagger", withExtension: "mlpackage") != nil
    }

    private func compiled(_ name: String) async throws -> MLModel? {
        guard let pkg = Bundle.main.url(forResource: name, withExtension: "mlpackage") else { return nil }
        let fm = FileManager.default
        let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Models", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let dest = dir.appendingPathComponent("\(name)-\(build).mlmodelc")
        if !fm.fileExists(atPath: dest.path) {
            // Old builds' compiled copies: remove so they don't pile up.
            for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix(name + "-") { try? fm.removeItem(at: old) }
            let tmp = try await MLModel.compileModel(at: pkg)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tmp, to: dest)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        return try MLModel(contentsOf: dest, configuration: cfg)
    }

    private func load() async {
        guard !loaded else { return }
        loaded = true
        if let t = Bundle.main.url(forResource: "JoyTag-tags", withExtension: "txt"), let s = try? String(contentsOf: t, encoding: .utf8) {
            joyLabels = s.split(whereSeparator: \.isNewline).map(String.init)
        }
        if let t = Bundle.main.url(forResource: "WDTagger-tags", withExtension: "csv"), let s = try? String(contentsOf: t, encoding: .utf8) {
            (wdLabels, wdCats) = DetailedTags.parseWDCSV(s)
            characters = Set(zip(wdLabels, wdCats).filter { $0.1 == 4 || $0.1 == 3 || $0.1 == 1 }.map { $0.0.lowercased() })
            ratingIdx = ["general", "sensitive", "questionable", "explicit"].compactMap { n in zip(wdLabels.indices, zip(wdLabels, wdCats)).first { $0.1.0 == n && $0.1.1 == 9 }?.0 }
        }
        do { joy = joyLabels.isEmpty ? nil : try await compiled("JoyTag") } catch { lastError = "JoyTag: \(error.localizedDescription)" }
        do { wd = wdLabels.isEmpty ? nil : try await compiled("WDTagger") } catch { lastError = "WD tagger: \(error.localizedDescription)" }
    }

    /// Frees both models (end of a batch, memory warning). They reload from the compiled cache next time.
    func unload() { joy = nil; wd = nil; loaded = false }

    var isReady: Bool { joy != nil || wd != nil }

    /// Detailed tags for one sticker (empty when off, unavailable, or suppressed by the minor rule).
    func tags(for url: URL, vision: [String]) async -> [String] {
        guard SVSettings.detailedTags else { return [] }
        await load()
        guard joy != nil || wd != nil, let img = Self.input(url) else { return [] }
        var cands: [DetailedTags.Candidate] = []
        var rating: (Float, Float, Float, Float)?
        if let m = joy, let p = Self.predict(m, img), p.count == joyLabels.count {
            for (i, v) in p.enumerated() where v >= DetailedTags.signalThreshold { cands.append(.init(joyLabels[i], v)) }
        }
        if let m = wd, let p = Self.predict(m, img), p.count == wdLabels.count {
            for (i, v) in p.enumerated() where v >= DetailedTags.signalThreshold && wdCats[i] != 9 { cands.append(.init(wdLabels[i], v, wd: true, category: wdCats[i])) }
            if ratingIdx.count == 4 { rating = (p[ratingIdx[0]], p[ratingIdx[1]], p[ratingIdx[2]], p[ratingIdx[3]]) }
        }
        return DetailedTags.combine(cands, wdRating: rating, vision: vision, characters: characters).tags
    }

    /// 448×448 RGB: middle frame for animations, transparent areas composited on white, padded square.
    nonisolated static func input(_ url: URL) -> CGImage? {
        guard let src = ImageKit.source(url) else { return nil }
        let n = CGImageSourceGetCount(src)
        guard let frame = ImageKit.downsampled(src, n > 1 ? n / 2 : 0, maxPixel: 448) else { return nil }
        let side = 448
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(UIColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let w = CGFloat(frame.width), h = CGFloat(frame.height), s = CGFloat(side) / max(w, h)
        ctx.interpolationQuality = .high
        ctx.draw(frame, in: CGRect(x: (CGFloat(side) - w * s) / 2, y: (CGFloat(side) - h * s) / 2, width: w * s, height: h * s))
        return ctx.makeImage()
    }

    nonisolated static func predict(_ m: MLModel, _ img: CGImage) -> [Float]? {
        guard let c = m.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let fv = try? MLFeatureValue(cgImage: img, constraint: c, options: nil),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": fv]),
              let out = try? m.prediction(from: input),
              let arr = out.featureValue(for: "probs")?.multiArrayValue else { return nil }
        if arr.dataType == .float32 {
            return arr.withUnsafeBufferPointer(ofType: Float.self) { Array($0.prefix(arr.count)) }
        }
        return MLShapedArray<Float>(converting: arr).scalars
    }
}
