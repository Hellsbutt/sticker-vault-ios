import SwiftUI

/// v3.1 Liquid Glass helpers. Compiled against the iOS 26.5 SDK: on iOS 26+ these use the real SwiftUI glass APIs
/// (.glassEffect, GlassEffectContainer, glassEffectID morphing, .glass / .glassProminent button styles);
/// on iOS 17–25 they fall back to system materials.
extension View {
    /// `level`: Settings › Appearance › Glass (0.5 = the original look). Evaluated at render time; the Appearance preview passes its draft.
    @ViewBuilder func svGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, level: Double = SVSettings.glass) -> some View {
        let scaled = tint.map { $0.opacity(GlassLevel.tintScale(level)) }
        if #available(iOS 26.0, *) {
            self.background { if GlassLevel.frost(level) > 0 { shape.fill(.regularMaterial).opacity(GlassLevel.frost(level)).allowsHitTesting(false) } }
                .glassEffect(Self.svGlassValue(tint: tint == nil || level == GlassLevel.normal ? tint : scaled, interactive: interactive, level: level), in: shape)
        } else {
            switch GlassLevel.material(level) {
            case .thick: self.background(.thickMaterial, in: shape).overlay(shape.fill((tint ?? .clear).opacity(0.22 * GlassLevel.tintScale(level))).allowsHitTesting(false))
            case .regular: self.background(.regularMaterial, in: shape).overlay(shape.fill((tint ?? .clear).opacity(0.22 * GlassLevel.tintScale(level))).allowsHitTesting(false))
            case .ultraThin: self.background(.ultraThinMaterial, in: shape).overlay(shape.fill((tint ?? .clear).opacity(0.22 * GlassLevel.tintScale(level))).allowsHitTesting(false))
            case .clearer: self.background(.ultraThinMaterial.opacity(0.5), in: shape).overlay(shape.fill((tint ?? .clear).opacity(0.22 * GlassLevel.tintScale(level))).allowsHitTesting(false))
            }
        }
    }

    func svGlass(tint: Color? = nil, interactive: Bool = false) -> some View { svGlass(Capsule(), tint: tint, interactive: interactive, level: SVSettings.glass) }

    @available(iOS 26.0, *)
    static func svGlassValue(tint: Color?, interactive: Bool, level: Double = GlassLevel.normal) -> Glass {
        var g = GlassLevel.style(level) == .clear ? Glass.clear : Glass.regular
        if let t = tint { g = g.tint(t) }
        if interactive { g = g.interactive() }
        return g
    }

    /// Morphing between glass shapes that share a namespace (chips, selection bar).
    @ViewBuilder func svGlassID<ID: Hashable & Sendable>(_ id: ID, in ns: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) { self.glassEffectID(id, in: ns) } else { self }
    }

    @ViewBuilder func svGlassTransition() -> some View {
        if #available(iOS 26.0, *) { self.glassEffectTransition(.matchedGeometry) } else { self.transition(.move(edge: .bottom).combined(with: .opacity)) }
    }

    /// Prominent burgundy-tinted glass button on iOS 26, filled capsule before.
    @ViewBuilder func svProminentButton() -> some View {
        if #available(iOS 26.0, *) { self.buttonStyle(.glassProminent).tint(.brand).controlSize(.large) } else { self.buttonStyle(PrimaryButton()) }
    }

    @ViewBuilder func svGlassButton() -> some View {
        if #available(iOS 26.0, *) { self.buttonStyle(.glass) } else { self.buttonStyle(.bordered) }
    }

    /// Tab bar shrinks while scrolling the grid (iOS 26 Liquid Glass tab bar).
    @ViewBuilder func svTabBarMinimize() -> some View {
        if #available(iOS 26.0, *) { self.tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }
}

/// GlassEffectContainer on iOS 26 so neighbouring glass shapes blend and morph; a plain group before.
struct SVGlassContainer<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 26.0, *) { GlassEffectContainer(spacing: spacing) { content() } } else { content() }
    }
}
