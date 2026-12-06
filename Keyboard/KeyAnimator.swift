import UIKit
import ImageIO

/// Decodes one animated sticker a few frames ahead on a background queue, downsampled to the cell size.
/// Memory per player ≈ (ringFrames + 1) × cell² × 4 B (see AnimPlan); nothing else is retained.
final class FramePlayer: @unchecked Sendable {
    let src: CGImageSource
    let count: Int
    let delays: [Double]
    let px: Int
    let bytes: Int

    private let lock = NSLock()
    private var ready: [(CGImage, Double)] = []
    private var nextDecode = 1                    // frame 0 is already on screen as the thumbnail
    private var decoding = false
    private var stopped = false
    private var shownAt: CFTimeInterval = 0
    private var currentDelay: Double

    init?(url: URL, px: Int) {
        guard let src = ImageKit.source(url) else { return nil }
        let n = CGImageSourceGetCount(src)
        let (w, h) = ImageKit.pixelSize(src)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        let d = AnimPlan.decide(width: w, height: h, frameCount: n, fileBytes: size, cellPixels: px)
        guard d.animate else { return nil }
        self.src = src; count = n; self.px = px; bytes = d.bytes
        delays = (0..<n).map { ImageKit.delay(src, $0) }
        currentDelay = delays[0]
    }

    static let queue: OperationQueue = {
        let q = OperationQueue(); q.name = "sv.kb.anim"; q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q
    }()

    func start(at now: CFTimeInterval) { lock.lock(); shownAt = now; lock.unlock(); fill() }

    func stop() { lock.lock(); stopped = true; ready.removeAll(); lock.unlock() }

    /// Main thread, once per display-link tick: the frame that should be showing now, if it changed.
    func frame(at now: CFTimeInterval) -> CGImage? {
        lock.lock()
        var out: CGImage?
        while let f = ready.first, now - shownAt >= currentDelay {
            // Behind schedule (a 20 ms GIF on a 30 Hz tick): drop intermediate frames instead of slowing down.
            shownAt = (now - shownAt < currentDelay * 4) ? shownAt + currentDelay : now
            currentDelay = f.1; out = f.0; ready.removeFirst()
        }
        lock.unlock()
        if out != nil { fill() }
        return out
    }

    private func fill() {
        lock.lock()
        if decoding || stopped || ready.count >= AnimPlan.ringFrames { lock.unlock(); return }
        decoding = true; lock.unlock()
        Self.queue.addOperation { [self] in
            while true {
                lock.lock()
                if stopped || ready.count >= AnimPlan.ringFrames { decoding = false; lock.unlock(); return }
                let i = nextDecode; nextDecode = (nextDecode + 1) % count
                lock.unlock()
                var cg: CGImage?
                autoreleasepool { cg = ImageKit.downsampled(src, i, maxPixel: px) }
                lock.lock()
                if let cg = cg, !stopped { ready.append((cg, delays[i])) }
                else if cg == nil { stopped = true }
                lock.unlock()
            }
        }
    }
}

/// One shared CADisplayLink drives every visible animated cell. Only on-screen cells animate (at most
/// AnimPlan.maxPlayers, within AnimPlan.budgetBytes); everything is released when the panel hides, a cell scrolls
/// off, the setting is turned off, or iOS sends a memory warning.
/// Anything KeyAnimator can drive: grid cells and the zoomed-sticker overlay.
@MainActor
protocol AnimTarget: AnyObject {
    var isShownOnScreen: Bool { get }
    /// Decode size in pixels (cells cap at 256; the zoom asks for more).
    var animPixels: Int { get }
    var frame: CGRect { get }
    func show(frame cg: CGImage)
    func showStill()
}

@MainActor
final class KeyAnimator {
    static let shared = KeyAnimator()

