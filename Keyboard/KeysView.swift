import UIKit

enum KeyAction {
    case char(String), backspace, deleteWord, doubleSpace, shift, space, ret, pageNumbers, pageLetters, pageSymbols, globe
}

protocol KeysViewDelegate: AnyObject {
    func keys(_ v: KeysView, did action: KeyAction)
    func keysMoveCursor(_ v: KeysView, by offset: Int)
    func keysFeedback()
}

/// One key cap. Shows a press preview, and on long-press a picker of accents / the number hint.
final class KeyButton: UIControl {
    let action: KeyAction
    let label = UILabel()
    let hint = UILabel()
    var alternates: [String] = []
    var isSpecial: Bool
    var onSelectAlternate: ((String) -> Void)?
    private var preview: UIView?
    private var picker: UIStackView?
    private var pickerIndex = 0
    private var longTimer: Timer?

    init(_ action: KeyAction, title: String, symbol: String? = nil, special: Bool = false) {
        self.action = action; self.isSpecial = special
        super.init(frame: .zero)
        layer.cornerRadius = SVMetrics.keyRadius; layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.18; layer.shadowOffset = CGSize(width: 0, height: 1); layer.shadowRadius = 0
        backgroundColor = special ? SVColor.brandSoft : SVColor.surface
        label.textAlignment = .center; label.textColor = SVColor.textPrimary
        label.font = special ? .systemFont(ofSize: 15, weight: .medium) : .systemFont(ofSize: 23, weight: .regular)
        label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.6
        if let s = symbol {
            let a = NSTextAttachment(); a.image = UIImage(systemName: s, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))?.withTintColor(SVColor.textPrimary)
            label.attributedText = NSAttributedString(attachment: a)
        } else { label.text = title }
        hint.font = .systemFont(ofSize: 10, weight: .medium); hint.textColor = SVColor.textSecondary; hint.textAlignment = .right
        addSubview(label); addSubview(hint)
        isAccessibilityElement = true; accessibilityLabel = title; accessibilityTraits = .keyboardKey
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 2)
        hint.frame = CGRect(x: 0, y: 2, width: bounds.width - 4, height: 12)
        layer.shadowPath = UIBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: 0.5), cornerRadius: SVMetrics.keyRadius).cgPath
    }

    func setTitle(_ t: String) { label.text = t; accessibilityLabel = t }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        backgroundColor = isSpecial ? SVColor.surface : SVColor.brandSoft
        if case .char = action, !isSpecial { showPreview() }
        if !alternates.isEmpty {
            longTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { [weak self] _ in self?.showPicker() }
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let p = picker, let t = touches.first else { return }
        let x = t.location(in: p).x
        let w = p.bounds.width / CGFloat(max(1, p.arrangedSubviews.count))
        let i = max(0, min(p.arrangedSubviews.count - 1, Int(x / w)))
        if i != pickerIndex { pickerIndex = i; highlightPicker() }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if picker != nil {
            let choice = alternates[pickerIndex]
            reset(); onSelectAlternate?(choice)
            cancelTracking(with: event); return
        }
        super.touchesEnded(touches, with: event); reset()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); reset() }

    private func reset() {
        longTimer?.invalidate(); longTimer = nil
        UIView.animate(withDuration: 0.12) { self.backgroundColor = self.isSpecial ? SVColor.brandSoft : SVColor.surface }
        preview?.removeFromSuperview(); preview = nil
        picker?.superview?.removeFromSuperview(); picker = nil
    }

    private func showPreview() {
        guard let host = superview?.superview else { return }
        let f = convert(bounds, to: host)
        let v = UILabel(frame: CGRect(x: f.minX - 6, y: f.minY - f.height - 10, width: f.width + 12, height: f.height + 6))
        v.text = label.text; v.font = .systemFont(ofSize: 32); v.textAlignment = .center; v.textColor = SVColor.textPrimary
        v.backgroundColor = SVColor.surface; v.layer.cornerRadius = 10; v.layer.masksToBounds = true
        v.layer.borderColor = SVColor.separator.cgColor; v.layer.borderWidth = 1
        host.addSubview(v); preview = v
    }

    private func showPicker() {
        preview?.removeFromSuperview(); preview = nil
        guard let host = superview?.superview else { return }
        let f = convert(bounds, to: host)
        let w = f.width * CGFloat(alternates.count)
        var x = f.midX - f.width / 2
        if x + w > host.bounds.width - 4 { x = host.bounds.width - 4 - w }
        x = max(4, x)
        let box = UIView(frame: CGRect(x: x, y: f.minY - f.height - 12, width: w, height: f.height + 4))
        box.backgroundColor = SVColor.surface; box.layer.cornerRadius = 10
        box.layer.shadowColor = UIColor.black.cgColor; box.layer.shadowOpacity = 0.2; box.layer.shadowRadius = 8
        let stack = UIStackView(frame: box.bounds); stack.distribution = .fillEqually
        for a in alternates {
            let l = UILabel(); l.text = a; l.textAlignment = .center; l.font = .systemFont(ofSize: 24); l.textColor = SVColor.textPrimary
            l.layer.cornerRadius = 8; l.layer.masksToBounds = true; stack.addArrangedSubview(l)
        }
        box.addSubview(stack); host.addSubview(box); picker = stack
        pickerIndex = 0; highlightPicker()
        if SVSettings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    private func highlightPicker() {
        for (i, v) in (picker?.arrangedSubviews ?? []).enumerated() {
            let l = v as! UILabel
            l.backgroundColor = i == pickerIndex ? SVColor.brand : .clear
            l.textColor = i == pickerIndex ? SVColor.onBrand : SVColor.textPrimary
        }
    }
}

