import SwiftUI
import UIKit
import UniformTypeIdentifiers
import BackgroundTasks

/// v3.1 backups (parity with Android 3.2.1): always ask what to back up → where (Files folder or Share) → stream
/// the zip(s) in the background with progress + Cancel, verify each file is bigger than 0 B, show the real error.
@MainActor
final class BackupCenter: ObservableObject {
    static let shared = BackupCenter()

    enum Destination { case folder(URL), share }
    struct Running: Equatable {
        var done = 0, total = 0
        var job = "", jobIndex = 1, jobCount = 1
        var cancelling = false
        var restoring = false                       // restore: done/total are MB
        var tagging = false                         // auto-tag: done/total are stickers
        var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }
    struct Finished: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var files: [URL] = []
        var failed = false
    }

    @Published var picker: BackupScope?             // shows the scope picker
    @Published var askDestination: BackupScope?     // shows Save to Files / Share
    @Published var folderPickFor: BackupScope?      // shows the Files folder picker
    @Published var running: Running?
    @Published var finished: Finished?
    @Published var shareFiles: [URL]?

    private var cancelFlag = CancelFlag()
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var continued: AnyObject?               // BGContinuedProcessingTask on iOS 26

    /// Settings › Backup & export › Export backup… — always opens the picker first. Favourites is the default.
    func export() { picker = .favouritesOnly() }
    /// Folder chip › Back up this folder (nil = Default; "all" = Everything).
    func backUp(folder: String?) { askDestination = folder == "all" ? .everythingScope() : .folder(folder) }

    func choose(_ scope: BackupScope, share: Bool) {
        picker = nil
        if share { start(scope, to: .share) } else { folderPickFor = scope }
    }

    func folderPicked(_ url: URL?) {
        guard let scope = folderPickFor else { return }
        folderPickFor = nil
        if let u = url { start(scope, to: .folder(u)) }
    }

    func cancel() { cancelFlag.set(); running?.cancelling = true }

    // MARK: auto-tag (v3.1.3: on-device Vision + optional Apple Intelligence, batch in the background)
    @Published private(set) var tagWorking = false
    var isTagging: Bool { tagWorking }

    /// Tags stickers that have no on-device tags yet (or everything when `retag`). `quiet`: small runs after an import show no card.
    /// `all`: also run the Apple Intelligence phase over the whole vault (Settings button); otherwise only on the stickers just tagged.
    func autoTag(retag: Bool = false, quiet: Bool = false, all: Bool = false) {
        guard !tagWorking else { if !quiet { AppModel.shared.show("Tagging is already running", symbol: "sparkles") }; return }
        if !quiet && running != nil { finished = Finished(title: "Something is already running", message: "Wait for it to finish or cancel it.", failed: true); return }
        let todo = TagBatch.todo(VaultStore.shared.index().items, retagAll: retag).map(\.id)
        let refine = SVSettings.emotionTags
        guard !todo.isEmpty || (all && refine) else { if !quiet { AppModel.shared.show("Every sticker is already tagged", symbol: "sparkles") }; return }
        if retag { RefinedSet.clear() }
        tagWorking = true
        cancelFlag = CancelFlag()
        let flag = cancelFlag
        if !quiet {
            running = Running(done: 0, total: max(todo.count, 1), job: "Starting…", tagging: true)
            beginBackground(total: todo.count, title: "Tagging stickers")
        }
        Task.detached(priority: .utility) {
            let sum = await AutoTagEngine.run(ids: todo, refine: refine, refineAll: all, flag: flag) { d, t, phase in
                DispatchQueue.main.async { if BackupCenter.shared.running != nil { BackupCenter.shared.update(done: d, total: max(t, 1), job: phase) } }
            }
            await MainActor.run { self.finishTagging(sum, quiet: quiet) }
        }
    }

    private func finishTagging(_ s: AutoTagEngine.Summary, quiet: Bool) {
        let wasRunning = running != nil
        running = nil; tagWorking = false
        if wasRunning { endBackground(success: !s.cancelled) }
        AppModel.shared.reload()
        AppModel.shared.runOnlineTags()
        let mins = s.elapsed >= 90 ? "\(Int((s.elapsed / 60).rounded())) min" : "\(Int(s.elapsed.rounded())) s"
        var msg = "\(s.tagged) sticker\(s.tagged == 1 ? "" : "s") tagged on this iPhone in \(mins)."
        if SVSettings.emotionTags {
            if s.lm { msg += " Apple Intelligence added emotion tags to \(s.refined). It works for up to 8 minutes per run — run Auto-tag again to continue." }
            else if let r = s.lmReason { msg += " Emotion tags skipped: " + r }
        }
        if s.cancelled { finished = Finished(title: "Tagging stopped", message: "Everything finished so far was kept. " + msg); return }
        if quiet { return }
        AppModel.shared.show("Tagged \(s.tagged) sticker\(s.tagged == 1 ? "" : "s")", symbol: "sparkles")
        finished = Finished(title: "Auto-tag finished", message: msg)
    }

    // MARK: restore (v3.1 build 3: streams any size / ZIP64 straight into the vault)
    /// Restores a backup zip in the background with progress + Cancel. `url` may be security-scoped (Files picker)
    /// or a plain file in the app's Documents folder.
    func restore(_ url: URL) {
        guard running == nil else { finished = Finished(title: "Something is already running", message: "Wait for the current backup or restore to finish, or cancel it.", failed: true); return }
        running = Running(done: 0, total: 0, job: url.lastPathComponent, restoring: true)
        cancelFlag = CancelFlag()
        let flag = cancelFlag
        beginBackground(total: 0, title: "Restoring stickers")
        Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var lastTick = Date.distantPast
            let result: Result<BackupRestore.Result, Error> = Result {
                try VaultStore.shared.restoreBackup(from: url) { done, total in
                    if Date().timeIntervalSince(lastTick) > 0.15 {
                        lastTick = Date()
                        let d = Int(done >> 20), t = Int(max(total >> 20, 1))
                        DispatchQueue.main.async { BackupCenter.shared.update(done: d, total: t) }
                    }
                    return !flag.isSet
                }
            }
            await MainActor.run { self.finishRestore(result, name: url.lastPathComponent) }
        }
    }

    private func finishRestore(_ r: Result<BackupRestore.Result, Error>, name: String) {
        running = nil
        switch r {
        case .success(let x):
            endBackground(success: true)
            AppModel.shared.show("Restored \(x.added) new sticker\(x.added == 1 ? "" : "s")")
            finished = Finished(title: "Restore finished", message: "\(x.added) new sticker\(x.added == 1 ? "" : "s") (\(BackupPlanner.formatSize(Int64(x.bytes)))) merged from \(name). Stickers you already had were kept; newest changes win." + (x.skipped > 0 ? "\n\n\(x.skipped) damaged file\(x.skipped == 1 ? " was" : "s were") skipped, so \(x.skipped == 1 ? "its sticker" : "those stickers") weren't added. First problem: \(x.firstError ?? "unknown")" : ""))
            AppModel.shared.runOfflineTags()
        case .failure(let e):
            endBackground(success: false)
            if e is ZipReader.Cancelled { AppModel.shared.show("Restore cancelled — nothing changed", symbol: "xmark.circle.fill"); return }
            finished = Finished(title: "Restore failed", message: Self.describe(e) + "\nNothing in your vault was changed.", failed: true)
        }
    }

    // MARK: run
    func start(_ scope: BackupScope, to dest: Destination) {
        guard running == nil else { finished = Finished(title: "A backup is already running", message: "Wait for it to finish or cancel it.", failed: true); return }
        let store = VaultStore.shared
        let idx = store.index()
        let jobs = BackupPlanner.jobs(scope, index: idx)
        guard !jobs.isEmpty, jobs.contains(where: { !$0.itemIds.isEmpty }) else {
            finished = Finished(title: "Nothing to back up", message: "The stickers you picked are empty.", failed: true); return
        }
        let total = jobs.reduce(0) { $0 + $1.itemIds.count }
        running = Running(done: 0, total: total, job: jobs[0].label, jobIndex: 1, jobCount: jobs.count)
        cancelFlag = CancelFlag()
        let flag = cancelFlag
        beginBackground(total: total, title: "Backing up stickers")

        Task.detached(priority: .userInitiated) {
            let outcome = await Self.run(jobs: jobs, index: idx, dest: dest, total: total, flag: flag)
            await MainActor.run { self.finish(outcome, dest: dest) }
        }
    }

    struct Outcome: Sendable {
        var files: [URL] = []
        var bytes: UInt64 = 0
        var stickers = 0
        var skipped = 0
        var error: String?
        var cancelled = false
    }

    nonisolated static func run(jobs: [BackupJob], index: VaultIndex, dest: Destination, total: Int, flag: CancelFlag) async -> Outcome {
        var out = Outcome()
        let fm = FileManager.default
        var dir: URL
        var scoped = false
        switch dest {
        case .folder(let u): dir = u; scoped = u.startAccessingSecurityScopedResource()
        case .share:
            dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // Free-space check for the temporary copy that the share sheet hands over.
            let need = jobs.reduce(Int64(0)) { acc, j in acc + j.itemIds.compactMap { id in index.items.first { $0.id == id } }.reduce(0) { $0 + VaultStore.shared.backupSize($1) } }
            if let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
               free < need + 50_000_000 {
                out.error = "Not enough free space: the backup needs about \(BackupPlanner.formatSize(need)), \(BackupPlanner.formatSize(free)) free. Use Save to Files on another location, or pick fewer folders."
                return out
            }
        }
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        var doneBefore = 0
        var lastTick = Date.distantPast
        for (n, job) in jobs.enumerated() {
            let startDone = doneBefore
            await MainActor.run { BackupCenter.shared.update(done: startDone, job: job.label, jobIndex: n + 1, jobCount: jobs.count) }
            let url = uniqueURL(dir, job.fileName)
            let base = doneBefore
            do {
                let sink = try FileSink(url: url)
                let r: BackupWriter.Result
                do {
                    r = try VaultStore.shared.writeBackup(job: job, index: index, to: sink) { done, _ in
                        if Date().timeIntervalSince(lastTick) > 0.1 {
                            lastTick = Date()
                            let d = base + done
                            DispatchQueue.main.async { BackupCenter.shared.update(done: d) }
                        }
                        return !flag.isSet
                    }
                    try sink.close()
                } catch { try? sink.close(); throw error }
                let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
                guard size > 0 else { throw BackupFailure("\(url.lastPathComponent) was saved as 0 B. Nothing was written to the destination — try another folder or Share.") }
                out.files.append(url); out.bytes += size; out.stickers += r.stickers; out.skipped += r.skipped
                doneBefore += job.itemIds.count
            } catch {
                try? fm.removeItem(at: url)
                if error is BackupWriter.Cancelled { out.cancelled = true } else { out.error = describe(error) }
                return out
            }
        }
        return out
    }

    nonisolated static func uniqueURL(_ dir: URL, _ name: String) -> URL {
        var u = dir.appendingPathComponent(name), n = 2
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\(base)-\(n).\(ext)"); n += 1 }
        return u
    }

    /// The real error, including the underlying POSIX / Cocoa reason, not a generic "failed".
    nonisolated static func describe(_ e: Error) -> String {
        let ns = e as NSError
        var s = e.localizedDescription
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError { s += " (\(u.localizedDescription), \(u.domain) \(u.code))" }
        else if !(e is LocalizedError) && !(e is BackupFailure) { s += " (\(ns.domain) \(ns.code))" }
        return s
    }

    func update(done: Int, total: Int? = nil, job: String? = nil, jobIndex: Int? = nil, jobCount: Int? = nil) {
        guard var r = running else { return }
        r.done = done
        if let t = total { r.total = t }
        if let j = job { r.job = j }; if let i = jobIndex { r.jobIndex = i }; if let c = jobCount { r.jobCount = c }
        running = r
        reportProgress(done: done, total: r.total, job: r.job)
    }

    private func finish(_ o: Outcome, dest: Destination) {
        running = nil
        endBackground(success: o.error == nil && !o.cancelled)
        if o.cancelled {
            AppModel.shared.show("Backup cancelled", symbol: "xmark.circle.fill")
            if !o.files.isEmpty { finished = Finished(title: "Backup cancelled", message: "\(o.files.count) finished file\(o.files.count == 1 ? " was" : "s were") kept.", files: o.files) }
            return
        }
        if let e = o.error { finished = Finished(title: "Backup failed", message: e, files: o.files, failed: true); return }
        SVSettings.lastBackup = Date()
        let size = BackupPlanner.formatSize(Int64(o.bytes))
        let skipped = o.skipped > 0 ? "\n\(o.skipped) sticker\(o.skipped == 1 ? " was" : "s were") missing on disk and left out." : ""
        switch dest {
        case .share:
            shareFiles = o.files
        case .folder:
            finished = Finished(title: "Backup saved (\(size))",
                                message: "\(o.stickers) sticker\(o.stickers == 1 ? "" : "s") in \(o.files.count) file\(o.files.count == 1 ? "" : "s"): " + o.files.map(\.lastPathComponent).joined(separator: ", ") + skipped,
                                files: o.files)
        }
        AppModel.shared.show("Backup saved (\(size))")
    }

    // MARK: background execution
    /// iOS 26: BGContinuedProcessingTask (system progress UI, keeps going when you leave the app).
    /// Before that, or if the system refuses the request: UIApplication.beginBackgroundTask.
    private func beginBackground(total: Int, title: String) {
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "Sticker Vault " + title) { [weak self] in
            // Out of background time: stop cleanly instead of being killed mid-file.
            self?.cancel()
            self?.endBackground(success: false)
        }
        if #available(iOS 26.0, *) { submitContinued(total: total, title: title) }
    }

    private func endBackground(success: Bool) {
        if #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask {
            t.setTaskCompleted(success: success)
        }
        continued = nil
        if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
    }

    private func reportProgress(done: Int, total: Int, job: String) {
        if #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask {
            t.progress.totalUnitCount = Int64(total)
            t.progress.completedUnitCount = Int64(done)
            let r = running
            if r?.tagging == true {
                t.updateTitle("Tagging stickers", subtitle: "\(done) of \(total) · \(job)")
            } else if r?.restoring == true {
                t.updateTitle("Restoring stickers", subtitle: "\(done) of \(total) MB · \(job)")
            } else {
                t.updateTitle("Backing up stickers", subtitle: "\(done) of \(total) · \(job)")
            }
        }
    }

    /// The wildcard must be listed in Info.plist BGTaskSchedulerPermittedIdentifiers. Sideloading tools that rewrite
    /// the bundle ID make it not match; then we skip it and rely on beginBackgroundTask.
    private static var registeredWildcard: String?
    private static var triedRegister = false

    @available(iOS 26.0, *)
    private func submitContinued(total: Int, title: String) {
        guard let bid = Bundle.main.bundleIdentifier else { return }
        // Derived from the runtime bundle id: iloader/SideStore re-sign as com.bright.stickervault.<TEAMID>, and
        // Info.plist lists both the plain and the team-suffixed wildcard. Use whichever one matches this install.
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let wildcard = permitted.first { $0 == bid + ".backup.*" } ?? bid + ".backup.*"
        if !Self.triedRegister {
            Self.triedRegister = true
            if permitted.contains(wildcard) {
                let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: wildcard, using: nil) { task in
                    DispatchQueue.main.async { BackupCenter.shared.attach(task) }
                }
                if ok { Self.registeredWildcard = wildcard }
            }
        }
        guard let w = Self.registeredWildcard else { return }
        let id = String(w.dropLast()) + UUID().uuidString
        let req = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Starting…")
        req.strategy = .fail
        do { try BGTaskScheduler.shared.submit(req) } catch { /* fall back to beginBackgroundTask, already running */ }
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGTask) {
        guard let t = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
        guard let r = running else { t.setTaskCompleted(success: true); return }
        t.expirationHandler = { DispatchQueue.main.async { BackupCenter.shared.cancel() } }
        continued = t
        reportProgress(done: r.done, total: r.total, job: r.job)
    }
}

