import UIKit

/// Doctor-Strange-style portal embers: one small CAEmitterLayer, reused. A "head" burst follows the ring's
/// leading point; when the ring is closed the embers orbit the whole rounded square. GPU-only, ~no memory.
@MainActor
final class PortalSparks {
    static let shared = PortalSparks()
    let layer = CAEmitterLayer()
    private let ember = CAEmitterCell()
    private let spark = CAEmitterCell()

    private static let dot: CGImage? = {
        let s: CGFloat = 12
        let r = UIGraphicsImageRenderer(size: CGSize(width: s, height: s))
        return r.image { ctx in
            let c = ctx.cgContext
            let colors = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                c.drawRadialGradient(g, startCenter: CGPoint(x: s / 2, y: s / 2), startRadius: 0, endCenter: CGPoint(x: s / 2, y: s / 2), endRadius: s / 2, options: [])
            }
        }.cgImage
    }()

    private init() {
        for (c, big) in [(ember, true), (spark, false)] {
            c.contents = Self.dot
            c.lifetime = big ? 0.55 : 0.35; c.lifetimeRange = 0.2
            c.velocity = big ? 26 : 60; c.velocityRange = 20
            c.emissionRange = .pi * 2
            c.scale = big ? 0.32 : 0.16; c.scaleRange = 0.1; c.scaleSpeed = -0.4
            c.alphaSpeed = big ? -1.8 : -2.8
            c.spin = 4; c.spinRange = 6
            c.yAcceleration = big ? -10 : 18
        }
        layer.emitterCells = [ember, spark]
        layer.renderMode = .additive
        layer.birthRate = 0
        layer.emitterShape = .point
    }

    /// Ring colour (burgundy, or the theme colour when "Halo uses theme colour" is on) with a hot highlight.
    func colorize(_ base: UIColor, highlight: UIColor) {
        ember.color = base.cgColor
        spark.color = highlight.cgColor
        ember.redRange = 0.08; ember.greenRange = 0.05
    }

    /// Embers trail the ring head (progressive draw).
    func follow(_ host: CALayer, at p: CGPoint, intensity: Float = 1) {
        if layer.superlayer !== host { host.addSublayer(layer) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.frame = host.bounds
        layer.emitterShape = .point; layer.emitterMode = .points
        layer.emitterPosition = p
        ember.birthRate = 90; spark.birthRate = 40
        layer.birthRate = intensity
        CATransaction.commit()
    }

    /// Whole-ring orbit along a rounded rect outline (ring closed).
    func orbit(_ host: CALayer, rect: CGRect, intensity: Float = 1) {
        if layer.superlayer !== host { host.addSublayer(layer) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.frame = host.bounds
        layer.emitterShape = .rectangle; layer.emitterMode = .outline
        layer.emitterPosition = CGPoint(x: rect.midX, y: rect.midY); layer.emitterSize = rect.size
        ember.birthRate = 140; spark.birthRate = 60
        layer.birthRate = intensity
        CATransaction.commit()
    }

    /// Embers ride the head along precomputed points (used while the zoom ring unwinds).
    func ride(_ host: CALayer, points: [CGPoint], duration: CFTimeInterval) {
        if layer.superlayer !== host { host.addSublayer(layer) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.frame = host.bounds
        layer.emitterShape = .point; layer.emitterMode = .points
        layer.emitterPosition = points.last ?? .zero
        ember.birthRate = 45; spark.birthRate = 18
        layer.birthRate = 1
        CATransaction.commit()
        guard points.count > 1 else { return }
        let a = CAKeyframeAnimation(keyPath: "emitterPosition")
        a.values = points.map { NSValue(cgPoint: $0) }; a.duration = duration; a.calculationMode = .linear
        layer.add(a, forKey: "ride")
    }

    func stop() {
        layer.birthRate = 0
        layer.removeAnimation(forKey: "ride")
    }
    /// Let the last embers fade, then detach.
    func stopAndDetach(after: TimeInterval = 0.6) {
        stop()
        let l = layer
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, self.layer.birthRate == 0 else { return }
            l.removeFromSuperlayer()
        }
    }
}

/// Zoomed sticker filling the sticker panel after a copy. The burgundy ring unwinds over the clipboard
/// timer, a corner counter shows seconds left. Ends when the timer drains (clipboard cleared if still ours),
/// on a tap (clipboard kept with its expiry), or when something else lands on the clipboard.
@MainActor
final class StickerZoomView: UIView, AnimTarget {
    let imageView = UIImageView()
    private let ring = CAShapeLayer()
    private let ringHi = CAShapeLayer()
    private let counter = UILabel()
    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private var still: UIImage?
    private var playing = false
    private var sticker: Sticker?
    private var timer: Timer?
    private var start: TimeInterval = 0, expiry: TimeInterval = 0
    private var ours = 0
    var onClose: ((Bool) -> Void)?     // Bool: clipboard was cleared
    private(set) var closing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(backdrop)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        for (l, w) in [(ring, CGFloat(3.5)), (ringHi, CGFloat(1.3))] {
            l.fillColor = UIColor.clear.cgColor; l.lineWidth = w; l.lineCap = .round; l.strokeEnd = 1
            layer.addSublayer(l)
        }
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        counter.textAlignment = .center; counter.textColor = SVColor.onBrand
        counter.layer.cornerRadius = 10; counter.clipsToBounds = true
        addSubview(counter)
        applyColors()
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true; accessibilityLabel = "Copied sticker. Tap to close."
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyColors() {
        let c = SVColor.accent.resolvedColor(with: traitCollection)
        ring.strokeColor = c.cgColor
        ringHi.strokeColor = SVColor.accentHighlight.resolvedColor(with: traitCollection).cgColor
        counter.backgroundColor = c.withAlphaComponent(0.92)
        PortalSparks.shared.colorize(c, highlight: SVColor.accentHighlight.resolvedColor(with: traitCollection))
    }

    /// Square area the sticker and ring occupy.
    var stage: CGRect {
        let side = max(40, min(bounds.width - 24, bounds.height - 16))
        return CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
    private var ringRect: CGRect { stage.insetBy(dx: 2, dy: 2) }
    private var ringRadius: CGFloat { min(22, ringRect.width * 0.14) }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        if !closing, imageView.layer.animationKeys()?.isEmpty ?? true { imageView.frame = stage.insetBy(dx: 10, dy: 10) }
        ring.frame = bounds; ringHi.frame = bounds
        ring.path = UIBezierPath(roundedRect: ringRect, cornerRadius: ringRadius).cgPath
        ringHi.path = UIBezierPath(roundedRect: ringRect.insetBy(dx: 2.4, dy: 2.4), cornerRadius: max(2, ringRadius - 2)).cgPath
        counter.frame = CGRect(x: bounds.width - 46, y: 6, width: 40, height: 20)
    }

    // AnimTarget
    var isShownOnScreen: Bool { window != nil && !isHidden && !closing && bounds.width > 0 }
    var animPixels: Int { max(64, min(512, Int(stage.width * UIScreen.main.scale))) }
    func show(frame cg: CGImage) { playing = true; imageView.image = UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up) }
    func showStill() { if playing { playing = false; imageView.image = still } }

    /// Grow from the tapped cell to fill the panel, then start the countdown.
    func present(_ s: Sticker, image: UIImage?, from cellFrame: CGRect?, duration: TimeInterval, changeCount: Int) {
        sticker = s; still = image; imageView.image = image; ours = changeCount
        start = CACurrentMediaTime(); expiry = start + duration
        layoutIfNeeded()
        let target = stage.insetBy(dx: 10, dy: 10)
        backdrop.alpha = 0; ring.opacity = 0; ringHi.opacity = 0; counter.alpha = 0
        imageView.frame = cellFrame ?? target.insetBy(dx: target.width * 0.3, dy: target.height * 0.3)
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4, options: [.allowUserInteraction]) {
            self.imageView.frame = target; self.backdrop.alpha = 1; self.counter.alpha = 1
        } completion: { _ in
            guard !self.closing else { return }
            self.ring.opacity = 1; self.ringHi.opacity = 1
            self.beginDrain()
            if s.animated { KeyAnimator.shared.attach(self, sticker: s) }
        }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    private func beginDrain() {
        let now = CACurrentMediaTime()
        let frac = SelectionRing.drainFraction(now: now, start: start, expiry: expiry)
        let left = SelectionRing.remaining(now: now, expiry: expiry)
        for l in [ring, ringHi] {
            let a = CABasicAnimation(keyPath: "strokeEnd"); a.fromValue = frac; a.toValue = 0; a.duration = left
            CATransaction.begin(); CATransaction.setDisableActions(true); l.strokeEnd = 0; CATransaction.commit()
            l.add(a, forKey: "drain")
        }
        // Embers ride the unwinding head; a closing burst orbits the ring first.
        let r = ringRect
        let steps = 96
        let pts: [CGPoint] = (0...steps).map { i in
            let p = frac * Double(steps - i) / Double(steps)
            let q = SelectionRing.point(at: p, width: Double(r.width), height: Double(r.height), radius: Double(ringRadius))
            return CGPoint(x: r.minX + q.x, y: r.minY + q.y)
        }
        PortalSparks.shared.orbit(layer, rect: r)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.closing else { return }
            PortalSparks.shared.ride(self.layer, points: pts, duration: max(0.1, left - 0.45))
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        counter.text = SelectionRing.counterText(remaining: SelectionRing.remaining(now: now, expiry: expiry))
        switch SelectionRing.check(now: now, expiry: expiry, changeCount: UIPasteboard.general.changeCount, ours: ours) {
        case .keep, .tapped: break
        case .replaced: close(clear: false)
        case .expired(let clear): close(clear: clear)
        }
    }

    @objc private func tapped() { close(clear: false) }

    /// Keyboard hidden: tear down at once (the clipboard keeps its own expiry).
    func dismissNow() { guard !closing else { return }; finish(clear: false, animated: false) }

    func close(clear: Bool) { guard !closing else { return }; finish(clear: clear, animated: true) }

    private func finish(clear: Bool, animated: Bool) {
        closing = true
        timer?.invalidate(); timer = nil
        KeyAnimator.shared.detach(self)
        PortalSparks.shared.stopAndDetach()
        if clear, UIPasteboard.general.changeCount == ours { UIPasteboard.general.items = [] }
        let done = { [weak self] in guard let self else { return }; self.removeFromSuperview(); self.onClose?(clear) }
        guard animated else { done(); return }
        UIView.animate(withDuration: 0.22, animations: {
            self.alpha = 0; self.imageView.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        }) { _ in done() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { applyColors() }
    }
}