/// The typing keyboard: letters / numbers (with ₦) / symbols pages, SwiftKey-style extras.
final class KeysView: UIView {
    enum Page { case letters, numbers, symbols }
    enum Shift { case off, on, locked }
    weak var delegate: KeysViewDelegate?
    var page: Page = .letters { didSet { rebuild() } }
    var shift: Shift = .off { didSet { updateCase() } }
    var showGlobe = true { didSet { rebuild() } }
    var returnTitle = "return" { didSet { returnKey?.setTitle(returnTitle) } }
    private var rows: [[KeyButton]] = []
    private var returnKey: KeyButton?
    private var backTimer: Timer?
    private var backCount = 0
    private var lastSpace: TimeInterval = 0
    private var lastShift: TimeInterval = 0
    private var spaceStartX: CGFloat?
    private var spaceMoved = false
    weak var inputVC: UIInputViewController? { didSet { rebuild() } }

    static let accents: [String: [String]] = [
        "e": ["e", "é", "è", "ê", "ë", "ē"], "a": ["a", "á", "à", "â", "ä", "ã", "å"], "o": ["o", "ó", "ò", "ô", "ö", "õ", "ø"],
        "u": ["u", "ú", "ù", "û", "ü"], "i": ["i", "í", "ì", "î", "ï"], "n": ["n", "ñ", "ń"], "c": ["c", "ç"], "s": ["s", "ß", "ś"],
        "y": ["y", "ý", "ÿ"], "z": ["z", "ž", "ź", "ż"],
    ]

