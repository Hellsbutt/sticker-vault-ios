import UIKit

/// Sticker cell for the keyboard: static thumbnail (memory-light), burgundy halo (with a lighter inner highlight) for hold-to-send.
final class StickerKeyCell: UICollectionViewCell, AnimTarget {
    static let id = "s"
    let imageView = UIImageView()
    let star = UIImageView(image: UIImage(systemName: "star.fill"))
    let gif = UILabel()
    let halo = CAShapeLayer()
    let haloHi = CAShapeLayer()
    /// Small decoded-thumbnail cache (keyboard extensions get ~60 MB; keep this to 10 MB; animation players get their own 22 MB budget).
    nonisolated(unsafe) static let thumbs: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 10 * 1024 * 1024; return c }()
    var stickerId: String?
    private var sticker: Sticker?
    private var staticImage: UIImage?
    private var playing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = SVColor.surface2
        contentView.layer.cornerRadius = 12; contentView.layer.cornerCurve = .continuous; contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFit
        contentView.addSubview(imageView)
        star.tintColor = SVColor.accent; star.contentMode = .scaleAspectFit; contentView.addSubview(star)
        gif.text = "GIF"; gif.font = .systemFont(ofSize: 8, weight: .bold); gif.textColor = SVColor.onBrand; gif.textAlignment = .center
        gif.backgroundColor = SVColor.brand.withAlphaComponent(0.9); gif.layer.cornerRadius = 5; gif.clipsToBounds = true
        contentView.addSubview(gif)
        halo.fillColor = UIColor.clear.cgColor; halo.lineWidth = 3; halo.strokeEnd = 0; halo.lineCap = .round
        haloHi.fillColor = UIColor.clear.cgColor; haloHi.lineWidth = 1.2; haloHi.strokeEnd = 0; haloHi.lineCap = .round
        halo.addSublayer(haloHi)
        layer.addSublayer(halo)
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds.insetBy(dx: 5, dy: 5)
        star.frame = CGRect(x: bounds.width - 15, y: 3, width: 12, height: 12)
        gif.frame = CGRect(x: 4, y: bounds.height - 14, width: 22, height: 10)
        halo.frame = bounds
        halo.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 12).cgPath
        haloHi.frame = halo.bounds
        haloHi.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 3.4, dy: 3.4), cornerRadius: 10).cgPath
    }

    /// CGColors don't follow dark mode on their own: resolve the burgundy tokens for the current appearance.
    func refreshColors() { applyColors() }
    private func applyColors() {
        halo.strokeColor = SVColor.accent.resolvedColor(with: traitCollection).cgColor
        haloHi.strokeColor = SVColor.accentHighlight.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { applyColors() }
    }

    /// On screen inside a visible collection view (not scrolled off, not hidden by a panel switch).
    var isShownOnScreen: Bool { window != nil && superview?.isHidden == false && superview?.window != nil && bounds.width > 0 }

    var animPixels: Int { max(32, min(256, Int((bounds.width - 10) * UIScreen.main.scale))) }
    /// Animation frame from KeyAnimator (already downsampled to the cell).
    func show(frame cg: CGImage) { playing = true; imageView.image = UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up) }
    func showStill() { if playing { playing = false; imageView.image = staticImage } }
    /// Collection view is about to show this cell / has scrolled it away.
    func startAnimating() { if let s = sticker, s.animated { KeyAnimator.shared.attach(self, sticker: s) } }
    func stopAnimating() { KeyAnimator.shared.detach(self); showStill() }
    override func prepareForReuse() { super.prepareForReuse(); stopAnimating(); sticker = nil; staticImage = nil }

    func configure(_ s: Sticker) {
        stopAnimating(); sticker = s
        stickerId = s.id
        star.isHidden = !s.favourite; gif.isHidden = !s.animated
        setHalo(nil); transform = .identity
        let id = s.id
        if let hit = Self.thumbs.object(forKey: id as NSString) { imageView.image = hit; staticImage = hit; return }
        imageView.image = nil
        Task.detached(priority: .userInitiated) {
            // Decode off the main thread so the 120 Hz strip never hitches.
            guard let raw = VaultStore.shared.thumbnail(s) else { return }
            let img = raw.preparingForDisplay() ?? raw
            let px = img.size.width * img.scale * img.size.height * img.scale
            Self.thumbs.setObject(img, forKey: id as NSString, cost: Int(px * 4))
            await MainActor.run { if self.stickerId == id { self.staticImage = img; if !self.playing { self.imageView.image = img } } }
        }
    }

    func setHalo(_ p: CGFloat?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        halo.strokeEnd = p ?? 0
        haloHi.strokeEnd = p ?? 0
        CATransaction.commit()
    }

    /// Animated ring change (double-tap half ring, unwinding back to empty).
    func animateHalo(to p: CGFloat, duration: CFTimeInterval) {
        for l in [halo, haloHi] {
            let from = l.presentation()?.strokeEnd ?? l.strokeEnd
            let a = CABasicAnimation(keyPath: "strokeEnd"); a.fromValue = from; a.toValue = p; a.duration = duration
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            CATransaction.begin(); CATransaction.setDisableActions(true); l.strokeEnd = p; CATransaction.commit()
            l.add(a, forKey: "ring")
        }
    }
    /// Head of the ring in cell coordinates (sparks sit here).
    func ringPoint(_ p: CGFloat) -> CGPoint {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let q = SelectionRing.point(at: Double(p), width: Double(r.width), height: Double(r.height), radius: 12)
        return CGPoint(x: r.minX + q.x, y: r.minY + q.y)
    }

    func pressed(_ on: Bool) {
        SVAnim.spring { self.transform = on ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity }
    }
}

