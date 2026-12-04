import UIKit

/// Sticker cell for the keyboard: static thumbnail (memory-light), gold halo for hold-to-send.
final class StickerKeyCell: UICollectionViewCell {
    static let id = "s"
    let imageView = UIImageView()
    let star = UIImageView(image: UIImage(systemName: "star.fill"))
    let gif = UILabel()
    let halo = CAShapeLayer()
    var stickerId: String?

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
        halo.fillColor = UIColor.clear.cgColor; halo.strokeColor = SVColor.accent.cgColor; halo.lineWidth = 3; halo.strokeEnd = 0; halo.lineCap = .round
        layer.addSublayer(halo)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds.insetBy(dx: 5, dy: 5)
        star.frame = CGRect(x: bounds.width - 15, y: 3, width: 12, height: 12)
        gif.frame = CGRect(x: 4, y: bounds.height - 14, width: 22, height: 10)
        halo.frame = bounds
        halo.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 12).cgPath
    }

    func configure(_ s: Sticker) {
        stickerId = s.id
        star.isHidden = !s.favourite; gif.isHidden = !s.animated
        halo.strokeEnd = 0; transform = .identity
        imageView.image = nil
        let id = s.id
        DispatchQueue.global(qos: .userInitiated).async {
            let img = VaultStore.shared.thumbnail(s)
            DispatchQueue.main.async { if self.stickerId == id { self.imageView.image = img } }
        }
    }

    func setHalo(_ p: CGFloat?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        halo.strokeEnd = p ?? 0
        CATransaction.commit()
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
