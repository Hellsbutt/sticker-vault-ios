import SwiftUI
import UIKit

/// Appearance state while the sheet is open. Every change is written to the app group straight away (the keyboard and the
/// share extension read it from there); the app's own screens are rebuilt with the new colours when the sheet closes.
@MainActor
final class ThemeModel: ObservableObject {
    static let shared = ThemeModel()
    @Published var version = 0                 // bumped on commit: the app root is rebuilt with the new colours
    @Published var showAppearance = false
    @Published var rgb: RGB
    @Published var custom: Bool
    @Published var halo: Bool
    @Published var glass: Double
    @Published var hexText: String

    init() {
        let h = SVSettings.themeHex
        custom = h != nil; rgb = RGB(hex: h ?? ThemeMath.defaultBrandHex)
        halo = SVSettings.haloTheme; glass = SVSettings.glass
        hexText = ThemeMath.hexString(h ?? ThemeMath.defaultBrandHex)
    }

    func reloadFromSettings() {
        let h = SVSettings.themeHex
        custom = h != nil; rgb = RGB(hex: h ?? ThemeMath.defaultBrandHex); halo = SVSettings.haloTheme; glass = SVSettings.glass
        hexText = ThemeMath.hexString(rgb.hex)
    }

    var customHex: UInt32? { custom ? rgb.hex : nil }
    var brand: ThemeMath.Brand { ThemeMath.brand(custom: customHex) }
    var haloColors: ThemeMath.Halo { ThemeMath.halo(custom: customHex, follow: halo) }

    func setRGB(_ c: RGB) {
        rgb = c; custom = true; hexText = ThemeMath.hexString(c.hex)
        save()
    }
    func setHex(_ s: String) -> Bool {
        guard let v = ThemeMath.parseHex(s) else { return false }
        setRGB(RGB(hex: v)); return true
    }
    func reset() { custom = false; rgb = RGB(hex: ThemeMath.defaultBrandHex); hexText = ThemeMath.hexString(rgb.hex); halo = false; glass = GlassLevel.normal; save() }
    func resetGlass() { glass = GlassLevel.normal; save() }

    func save() {
        SVSettings.themeHex = customHex; SVSettings.haloTheme = halo; SVSettings.glass = glass
        SVSettings.themeStamp = Date().timeIntervalSince1970
        SVTheme.reload()
    }
    /// Sheet closed: rebuild the app with the new colours.
    func commit() { save(); version += 1 }
}

private func ui(_ hex: UInt32) -> Color { Color(UIColor(hex: hex)) }

struct AppearanceScreen: View {
    @ObservedObject var t = ThemeModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @FocusState private var hexFocus: Bool
    @State private var hexBad = false

    private var dark: Bool { scheme == .dark }
    private var brand: Color { ui(dark ? t.brand.dark : t.brand.light) }
    private var soft: Color { ui(dark ? t.brand.softDark : t.brand.softLight) }
    private var deep: Color { ui(dark ? t.brand.deepDark : t.brand.deepLight) }
    private var onBrand: Color { ui(dark ? t.brand.onBrandDark : t.brand.onBrandLight) }
    private var ring: Color { ui(dark ? t.haloColors.ring.dark : t.haloColors.ring.light) }
    private var ringHi: Color { ui(dark ? t.haloColors.highlight.dark : t.haloColors.highlight.light) }

