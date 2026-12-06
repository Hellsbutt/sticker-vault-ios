import SwiftUI
import UIKit

extension Color {
    static let brand = Color(SVColor.brand), brandDeep = Color(SVColor.brandDeep), brandSoft = Color(SVColor.brandSoft)
    static let accentHalo = Color(SVColor.accent), accentHighlight = Color(SVColor.accentHighlight), bg = Color(SVColor.bg), surface = Color(SVColor.surface), surface2 = Color(SVColor.surface2)
    static let textPrimary = Color(SVColor.textPrimary), textSecondary = Color(SVColor.textSecondary), danger = Color(SVColor.danger)
    static let onBrand = Color(SVColor.onBrand)
}

extension Animation { static let sv = Animation.spring(response: 0.35, dampingFraction: 0.82) }

/// v3.1 image pipeline for A-series Pro chips: decoding is ImageIO-downsampled (cell size × screen scale), runs off the
/// main thread in Swift-concurrency tasks, dedupes in-flight requests, pre-decodes (byPreparingForDisplay) so the
/// 120 Hz scroll never pays for decompression, and prefetches upcoming cells with a bounded task group.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private let inflight = InflightImages()
    private let scale: CGFloat
    init() {
        cache.totalCostLimit = 192 * 1024 * 1024
        scale = UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 3
    }

    private func key(_ s: Sticker, _ px: Int, _ animate: Bool) -> NSString { "\(s.id)-\(px)-\(animate && s.animated)" as NSString }
    func pixels(_ points: CGFloat) -> Int { Int(points * scale) }

    /// Synchronous memory hit (used on the main thread so cached cells appear in the same frame).
    func cached(_ s: Sticker, points: CGFloat, animate: Bool) -> UIImage? { cache.object(forKey: key(s, pixels(points), animate)) }

    func load(_ s: Sticker, points: CGFloat, animate: Bool, done: @escaping @MainActor (UIImage?) -> Void) {
        if let img = cached(s, points: points, animate: animate) { MainActor.assumeIsolated { done(img) }; return }
        let px = pixels(points)
        Task.detached(priority: .userInitiated) {
            let img = await self.image(s, px: px, animate: animate)
            await MainActor.run { done(img) }
        }
    }

    func image(_ s: Sticker, px: Int, animate: Bool) async -> UIImage? {
        let k = key(s, px, animate)
        if let img = cache.object(forKey: k) { return img }
        let url = VaultStore.shared.fileURL(s)
        let anim = animate && s.animated
        let ks = k as String
        return await inflight.run(ks) {
            let img: UIImage?
            if anim { img = ImageKit.animatedImage(url, maxPixel: px) }
            else { img = ImageKit.thumbnail(url, maxPixel: px).map { $0.preparingForDisplay() ?? $0 } }
            if let img = img {
                let frames = max(1, img.images?.count ?? 1)
                self.cache.setObject(img, forKey: ks as NSString, cost: frames * px * px * 4)
            }
            return img
        }
    }

    private var lastPrefetch = ""
    /// Decode the next screenfuls in parallel across the performance + efficiency cores.
    @MainActor func prefetch(_ list: [Sticker], from index: Int, points: CGFloat, ahead: Int = 30) {
        let lo = min(list.count, index + 1), hi = min(list.count, index + ahead)
        guard lo < hi else { return }
        let tag = "\(list[lo].id)-\(hi)"
        if tag == lastPrefetch { return }
        lastPrefetch = tag
        let todo = list[lo..<hi].filter { cached($0, points: points, animate: true) == nil }
        guard !todo.isEmpty else { return }
        let px = pixels(points)
        Task.detached(priority: .utility) {
            let limit = max(2, ProcessInfo.processInfo.activeProcessorCount)
            await withTaskGroup(of: Void.self) { g in
                var it = todo.makeIterator(), running = 0
                while running < limit, let s = it.next() { g.addTask { _ = await self.image(s, px: px, animate: true) }; running += 1 }
                while await g.next() != nil { if let s = it.next() { g.addTask { _ = await self.image(s, px: px, animate: true) } } }
            }
        }
    }
}

/// One decode per key even when the grid and the prefetcher ask at the same time.
actor InflightImages {
    private var tasks: [String: Task<UIImage?, Never>] = [:]
    func run(_ key: String, _ work: @escaping @Sendable () -> UIImage?) async -> UIImage? {
        if let t = tasks[key] { return await t.value }
        let t = Task.detached(priority: .userInitiated) { work() }
        tasks[key] = t
        let v = await t.value
        tasks[key] = nil
        return v
    }
}

