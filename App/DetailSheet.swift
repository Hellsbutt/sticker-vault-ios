import SwiftUI

struct DetailSheet: View {
    let sticker: Sticker
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var newTag = ""
    @State private var share = false
    @State private var moving = false
    @State private var starPop = false

    var s: Sticker { model.index.items.first { $0.id == sticker.id } ?? sticker }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: SVMetrics.cardRadius, style: .continuous).fill(Color.surface2)
                    Checker().clipShape(RoundedRectangle(cornerRadius: SVMetrics.cardRadius, style: .continuous))
                    StickerImage(sticker: s, points: 280).padding(16)
                }
                .frame(height: 260).padding(.horizontal, 20).padding(.top, 20)

                HStack(spacing: 12) {
                    action("Copy", "doc.on.doc.fill", primary: true) { model.copy(s) }
                    action("Share", "square.and.arrow.up") { share = true; model.store.markUsed(s.id) }
                    action(s.favourite ? "Starred" : "Star", s.favourite ? "star.fill" : "star") {
                        model.store.toggleFavourite(s.id); model.haptic()
                        starPop = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { starPop = false }
                    }
                    .scaleEffect(starPop ? 1.15 : 1).animation(.spring(response: 0.25, dampingFraction: 0.5), value: starPop)
                    action("Photos", "photo.badge.plus") { Task { model.show(await PhotosExport.export([s]), symbol: "photo.fill") } }
                }
                .padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Tags").font(.headline)
                        Spacer()
                        Text(model.folderName(s.folderId)).font(.caption.weight(.medium)).foregroundColor(.textSecondary)
                        Button("Move") { moving = true }.font(.caption.weight(.semibold))
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(model.tags(s), id: \.self) { t in
                            TagChip(text: t, source: source(of: t), onRemove: t == TagText.normalize(model.folderName(s.folderId)) ? nil : { model.store.removeTag(s.id, t) })
                        }
                    }
                    HStack {
                        TextField("Add a tag", text: $newTag).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit(addTag).padding(.horizontal, 14).padding(.vertical, 10).background(Capsule().fill(Color.surface2))
                        Button(action: addTag) { Image(systemName: "plus.circle.fill").font(.system(size: 28)) }.disabled(newTag.isEmpty)
                    }
                    Button { model.autoTag(s) } label: {
                        if model.taggingIds.contains(s.id) { Label("Tagging on your iPhone…", systemImage: "sparkles") }
                        else { Label(s.offlineTagged ? "Auto-tag again" : "Auto-tag", systemImage: "sparkles") }
                    }
                    .font(.callout.weight(.semibold)).foregroundColor(.brandDeep).disabled(model.taggingIds.contains(s.id))
                    Text("Auto-tag reads the picture, any words on it and faces/animals, fully on this iPhone, and replaces only the “on-device” tags. Your own tags stay. Removed tags never come back when the sticker is re-tagged. Folder name always counts as a tag.")
                        .font(.caption).foregroundColor(.textSecondary)
                }
                .padding(16).background(RoundedRectangle(cornerRadius: SVMetrics.cardRadius, style: .continuous).fill(Color.surface)).padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 6) {
                    info("Format", s.kind.uppercased() + (s.animated ? " · animated" : "") + (s.isWebPWithGIF ? " + GIF copy for Snapchat" : ""))
                    info("Size", "\(s.width) × \(s.height) px")
                    info("Added", s.addedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: SVMetrics.cardRadius, style: .continuous).fill(Color.surface)).padding(.horizontal, 20)

                Button(role: .destructive) { model.store.delete([s.id]); dismiss() } label: { Label("Delete sticker", systemImage: "trash") }
                    .foregroundColor(.danger).padding(.bottom, 24)
            }
        }
        .background(Color.bg.ignoresSafeArea())
        .sheet(isPresented: $share) { ShareSheet(items: [model.store.shareURL(s)]).presentationDetents([.medium, .large]) }
        .confirmationDialog("Move to folder", isPresented: $moving) {
            Button("Default") { model.store.move([s.id], to: nil) }
            ForEach(model.index.folders) { f in Button(f.name) { model.store.move([s.id], to: f.id) } }
        }
    }

    func source(of t: String) -> String? {
        if s.manualTags.contains(t) { return "you" }
        if s.offlineTags.contains(t) { return "on-device" }
        if s.onlineTags.contains(t) { return "online" }
        return "folder"
    }

    func addTag() { model.store.addManualTag(s.id, newTag); newTag = "" }

    func action(_ title: String, _ symbol: String, primary: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                Text(title).font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .foregroundColor(primary ? .onBrand : .brandDeep)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(primary ? Color.brand : Color.brandSoft))
        }
        .buttonStyle(.plain)
    }

    func info(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundColor(.textSecondary); Spacer(); Text(v).multilineTextAlignment(.trailing) }.font(.callout)
    }
}
