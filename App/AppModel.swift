import SwiftUI
import Combine
import Network

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    let store = VaultStore.shared
    @Published var index = VaultIndex()
    @Published var toast: Toast?
    @Published var busy: String?
    @Published var tab = 0                       // lives here so rebuilding the UI (theme change) keeps the selected tab
    @Published var onWiFi = false
    private var bag = Set<AnyCancellable>()
    private let monitor = NWPathMonitor()

    struct Toast: Equatable { let id = UUID(); let text: String; let symbol: String }

    init() {
        reload()
        NotificationCenter.default.publisher(for: VaultStore.localChange)
            .debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }.store(in: &bag)
        monitor.pathUpdateHandler = { path in
            let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive
            Task { @MainActor in AppModel.shared.onWiFi = wifi; if wifi { AppModel.shared.runOnlineTags() } }
        }
        monitor.start(queue: DispatchQueue(label: "net"))
    }

    func reload() { index = store.index() }

    func show(_ text: String, symbol: String = "checkmark.circle.fill") {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { toast = Toast(text: text, symbol: symbol) }
        let t = toast
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.toast == t { withAnimation(.easeOut(duration: 0.2)) { self?.toast = nil } }
        }
    }

    func haptic(_ style: UINotificationFeedbackGenerator.FeedbackType = .success) {
        if SVSettings.haptics { UINotificationFeedbackGenerator().notificationOccurred(style) }
    }

    func folderName(_ id: String?) -> String { store.folderName(id, in: index) ?? "Default" }
    func tags(_ s: Sticker) -> [String] { store.tags(s, in: index) }
    func stickers(_ scope: VaultScope, query: String) -> [Sticker] { store.stickers(scope, query: query, in: index) }

    // MARK: actions
    func copy(_ s: Sticker) {
        if StickerClipboard.copy(store.shareURL(s), animated: s.animated) {
            store.markUsed(s.id); haptic(); show("Copied — paste it in the chat", symbol: "doc.on.clipboard.fill")
        }
    }

    func importItems(_ items: [(Data, String?)], folder: String?) {
        busy = "Importing \(items.count)…"
        Task.detached(priority: .userInitiated) {
            var a = 0, d = 0, f = 0, packs = 0
            for (data, name) in items {
                if data.prefix(2) == Data([0x50, 0x4B]) {
                    let r = VaultStore.shared.importPack(data, name: name ?? "Pack"); a += r.added; d += r.dup; f += r.failed; packs += 1
                    continue
                }
                switch VaultStore.shared.importData(data, name: name, folderId: folder) {
                case .added: a += 1
                case .duplicate: d += 1
                case .failed: f += 1
                }
            }
            let (ra, rd, rf) = (a, d, f)
            await MainActor.run {
                let (a, d, f) = (ra, rd, rf)
                self.busy = nil
                var parts = ["\(a) added"]
                if d > 0 { parts.append("\(d) already in vault") }
                if f > 0 { parts.append("\(f) not supported") }
                self.show(parts.joined(separator: " · "), symbol: a > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                self.runOfflineTags()
            }
        }
    }

    // MARK: tagging
    @Published var taggingIds = Set<String>()

    /// After imports / when the app opens: tag new stickers. Big backlogs (e.g. right after a 9,000-sticker restore) wait for
    /// Settings › Auto-tag all untagged, so the app never starts a long run by itself.
    func runOfflineTags() {
        guard SVSettings.autoTagNew, !BackupCenter.shared.isTagging else { return }
        let n = index.items.filter { !$0.offlineTagged }.count
        guard n > 0, n <= 200 else { return }
        BackupCenter.shared.autoTag(quiet: n <= 12)
    }

    var untaggedCount: Int { index.items.filter { !$0.offlineTagged }.count }

    /// One sticker, right now (detail sheet / long-press menu).
    func autoTag(_ s: Sticker) {
        guard !taggingIds.contains(s.id) else { return }
        taggingIds.insert(s.id)
        let refine = SVSettings.emotionTags
        Task {
            let r = await AutoTagEngine.tagOne(s, refine: refine)
            taggingIds.remove(s.id)
            haptic()
            let shown = (r.emotion + r.tags).prefix(4).joined(separator: ", ")
            show(shown.isEmpty ? "Nothing recognised in this sticker" : "Tagged: " + shown, symbol: "sparkles")
        }
    }

    private var onlineRunning = false
    func runOnlineTags(force: Bool = false) {
        guard SVSettings.onlineTags, !onlineRunning, Keychain.visionKey != nil else { return }
        if SVSettings.wifiOnly && !onWiFi && !force { return }
        if let until = SVSettings.onlineBackoffUntil, until > Date(), !force { return }
        onlineRunning = true
        Task.detached(priority: .utility) {
            let msg = await CloudVision.upgradeAll()
            await MainActor.run { self.onlineRunning = false; SVSettings.onlineStatus = msg; self.objectWillChange.send() }
        }
    }
}