final class ChipCell: UICollectionViewCell {
    static let id = "c"
    let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 13, weight: .semibold); label.textAlignment = .center
        contentView.addSubview(label); contentView.layer.cornerRadius = 14
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = contentView.bounds.insetBy(dx: 10, dy: 0); contentView.layer.cornerRadius = bounds.height / 2 }
    func configure(_ t: String, selected: Bool) {
        label.text = t
        label.textColor = selected ? SVColor.onBrand : SVColor.textPrimary
        contentView.backgroundColor = selected ? SVColor.brand : SVColor.surface2
    }
}

final class TextCell: UICollectionViewCell {
    static let id = "t"
    let label = UILabel()
    let pin = UIImageView(image: UIImage(systemName: "pin.fill"))
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = SVColor.surface; contentView.layer.cornerRadius = 10
        label.font = .systemFont(ofSize: 14); label.numberOfLines = 2; label.textColor = SVColor.textPrimary
        pin.tintColor = SVColor.brand; pin.contentMode = .scaleAspectFit
        contentView.addSubview(label); contentView.addSubview(pin)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: 12, dy: 6).inset(by: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 18))
        pin.frame = CGRect(x: bounds.width - 22, y: 8, width: 12, height: 12)
    }
}

final class EmojiCell: UICollectionViewCell {
    static let id = "e"
    let label = UILabel()
    override init(frame: CGRect) { super.init(frame: frame); label.font = .systemFont(ofSize: 30); label.textAlignment = .center; contentView.addSubview(label) }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = contentView.bounds }
}

/// On-phone clipboard history (text). Read only when the Clipboard panel is opened.
final class ClipHistory {
    struct Item: Codable, Equatable { var text: String; var pinned: Bool; var at: Date }
    private let url = AppGroup.containerURL.appendingPathComponent("Vault/clipboard.json")
    private(set) var items: [Item] = []
    init() { items = (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: url))) ?? [] }
    func add(_ t: String) {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 4000 else { return }
        if let i = items.firstIndex(where: { $0.text == s }) { let it = items.remove(at: i); items.insert(Item(text: s, pinned: it.pinned, at: Date()), at: 0) }
        else { items.insert(Item(text: s, pinned: false, at: Date()), at: 0) }
        let pinned = items.filter(\.pinned), loose = items.filter { !$0.pinned }.prefix(30)
        items = pinned + loose
        items.sort { ($0.pinned ? 1 : 0, $0.at) > ($1.pinned ? 1 : 0, $1.at) }
        save()
    }
    func togglePin(_ i: Int) { items[i].pinned.toggle(); save() }
    func remove(_ i: Int) { items.remove(at: i); save() }
    private func save() { try? JSONEncoder().encode(items).write(to: url, options: .atomic) }
}
