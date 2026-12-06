import SwiftUI
import PhotosUI
import _PhotosUI_SwiftUI
import UniformTypeIdentifiers

enum ScreenKind { case vault, favourites, recent }

struct VaultScreen: View {
    let kind: ScreenKind
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var folder: String?? = .none          // .none = All, .some(nil) = Default
    @State private var detail: Sticker?
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var renaming: Folder?
    @State private var moveSheet = false
    @State private var shareItems: [Any]?
    @State private var wifiPick: SharePick?
    @Namespace private var glassNS

    var title: String { kind == .vault ? "Sticker Vault" : kind == .favourites ? "Favourites" : "Recent" }

    var scope: VaultScope {
        switch kind {
        case .favourites: return .favourites
        case .recent: return .recent
        case .vault: if let f = folder { return .folder(f) } else { return .all }
        }
    }

    var items: [Sticker] { model.stickers(scope, query: query) }

    var body: some View {
        withDialogs(withPickers(navigation))
    }

    var navigation: some View {
        NavigationStack {
            GeometryReader { geo in grid(geo) }
            .background(Color.bg.ignoresSafeArea())
            .navigationTitle(title)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search tags")
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        }
    }

    func grid(_ geo: GeometryProxy) -> some View {
        let margin = SVMetrics.margin(for: geo.size.width)
        let cols = max(3, Int((geo.size.width - 2 * margin + SVMetrics.gap) / (SVMetrics.minCell + SVMetrics.gap)))
        let cell = floor((geo.size.width - 2 * margin - CGFloat(cols - 1) * SVMetrics.gap) / CGFloat(cols))
        let list = items
        return ScrollView {
            if kind == .vault { folderChips.padding(.bottom, 4) }
            if !query.isEmpty { tagSuggestions(margin) }
            if list.isEmpty {
                emptyState.frame(height: geo.size.height * 0.7)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: SVMetrics.gap), count: cols), spacing: SVMetrics.gap) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                        gridCell(s, cell).onAppear { ImageCache.shared.prefetch(list, from: i, points: cell) }
                    }
                }
                .padding(.horizontal, margin).padding(.bottom, 96)
                .animation(.sv, value: list.map(\.id))
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    func gridCell(_ s: Sticker, _ cell: CGFloat) -> some View {
        StickerCell(sticker: s, size: cell, selected: selection.contains(s.id), selecting: selecting)
            .onTapGesture { tap(s) }
            .contextMenu { menu(s) } preview: { StickerImage(sticker: s, points: 280).frame(width: 280, height: 280).padding() }
    }

    func withPickers<V: View>(_ v: V) -> some View {
        v.sheet(item: $detail) { s in DetailSheet(sticker: s).environmentObject(model).presentationDetents([.medium, .large]).presentationDragIndicator(.visible) }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 50, matching: .images, preferredItemEncoding: .current)
        .onChange(of: photoItems) { items in loadPhotos(items) }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { r in loadFiles(r) }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) { ShareSheet(items: shareItems ?? []).presentationDetents([.medium, .large]) }
        .sheet(isPresented: Binding(get: { wifiPick != nil }, set: { if !$0 { wifiPick = nil } })) {
            NavigationStack { WiFiSendScreen(initial: wifiPick).environmentObject(model).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { wifiPick = nil } } } }
        }
    }

    func withDialogs<V: View>(_ v: V) -> some View {
        v.alert("New folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { let f = model.store.createFolder(name: folderName); folderName = ""; withAnimation(.sv) { folder = .some(f.id) } }
            Button("Cancel", role: .cancel) { folderName = "" }
        }
        .alert("Rename folder", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Save") { if let f = renaming { model.store.renameFolder(f.id, to: folderName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Move to folder", isPresented: $moveSheet) {
            Button("Default") { model.store.move(Array(selection), to: nil); endSelect() }
            ForEach(model.index.folders) { f in Button(f.name) { model.store.move(Array(selection), to: f.id); endSelect() } }
        }
    }

    static let importTypes: [UTType] = [.gif, .png, .jpeg, .heic, .image, .zip, UTType("org.webmproject.webp") ?? .image,
                                        UTType(filenameExtension: "wastickers") ?? .data]

    // MARK: pieces
    var folderChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            SVGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button { withAnimation(.sv) { folder = .none } } label: { Chip(title: "All", symbol: "square.grid.2x2", selected: folder == .none).svGlassID("all", in: glassNS) }
                        .contextMenu { backupItem("all") }
                    Button { withAnimation(.sv) { folder = .some(nil) } } label: { Chip(title: "Default", selected: folder == .some(nil)).svGlassID("default", in: glassNS) }
                        .contextMenu { backupItem(nil) }
                    ForEach(model.index.folders) { f in
                        Button { withAnimation(.sv) { folder = .some(f.id) } } label: { Chip(title: f.name, selected: folder == .some(f.id)).svGlassID(f.id, in: glassNS) }
                            .contextMenu {
                                backupItem(f.id)
                                Button { folderName = f.name; renaming = f } label: { Label("Rename", systemImage: "pencil") }
                                Button(role: .destructive) { model.store.deleteFolder(f.id); if folder == .some(f.id) { folder = .none } } label: { Label("Delete folder (keeps stickers)", systemImage: "folder.badge.minus") }
                            }
                    }
                    Button { newFolder = true } label: { Chip(title: "New", symbol: "plus", selected: false).svGlassID("new", in: glassNS) }
                }
                .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder func backupItem(_ id: String?) -> some View {
        Button { BackupCenter.shared.backUp(folder: id) } label: {
            Label(id == "all" ? "Back up everything" : "Back up this folder", systemImage: "externaldrive.badge.plus")
        }
    }

    func tagSuggestions(_ margin: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.store.topTags(prefix: query.split(separator: " ").last.map(String.init) ?? ""), id: \.self) { t in
                    Button { var w = query.split(separator: " ").dropLast().map(String.init); w.append(t); query = w.joined(separator: " ") } label: { TagChip(text: t) }
                }
            }.padding(.horizontal, margin)
        }.buttonStyle(.plain).padding(.bottom, 6)
    }

    @ViewBuilder var emptyState: some View {
        if !query.isEmpty { EmptyState(symbol: "magnifyingglass", text: "No stickers tagged “\(query)”.") }
        else if kind == .favourites { EmptyState(symbol: "star", text: "Star stickers you use a lot. They show here and in the keyboard's Favourites tab.") }
        else if kind == .recent { EmptyState(symbol: "clock", text: "Stickers you copy or share show up here.") }
        else { EmptyState(symbol: "square.and.arrow.down", text: "Import GIFs, WebPs and stickers from Photos or Files, or share them here from any app.", button: "Import from Photos") { showPhotos = true } }
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if !items.isEmpty { Button(selecting ? "Done" : "Select") { withAnimation(.sv) { if selecting { endSelect() } else { selecting = true } } } }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            if kind == .vault {
                Menu {
                    Button { showPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
                    Button { showFiles = true } label: { Label("From Files (GIF, WebP, .wastickers)", systemImage: "folder") }
                    Button { pasteImport() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                } label: { Image(systemName: "plus.circle.fill").font(.system(size: 22)).symbolRenderingMode(.hierarchical) }
            }
        }
    }

    var selectionBar: some View {
        HStack(spacing: 24) {
            Text("\(selection.count) selected").font(.callout.weight(.semibold)).foregroundColor(.textSecondary)
            Spacer()
            Button { moveSheet = true } label: { Image(systemName: "folder") }
            Button { Task { let m = await PhotosExport.export(chosen()); model.show(m, symbol: "photo.fill"); endSelect() } } label: { Image(systemName: "photo.badge.plus") }
            Button { wifiPick = .selected(Array(selection)) } label: { Image(systemName: "wifi") }
            Button { shareItems = chosen().map { model.store.shareURL($0) } } label: { Image(systemName: "square.and.arrow.up") }
            Button(role: .destructive) { model.store.delete(Array(selection)); endSelect() } label: { Image(systemName: "trash") }.foregroundColor(.danger)
        }
        .font(.system(size: 20)).disabled(selection.isEmpty)
        .padding(.horizontal, 20).padding(.vertical, 14)
        .svGlass(Capsule(), interactive: true)
        .padding(.horizontal, 12).padding(.bottom, 6)
        .svGlassTransition()
    }

    @ViewBuilder func menu(_ s: Sticker) -> some View {
        Button { model.copy(s) } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button { shareItems = [model.store.shareURL(s)]; model.store.markUsed(s.id) } label: { Label("Share…", systemImage: "square.and.arrow.up") }
        Button { model.store.toggleFavourite(s.id); model.haptic() } label: { Label(s.favourite ? "Remove from Favourites" : "Add to Favourites", systemImage: s.favourite ? "star.slash" : "star") }
        Button { model.autoTag(s) } label: { Label("Auto-tag", systemImage: "sparkles") }
        Button { selection = [s.id]; moveSheet = true } label: { Label("Move to…", systemImage: "folder") }
        Button(role: .destructive) { model.store.delete([s.id]) } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: actions
    func chosen() -> [Sticker] { items.filter { selection.contains($0.id) } }
    func endSelect() { withAnimation(.sv) { selecting = false; selection = [] } }
    func tap(_ s: Sticker) {
        if selecting { if selection.contains(s.id) { selection.remove(s.id) } else { selection.insert(s.id) }; UISelectionFeedbackGenerator().selectionChanged() }
        else { detail = s }
    }
    var targetFolder: String? { if case .some(let f) = folder { return f }; return nil }

    func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let f = targetFolder
        Task {
            var out: [(Data, String?)] = []
            for it in items { if let d = try? await it.loadTransferable(type: Data.self) { out.append((d, nil)) } }
            photoItems = []
            model.importItems(out, folder: f)
        }
    }

    func loadFiles(_ r: Result<[URL], Error>) {
        guard case .success(let urls) = r else { return }
        var out: [(Data, String?)] = []
        for u in urls {
            let ok = u.startAccessingSecurityScopedResource()
            if let d = try? Data(contentsOf: u) { out.append((d, u.lastPathComponent)) }
            if ok { u.stopAccessingSecurityScopedResource() }
        }
        model.importItems(out, folder: targetFolder)
    }

    func pasteImport() {
        let pb = UIPasteboard.general
        var out: [(Data, String?)] = []
        for item in pb.items { for (k, v) in item where UTType(k)?.conforms(to: .image) == true { if let d = v as? Data { out.append((d, nil)); break } else if let i = v as? UIImage, let d = i.pngData() { out.append((d, nil)); break } } }
        if out.isEmpty { model.show("Nothing to paste — copy an image first", symbol: "exclamationmark.circle.fill") } else { model.importItems(out, folder: targetFolder) }
    }
}
