import SwiftUI

@main
struct StickerVaultApp: App {
    @StateObject private var model = AppModel.shared
    @StateObject private var theme = ThemeModel.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("onboarded") private var onboarded = false

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(model)
                    .tint(Color(SVColor.brand))
                    .id(theme.version)          // rebuilt with the new colours when Appearance closes
            }
                .sheet(isPresented: $theme.showAppearance, onDismiss: { theme.commit() }) { AppearanceScreen().presentationDetents([.large]) }
                .fullScreenCover(isPresented: Binding(get: { !onboarded }, set: { onboarded = !$0 })) { Onboarding { onboarded = true } }
                .onOpenURL { _ in }
        }
        .onChange(of: phase) { p in if p == .active { model.reload(); model.runOfflineTags(); model.runOnlineTags() } }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView(selection: $model.tab) {
            VaultScreen(kind: .vault).tabItem { Label("Vault", systemImage: "square.grid.2x2") }.tag(0)
            VaultScreen(kind: .favourites).tabItem { Label("Favourites", systemImage: "star") }.tag(1)
            VaultScreen(kind: .recent).tabItem { Label("Recent", systemImage: "clock") }.tag(2)
            SettingsScreen().tabItem { Label("Settings", systemImage: "gearshape") }.tag(3)
                .badge(model.index.pendingReview.isEmpty ? 0 : model.index.pendingReview.count)
        }
        .svTabBarMinimize()
        .modifier(BackupHost())
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let b = model.busy { ToastView(toast: .init(text: b, symbol: "arrow.down.circle.fill")).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if let t = model.toast { ToastView(toast: t).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(.bottom, 64).animation(.sv, value: model.toast).animation(.sv, value: model.busy)
        }
    }
}

struct Onboarding: View {
    let done: () -> Void
    @State private var page = 0
    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                OnboardPage(symbol: "square.stack.3d.up.fill", title: "Your sticker vault",
                            text: "Keep every GIF, WebP and sticker in folders, with Favourites, Recent and instant tag search. Tags are made on your iPhone, offline.").tag(0)
                OnboardPage(symbol: "keyboard.fill", title: "Turn on the keyboard",
                            text: "Settings › General › Keyboard › Keyboards › Add New Keyboard › Sticker Vault. Then tap Sticker Vault and switch on Allow Full Access — iOS needs it so the keyboard can copy stickers.").tag(1)
                OnboardPage(symbol: "paperplane.fill", title: "Send in Snapchat",
                            text: "In a chat, hold 🌐 and pick Sticker Vault. Hold a sticker until the burgundy ring fills — it's copied. Tap the message box › Paste › Send.").tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            Button(page < 2 ? "Next" : "Start") {
                if page < 2 { withAnimation(.sv) { page += 1 } } else { done() }
            }
            .svProminentButton().padding(.bottom, 40)
        }
        .background(Color.bg.ignoresSafeArea())
    }
}

struct OnboardPage: View {
    let symbol: String, title: String, text: String
    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 56, weight: .regular)).foregroundColor(.brand)
                .frame(width: 132, height: 132).background(Circle().fill(Color.brandSoft))
            Text(title).font(.system(size: 28, weight: .bold)).foregroundColor(.textPrimary)
            Text(text).font(.body).foregroundColor(.textSecondary).multilineTextAlignment(.center).padding(.horizontal, 32)
            Spacer(); Spacer()
        }
    }
}
