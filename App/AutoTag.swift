import UIKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence (on-device language model, iOS 26+) for emotion / meme tags. Everything is optional: when the framework
/// is missing at runtime (iOS < 26), the device isn't eligible, Apple Intelligence is off or the model isn't downloaded,
/// `isAvailable` is false and callers silently keep Vision-only tags.
enum EmotionLM {
    /// nil when available; otherwise a short reason for Settings.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "This iPhone doesn't support Apple Intelligence."
            case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is off (Settings › Apple Intelligence & Siri)."
            case .unavailable(.modelNotReady): return "The Apple Intelligence model is still downloading."
            case .unavailable: return "Apple Intelligence isn't available right now."
            }
        }
        return "Needs iOS 26 or later."
        #else
        return "Not built into this version."
        #endif
    }
    static var isAvailable: Bool { unavailableReason == nil }

    /// Up to 6 emotion/meme tags for a sticker whose contents are `tags` (Vision labels + OCR words). nil = unavailable or failed.
    static func tags(from contents: [String]) async -> [String]? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), isAvailable, !contents.isEmpty {
            do {
                let session = LanguageModelSession(model: .default, instructions: EmotionPrompt.instructions)
                let r = try await session.respond(to: EmotionPrompt.prompt(tags: contents, text: ""))
                return EmotionPrompt.parse(r.content)
            } catch { return nil }   // guardrail, rate limit, cancelled: keep Vision tags
        }
        #endif
        return nil
    }
}

/// Stickers that already got their Apple Intelligence pass (local only; not part of backups).
enum RefinedSet {
    private static var url: URL { VaultStore.shared.root.appendingPathComponent("refined-ids.txt") }
    static func load() -> Set<String> { Set(((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)) }
    static func save(_ s: Set<String>) { try? s.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
    static func clear() { try? FileManager.default.removeItem(at: url) }
}

enum AutoTagEngine {
    struct Summary { var tagged = 0; var refined = 0; var cancelled = false; var lm = false; var lmReason: String?; var elapsed: TimeInterval = 0 }
    static let refineBudget: TimeInterval = 8 * 60          // Apple Intelligence phase per run; run again to continue
    static let flushEvery = 40

    private static func limit() -> Int {
        TagBatch.concurrency(cores: ProcessInfo.processInfo.activeProcessorCount,
                             thermal: ProcessInfo.processInfo.thermalState.rawValue, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// One sticker, now (detail sheet / long-press). Returns the final auto tags.
    static func tagOne(_ s: Sticker, refine: Bool) async -> (tags: [String], emotion: [String]) {
        let url = VaultStore.shared.fileURL(s)
        let vision = await Task.detached(priority: .userInitiated) { OfflineTagger.tags(for: url) }.value
        let base = vision + (await DetailedTagger.shared.tags(for: url, vision: vision))
        VaultStore.shared.applyAutoTags([s.id: base])
        var emo: [String] = []
        if refine, let e = await EmotionLM.tags(from: base) { emo = e; VaultStore.shared.applyAutoTags([s.id: e], additive: true) }
        if !emo.isEmpty { var r = RefinedSet.load(); r.insert(s.id); RefinedSet.save(r) }
        return (base, emo)
    }

    /// Batch: phase 1 Vision on every sticker in `ids` (concurrent, throttled), phase 2 Apple Intelligence emotion tags.
    /// Results are saved every `flushEvery` stickers, so cancelling keeps everything finished.
    static func run(ids: [String], refine: Bool, refineAll: Bool, flag: CancelFlag,
                    progress: @escaping @Sendable (_ done: Int, _ total: Int, _ phase: String) -> Void) async -> Summary {
        var sum = Summary()
        let t0 = Date()
        let store = VaultStore.shared
        let byId = Dictionary(store.index().items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = ids.compactMap { byId[$0] }
        let total = items.count
        var done = 0
        var buffer: [String: [String]] = [:]
        var lastFlush = Date(), lastTick = Date.distantPast
        func flush() { if !buffer.isEmpty { store.applyAutoTags(buffer); buffer = [:]; lastFlush = Date() } }

        await withTaskGroup(of: (String, [String]).self) { g in
            var it = items.makeIterator(), running = 0, exhausted = false
            while !flag.isSet {
                let lim = limit()
                while !exhausted, running < lim, !flag.isSet {
                    guard let s = it.next() else { exhausted = true; break }
                    let url = store.fileURL(s), id = s.id
                    g.addTask(priority: .utility) {
                        // Vision runs concurrently; the detailed models are serialised inside their actor.
                        let vision = OfflineTagger.tags(for: url)
                        return (id, vision + (await DetailedTagger.shared.tags(for: url, vision: vision)))
                    }
                    running += 1
                }
                if running == 0 {
                    if exhausted { break }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)     // phone too hot: pause until it cools
                    continue
                }
                guard let r = await g.next() else { break }
                running -= 1; done += 1
                buffer[r.0] = r.1
                if buffer.count >= flushEvery || Date().timeIntervalSince(lastFlush) > 2 { flush() }
                if Date().timeIntervalSince(lastTick) > 0.15 { lastTick = Date(); progress(done, total, "Reading stickers on this iPhone") }
            }
            for await r in g { buffer[r.0] = r.1; done += 1 }          // finish what already started
            flush()
        }
        await DetailedTagger.shared.unload()                          // give the ~270 MB of model memory back
        sum.tagged = done
        if flag.isSet { sum.cancelled = true; sum.elapsed = Date().timeIntervalSince(t0); return sum }

        // Phase 2: Apple Intelligence, only where it exists and only for stickers with something to describe.
        if refine {
            sum.lmReason = EmotionLM.unavailableReason
            sum.lm = sum.lmReason == nil
            if sum.lm {
                var refined = RefinedSet.load()
                let fresh = store.index().items
                let cand = (fresh.filter { $0.favourite } + fresh.filter { !$0.favourite })
                    .filter { !$0.offlineTags.isEmpty && !refined.contains($0.id) && (refineAll || byId[$0.id] != nil) }
                let slice = Array(cand.prefix(3000))
                var n = 0
                var emo: [String: [String]] = [:]
                let started = Date()
                for s in slice {
                    if flag.isSet { sum.cancelled = true; break }
                    if Date().timeIntervalSince(started) > SVSettings.emotionBudget { break }
                    if ProcessInfo.processInfo.thermalState.rawValue >= 2 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                    if let e = await EmotionLM.tags(from: s.offlineTags), !e.isEmpty { emo[s.id] = e; sum.refined += 1 }
                    refined.insert(s.id); n += 1
                    if emo.count >= 10 { store.applyAutoTags(emo, additive: true); emo = [:]; RefinedSet.save(refined) }
                    if Date().timeIntervalSince(lastTick) > 0.3 { lastTick = Date(); progress(n, slice.count, "Emotion tags (Apple Intelligence)") }
                }
                store.applyAutoTags(emo, additive: true); RefinedSet.save(refined)
            }
        }
        sum.elapsed = Date().timeIntervalSince(t0)
        return sum
    }
}