    override init(frame: CGRect) { super.init(frame: frame); isMultipleTouchEnabled = true; rebuild() }
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        rows = []
        let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let numRows = ["1234567890", "-/:;()₦&@\"", ".,?!'"]
        let symRows = ["[]{}#%^*+=", "_\\|~<>$€£•", ".,?!'"]
        let src = page == .letters ? letterRows : page == .numbers ? numRows : symRows
        for (r, s) in src.enumerated() {
            var row: [KeyButton] = []
            if r == 2 {
                if page == .letters { row.append(make(.shift, "shift", symbol: "shift", special: true)) }
                else { row.append(make(page == .numbers ? .pageSymbols : .pageNumbers, page == .numbers ? "#+=" : "123", special: true)) }
            }
            for (i, ch) in s.enumerated() {
                let k = make(.char(String(ch)), String(ch))
                if page == .letters {
                    if r == 0 { k.hint.text = String((i + 1) % 10); k.alternates = [String((i + 1) % 10)] + (Self.accents[String(ch)] ?? []).dropFirst() }
                    else if let a = Self.accents[String(ch)] { k.alternates = a }
                    k.onSelectAlternate = { [weak self] alt in self?.typeAlternate(alt) }
                }
                row.append(k)
            }
            if r == 2 { row.append(make(.backspace, "delete", symbol: "delete.left", special: true)) }
            rows.append(row)
        }
        var bottom: [KeyButton] = [make(page == .letters ? .pageNumbers : .pageLetters, page == .letters ? "123" : "ABC", special: true)]
        if showGlobe { bottom.append(make(.globe, "next keyboard", symbol: "globe", special: true)) }
        let space = make(.space, "space"); space.label.font = .systemFont(ofSize: 15); bottom.append(space)
        let ret = make(.ret, returnTitle, special: true); returnKey = ret; bottom.append(ret)
        rows.append(bottom)
        rows.flatMap { $0 }.forEach(addSubview)
        updateCase(); setNeedsLayout()
    }

    private func make(_ a: KeyAction, _ title: String, symbol: String? = nil, special: Bool = false) -> KeyButton {
        let k = KeyButton(a, title: title, symbol: symbol, special: special)
        switch a {
        case .backspace:
            k.addTarget(self, action: #selector(backDown), for: .touchDown)
            k.addTarget(self, action: #selector(backUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        case .globe:
            if let vc = inputVC { k.addTarget(vc, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents) }
        case .space:
            k.addTarget(self, action: #selector(spaceDown(_:event:)), for: .touchDown)
            k.addTarget(self, action: #selector(spaceDrag(_:event:)), for: [.touchDragInside, .touchDragOutside])
            k.addTarget(self, action: #selector(spaceUp), for: [.touchUpInside, .touchUpOutside])
        default:
            k.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
        }
        k.addTarget(self, action: #selector(feedback), for: .touchDown)
        return k
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = 6, side: CGFloat = 3, vgap: CGFloat = 10
        let rowH = (bounds.height - vgap * CGFloat(rows.count)) / CGFloat(rows.count)
        let unit = (bounds.width - 2 * side - 9 * gap) / 10
        for (r, row) in rows.enumerated() {
            let y = vgap / 2 + CGFloat(r) * (rowH + vgap)
            if r == rows.count - 1 {
                let small = unit * 1.25, ret = unit * 2.2
                let spaceW = bounds.width - 2 * side - small * CGFloat(row.count - 2) - ret - gap * CGFloat(row.count - 1)
                var x = side
                for k in row {
                    let w: CGFloat
                    if case .space = k.action { w = spaceW } else if case .ret = k.action { w = ret } else { w = small }
                    k.frame = CGRect(x: x, y: y, width: w, height: rowH); x += w + gap
                }
            } else if r == 2 {
                let chars = row.count - 2
                let wide = (bounds.width - 2 * side - CGFloat(chars) * unit - gap * CGFloat(row.count - 1)) / 2
                var x = side
                for (i, k) in row.enumerated() {
                    let w = (i == 0 || i == row.count - 1) ? wide : unit
                    k.frame = CGRect(x: x, y: y, width: w, height: rowH); x += w + gap
                }
            } else {
                let total = CGFloat(row.count) * unit + CGFloat(row.count - 1) * gap
                var x = (bounds.width - total) / 2
                for k in row { k.frame = CGRect(x: x, y: y, width: unit, height: rowH); x += unit + gap }
            }
        }
    }

    private func updateCase() {
        for k in rows.flatMap({ $0 }) {
            if case .char(let c) = k.action, page == .letters {
                k.setTitle(shift == .off ? c : c.uppercased())
            }
            if case .shift = k.action {
                let name = shift == .locked ? "capslock.fill" : shift == .on ? "shift.fill" : "shift"
                let a = NSTextAttachment(); a.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))?.withTintColor(SVColor.textPrimary)
                k.label.attributedText = NSAttributedString(attachment: a)
                k.backgroundColor = shift == .off ? SVColor.brandSoft : SVColor.surface
            }
        }
    }

    @objc private func feedback() { delegate?.keysFeedback() }

    private func typeAlternate(_ s: String) {
        delegate?.keys(self, did: .char(shift == .off ? s : s.uppercased()))
        if shift == .on { shift = .off }
    }

    @objc private func tapped(_ k: KeyButton) {
        switch k.action {
        case .char(let c):
            delegate?.keys(self, did: .char(page == .letters && shift != .off ? c.uppercased() : c))
            if shift == .on { shift = .off }
            if page != .letters && c == "'" { page = .letters }
        case .shift:
            let now = Date.timeIntervalSinceReferenceDate
            if now - lastShift < 0.3 { shift = .locked } else { shift = shift == .off ? .on : .off }
            lastShift = now
        case .pageNumbers: page = .numbers
        case .pageLetters: page = .letters
        case .pageSymbols: page = .symbols
        default: delegate?.keys(self, did: k.action)
        }
    }


    // Backspace: repeats after 0.45 s, deletes whole words after ~2 s.
    @objc private func backDown() {
        backCount = 0
        delegate?.keys(self, did: .backspace)
        backTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.backTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.backCount += 1
                self.delegate?.keys(self, did: self.backCount > 20 ? .deleteWord : .backspace)
            }
        }
    }
    @objc private func backUp() { backTimer?.invalidate(); backTimer = nil }

    // Space: slide to move the cursor; double-space types ". ".
    @objc private func spaceDown(_ k: KeyButton, event: UIEvent) {
        spaceStartX = event.allTouches?.first?.location(in: self).x; spaceMoved = false
    }
    @objc private func spaceDrag(_ k: KeyButton, event: UIEvent) {
        guard let start = spaceStartX, let x = event.allTouches?.first?.location(in: self).x else { return }
        let steps = Int((x - start) / 9)
        if steps != 0 {
            spaceMoved = true; spaceStartX = start + CGFloat(steps) * 9
            delegate?.keysMoveCursor(self, by: steps)
        }
    }
    @objc private func spaceUp() {
        defer { spaceStartX = nil }
        if spaceMoved { return }
        let now = Date.timeIntervalSinceReferenceDate
        if now - lastSpace < 0.35 { delegate?.keys(self, did: .doubleSpace); lastSpace = 0 }
        else { delegate?.keys(self, did: .space); lastSpace = now }
    }
}