    var body: some View {
        NavigationStack {
            Form {
                Section { preview.listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                Section {
                    ColorPicker("Pick a colour", selection: Binding(get: { Color(UIColor(red: t.rgb.r, green: t.rgb.g, blue: t.rgb.b, alpha: 1)) },
                                                                     set: { c in var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                                                                            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a); t.setRGB(RGB(Double(r), Double(g), Double(b))) }), supportsOpacity: false)
                    presets
                    HStack {
                        Text("Hex")
                        Spacer()
                        TextField("#RRGGBB", text: $t.hexText).textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable)
                            .multilineTextAlignment(.trailing).font(.body.monospaced()).focused($hexFocus).foregroundColor(hexBad ? .red : .primary)
                            .onChange(of: t.hexText) { v in hexBad = !v.isEmpty && ThemeMath.parseHex(v) == nil && v.filter { $0 != "#" }.count >= 6; if !hexBad, ThemeMath.parseHex(v) != nil, v.filter({ $0 != "#" }).count >= 6 { _ = t.setHex(v) } }
                            .onSubmit { if !t.setHex(t.hexText) { t.hexText = ThemeMath.hexString(t.rgb.hex) } }
                    }
                    slider("Red", Binding(get: { t.rgb.r }, set: { var c = t.rgb; c.r = $0; t.setRGB(c) }), .red)
                    slider("Green", Binding(get: { t.rgb.g }, set: { var c = t.rgb; c.g = $0; t.setRGB(c) }), .green)
                    slider("Blue", Binding(get: { t.rgb.b }, set: { var c = t.rgb; c.b = $0; t.setRGB(c) }), .blue)
                    slider("Hue", Binding(get: { t.rgb.hsb.h }, set: { let o = t.rgb.hsb; t.setRGB(RGB(h: $0, s: o.s, v: o.v)) }), .orange)
                    slider("Saturation", Binding(get: { t.rgb.hsb.s }, set: { let o = t.rgb.hsb; t.setRGB(RGB(h: o.h, s: $0, v: o.v)) }), .pink)
                    slider("Brightness", Binding(get: { t.rgb.hsb.v }, set: { let o = t.rgb.hsb; t.setRGB(RGB(h: o.h, s: o.s, v: $0)) }), .gray)
                } header: { Text("Theme colour") } footer: {
                    Text("Used across the app, the keyboard and the share sheet. Dark mode gets a lighter shade of the same colour automatically.")
                }
                Section {
                    Toggle("Halo uses theme colour", isOn: Binding(get: { t.halo }, set: { t.halo = $0; t.save() })).tint(brand)
                } footer: { Text("Off keeps the hold-to-copy ring and the Favourite star burgundy.") }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Slider(value: Binding(get: { t.glass }, set: { t.glass = $0; t.save() }), in: 0...1).tint(brand)
                        HStack { Text("Frosted").font(.caption).foregroundColor(.secondary); Spacer()
                                 Text(abs(t.glass - GlassLevel.normal) < 0.02 ? "Default" : "\(Int((t.glass * 100).rounded()))%").font(.caption.weight(.semibold)); Spacer()
                                 Text("Clear").font(.caption).foregroundColor(.secondary) }
                    }
                    Button("Reset glass to default") { t.resetGlass() }.disabled(abs(t.glass - GlassLevel.normal) < 0.001)
                } header: { Text("Glass") } footer: {
                    Text("Middle is the Liquid Glass look you have now. Left adds frosted material and stronger tint; right makes controls clearer and the tint lighter. On iOS 26 the far right switches to Clear glass; before iOS 26 it changes the material thickness.")
                }
                Section { Button("Reset appearance to default", role: .destructive) { t.reset() }.disabled(!t.custom && !t.halo && abs(t.glass - GlassLevel.normal) < 0.001) }
            }
            .scrollContentBackground(.hidden).background(Color(SVColor.bg).ignoresSafeArea())
            .navigationTitle("Appearance").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(brand) } }
            .scrollDismissesKeyboard(.interactively)
        }
        .tint(brand)
    }

    func slider(_ name: String, _ v: Binding<Double>, _ c: Color) -> some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 84, alignment: .leading).font(.callout)
            Slider(value: v, in: 0...1).tint(c)
            Text("\(Int((v.wrappedValue * (name == "Hue" ? 360 : name == "Red" || name == "Green" || name == "Blue" ? 255 : 100)).rounded()))")
                .font(.caption.monospacedDigit()).foregroundColor(.secondary).frame(width: 34, alignment: .trailing)
        }
    }

    var presets: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Presets").font(.callout).foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(ThemeMath.presets, id: \.hex) { p in
                        let selected = (t.custom ? t.rgb.hex : ThemeMath.defaultBrandHex) == p.hex
                        Button {
                            if p.hex == ThemeMath.defaultBrandHex { t.custom = false; t.rgb = RGB(hex: p.hex); t.hexText = ThemeMath.hexString(p.hex); t.save() } else { t.setRGB(RGB(hex: p.hex)) }
                        } label: {
                            VStack(spacing: 4) {
                                Circle().fill(ui(p.hex)).frame(width: 38, height: 38)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.15), lineWidth: selected ? 3 : 1))
                                    .overlay { if selected { Image(systemName: "checkmark").font(.caption.bold()).foregroundColor(.white) } }
                                Text(p.name.replacingOccurrences(of: " (default)", with: "")).font(.system(size: 10)).foregroundColor(.secondary)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(p.name)
                    }
                }.padding(.vertical, 2)
            }
        }
    }

    /// Live preview: chips, a sticker cell with the halo and star, a button and a glass bar over a colourful backdrop.
    var preview: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Text("Vault").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(brand)).foregroundColor(onBrand)
                Text("Funny").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(soft)).foregroundColor(deep)
                Spacer()
                Text("Copy").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 16).padding(.vertical, 8).background(Capsule().fill(brand)).foregroundColor(onBrand)
            }
            ZStack {
                LinearGradient(colors: [.orange, .pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.85)).frame(width: 64, height: 64)
                        .overlay(Image(systemName: "face.smiling.inverse").font(.system(size: 30)).foregroundColor(brand))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).inset(by: 1.5).trim(from: 0, to: 0.72).stroke(ring, style: StrokeStyle(lineWidth: 3, lineCap: .round)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).inset(by: 3.4).trim(from: 0, to: 0.72).stroke(ringHi, style: StrokeStyle(lineWidth: 1.2, lineCap: .round)))
                        .overlay(alignment: .topTrailing) { Image(systemName: "star.fill").font(.system(size: 12)).foregroundColor(ring).padding(6) }
                    HStack(spacing: 18) {
                        Image(systemName: "square.grid.2x2.fill"); Image(systemName: "clock.fill"); Image(systemName: "star.fill"); Image(systemName: "magnifyingglass")
                    }
                    .font(.system(size: 18)).foregroundColor(brand).padding(.horizontal, 18).padding(.vertical, 14)
                    .svGlass(Capsule(), tint: brand, level: t.glass)
                }
            }
            .frame(height: 112).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(SVColor.surface)))
    }
}

struct AboutScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 44)).foregroundColor(.brand)
                    Text("Sticker Vault").font(.title2.weight(.bold))
                    Text(Credits.madeBy).font(.callout).foregroundColor(.textSecondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }.listRowBackground(Color.clear)
            Section {
                LabeledContent("Version", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " (build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                LabeledContent("Stickers", value: "\(model.index.items.count) in \(model.index.folders.count + 1) folders")
                LabeledContent("Keyboard sharing", value: AppGroup.isShared ? "On" : "Off — reinstall with SideStore/iloader")
                LabeledContent("Made by", value: "Bright")
                if let url = Credits.telegramURL {
                    Link(destination: url) { HStack { Label("Telegram", systemImage: "paperplane.fill"); Spacer(); Text("@" + Credits.TELEGRAM_HANDLE).foregroundColor(.textSecondary); Image(systemName: "arrow.up.right").font(.caption).foregroundColor(.textSecondary) } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Color.bg.ignoresSafeArea())
        .navigationTitle("About")
    }
}