struct BackupFailure: Error, LocalizedError {
    let msg: String
    init(_ m: String) { msg = m }
    var errorDescription: String? { msg }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    func set() { lock.lock(); v = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
}

// MARK: UI

/// "What to back up?" — Favourites (default), each folder with counts and sizes, Everything; one file or one per folder.
struct BackupPickerSheet: View {
    @State var scope: BackupScope
    @ObservedObject var center = BackupCenter.shared
    @State private var rows: [BackupRow] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if loading { HStack { ProgressView(); Text("Counting stickers…").foregroundColor(.textSecondary) } }
                    ForEach(rows) { r in
                        Button { toggle(r.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isOn(r.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22)).foregroundStyle(isOn(r.id) ? Color.brand : Color.textSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.label).font(.body.weight(.semibold)).foregroundColor(.textPrimary)
                                    Text("\(r.count) sticker\(r.count == 1 ? "" : "s") · \(BackupPlanner.formatSize(r.bytes))").font(.footnote).foregroundColor(.textSecondary)
                                }
                                Spacer()
                                if r.id == "fav" { Image(systemName: "star.fill").foregroundColor(.accentHalo) }
                            }
                        }
                        .disabled(r.count == 0 && r.id != "all")
                        .opacity(scope.everything && r.id != "all" ? 0.45 : 1)
                    }
                } header: { Text("What to back up") } footer: {
                    Text("Favourites, folder and multi-folder backups hold only those stickers, their tags and Favourites. They never delete anything when restored. Everything also carries deletions and settings.")
                }
                Section {
                    Picker("Files", selection: $scope.onePerFolder) {
                        Text("One file").tag(false)
                        Text("One file per folder").tag(true)
                    }.pickerStyle(.segmented)
                } footer: {
                    Text(scope.onePerFolder ? "Each folder (and Favourites) gets its own sticker-vault-<folder>-date.zip that restores on its own and keeps the folder name." : "Everything you picked goes into one zip.")
                }
                Section {
                    Text(summary).font(.callout.weight(.medium)).foregroundColor(.textPrimary)
                }
            }
            .navigationTitle("Export backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { center.picker = nil } } }
            .safeAreaInset(edge: .bottom) {
                SVGlassContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button { center.choose(scope, share: true) } label: { Label("Share…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                            .svGlassButton().controlSize(.large)
                        Button { center.choose(scope, share: false) } label: { Label("Save to Files…", systemImage: "folder").frame(maxWidth: .infinity) }
                            .svProminentButton()
                    }
                    .disabled(scope.isEmpty || selectedCount == 0)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                }
            }
        }
        .task {
            let r = await Task.detached(priority: .userInitiated) { VaultStore.shared.backupRows() }.value
            rows = r; loading = false
        }
    }

    var selected: [BackupRow] {
        if scope.everything { return rows.filter { $0.id == "all" } }
        return rows.filter { isOn($0.id) }
    }
    var selectedCount: Int {
        if loading { return 1 }
        if scope.everything { return rows.first { $0.id == "all" }?.count ?? 0 }
        return selected.reduce(0) { $0 + $1.count }
    }
    var summary: String {
        let b = selected.reduce(Int64(0)) { $0 + $1.bytes }
        let files = scope.onePerFolder ? (scope.everything ? max(1, rows.filter { $0.id != "fav" && $0.id != "all" && $0.count > 0 }.count) : selected.count) : 1
        return "About \(selectedCount) sticker\(selectedCount == 1 ? "" : "s"), ~\(BackupPlanner.formatSize(b)) · \(files) file\(files == 1 ? "" : "s")"
    }

    func isOn(_ id: String) -> Bool {
        switch id {
        case "all": return scope.everything
        case "fav": return scope.favourites
        case "default": return scope.defaultFolder
        default: return scope.folderIds.contains(id)
        }
    }

    func toggle(_ id: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.sv) {
            switch id {
            case "all": scope.everything.toggle()
            case "fav": scope.everything = false; scope.favourites.toggle()
            case "default": scope.everything = false; scope.defaultFolder.toggle()
            default:
                scope.everything = false
                if let i = scope.folderIds.firstIndex(of: id) { scope.folderIds.remove(at: i) } else { scope.folderIds.append(id) }
            }
        }
    }
}