/// UIImageView wrapper: plays animated stickers only while on screen.
struct StickerImage: UIViewRepresentable {
    let sticker: Sticker
    var points: CGFloat
    var animate = true

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFit
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.accessibilityIgnoresInvertColors = true
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        let tag = "\(sticker.id)-\(Int(points))-\(animate)"
        if v.accessibilityIdentifier == tag { return }
        v.accessibilityIdentifier = tag
        if let hit = ImageCache.shared.cached(sticker, points: points, animate: animate) {
            v.image = hit; if hit.images != nil { v.startAnimating() }; return
        }
        v.image = nil
        ImageCache.shared.load(sticker, points: points, animate: animate) { img in
            guard v.accessibilityIdentifier == tag else { return }
            UIView.transition(with: v, duration: 0.15, options: .transitionCrossDissolve) { v.image = img }
            if img?.images != nil { v.startAnimating() }
        }
    }
}

/// Subtle checkerboard so transparent stickers read clearly (6% contrast).
struct Checker: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 10
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color.textPrimary.opacity(0.03)))
                }
            }
        }
    }
}

struct StickerCell: View {
    let sticker: Sticker
    let size: CGFloat
    var selected = false
    var selecting = false
    @State private var pressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SVMetrics.cellRadius, style: .continuous).fill(Color.surface2)
            Checker().clipShape(RoundedRectangle(cornerRadius: SVMetrics.cellRadius, style: .continuous))
            StickerImage(sticker: sticker, points: size, animate: SVSettings.animatePreviews).padding(6)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .topTrailing) {
            if sticker.favourite {
                Image(systemName: "star.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.accentHighlight, .accentHalo], startPoint: .top, endPoint: .bottom))
                    .padding(5).svGlass(Circle()).padding(5).transition(.scale)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if sticker.animated {
                Text("GIF").font(.system(size: 9, weight: .bold)).foregroundColor(.onBrand)
                    .padding(.horizontal, 5).padding(.vertical, 2).background(Capsule().fill(Color.brand.opacity(0.9))).padding(6)
            }
        }
        .overlay {
            if selecting {
                RoundedRectangle(cornerRadius: SVMetrics.cellRadius, style: .continuous)
                    .strokeBorder(selected ? Color.brand : Color.clear, lineWidth: 3)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 20))
                            .foregroundStyle(selected ? Color.onBrand : Color.white, selected ? Color.brand : Color.black.opacity(0.25)).padding(6)
                    }
            }
        }
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.sv, value: pressed)
        .animation(.sv, value: sticker.favourite)
        .contentShape(RoundedRectangle(cornerRadius: SVMetrics.cellRadius))
        .accessibilityLabel(Text(AppModel.shared.tags(sticker).prefix(3).joined(separator: ", ")))
    }
}

struct Chip: View {
    let title: String
    var symbol: String?
    let selected: Bool
    var body: some View {
        HStack(spacing: 6) {
            if let s = symbol { Image(systemName: s).font(.system(size: 13, weight: .semibold)) }
            Text(title).font(.system(size: 15, weight: .semibold))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .foregroundColor(selected ? .onBrand : .textPrimary)
        .svGlass(Capsule(), tint: selected ? .brand : nil, interactive: true)
        .animation(.sv, value: selected)
    }
}

struct TagChip: View {
    let text: String
    var source: String?
    var onRemove: (() -> Void)?
    var body: some View {
        HStack(spacing: 4) {
            Text(text).font(.system(size: 13, weight: .medium))
            if let s = source { Text(s).font(.system(size: 10, weight: .bold)).foregroundColor(.textSecondary) }
            if let r = onRemove { Button(action: r) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }.buttonStyle(.plain) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.brandSoft)).foregroundColor(.brandDeep)
    }
}

struct EmptyState: View {
    let symbol: String, text: String
    var button: String?
    var action: (() -> Void)?
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 40, weight: .regular)).foregroundColor(.brand)
                .frame(width: 96, height: 96).background(Circle().fill(Color.brandSoft))
            Text(text).font(.body).foregroundColor(.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 280)
            if let b = button, let a = action {
                Button(b, action: a).svProminentButton()
            }
        }
        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundColor(.onBrand)
            .padding(.horizontal, 22).padding(.vertical, 13)
            .background(Capsule().fill(configuration.isPressed ? Color.brandDeep : Color.brand))
            .scaleEffect(configuration.isPressed ? 0.96 : 1).animation(.sv, value: configuration.isPressed)
    }
}

struct ToastView: View {
    let toast: AppModel.Toast
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol).foregroundColor(Color(SVColor.success)).font(.system(size: 18, weight: .semibold))
            Text(toast.text).font(.callout.weight(.medium)).foregroundColor(.textPrimary)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .svGlass(Capsule())
        .shadow(color: .black.opacity(0.10), radius: 20, y: 8)
    }
}

/// Wraps UIActivityViewController (share to Snapchat, WhatsApp, Files, …).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Simple flowing layout for tag chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > w, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing; row = max(row, s.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > b.maxX, x > b.minX { x = b.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}