    private struct Slot { weak var cell: AnimTarget?; var sticker: Sticker; var player: FramePlayer? }
    private var slots: [ObjectIdentifier: Slot] = [:]
    private var link: CADisplayLink?
    private var suspended = false
    private var failed = Set<String>()                 // stickers that can't animate (too big, bad file): don't retry

    /// Estimated bytes held by running players (for tests/diagnostics).
    var usedBytes: Int { slots.values.reduce(0) { $0 + ($1.player?.bytes ?? 0) } }
    var activePlayers: Int { slots.values.filter { $0.player != nil }.count }

    func attach(_ cell: AnimTarget, sticker: Sticker) {
        guard SVSettings.animatePreviews, !failed.contains(sticker.id) else { return }
        slots[ObjectIdentifier(cell)] = Slot(cell: cell, sticker: sticker, player: nil)
        kick()
    }

    func detach(_ cell: AnimTarget) {
        if let s = slots.removeValue(forKey: ObjectIdentifier(cell)) { s.player?.stop() }
        if slots.isEmpty { link?.isPaused = true }
    }

    /// Panel hidden / app backgrounded: release every decoder and show still thumbnails.
    func suspend() {
        suspended = true
        for (k, s) in slots { s.player?.stop(); slots[k]?.player = nil; s.cell?.showStill() }
        link?.isPaused = true
    }

    func resume() { suspended = false; kick() }

    func memoryWarning() {
        for (k, s) in slots { s.player?.stop(); slots[k]?.player = nil; s.cell?.showStill() }
        slots.removeAll(); link?.isPaused = true
    }

    /// The setting changed (or the panel came back): drop everything and let visible cells re-attach.
    func stopAll() { memoryWarning() }

    private func kick() {
        guard !suspended, !slots.isEmpty else { return }
        if link == nil {
            let l = CADisplayLink(target: LinkProxy(self), selector: #selector(LinkProxy.tick(_:)))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)   // sticker delays are 20–100 ms: no need for 120 Hz
            l.add(to: .main, forMode: .common)
            link = l
        }
        link?.isPaused = false
    }

    fileprivate func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        guard SVSettings.animatePreviews, !suspended else { suspend(); return }
        var used = usedBytes, active = activePlayers
        // Start players for cells that are on screen and don't have one yet (left to right).
        let waiting = slots.filter { $0.value.player == nil }.compactMap { (k, s) in s.cell.map { (k, s, $0) } }
            .sorted { $0.2.frame.minX < $1.2.frame.minX }
        for (k, s, cell) in waiting {
            guard cell.isShownOnScreen else { continue }
            guard active < AnimPlan.maxPlayers else { break }
            let px = cell.animPixels
            guard let p = FramePlayer(url: VaultStore.shared.fileURL(s.sticker), px: px) else { failed.insert(s.sticker.id); slots[k] = nil; continue }
            guard AnimPlan.canStart(activePlayers: active, usedBytes: used, adding: p.bytes) else { break }
            p.start(at: now); slots[k]?.player = p; active += 1; used += p.bytes
        }
        var anyPlayer = false
        for (k, s) in slots {
            guard let cell = s.cell else { s.player?.stop(); slots[k] = nil; continue }
            guard cell.isShownOnScreen else {
                // Scrolled off or the panel was swapped out: free the decoder now.
                if let p = s.player { p.stop(); slots[k]?.player = nil; cell.showStill() }
                continue
            }
            if let p = s.player { anyPlayer = true; if let cg = p.frame(at: now) { cell.show(frame: cg) } }
        }
        if slots.isEmpty || (!anyPlayer && slots.values.allSatisfy { $0.cell?.isShownOnScreen != true }) { l.isPaused = slots.isEmpty }
    }
}

private final class LinkProxy: NSObject {
    weak var owner: KeyAnimator?
    init(_ o: KeyAnimator) { owner = o }
    @objc func tick(_ l: CADisplayLink) { MainActor.assumeIsolated { owner?.tick(l) } }
}