/// Glass progress card: "Backing up stickers: N of M", file k of n, Cancel.
struct BackupProgressCard: View {
    let r: BackupCenter.Running
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "externaldrive.fill.badge.timemachine").foregroundColor(.brand)
                Text(r.tagging ? "Tagging: \(r.done) of \(r.total)" : r.restoring ? (r.total == 0 ? "Restoring: reading backup…" : "Restoring: \(r.done) of \(r.total) MB") : "Backing up stickers: \(r.done) of \(r.total)").font(.callout.weight(.semibold)).foregroundColor(.textPrimary)
                Spacer()
                Button(r.cancelling ? "Stopping…" : "Cancel") { BackupCenter.shared.cancel() }
                    .svGlassButton().disabled(r.cancelling)
            }
            ProgressView(value: r.fraction).tint(.brand)
            Text(!r.restoring && !r.tagging && r.jobCount > 1 ? "\(r.job) · file \(r.jobIndex) of \(r.jobCount)" : r.job).font(.footnote).foregroundColor(.textSecondary)
        }
        .padding(16)
        .svGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
    }
}

/// Files folder picker (works for one file and for one file per folder).
struct FolderPicker: UIViewControllerRepresentable {
    let done: (URL?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        vc.allowsMultipleSelection = false
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: (URL?) -> Void
        var called = false
        init(done: @escaping (URL?) -> Void) { self.done = done }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { called = true; done(urls.first) }
        func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { called = true; done(nil) }
    }
}

