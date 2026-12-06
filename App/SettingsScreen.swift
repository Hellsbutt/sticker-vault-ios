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
    @State private var animPrev = SVSettings.animatePreviews
    @State private var autoTagNew = SVSettings.autoTagNew
    @State private var emotion = SVSettings.emotionTags
    @State private var clipSeconds = SVSettings.clipSeconds
    @State private var holdSend = SVSettings.holdSend
    @State private var doubleTapGap = SVSettings.doubleTapGap
    @State private var emotionBudget = SVSettings.emotionBudgetMin
    @State private var detailed = SVSettings.detailedTags
    @ObservedObject private var center = BackupCenter.shared
    @State private var online = SVSettings.onlineTags
    @State private var wifiOnly = SVSettings.wifiOnly
    @State private var apiKey = ""
    @State private var hasKey = Keychain.visionKey != nil
    @State private var restoring = false
    @State private var docZips: [DocZip] = []
    @State private var confirmZip: DocZip?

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
                    TimeSlider(title: "Hold duration", value: $holdSend, range: SendGesture.holdRange, step: SendGesture.holdStep,
                               format: { String(format: "%.2g s", $0) }, presets: SendGesture.holdPresets.map { (String(format: "%.2g s", $0), $0) })
                        .onChange(of: holdSend) { SVSettings.holdSend = $0 }
                    TimeSlider(title: "Double-tap window", value: $doubleTapGap, range: SendGesture.doubleTapRange, step: SendGesture.doubleTapStep,
                               format: { String(format: "%.2g s", $0) }, presets: SendGesture.doubleTapPresets.map { (String(format: "%.2g s", $0), $0) })
                        .onChange(of: doubleTapGap) { SVSettings.doubleTapGap = $0 }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Clipboard timer")
                            Spacer()
                            Text(ClipTimer.sliderPinned(clipSeconds) ? ClipTimer.title(clipSeconds) : (clipSeconds == 0 ? "Off" : "\(clipSeconds) s"))
                                .foregroundColor(.secondary).monospacedDigit()
                        }
                        Picker("Clipboard timer", selection: $clipSeconds) {
                            ForEach(ClipTimer.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden().pickerStyle(.segmented)
                        .onChange(of: clipSeconds) { if ClipTimer.preset(for: $0) != nil { SVSettings.clipSeconds = $0 } }
                        // 0…30 s slider. A preset longer than 30 s pins the thumb at 30 and the label shows the preset.
                        Slider(value: Binding(
                            get: { Double(ClipTimer.sliderValue(clipSeconds)) },
                            set: { clipSeconds = Int($0.rounded()); SVSettings.clipSeconds = clipSeconds }
                        ), in: 0...Double(ClipTimer.sliderMax), step: 1)
                        if clipSeconds == 0 {
                            Text("Copied stickers stay on the clipboard until you copy something else. No zoom countdown.")
                                .font(.caption).foregroundColor(.secondary)
                        } else if ClipTimer.sliderPinned(clipSeconds) {
                            Text("Slider goes to 30 s · using \(ClipTimer.title(clipSeconds)). Drag to pick 0–30 s.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle("Animate previews", isOn: $animPrev).onChange(of: animPrev) { SVSettings.animatePreviews = $0 }
                    Toggle("Animated stickers paste as GIF", isOn: $animGIF).onChange(of: animGIF) { SVSettings.animatedAsGIF = $0 }
                    Toggle("Haptics", isOn: $haptics).onChange(of: haptics) { SVSettings.haptics = $0 }
                } header: { Text("Sending") } footer: { Text("Hold: the ring draws as you hold and copies at the hold duration (default 1.5 s). Double tap: first tap draws half the ring; the second within the window copies. When the clipboard timer is on, the copied sticker zooms up and the ring counts down, then the clipboard is cleared (only if it still holds that sticker). 0 s skips the zoom and leaves the sticker on the clipboard. Tap the zoom to close it early. iOS keyboards can't drop images into chats, so you paste once it's copied. Turn off GIF if an app only shows a still frame.") }
                Section {
                    Button { BackupCenter.shared.autoTag(all: true) } label: {
                        row("sparkles", "Auto-tag all untagged", model.untaggedCount > 0 ? "\(model.untaggedCount) waiting" : "All done")
                    }.disabled(center.isTagging || center.running != nil)
                    Button { BackupCenter.shared.autoTag(retag: true, all: true) } label: { row("arrow.triangle.2.circlepath", "Re-tag everything", nil) }
                        .disabled(center.isTagging || center.running != nil)
                    Toggle("Auto-tag new imports", isOn: $autoTagNew).onChange(of: autoTagNew) { SVSettings.autoTagNew = $0 }
                    Toggle("Emotion tags (Apple Intelligence)", isOn: $emotion).onChange(of: emotion) { SVSettings.emotionTags = $0 }
                    if emotion {
                        TimeSlider(title: "Emotion-tag time cap", value: Binding(
                            get: { Double(emotionBudget) },
                            set: { emotionBudget = Int($0.rounded()); SVSettings.emotionBudgetMin = emotionBudget }
                        ), range: Double(EmotionBudget.range.lowerBound)...Double(EmotionBudget.range.upperBound), step: 1,
                                   format: { EmotionBudget.title(Int($0.rounded())) },
                                   presets: EmotionBudget.presets.map { (EmotionBudget.title($0), Double($0)) })
                    }
                    if DetailedTagger.isBundled {
                        Toggle("Detailed tags (explicit & style)", isOn: $detailed).onChange(of: detailed) { SVSettings.detailedTags = $0 }
                    }
                } header: { Text("Offline tags") } footer: {
                    Text("Tags come from the picture, words on it, faces and animals, using the iPhone's own Vision engine. Nothing leaves the phone. " + (DetailedTagger.isBundled ? "Detailed tags add a rating (safe, suggestive or explicit) plus acts, outfits, poses and art style from two on-device taggers (JoyTag and WD v3); tags that suggest a minor are never added, and such stickers get no detailed tags at all. The first run prepares the models once (about a minute). " : "") + "It runs several stickers at a time, backs off when the phone gets warm, and keeps what's finished if you cancel. Your own tags and removed tags are never changed. " + (EmotionLM.unavailableReason.map { "Emotion tags are off here: \($0)" } ?? "Apple Intelligence adds up to 6 emotion/meme tags like laughing or sarcastic (up to the time cap per run (default 8 minutes); run again to continue)."))
                }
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
                    NavigationLink { WiFiSendScreen() } label: { row("wifi", "Share over Wi-Fi", "All, Favourites or selected") }
                    NavigationLink { WiFiReceiveScreen() } label: { row("arrow.down.circle", "Receive over Wi-Fi", "Nearby or QR") }
                } header: { Text("Wi-Fi") } footer: { Text("Send stickers to a friend on the same Wi-Fi — iPhone or Android. They merge into the other vault; stickers already there, and their tags and Favourites, are never overwritten. A 6-digit code (or the QR) keeps the transfer just between you. Stay on the same network; no internet is used.") }
                Section {
                    Button { BackupCenter.shared.export() } label: { row("externaldrive.badge.icloud", "Export backup…", SVSettings.lastBackup.map { "Last: " + $0.formatted(date: .abbreviated, time: .shortened) }) }
                    Button { restoring = true } label: { row("arrow.down.doc", "Restore / merge a backup…", nil) }
                    ForEach(docZips) { z in
                        Button { confirmZip = z } label: { row("doc.zipper", "Restore " + z.url.lastPathComponent, BackupPlanner.formatSize(z.size)) }
                    }
                    Button { Task { model.show(await PhotosExport.export(model.stickers(.favourites, query: "")), symbol: "photo.fill") } } label: { row("photo.on.rectangle.angled", "Export Favourites to Photos", nil) }
                    Button { Task { model.show(await PhotosExport.export(model.index.items), symbol: "photo.fill") } } label: { row("photo.stack", "Export all to Photos", "\(model.index.items.count)") }
                } header: { Text("Backup & export") } footer: {
                    Text("Export asks what to back up (Favourites, any folder, or Everything), as one file or one file per folder. It keeps going in the background with progress and Cancel. Backups open on Android 3.2.1 too. Choose Google Drive in Files to keep them in Drive. Restoring merges: newest change wins; only an Everything backup carries deletions. Restores of any size run in the background with progress and Cancel. Zips put in Files › On My iPhone › Sticker Vault show up here for one-tap restore.")
                }
                Section {
                    Button { ThemeModel.shared.showAppearance = true } label: { row("paintpalette", "Appearance", "Theme · Halo · Glass") }
                    NavigationLink { AboutScreen() } label: { row("info.circle", "About", (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " (" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") + ")") }
                } footer: { Text(Credits.madeBy) }
            }
            .scrollContentBackground(.hidden).background(Color.bg.ignoresSafeArea())
            .navigationTitle("Settings")
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.zip]) { r in restore(r) }
            .onAppear(perform: scanDocuments)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in scanDocuments() }
            .confirmationDialog(confirmZip.map { "Restore \($0.url.lastPathComponent)?" } ?? "", isPresented: Binding(get: { confirmZip != nil }, set: { if !$0 { confirmZip = nil } }), titleVisibility: .visible) {
                Button("Restore / merge") { if let z = confirmZip { confirmZip = nil; BackupCenter.shared.restore(z.url) } }
                Button("Cancel", role: .cancel) { confirmZip = nil }
            } message: { Text("Merges it into your vault (\(BackupPlanner.formatSize(confirmZip?.size ?? 0))). Nothing you have is removed unless it's an Everything backup with newer deletions.") }
        }
    }

    struct DocZip: Identifiable { let url: URL; let size: Int64; var id: String { url.path } }

    /// Zips in the app's own Documents folder (Files › On My iPhone › Sticker Vault, or copied in over USB).
    func scanDocuments() {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            var found: [DocZip] = []
            for dir in [docs, docs.appendingPathComponent("Inbox")] {
                let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
                for u in urls where u.pathExtension.lowercased() == "zip" {
                    let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard v?.isRegularFile == true else { continue }
                    found.append(DocZip(url: u, size: Int64(v?.fileSize ?? 0)))
                }
            }
            let sorted = found.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
            await MainActor.run { docZips = sorted }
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

    func restore(_ r: Result<URL, Error>) {
        guard case .success(let u) = r else { return }
        BackupCenter.shared.restore(u)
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
                Button("Approve all") { apply(nil, approve: true) }.svProminentButton()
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
                Text("1. Open a Snapchat chat and switch to the Sticker Vault keyboard.\n2. Hold a sticker until the burgundy ring fills (or double-tap / tap, per Settings).\n3. Tap and hold the message box › Paste › send.")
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

/// A labelled slider with optional preset chips, used for every time-related setting.
struct TimeSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var format: (Double) -> String
    var presets: [(String, Double)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundColor(.secondary).monospacedDigit()
            }
            if !presets.isEmpty {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.1) { p in
                        Button(p.0) { value = p.1 }
                            .buttonStyle(.bordered)
                            .tint(abs(value - p.1) < step / 2 ? Color.brand : Color.secondary)
                            .controlSize(.small)
                    }
                }
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}
