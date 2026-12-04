import SwiftUI
import UniformTypeIdentifiers

struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    let url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try FileWrapper(url: url) }
}

struct SettingsScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var sendMode = SVSettings.sendMode
    @State private var haptics = SVSettings.haptics
    @State private var keySound = SVSettings.keySound
    @State private var autocorrect = SVSettings.autocorrect
    @State private var autoCap = SVSettings.autoCapitalize
    @State private var learn = SVSettings.learnWords
    @State private var animGIF = SVSettings.animatedAsGIF
    @State private var online = SVSettings.onlineTags
    @State private var wifiOnly = SVSettings.wifiOnly
    @State private var apiKey = ""
    @State private var hasKey = Keychain.visionKey != nil
    @State private var backup: BackupFile?
    @State private var exporting = false
    @State private var restoring = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { KeyboardSetupView() } label: { row("keyboard", "Set up the keyboard", keyboardStatus) }
                    NavigationLink { SnapchatGuide() } label: { row("paperplane", "Send stickers in Snapchat", nil) }
                }
                Section {
                    Picker("Gesture", selection: $sendMode) { ForEach(SendMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .onChange(of: sendMode) { SVSettings.sendMode = $0 }
                    Toggle("Animated stickers paste as GIF", isOn: $animGIF).onChange(of: animGIF) { SVSettings.animatedAsGIF = $0 }
                    Toggle("Haptics", isOn: $haptics).onChange(of: haptics) { SVSettings.haptics = $0 }
                } header: { Text("Sending") } footer: { Text("Hold: gold ring and a tap at 1 s, copied at 1.5 s. iOS keyboards can't drop images into chats, so you paste once it's copied. Turn off GIF if an app only shows a still frame.") }
                Section {
                    Toggle("Autocorrect", isOn: $autocorrect).onChange(of: autocorrect) { SVSettings.autocorrect = $0 }
                    Toggle("Auto-capitalise", isOn: $autoCap).onChange(of: autoCap) { SVSettings.autoCapitalize = $0 }
                    Toggle("Learn my words", isOn: $learn).onChange(of: learn) { SVSettings.learnWords = $0 }
                    Toggle("Key click sound", isOn: $keySound).onChange(of: keySound) { SVSettings.keySound = $0 }
                } header: { Text("Typing") } footer: { Text("Learned words stay on this iPhone. iOS never shows custom keyboards in password fields.") }
                Section {
                    if hasKey {
                        Toggle("Online tag upgrade", isOn: $online).onChange(of: online) { SVSettings.onlineTags = $0; model.runOnlineTags() }
                        Toggle("Wi-Fi only", isOn: $wifiOnly).onChange(of: wifiOnly) { SVSettings.wifiOnly = $0 }
                        Button("Upgrade tags now") { model.runOnlineTags(force: true) }
                        Button("Remove API key", role: .destructive) { Keychain.visionKey = nil; hasKey = false; online = false; SVSettings.onlineTags = false }
                    } else {
                        SecureField("Google Cloud Vision API key", text: $apiKey)
                        Button("Save key") { Keychain.visionKey = apiKey.trimmingCharacters(in: .whitespaces); apiKey = ""; hasKey = true }.disabled(apiKey.isEmpty)
                    }
                    if !model.index.pendingReview.isEmpty {
                        NavigationLink { ReviewView() } label: { row("star.bubble", "Review Favourites tags", "\(model.index.pendingReview.count) waiting") }
                    }
                } header: { Text("Online tags (optional)") } footer: {
                    Text(SVSettings.onlineStatus.isEmpty ? "Uses your own key (labels, web entities, text). Favourites are never changed without your review. The key is kept in the iPhone Keychain and never backed up." : SVSettings.onlineStatus)
                }
                Section {
                    Button { makeBackup() } label: { row("externaldrive.badge.icloud", "Back up vault…", SVSettings.lastBackup.map { "Last: " + $0.formatted(date: .abbreviated, time: .shortened) }) }
                    Button { restoring = true } label: { row("arrow.down.doc", "Restore / merge a backup…", nil) }
                    Button { Task { model.show(await PhotosExport.export(model.stickers(.favourites, query: "")), symbol: "photo.fill") } } label: { row("photo.on.rectangle.angled", "Export Favourites to Photos", nil) }
                    Button { Task { model.show(await PhotosExport.export(model.index.items), symbol: "photo.fill") } } label: { row("photo.stack", "Export all to Photos", "\(model.index.items.count)") }
                } header: { Text("Backup & export") } footer: {
                    Text("Back up saves one .zip (stickers, folders, tags, Favourites, Recent, settings). Choose Google Drive in the Files picker to keep it in Drive. Restoring merges: newest change wins, deletes are kept.")
                }
                Section("About") {
                    LabeledContent("Version", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                    LabeledContent("Stickers", value: "\(model.index.items.count) in \(model.index.folders.count + 1) folders")
                    LabeledContent("Keyboard sharing", value: AppGroup.isShared ? "On" : "Off — reinstall with SideStore/iloader")
                    LabeledContent("Made for", value: "Bright · Designer")
                }
            }
            .scrollContentBackground(.hidden).background(Color.bg.ignoresSafeArea())
            .navigationTitle("Settings")
            .fileExporter(isPresented: $exporting, document: backup, contentType: .zip, defaultFilename: "StickerVault-backup-\(Date().formatted(.iso8601.year().month().day()))") { r in
                if case .success = r { SVSettings.lastBackup = Date(); model.show("Backup saved") } else if case .failure(let e) = r { model.show(e.localizedDescription, symbol: "exclamationmark.circle.fill") }
            }
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.zip]) { r in restore(r) }
        }
    }

    var keyboardStatus: String {
        let d = AppGroup.defaults
        guard d.object(forKey: "kbSeen") != nil else { return "Not used yet" }
        return d.bool(forKey: "kbFullAccess") ? "Ready" : "Needs Full Access"
    }

    func row(_ symbol: String, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundColor(.brand).frame(width: 28)
            Text(title).foregroundColor(.textPrimary)
            Spacer()
            if let d = detail { Text(d).font(.callout).foregroundColor(.textSecondary) }
        }
    }

    func makeBackup() {
        model.busy = "Packing backup…"
        Task.detached {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("StickerVault-backup.zip")
            try? FileManager.default.removeItem(at: url)
            let ok = (try? VaultStore.shared.writeBackup(to: url)) != nil
            await MainActor.run {
                model.busy = nil
                if ok { backup = BackupFile(url: url); exporting = true } else { model.show("Backup failed", symbol: "exclamationmark.circle.fill") }
            }
        }
    }

    func restore(_ r: Result<URL, Error>) {
        guard case .success(let u) = r else { return }
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u) else { return }
        do { let n = try VaultStore.shared.restoreBackup(d); model.show("Restored \(n) new sticker\(n == 1 ? "" : "s")"); model.runOfflineTags() }
        catch { model.show("That file isn't a Sticker Vault backup", symbol: "exclamationmark.circle.fill") }
    }
}