/// Hosts every backup sheet/dialog/overlay at the root so a folder's long-press can start one from anywhere.
struct BackupHost: ViewModifier {
    @ObservedObject var center = BackupCenter.shared
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let r = center.running {
                    BackupProgressCard(r: r).padding(.bottom, 70).svGlassTransition()
                }
            }
            .animation(.sv, value: center.running)
            .sheet(item: Binding(get: { center.picker.map(ScopeBox.init) }, set: { if $0 == nil { center.picker = nil } })) { box in
                BackupPickerSheet(scope: box.scope).presentationDetents([.large]).presentationBackground(.regularMaterial)
            }
            .confirmationDialog("Back up", isPresented: Binding(get: { center.askDestination != nil }, set: { if !$0 { center.askDestination = nil } }), titleVisibility: .visible) {
                Button("Save to Files…") { if let s = center.askDestination { center.askDestination = nil; center.folderPickFor = s } }
                Button("Share…") { if let s = center.askDestination { center.askDestination = nil; center.start(s, to: .share) } }
                Button("Cancel", role: .cancel) { center.askDestination = nil }
            } message: { Text("Pick a folder in Files, or share the zip.") }
            .sheet(isPresented: Binding(get: { center.folderPickFor != nil }, set: { if !$0 { center.folderPicked(nil) } })) {
                FolderPicker { center.folderPicked($0) }.ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { center.shareFiles != nil }, set: { if !$0 { center.shareFiles = nil } })) {
                ShareSheet(items: center.shareFiles ?? []).presentationDetents([.medium, .large])
            }
            .alert(center.finished?.title ?? "", isPresented: Binding(get: { center.finished != nil }, set: { if !$0 { center.finished = nil } })) {
                if let f = center.finished, !f.files.isEmpty, !f.failed { Button("Share") { center.shareFiles = f.files; center.finished = nil } }
                Button("OK", role: .cancel) { center.finished = nil }
            } message: { Text(center.finished?.message ?? "") }
    }
}

struct ScopeBox: Identifiable { let scope: BackupScope; var id: String { (try? String(data: JSONEncoder().encode(scope), encoding: .utf8)) ?? "" } ; init(_ s: BackupScope) { scope = s } }
