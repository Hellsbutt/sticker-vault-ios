import UIKit

final class KBInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { SVSettings.keySound }
}

@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController, KeysViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
    enum Mode: Equatable { case keys, stickers, recent, favourites, search, clipboard, emoji }

    private let store = VaultStore.shared
    private lazy var suggester = Suggester()
    private lazy var clips = ClipHistory()
    private var mode: Mode = .keys
    private var folder: String?? = .none
    private var stickers: [Sticker] = []
    private var folders: [Folder] = []
    private var query = ""
    private var suggestions: [String] = []
    private var emojiCategory = 0
    private var doubleTap = SendGesture.DoubleTap()

    private let topBar = UIView()
    private let toolbar = UIStackView()
    private var toolbarGlass: UIView?
    private let suggestBar = UIStackView()
    private let searchBar = UIView()
    private let searchLabel = UILabel()
    private let content = UIView()
    private let keys = KeysView()
    private let banner = UILabel()
    private var heightC: NSLayoutConstraint!
    private var toolButtons: [Mode: UIButton] = [:]
    private var rightButton = UIButton(type: .system)

    private lazy var chipsCV = makeCV(horizontal: true)
    private lazy var stickerCV = makeCV(horizontal: true)
    private lazy var emojiCV = makeCV(horizontal: true)
    private lazy var clipCV = makeCV(horizontal: false)
    private let emojiBar = UIStackView()
    private let emptyLabel = UILabel()

    // hold-to-send state
    private var holdLink: CADisplayLink?
    private var holdStart: CFTimeInterval = 0
    private var holdCell: StickerKeyCell?
    private var holdSticker: Sticker?
    private var holdArmed = false
    private var zoom: StickerZoomView?
    private var halfRing: (id: String, cell: StickerKeyCell, unwind: DispatchWorkItem)?
    private var holdSent = false

    override func loadView() {
        let v = KBInputView(frame: CGRect(x: 0, y: 0, width: 390, height: 264), inputViewStyle: .keyboard)
        v.allowsSelfSizing = true
        inputView = v
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SVColor.bg
        heightC = view.heightAnchor.constraint(equalToConstant: 264); heightC.priority = .init(999); heightC.isActive = true
        [topBar, content, banner].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor), topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor), topBar.heightAnchor.constraint(equalToConstant: 44),
            content.topAnchor.constraint(equalTo: topBar.bottomAnchor), content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor), content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            banner.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6), banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24), banner.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
        buildTopBar()
        banner.font = .systemFont(ofSize: 13, weight: .semibold); banner.textColor = SVColor.textPrimary; banner.textAlignment = .center
        banner.numberOfLines = 2; banner.backgroundColor = SVColor.surface; banner.layer.cornerRadius = 16; banner.clipsToBounds = true
        banner.alpha = 0; banner.isUserInteractionEnabled = false
        keys.delegate = self; keys.inputVC = self
        emptyLabel.font = .systemFont(ofSize: 15); emptyLabel.textColor = SVColor.textSecondary; emptyLabel.textAlignment = .center; emptyLabel.numberOfLines = 0

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdGesture(_:)))
        hold.minimumPressDuration = 0.2; hold.allowableMovement = 10; hold.delegate = self
        stickerCV.addGestureRecognizer(hold)
        NotificationCenter.default.addObserver(self, selector: #selector(vaultChanged), name: VaultStore.localChange, object: nil)
        AppGroup.defaults.set(Date(), forKey: "kbSeen")
        setMode(.keys)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAppearance()
        AppGroup.defaults.set(hasFullAccess, forKey: "kbFullAccess")
        keys.showGlobe = needsInputModeSwitchKey
        updateReturnKey(); autoShift(); refreshSuggestions()
    }

    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); suggester.save(); zoom?.dismissNow(); cancelHalfRing(); KeyAnimator.shared.suspend() }

    private var themeStampSeen: Double = -1
    /// Settings › Appearance (theme colour, halo colour, glass level) is read from the app group each time the keyboard appears.
    private func refreshAppearance() {
        let stamp = SVSettings.themeStamp
        guard stamp != themeStampSeen else { return }
        themeStampSeen = stamp
        SVTheme.reload()
        // Dynamic colours re-resolve when the trait collection changes: flip the style override for one pass.
        view.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle == .dark ? .light : .dark
        view.overrideUserInterfaceStyle = .unspecified
        applyGlassLevel()
        stickerCV.visibleCells.forEach { ($0 as? StickerKeyCell)?.refreshColors() }
        stickerCV.reloadData(); chipsCV.reloadData()
    }

    private func applyGlassLevel() {
        guard #available(iOS 26.0, *), let ev = toolbarGlass as? UIVisualEffectView else { return }
        let v = SVSettings.glass
        let g = UIGlassEffect(style: GlassLevel.style(v) == .clear ? .clear : .regular)
        g.isInteractive = true
        ev.effect = g
        ev.backgroundColor = GlassLevel.frost(v) > 0 ? SVColor.surface.withAlphaComponent(CGFloat(GlassLevel.frost(v)) * 0.85) : nil
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        KeyAnimator.shared.resume()
        if mode != .keys { stickerCV.visibleCells.forEach { ($0 as? StickerKeyCell)?.startAnimating() } }   // picks up the Animate previews setting
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        KeyAnimator.shared.memoryWarning()
        StickerKeyCell.thumbs.removeAllObjects()
    }

    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        if cv === stickerCV { (cell as? StickerKeyCell)?.startAnimating() }
    }
    func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        if cv === stickerCV { (cell as? StickerKeyCell)?.stopAnimating() }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        updateReturnKey(); autoShift(); refreshSuggestions()
    }

    // MARK: top bar
    private func buildTopBar() {
        topBar.backgroundColor = SVColor.bg
        for v in [toolbar, suggestBar, searchBar] { v.translatesAutoresizingMaskIntoConstraints = false; topBar.addSubview(v) }
        rightButton.translatesAutoresizingMaskIntoConstraints = false; topBar.addSubview(rightButton)
        NSLayoutConstraint.activate([
            rightButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -6), rightButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            rightButton.widthAnchor.constraint(equalToConstant: 44), rightButton.heightAnchor.constraint(equalToConstant: 40),
        ])
        for v in [toolbar, suggestBar, searchBar] as [UIView] {
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 6), v.trailingAnchor.constraint(equalTo: rightButton.leadingAnchor, constant: -4),
                                         v.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 4), v.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -4)])
        }
        toolbar.distribution = .fillEqually; toolbar.spacing = 4
        if #available(iOS 26.0, *) {
            // Liquid Glass behind the tool strip (one effect view keeps the extension light on memory).
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            let ev = UIVisualEffectView(effect: glass)
            ev.translatesAutoresizingMaskIntoConstraints = false
            ev.layer.cornerRadius = 20; ev.layer.cornerCurve = .continuous; ev.clipsToBounds = true
            ev.isUserInteractionEnabled = false
            topBar.insertSubview(ev, at: 0)
            NSLayoutConstraint.activate([ev.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: -2), ev.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: 2),
                                         ev.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: -2), ev.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 2)])
            toolbarGlass = ev
            applyGlassLevel()
        }
        let items: [(Mode, String, String)] = [(.stickers, "square.grid.2x2.fill", "Stickers"), (.recent, "clock.fill", "Recent"), (.favourites, "star.fill", "Favourites"),
                                               (.search, "magnifyingglass", "Search stickers"), (.clipboard, "doc.on.clipboard.fill", "Clipboard"), (.emoji, "face.smiling.fill", "Emoji")]
        for (m, sym, name) in items {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
            b.tintColor = SVColor.textSecondary; b.layer.cornerRadius = 18; b.accessibilityLabel = name
            b.addAction(UIAction { [weak self] _ in self?.feedbackLight(); self?.setMode(self?.mode == m ? .keys : m) }, for: .touchUpInside)
            toolButtons[m] = b; toolbar.addArrangedSubview(b)
        }
        rightButton.tintColor = SVColor.textPrimary
        rightButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            if self.mode == .keys { self.dismissKeyboard() } else { self.setMode(.keys) }
        }, for: .touchUpInside)

        suggestBar.distribution = .fillEqually; suggestBar.spacing = 1
        for i in 0..<3 {
            let b = UIButton(type: .system); b.tag = i
            b.titleLabel?.font = .systemFont(ofSize: 17, weight: i == 1 ? .semibold : .regular); b.setTitleColor(SVColor.textPrimary, for: .normal)
            b.titleLabel?.lineBreakMode = .byTruncatingTail
            b.addAction(UIAction { [weak self] _ in self?.pickSuggestion(i) }, for: .touchUpInside)
            let lp = UILongPressGestureRecognizer(target: self, action: #selector(forgetSuggestion(_:))); b.addGestureRecognizer(lp)
            suggestBar.addArrangedSubview(b)
        }

        searchBar.backgroundColor = SVColor.surface2; searchBar.layer.cornerRadius = 18
        let icon = UIImageView(image: UIImage(systemName: "magnifyingglass")); icon.tintColor = SVColor.textSecondary
        icon.frame = CGRect(x: 12, y: 9, width: 18, height: 18); searchBar.addSubview(icon)
        searchLabel.font = .systemFont(ofSize: 16); searchLabel.translatesAutoresizingMaskIntoConstraints = false; searchBar.addSubview(searchLabel)
        NSLayoutConstraint.activate([searchLabel.leadingAnchor.constraint(equalTo: searchBar.leadingAnchor, constant: 38), searchLabel.trailingAnchor.constraint(equalTo: searchBar.trailingAnchor, constant: -12),
                                     searchLabel.centerYAnchor.constraint(equalTo: searchBar.centerYAnchor)])
    }

    private func updateTopBar() {
        let showSuggest = mode == .keys && !suggestions.isEmpty
        toolbar.isHidden = showSuggest || mode == .search
        toolbarGlass?.isHidden = toolbar.isHidden
        suggestBar.isHidden = !showSuggest
        searchBar.isHidden = mode != .search
        for (m, b) in toolButtons {
            let on = m == mode
            b.tintColor = on ? SVColor.onBrand : SVColor.textSecondary
            b.backgroundColor = on ? SVColor.brand : .clear
        }
        let sym = mode == .keys ? "keyboard.chevron.compact.down" : "keyboard"
        rightButton.setImage(UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        rightButton.accessibilityLabel = mode == .keys ? "Hide keyboard" : "Letters"
        if mode == .search {
            searchLabel.text = query.isEmpty ? "Search tags…" : query + "▏"
            searchLabel.textColor = query.isEmpty ? SVColor.textSecondary : SVColor.textPrimary
        }
        for (i, v) in suggestBar.arrangedSubviews.enumerated() {
            let b = v as! UIButton
            b.setTitle(i < suggestions.count ? suggestions[i] : "", for: .normal)
            b.isEnabled = i < suggestions.count
        }
    }

    // MARK: modes
    private func setMode(_ m: Mode) {
        mode = m
        zoom?.dismissNow(); stickerCV.isHidden = false
        content.subviews.forEach { $0.removeFromSuperview() }
        let w = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let pad = SVMetrics.margin(for: w) - 8
        switch m {
        case .keys:
            heightC.constant = 264
            pin(keys, top: 0, height: nil)
        case .stickers, .recent, .favourites:
            heightC.constant = 264
            if m == .stickers {
                folders = store.index().folders
                pin(chipsCV, top: 6, height: 30, inset: pad); chipsCV.reloadData()
                pin(stickerCV, top: 42, height: nil, inset: pad, bottom: 8)
            } else {
                pin(stickerCV, top: 8, height: nil, inset: pad, bottom: 8)
            }
            reloadStickers()
        case .search:
            heightC.constant = 44 + 72 + 216
            pin(stickerCV, top: 6, height: 62, inset: pad)
            pin(keys, top: 72, height: nil)
            reloadStickers()
        case .clipboard:
            heightC.constant = 264
            if hasFullAccess, UIPasteboard.general.hasStrings, let s = UIPasteboard.general.string { clips.add(s) }
            pin(clipCV, top: 8, height: nil, inset: pad, bottom: 8); clipCV.reloadData()
            if clips.items.isEmpty { showEmpty(hasFullAccess ? "Text you copy shows up here. Tap to type it, hold to pin." : "Turn on Allow Full Access to see your clipboard here.") }
        case .emoji:
            heightC.constant = 264
            pin(emojiCV, top: 4, height: nil, inset: 4, bottom: 44); emojiCV.reloadData()
            buildEmojiBar()
        }
        updateTopBar()
        if m != .keys && !AppGroup.isShared && [.stickers, .recent, .favourites, .search].contains(m) {
            toast("Open Sticker Vault once. If stickers still don't show, reinstall with SideStore/iloader (App Group missing).", seconds: 4)
        }
    }

    private func pin(_ v: UIView, top: CGFloat, height: CGFloat?, inset: CGFloat = 0, bottom: CGFloat = 0) {
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        var c = [v.topAnchor.constraint(equalTo: content.topAnchor, constant: top),
                 v.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
                 v.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset)]
        if let h = height { c.append(v.heightAnchor.constraint(equalToConstant: h)) }
        else { c.append(v.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -bottom)) }
        NSLayoutConstraint.activate(c)
    }

    private func showEmpty(_ text: String) {
        emptyLabel.text = text
        pin(emptyLabel, top: 60, height: 80, inset: 32)
    }

    private func reloadStickers() {
        emptyLabel.removeFromSuperview()
        switch mode {
        case .recent: stickers = store.stickers(.recent)
        case .favourites: stickers = store.stickers(.favourites)
        case .search: stickers = store.stickers(.all, query: query)
        default: stickers = store.stickers(folder.map { .folder($0) } ?? .all)
        }
        stickerCV.reloadData()
        stickerCV.setContentOffset(.zero, animated: false)
        if stickers.isEmpty {
            let msg: String
            switch mode {
            case .recent: msg = "Stickers you send show up here."
            case .favourites: msg = "Star stickers in the Sticker Vault app to pin them here."
            case .search: msg = query.isEmpty ? "Type to search your stickers by tag." : "No stickers tagged “\(query)”."
            default: msg = "Your vault is empty. Open Sticker Vault to import GIFs and stickers."
            }
            if mode == .search { emptyLabel.text = msg; pin(emptyLabel, top: 6, height: 62, inset: 24) } else { showEmpty(msg) }
        }
    }

    @objc private func vaultChanged() {
        if [.stickers, .recent, .favourites, .search].contains(mode) { folders = store.index().folders; chipsCV.reloadData(); reloadStickers() }
    }

    // MARK: collection views
    private func makeCV(horizontal: Bool) -> UICollectionView {
        let l = UICollectionViewFlowLayout()
        l.scrollDirection = horizontal ? .horizontal : .vertical
        l.minimumInteritemSpacing = SVMetrics.gap; l.minimumLineSpacing = SVMetrics.gap
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .clear; cv.showsHorizontalScrollIndicator = false; cv.showsVerticalScrollIndicator = false
        cv.dataSource = self; cv.delegate = self; cv.delaysContentTouches = false
        cv.register(StickerKeyCell.self, forCellWithReuseIdentifier: StickerKeyCell.id)
        cv.register(ChipCell.self, forCellWithReuseIdentifier: ChipCell.id)
        cv.register(TextCell.self, forCellWithReuseIdentifier: TextCell.id)
        cv.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.id)
        return cv
    }

    private var emojiList: [String] {
        if emojiCategory == 0 { return AppGroup.defaults.stringArray(forKey: "emojiRecent") ?? EmojiData.split("😂❤️🔥👍🙏😍😭🥰😊🤣") }
        return EmojiData.split(EmojiData.categories[emojiCategory - 1].emojis)
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int {
        if cv === chipsCV { return 2 + folders.count }
        if cv === stickerCV { return stickers.count }
        if cv === clipCV { return clips.items.count }
        return emojiList.count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        if cv === chipsCV {
            let c = cv.dequeueReusableCell(withReuseIdentifier: ChipCell.id, for: ip) as! ChipCell
            let (title, sel) = chip(ip.item)
            c.configure(title, selected: sel); return c
        }
        if cv === stickerCV {
            let c = cv.dequeueReusableCell(withReuseIdentifier: StickerKeyCell.id, for: ip) as! StickerKeyCell
            c.configure(stickers[ip.item]); return c
        }
        if cv === clipCV {
            let c = cv.dequeueReusableCell(withReuseIdentifier: TextCell.id, for: ip) as! TextCell
            c.label.text = clips.items[ip.item].text; c.pin.isHidden = !clips.items[ip.item].pinned
            if c.gestureRecognizers?.isEmpty ?? true { c.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(clipHold(_:)))) }
            return c
        }
        let c = cv.dequeueReusableCell(withReuseIdentifier: EmojiCell.id, for: ip) as! EmojiCell
        c.label.text = emojiList[ip.item]; return c
    }

    private func chip(_ i: Int) -> (String, Bool) {
        switch i {
        case 0: return ("All", folder == .none)
        case 1: return ("Default", folder == .some(nil))
        default: let f = folders[i - 2]; return (f.name, folder == .some(f.id))
        }
    }

    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, sizeForItemAt ip: IndexPath) -> CGSize {
        if cv === chipsCV {
            let t = chip(ip.item).0 as NSString
            return CGSize(width: t.size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]).width + 24, height: 28)
        }
        if cv === stickerCV {
            let rows: CGFloat = mode == .search ? 1 : 2
            let s = floor((cv.bounds.height - SVMetrics.gap * (rows - 1)) / rows)
            return CGSize(width: max(40, s), height: max(40, s))
        }
        if cv === clipCV { return CGSize(width: cv.bounds.width, height: 50) }
        let s = floor((cv.bounds.height - 3 * 2) / 4)
        return CGSize(width: s, height: s)
    }

    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, minimumLineSpacingForSectionAt s: Int) -> CGFloat { cv === emojiCV ? 2 : SVMetrics.gap }
    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, minimumInteritemSpacingForSectionAt s: Int) -> CGFloat { cv === emojiCV ? 2 : SVMetrics.gap }

    func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) {
        if cv === chipsCV {
            switch ip.item { case 0: folder = .none; case 1: folder = .some(nil); default: folder = .some(folders[ip.item - 2].id) }
            feedbackLight(); chipsCV.reloadData(); reloadStickers(); return
        }
        if cv === clipCV { textDocumentProxy.insertText(clips.items[ip.item].text); feedbackLight(); return }
        if cv === emojiCV {
            let e = emojiList[ip.item]
            textDocumentProxy.insertText(e); feedbackLight()
            var r = AppGroup.defaults.stringArray(forKey: "emojiRecent") ?? []
            r.removeAll { $0 == e }; r.insert(e, at: 0); AppGroup.defaults.set(Array(r.prefix(32)), forKey: "emojiRecent")
            return
        }
        let s = stickers[ip.item]
        let cell = cv.cellForItem(at: ip) as? StickerKeyCell
        switch SVSettings.sendMode {
        case .tap: send(s, cell: cell)
        case .doubleTap:
            if doubleTap.tap(s.id, at: CACurrentMediaTime(), gap: SVSettings.doubleTapGap) {
                // Second tap: close the ring, then copy + zoom.
                let c = (halfRing?.id == s.id ? halfRing?.cell : nil) ?? cell
                halfRing?.unwind.cancel(); halfRing = nil
                if let c {
                    c.animateHalo(to: 1, duration: 0.14)
                    PortalSparks.shared.orbit(c.layer, rect: c.bounds.insetBy(dx: 1.5, dy: 1.5))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in self?.send(s, cell: c) }
                } else { send(s, cell: nil) }
            } else {
                cell?.pressed(true); DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { cell?.pressed(false) }
                if let c = cell { showHalfRing(s, cell: c) }
            }
        case .hold:
            toast("Hold the sticker to send it")
        }
    }

    /// Double-tap mode, first tap: half the ring draws with embers at its head; it unwinds if no second tap comes.
    private func showHalfRing(_ s: Sticker, cell: StickerKeyCell) {
        cancelHalfRing()
        PortalSparks.shared.colorize(SVColor.accent.resolvedColor(with: traitCollection), highlight: SVColor.accentHighlight.resolvedColor(with: traitCollection))
        cell.animateHalo(to: CGFloat(SelectionRing.firstTapProgress), duration: 0.16)
        PortalSparks.shared.follow(cell.layer, at: cell.ringPoint(CGFloat(SelectionRing.firstTapProgress)))
        let work = DispatchWorkItem { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.halfRing = nil
            cell.animateHalo(to: 0, duration: 0.3)
            PortalSparks.shared.stopAndDetach(after: 0.5)
        }
        halfRing = (s.id, cell, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + SVSettings.doubleTapGap + 0.05, execute: work)
    }
    private func cancelHalfRing() {
        guard let h = halfRing else { return }
        h.unwind.cancel(); h.cell.setHalo(nil); PortalSparks.shared.stopAndDetach(after: 0); halfRing = nil
    }

    @objc private func clipHold(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let c = g.view as? UICollectionViewCell, let ip = clipCV.indexPath(for: c) else { return }
        let item = clips.items[ip.item]
        if item.pinned { clips.togglePin(ip.item); toast("Unpinned") }
        else if ip.item < clips.items.count {
            clips.togglePin(ip.item); toast("Pinned · hold again to unpin")
        }
        clipCV.reloadData()
    }

    private func buildEmojiBar() {
        emojiBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        emojiBar.distribution = .fillEqually
        let syms = ["clock"] + EmojiData.categories.map(\.symbol) + ["delete.left"]
        for (i, s) in syms.enumerated() {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: s), for: .normal)
            b.tintColor = i == emojiCategory ? SVColor.brand : SVColor.textSecondary
            b.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                if i == syms.count - 1 { self.textDocumentProxy.deleteBackward(); return }
                self.emojiCategory = i; self.emojiCV.reloadData(); self.emojiCV.setContentOffset(.zero, animated: false); self.buildEmojiBar()
            }, for: .touchUpInside)
            emojiBar.addArrangedSubview(b)
        }
        pin(emojiBar, top: 220, height: 40, inset: 8)
    }

    // MARK: hold to send
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

    @objc private func holdGesture(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard let ip = stickerCV.indexPathForItem(at: g.location(in: stickerCV)), let cell = stickerCV.cellForItem(at: ip) as? StickerKeyCell else { return }
            holdCell = cell; holdSticker = stickers[ip.item]; holdArmed = false; holdSent = false
            cell.pressed(true)
            if SVSettings.sendMode != .hold { return }
            holdStart = CACurrentMediaTime() - g.minimumPressDuration
            holdLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(holdTick))
            if #available(iOS 15.0, *) { link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120) }
            link.add(to: .main, forMode: .common); holdLink = link
            cancelHalfRing()
            PortalSparks.shared.colorize(SVColor.accent.resolvedColor(with: traitCollection), highlight: SVColor.accentHighlight.resolvedColor(with: traitCollection))
        case .ended, .cancelled, .failed:
            holdLink?.invalidate(); holdLink = nil
            holdCell?.pressed(false)
            if !holdSent, SVSettings.sendMode == .hold, let c = holdCell {
                // Let go early: the ring unwinds and the embers die out.
                c.animateHalo(to: 0, duration: 0.22); PortalSparks.shared.stopAndDetach(after: 0.5)
            } else if !holdSent { holdCell?.setHalo(nil) }
            if SVSettings.sendMode != .hold, g.state == .ended, let s = holdSticker, let ip = stickerCV.indexPathForItem(at: g.location(in: stickerCV)) {
                if stickers.indices.contains(ip.item), stickers[ip.item].id == s.id { collectionView(stickerCV, didSelectItemAt: ip) }
            }
            holdCell = nil; holdSticker = nil
        default: break
        }
    }

    @objc private func holdTick() {
        let elapsed = CACurrentMediaTime() - holdStart
        let holdFor = SVSettings.holdSend
        // The ring draws in step with the configured hold duration, embers at its head.
        let p = SelectionRing.holdProgress(elapsed, duration: holdFor)
        if !holdArmed, elapsed >= SVSettings.holdArm { holdArmed = true; impact(.medium) }
        if let c = holdCell {
            c.setHalo(CGFloat(p))
            PortalSparks.shared.follow(c.layer, at: c.ringPoint(CGFloat(p)), intensity: Float(0.4 + 0.6 * p))
        }
        if p >= 1, !holdSent, let s = holdSticker {
            holdSent = true; holdLink?.invalidate(); holdLink = nil
            if let c = holdCell { PortalSparks.shared.orbit(c.layer, rect: c.bounds.insetBy(dx: 1.5, dy: 1.5)) }
            send(s, cell: holdCell)
        }
    }

    private func send(_ s: Sticker, cell: StickerKeyCell?) {
        guard hasFullAccess else {
            toast("Turn on Allow Full Access: Settings › General › Keyboard › Keyboards › Sticker Vault", seconds: 4); return
        }
        let secs = SVSettings.clipSeconds
        let expiry = TimeInterval(secs)
        guard let count = StickerClipboard.copyCounting(store.shareURL(s), animated: s.animated, expiry: expiry) else {
            cell?.animateHalo(to: 0, duration: 0.2); PortalSparks.shared.stopAndDetach(); toast("Couldn't read that sticker"); return
        }
        store.markUsed(s.id)
        if SVSettings.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        if ClipTimer.usesZoom(secs) {
            presentZoom(s, cell: cell, expiry: expiry, changeCount: count)
        } else {
            // 0 s: no zoom, no auto-clear; a brief halo flash is enough confirmation (the toast still shows).
            if let c = cell {
                c.setHalo(1)
                UIView.animate(withDuration: 0.12, animations: { c.transform = CGAffineTransform(scaleX: 1.08, y: 1.08) }) { _ in
                    SVAnim.spring { c.transform = .identity }
                    UIView.animate(withDuration: 0.35, delay: 0.15) { c.halo.opacity = 0 } completion: { _ in c.setHalo(nil); c.halo.opacity = 1 }
                }
            }
            PortalSparks.shared.stopAndDetach(after: 0.4)
        }
        toast("Copied ✓  Tap the message box › Paste")
    }

    /// The copied sticker zooms to fill the sticker panel; its ring unwinds over the clipboard timer.
    private func presentZoom(_ s: Sticker, cell: StickerKeyCell?, expiry: TimeInterval, changeCount: Int) {
        zoom?.dismissNow()
        let host = content
        let z = StickerZoomView(frame: content.bounds)
        z.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(z)
        let fromFrame = cell.map { $0.convert($0.imageView.frame, to: z) }
        let still = cell?.imageView.image
        cell?.setHalo(nil); cell?.transform = .identity
        z.onClose = { [weak self, weak z] cleared in
            guard let self else { return }
            if self.zoom === z { self.zoom = nil }
            self.stickerCV.isHidden = false
            if cleared { self.toast("Clipboard cleared", seconds: 1.2) }
        }
        zoom = z
        z.present(s, image: still, from: fromFrame, duration: expiry, changeCount: changeCount)
        // Cells under the zoom stop decoding (KeyAnimator frees their players) so the big player has the budget.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak z] in
            guard let self, let z, self.zoom === z, !z.closing else { return }
            self.stickerCV.isHidden = true
        }
    }

    // MARK: typing
    func keys(_ v: KeysView, did action: KeyAction) {
        if mode == .search { searchKey(action); return }
        let proxy = textDocumentProxy
        switch action {
        case .char(let c):
            if c.count == 1, let ch = c.first, !ch.isLetter, ch != "'" { learnCurrentWord() }
            proxy.insertText(c)
        case .backspace: proxy.deleteBackward()
        case .deleteWord:
            let before = proxy.documentContextBeforeInput ?? ""
            var n = 0
            for ch in before.reversed() { if ch.isWhitespace && n > 0 { break }; n += 1 }
            for _ in 0..<max(1, n) { proxy.deleteBackward() }
        case .space:
            if SVSettings.autocorrect, let w = currentWord(), let fix = suggester.correction(w), fix != w {
                for _ in 0..<w.count { proxy.deleteBackward() }
                proxy.insertText(fix)
            } else { learnCurrentWord() }
            proxy.insertText(" ")
        case .doubleSpace:
            let before = proxy.documentContextBeforeInput ?? ""
            if before.hasSuffix(" "), let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
                proxy.deleteBackward(); proxy.insertText(". ")
            } else { proxy.insertText(" ") }
        case .ret: learnCurrentWord(); proxy.insertText("\n")
        default: break
        }
        autoShift(); refreshSuggestions()
    }

    private func searchKey(_ a: KeyAction) {
        switch a {
        case .char(let c): query += c.lowercased()
        case .space: query += " "
        case .backspace: if !query.isEmpty { query.removeLast() }
        case .deleteWord: query = ""
        case .ret: setMode(.stickers); return
        default: break
        }
        updateTopBar(); reloadStickers()
    }

    func keysMoveCursor(_ v: KeysView, by offset: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        feedbackLight()
    }

    func keysFeedback() {
        if SVSettings.keySound { UIDevice.current.playInputClick() }
        if SVSettings.haptics && hasFullAccess { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
    }

    private func currentWord() -> String? {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let w = String(before.reversed().prefix { $0.isLetter || $0 == "'" }.reversed())
        return w.isEmpty ? nil : w
    }

    private func learnCurrentWord() { if let w = currentWord() { suggester.learn(w) } }

    private func refreshSuggestions() {
        guard mode == .keys, let w = currentWord(), textDocumentProxy.keyboardType != .URL, textDocumentProxy.keyboardType != .emailAddress else {
            suggestions = []; updateTopBar(); return
        }
        var s = suggester.suggest(w)
        if !suggester.isKnown(w) && !s.contains(w) { s.insert("“\(w)”", at: 0) }
        suggestions = Array(s.prefix(3))
        if suggestions.count == 3 { suggestions.swapAt(0, 1) }       // best guess in the middle, like SwiftKey
        updateTopBar()
    }

    private func pickSuggestion(_ i: Int) {
        guard i < suggestions.count, let w = currentWord() else { return }
        var s = suggestions[i]
        if s.hasPrefix("“") { s = String(s.dropFirst().dropLast()); suggester.learn(s); suggester.learn(s) }
        for _ in 0..<w.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(s + " ")
        feedbackLight(); autoShift(); refreshSuggestions()
    }

    @objc private func forgetSuggestion(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let b = g.view as? UIButton, b.tag < suggestions.count else { return }
        let w = suggestions[b.tag].trimmingCharacters(in: CharacterSet(charactersIn: "“”"))
        if suggester.isLearned(w) { suggester.forget(w); toast("Forgot “\(w)”"); refreshSuggestions() }
    }

    private func autoShift() {
        guard SVSettings.autoCapitalize, keys.shift != .locked, keys.page == .letters else { return }
        let type = textDocumentProxy.autocapitalizationType ?? .sentences
        if type == .none { if keys.shift == .on { keys.shift = .off }; return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        let start = before.isEmpty || before.hasSuffix("\n") || (before.hasSuffix(" ") && (trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?")))
        let words = type == .words && (before.isEmpty || before.hasSuffix(" "))
        keys.shift = (start || words || type == .allCharacters) ? .on : .off
    }

    private func updateReturnKey() {
        let t: String
        switch textDocumentProxy.returnKeyType ?? .default {
        case .go: t = "go"; case .search, .google, .yahoo: t = "search"; case .send: t = "send"; case .done: t = "done"
        case .next: t = "next"; case .join: t = "join"; case .route: t = "route"; case .continue: t = "continue"
        default: t = "return"
        }
        keys.returnTitle = t
    }

    // MARK: feedback
    private func feedbackLight() { if SVSettings.haptics && hasFullAccess { UISelectionFeedbackGenerator().selectionChanged() } }
    private func impact(_ s: UIImpactFeedbackGenerator.FeedbackStyle) { if SVSettings.haptics && hasFullAccess { UIImpactFeedbackGenerator(style: s).impactOccurred() } }

    private var toastWork: DispatchWorkItem?
    private func toast(_ text: String, seconds: Double = 1.6) {
        banner.text = "  " + text + "  "
        view.bringSubviewToFront(banner)
        banner.transform = CGAffineTransform(translationX: 0, y: 12)
        SVAnim.spring { self.banner.alpha = 1; self.banner.transform = .identity }
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in UIView.animate(withDuration: 0.2) { self?.banner.alpha = 0 } }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
}