struct ReviewView: View {
    @EnvironmentObject var model: AppModel
    @State private var picked = Set<String>()
    var body: some View {
        List {
            Section { Text("Online tagging found new tags for these Favourites. Nothing changes until you approve.").font(.callout).foregroundColor(.textSecondary) }
            ForEach(model.index.pendingReview) { p in
                if let s = model.index.items.first(where: { $0.id == p.stickerId }) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: picked.contains(p.id) ? "checkmark.circle.fill" : "circle").foregroundColor(.brand).font(.system(size: 22))
                        StickerCell(sticker: s, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Before: " + p.before.joined(separator: ", ")).font(.caption).foregroundColor(.textSecondary)
                            Text("Adds: " + p.after.filter { !p.before.contains($0) }.joined(separator: ", ")).font(.caption.weight(.semibold)).foregroundColor(.brandDeep)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if picked.contains(p.id) { picked.remove(p.id) } else { picked.insert(p.id) } }
                }
            }
        }
        .navigationTitle("Review tags")
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Skip all") { apply(nil, approve: false) }
                Spacer()
                Button("Approve picked") { apply(picked, approve: true) }.disabled(picked.isEmpty)
                Button("Approve all") { apply(nil, approve: true) }.buttonStyle(PrimaryButton())
            }.padding().background(.ultraThinMaterial)
        }
    }

    func apply(_ ids: Set<String>?, approve: Bool) {
        VaultStore.shared.mutate { i in
            let chosen = i.pendingReview.filter { ids == nil || ids!.contains($0.stickerId) }
            if approve {
                for p in chosen { if let k = i.items.firstIndex(where: { $0.id == p.stickerId }) { i.items[k].onlineTags = p.after; i.items[k].modifiedAt = Date() } }
            }
            i.pendingReview.removeAll { p in chosen.contains { $0.stickerId == p.stickerId } }
        }
        NotificationCenter.default.post(name: VaultStore.localChange, object: nil)
        picked = []
    }
}

struct KeyboardSetupView: View {
    var body: some View {
        List {
            Section("Turn it on (once)") {
                step(1, "Open Settings › General › Keyboard › Keyboards.")
                step(2, "Add New Keyboard… › Sticker Vault.")
                step(3, "Tap Sticker Vault › switch on Allow Full Access › Allow.")
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            }
            Section("Why Full Access?") {
                Text("iOS only lets a keyboard put a sticker on the clipboard (and vibrate) with Full Access. Sticker Vault never sends what you type anywhere: it has no network code in the keyboard, and learned words stay on this iPhone.")
                    .font(.callout).foregroundColor(.textSecondary)
            }
            Section("Using it") {
                step(1, "In any app, hold 🌐 (or tap it) to switch to Sticker Vault.")
                step(2, "Toolbar: Stickers · Recent · Favourites · Search · Clipboard · Emoji · ABC.")
                step(3, "Hold space and slide to move the cursor. Hold a letter for accents or its number.")
            }
        }.navigationTitle("Keyboard")
    }
    func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.callout.weight(.bold)).foregroundColor(.onBrand).frame(width: 24, height: 24).background(Circle().fill(Color.brand))
            Text(t)
        }
    }
}

struct SnapchatGuide: View {
    var body: some View {
        List {
            Section("Send from the keyboard (fastest)") {
                Text("1. Open a Snapchat chat and switch to the Sticker Vault keyboard.\n2. Hold a sticker until the gold ring fills (or double-tap / tap, per Settings).\n3. Tap and hold the message box › Paste › send.")
            }
            Section("Share from the app") {
                Text("Open a sticker › Share › Snapchat › pick friends. Animated WebPs are always shared as their GIF copy.")
            }
            Section("Keep them in Snapchat's own sticker drawer") {
                Text("1. Settings › Export Favourites to Photos (album “Sticker Vault”).\n2. In Snapchat: chat › 🙂 Stickers › ✂︎ › New Sticker › pick from the album › Save Sticker.\nOne at a time (about 5 s each). Animated ones need Snapchat+ (trim to ≤ 5 s); otherwise they save as a still.")
            }
            Section("If a GIF arrives as a still picture") {
                Text("Some apps only take the first frame when pasting. Use Share instead, or switch off “Animated stickers paste as GIF”.")
            }
        }
        .font(.callout).navigationTitle("Snapchat")
    }
}
