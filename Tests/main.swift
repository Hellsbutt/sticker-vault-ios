import Foundation

/// Peak resident memory so far (Linux VmHWM), in bytes.
func peakRSS() -> Int {
    guard let s = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
    for l in s.split(separator: "\n") where l.hasPrefix("VmHWM:") { return (Int(l.split(separator: " ").dropFirst().first ?? "0") ?? 0) * 1024 }
    return 0
}
let bigDec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

// `svtests big <zip>`: restore a huge zip (made by Android's java.util.zip) into an empty temp vault, report peak memory.
if CommandLine.arguments.count >= 3 && CommandLine.arguments[1] == "big" {
    let zipURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let vault = FileManager.default.temporaryDirectory.appendingPathComponent("svbig-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: vault) }
    let before = peakRSS()
    var idx = VaultIndex()
    let t0 = Date()
    let zr = try! ZipReader(url: zipURL)
    let r = try! BackupRestore.restore(zip: zr, decode: { try bigDec.decode(VaultIndex.self, from: $0) }, current: { idx },
                                       commit: { body in body(&idx) }, fileURL: { vault.appendingPathComponent($0) })
    let after = peakRSS()
    let sizes = idx.items.map { ((try? FileManager.default.attributesOfItem(atPath: vault.appendingPathComponent($0.file).path))?[.size] as? NSNumber)?.intValue ?? -1 }
    let zsize = ((try? FileManager.default.attributesOfItem(atPath: zipURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
    print("big: zip \(zsize) B, zip64=\(r.zip64), entries=\(zr.entries.count), added=\(r.added), extracted=\(r.bytes) B, files ok=\(sizes.filter { $0 > 0 }.count)/\(sizes.count), \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    print("big: peak RSS before \(before / 1048576) MB, after \(after / 1048576) MB, growth \((after - before) / 1048576) MB")
    let want = CommandLine.arguments.count >= 4 ? Int(CommandLine.arguments[3]) : nil
    print("big: skipped=\(r.skipped)\(r.firstError.map { " first=" + $0 } ?? "")")
    let ok = r.zip64 && r.added == idx.items.count && r.added > 0 && sizes.allSatisfy { $0 > 0 } && after - before < (64 << 20) + idx.items.count * 4096 && r.skipped == 0 && (want == nil || r.added == want!)
    print(ok ? "big: PASS" : "big: FAIL")
    try? FileManager.default.removeItem(at: vault)      // exit() skips the defer
    exit(ok ? 0 : 1)
}
// `svtests manyprep <manifest.json> <N>`: an Android-sized manifest (N stickers files/m<i>.png) for ZipCompat many.
if CommandLine.arguments.count >= 4 && CommandLine.arguments[1] == "manyprep" {
    let n = Int(CommandLine.arguments[3])!
    var idx = VaultIndex()
    var many: [Sticker] = []
    for i in 0..<n {
        let mod: Date = Date(timeIntervalSince1970: 1_700_000_000 + Double(i))
        let fav: Bool = i % 7 == 0
        let tags: [String] = ["tag\(i % 97)", "cat", "funny"]
        let manual: [String] = i % 5 == 0 ? ["mine"] : []
        let s = Sticker(id: "m\(i)", folderId: nil, file: "m\(i).png", companion: nil, kind: "png", animated: false, hash: "hash-m\(i)", width: 64, height: 64,
                        addedAt: Date(timeIntervalSince1970: 1_700_000_000), modifiedAt: mod, favourite: fav, favouriteAt: Date(timeIntervalSince1970: 0),
                        offlineTags: tags, onlineTags: [], manualTags: manual, removedTags: [], offlineTagged: true, onlineTaggedAt: nil, sourceName: "IMG_\(i).png")
        many.append(s)
    }
    idx.items = many
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
    try! e.encode(idx).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

var failures = 0, passed = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if c { passed += 1 } else { failures += 1; print("FAIL line \(line): \(msg)") } }

// SendGesture (same rules as Android SendGesture.java)
check(SendGesture.holdProgress(0.5) == nil, "no halo before 1 s")
check(SendGesture.holdProgress(1.0) == 0, "halo starts at 1 s")
check(abs(SendGesture.holdProgress(1.25)! - 0.5) < 1e-9, "half at 1.25 s")
check(SendGesture.holdProgress(1.5) == 1 && SendGesture.holdProgress(3) == 1, "send at 1.5 s")
var dt = SendGesture.DoubleTap()
check(!dt.tap("a", at: 0), "first tap arms")
check(dt.tap("a", at: 0.3), "second tap within 0.4 s sends")
check(!dt.tap("a", at: 0.5), "gate resets after send")
check(!dt.tap("b", at: 0.6), "other item re-arms")
check(!dt.tap("b", at: 1.2), "too slow")
check(!dt.tap(nil, at: 1.3) && !dt.tap(nil, at: 1.4), "nil never sends")

// TagText
check(TagText.normalize("  Héllo_World!! ") == "hello world", "normalize: \(TagText.normalize("  Héllo_World!! "))")
check(TagText.ocrWords("THE cat and the CAT 2024 lol!") == ["cat", "lol"], "ocr words: \(TagText.ocrWords("THE cat and the CAT 2024 lol!"))")
let eff = TagText.effective(offline: ["Dog", "cat"], online: ["dog", "animal"], manual: ["funny"], removed: ["cat"], folder: "Memes")
check(eff == ["funny", "dog", "animal", "memes"], "effective tags: \(eff)")
check(TagText.matches(query: "fun do", tags: eff), "multi-word prefix match")
check(!TagText.matches(query: "cat", tags: eff), "removed tag never matches")
check(TagText.matches(query: "", tags: []), "empty query matches all")
check(TagText.score(query: "dog", tags: ["dog", "doge"]) == 4, "score exact+prefix")

// Zip round trip (stored)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("svtest-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
let f1 = tmp.appendingPathComponent("a.gif"); try! Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1, 2, 3]).write(to: f1)
let zurl = tmp.appendingPathComponent("b.zip")
try! Zip.write(entries: [(name: "files/a.gif", url: f1)], extra: [Zip.Entry(name: "m.json", data: Data("{}".utf8))], to: zurl)
let entries = try! Zip.read(Data(contentsOf: zurl))
check(entries.count == 2 && entries[0].name == "m.json" && entries[1].data == (try! Data(contentsOf: f1)), "zip round trip")
check(Zip.crc32(Data("123456789".utf8)) == 0xCBF43926, "crc32 check value")
// Interop: python's zipfile must read our archive
let py = Process(); py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
py.arguments = ["-c", "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(len(z.namelist()))", zurl.path]
let pipe = Pipe(); py.standardOutput = pipe; try! py.run(); py.waitUntilExit()
check(py.terminationStatus == 0 && String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "2", "python reads our zip")
// Interop: read a stored zip made by python
let pz = tmp.appendingPathComponent("p.zip")
let py2 = Process(); py2.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
py2.arguments = ["-c", "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('pack/1.webp', b'RIFF0000WEBPxx'); z.writestr('pack/tray.png', b'x'); z.close()", pz.path]
try! py2.run(); py2.waitUntilExit()
let pe = try! Zip.read(Data(contentsOf: pz))
check(pe.map(\.name) == ["pack/1.webp", "pack/tray.png"] && pe[0].data == Data("RIFF0000WEBPxx".utf8), "read python zip")

// VaultMerge
func st(_ id: String, mod: Double, fav: Bool = false, favAt: Double = 0, hash: String? = nil) -> Sticker {
    Sticker(id: id, folderId: nil, file: id + ".gif", companion: nil, kind: "gif", animated: true, hash: hash ?? "h" + id, width: 1, height: 1,
            addedAt: Date(timeIntervalSince1970: 0), modifiedAt: Date(timeIntervalSince1970: mod), favourite: fav, favouriteAt: Date(timeIntervalSince1970: favAt),
            offlineTags: [], onlineTags: [], manualTags: [], removedTags: [], offlineTagged: false, onlineTaggedAt: nil, sourceName: nil)
}
let now = Date(timeIntervalSince1970: 1_000 + 180 * 86400)
var L = VaultIndex(), R = VaultIndex()
var la = st("a", mod: 10); la.manualTags = ["local"]
var ra = st("a", mod: 20, fav: false, favAt: 5); ra.manualTags = ["remote"]
la.favourite = true; la.favouriteAt = Date(timeIntervalSince1970: 7)
L.items = [la, st("b", mod: 10), st("d", mod: 10, fav: true, favAt: 3)]
R.items = [ra, st("c", mod: 10), st("b", mod: 5), st("dup", mod: 1, hash: "hb"), st("d", mod: 10, fav: false, favAt: 3), st("e", mod: 10)]
R.tombstones = ["b": Date(timeIntervalSince1970: 1_000 + 179 * 86400)]
L.tombstones = ["e": Date(timeIntervalSince1970: 1_000 + 179 * 86400), "old": Date(timeIntervalSince1970: 1)]
L.recent = ["a", "b"]; R.recent = ["c", "a"]
L.folders = [Folder(id: "f1", name: "Old", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: Date(timeIntervalSince1970: 1))]
R.folders = [Folder(id: "f1", name: "New", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: Date(timeIntervalSince1970: 2)), Folder(id: "f2", name: "X", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: nil)]
let (m, newIds) = VaultMerge.merge(local: L, remote: R, now: now)
let byId = Dictionary(uniqueKeysWithValues: m.items.map { ($0.id, $0) })
check(byId["a"]?.manualTags == ["remote"], "newest edit wins")
check(byId["a"]?.favourite == true, "favourite has its own clock (local favouriteAt 7 > remote 5)")
check(byId["b"] == nil, "tombstone newer than edit deletes")
check(byId["c"] != nil && newIds == ["c"], "new remote item comes down: \(newIds)")
check(byId["dup"] == nil, "same-hash duplicate is skipped")
check(byId["d"]?.favourite == true, "favourite tie keeps favourite")
check(byId["e"] == nil, "local tombstone blocks resurrect")
check(m.tombstones["old"] == nil, "tombstones older than 180 days dropped")
check(m.recent == ["a", "c"], "recent merged: \(m.recent)")
check(m.folders.map(\.name) == ["New", "X"], "folders merged: \(m.folders.map(\.name))")

// Index JSON round-trip (dates as ISO 8601)
let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
let back = try! dec.decode(VaultIndex.self, from: enc.encode(m))
check(back.items.map(\.id) == m.items.map(\.id) && back.items.first?.shareFile == "a.gif", "index codable round trip")

// ---------------------------------------------------------------- v3.1 backup scope / streaming zip / cross-platform
let fixtures = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/fixtures")
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : tmp.path)
let vdir = tmp.appendingPathComponent("vault"); try! FileManager.default.createDirectory(at: vdir, withIntermediateDirectories: true)
func vs(_ id: String, folder: String?, fav: Bool = false) -> Sticker {
    var s = st(id, mod: 100, fav: fav, favAt: fav ? 50 : 0); s.folderId = folder
    try! Data((0..<(64 + id.count)).map { UInt8(($0 * 7 + id.count) & 0xFF) }).write(to: vdir.appendingPathComponent(s.file))
    return s
}
var V = VaultIndex()
V.folders = [Folder(id: "f1", name: "Memes", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: nil),
             Folder(id: "f2", name: "Ships / Boats", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: nil),
             Folder(id: "f3", name: "Empty", createdAt: Date(timeIntervalSince1970: 0), modifiedAt: nil)]
V.items = [vs("a", folder: nil), vs("b", folder: nil, fav: true), vs("c", folder: "f1", fav: true), vs("d", folder: "f1"), vs("e", folder: "f2")]
V.tombstones = ["z": Date(timeIntervalSince1970: 90)]
V.recent = ["c", "a"]
V.pendingReview = [PendingTagChange(stickerId: "c", before: [], after: ["x"], createdAt: Date()), PendingTagChange(stickerId: "a", before: [], after: ["y"], createdAt: Date())]
let fday = Date(timeIntervalSince1970: 1_796_500_000)
let dayS = BackupPlanner.day(fday)
let sizeOf: (Sticker) -> Int64 = { Int64((try? Data(contentsOf: vdir.appendingPathComponent($0.file)))?.count ?? 0) }

// Scope picker rows + manifest
let rows = BackupPlanner.rows(V, size: sizeOf)
check(rows.map(\.id) == ["fav", "default", "f1", "f2", "f3", "all"], "picker rows: \(rows.map(\.id))")
check(rows.map(\.count) == [2, 2, 2, 1, 0, 5] && rows[0].bytes == sizeOf(V.items[1]) + sizeOf(V.items[2]) && rows[5].bytes > 0, "row counts/sizes: \(rows.map(\.count))")
let favJobs = BackupPlanner.jobs(.favouritesOnly(), index: V, date: fday)
check(favJobs.count == 1 && favJobs[0].fileName == "sticker-vault-favourites-\(dayS).zip" && favJobs[0].itemIds == ["b", "c"] && !favJobs[0].full, "favourites job: \(favJobs)")
let favM = BackupPlanner.manifest(for: favJobs[0], index: V)
check(favM.items.map(\.id) == ["b", "c"] && favM.folders.map(\.id) == ["f1"], "favourites manifest items/folders")
check(favM.tombstones.isEmpty && favM.recent == ["c"] && favM.pendingReview.map(\.stickerId) == ["c"], "favourites manifest: no tombstones, filtered recent/review")
var multi = BackupScope.favouritesOnly(); multi.folderIds = ["f2"]
let mj = BackupPlanner.jobs(multi, index: V, date: fday)
check(mj.count == 1 && mj[0].fileName == "sticker-vault-backup-\(dayS).zip" && mj[0].itemIds == ["b", "c", "e"], "multi-choice single file: \(mj)")
var per = BackupScope.everythingScope(); per.onePerFolder = true
let pj = BackupPlanner.jobs(per, index: V, date: fday)
check(pj.map(\.fileName) == ["sticker-vault-default-\(dayS).zip", "sticker-vault-Memes-\(dayS).zip", "sticker-vault-Ships--Boats-\(dayS).zip"] && pj.allSatisfy { !$0.full },
      "one file per folder names (empty folder dropped): \(pj.map(\.fileName))")
let everyJ = BackupPlanner.jobs(.everythingScope(), index: V, date: fday)
check(everyJ.count == 1 && everyJ[0].full && BackupPlanner.manifest(for: everyJ[0], index: V).tombstones["z"] != nil, "everything keeps tombstones")
check(BackupScope.folder(nil).defaultFolder && BackupScope.folder("f1").folderIds == ["f1"] && BackupScope().isEmpty, "folder scope helpers")
let scopeJSON = try! JSONEncoder().encode(per)
check((try? JSONDecoder().decode(BackupScope.self, from: scopeJSON)) == per, "scope survives encode/decode")

// Per-folder zip, streamed
let isoEnc = JSONEncoder(); isoEnc.dateEncodingStrategy = .iso8601
let isoDec = JSONDecoder(); isoDec.dateDecodingStrategy = .iso8601
func pack(_ job: BackupJob, _ idx: VaultIndex, to url: URL, settings: Data? = nil, cancelAt: Int? = nil) throws -> BackupWriter.Result {
    let sink = try FileSink(url: url)
    defer { try? sink.close() }
    return try BackupWriter.write(job: job, index: idx, settings: settings, fileURL: { vdir.appendingPathComponent($0) },
                                  encode: { try isoEnc.encode($0) }, to: sink, progress: { n, _ in cancelAt.map { n < $0 } ?? true })
}
let memesJob = pj[1]
let memesURL = tmp.appendingPathComponent(memesJob.fileName)
let mr = try! pack(memesJob, V, to: memesURL)
let memesSize = ((try? FileManager.default.attributesOfItem(atPath: memesURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
check(mr.stickers == 2 && memesSize > 0 && memesSize == mr.bytes, "per-folder zip size \(memesSize) == written \(mr.bytes)")
let me = try! Zip.read(Data(contentsOf: memesURL))
check(me.map(\.name) == ["sticker-vault-manifest.json", "files/c.gif", "files/d.gif"], "per-folder zip entries: \(me.map(\.name))")
let py3 = Process(); py3.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
py3.arguments = ["-c", "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; assert all(i.compress_type==0 for i in z.infolist() if i.filename.startswith('files/')); print('ok')", memesURL.path]
let pipe3 = Pipe(); py3.standardOutput = pipe3; try! py3.run(); py3.waitUntilExit()
check(py3.terminationStatus == 0, "python validates per-folder zip, media STORED")
let memesM = try! isoDec.decode(VaultIndex.self, from: me[0].data)
let (restored, rnew) = VaultMerge.merge(local: VaultIndex(), remote: memesM)
check(rnew == ["c", "d"] && restored.folders.map(\.name) == ["Memes"] && restored.items.allSatisfy { $0.folderId == "f1" }, "per-folder zip restores on its own and keeps the folder")

// Partial backups never delete
let favURL = tmp.appendingPathComponent("fav.zip")
_ = try! pack(favJobs[0], V, to: favURL)
let favBack = try! isoDec.decode(VaultIndex.self, from: Zip.read(Data(contentsOf: favURL))[0].data)
var other = VaultIndex(); other.items = [st("q", mod: 1), st("r", mod: 1)]
let (afterFav, _) = VaultMerge.merge(local: other, remote: favBack)
check(favBack.tombstones.isEmpty && Set(afterFav.items.map(\.id)) == ["q", "r", "b", "c"], "favourites-only restore deletes nothing: \(afterFav.items.map(\.id))")
// Cancel stops the job
do { _ = try pack(everyJ[0], V, to: tmp.appendingPathComponent("cancel.zip"), cancelAt: 2); check(false, "cancel should throw") }
catch { check(error is BackupWriter.Cancelled, "cancel throws Cancelled") }
// Missing original is left out, not packed as a broken entry
var Vm = V; Vm.items.append(st("ghost", mod: 1))
let gr = try! pack(BackupPlanner.jobs(.folder(nil), index: Vm, date: fday)[0], Vm, to: tmp.appendingPathComponent("ghost.zip"))
check(gr.stickers == 2 && gr.skipped == 1, "missing file skipped: \(gr)")
// Settings only in the full zip
let fullURL = tmp.appendingPathComponent("full.zip")
_ = try! pack(everyJ[0], V, to: fullURL, settings: Data("{\"sendMode\":\"hold\"}".utf8))
let fullNames = try! Zip.read(Data(contentsOf: fullURL)).map(\.name)
check(fullNames.contains("sticker-vault-settings.json") && !me.map(\.name).contains("sticker-vault-settings.json"), "settings only in full backup")

// Cross-platform: Android 3.2.1 zips → iOS
func readAndroid(_ n: String) -> (VaultIndex, [String: Data])? {
    guard let d = try? Data(contentsOf: fixtures.appendingPathComponent(n)), let e = try? Zip.read(d),
          let m = e.first(where: { $0.name == "sticker-vault-manifest.json" }), let idx = try? isoDec.decode(VaultIndex.self, from: m.data) else { return nil }
    return (idx, Dictionary(e.map { ($0.name, $0.data) }, uniquingKeysWith: { a, _ in a }))
}
if let (aAll, aFiles) = readAndroid("android-3.2.1-everything.zip") {
    check(aAll.items.count == 5 && aAll.tombstones.count == 1 && aFiles["sticker-vault-settings.json"] != nil, "android everything zip (deflated JSON) reads: \(aAll.items.count)")
    check(aAll.items.allSatisfy { aFiles["files/" + $0.file]?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) }, "android media present for every item")
    // round trip: Android → iOS index → iOS per-folder + favourites zips → read back
    for s in aAll.items { try! aFiles["files/" + s.file]!.write(to: vdir.appendingPathComponent(s.file)) }
    var mine = VaultIndex(); mine.folders = [Folder(id: "ios-1", name: "memes", createdAt: Date(), modifiedAt: nil)]
    let (imp, impNew) = VaultMerge.merge(local: mine, remote: aAll)
    check(impNew.count == 5 && imp.folders.map(\.name) == ["memes", "Ships"], "android folder maps onto same-named iOS folder: \(imp.folders.map(\.name))")
    check(imp.items.filter { $0.folderId == "ios-1" }.count == 2 && imp.items.first { $0.manualTags == ["lol"] }?.favourite == true, "android tags/favourites survive")
    var rt = BackupScope.everythingScope(); rt.onePerFolder = true; rt.favourites = true
    let rtJobs = BackupPlanner.jobs(rt, index: imp, date: fday)
    var rtOK = rtJobs.count == 4
    for j in rtJobs {
        let u = outDir.appendingPathComponent("ios-3.1-" + j.fileName)
        _ = try! pack(j, imp, to: u)
        let back = try! isoDec.decode(VaultIndex.self, from: Zip.read(Data(contentsOf: u))[0].data)
        rtOK = rtOK && back.items.map(\.id) == j.itemIds && back.tombstones.isEmpty
    }
    check(rtOK, "iOS re-exports android stickers per folder: \(rtJobs.map(\.fileName))")
    let fullRT = outDir.appendingPathComponent("ios-3.1-everything.zip")
    _ = try! pack(BackupPlanner.jobs(.everythingScope(), index: imp)[0], imp, to: fullRT, settings: Data("{}".utf8))
    check(((try? FileManager.default.attributesOfItem(atPath: fullRT.path))?[.size] as? NSNumber)?.intValue ?? 0 > 0, "iOS everything zip written for Android restore")
} else { check(false, "android everything fixture missing at \(fixtures.path)") }
if let (aFav, _) = readAndroid("android-3.2.1-favourites.zip") {
    check(aFav.items.count == 2 && aFav.tombstones.isEmpty && aFav.items.allSatisfy(\.favourite), "android favourites zip: partial, no tombstones")
    var keep = VaultIndex(); keep.items = [st("keepme", mod: 1)]; keep.tombstones = [:]
    check(VaultMerge.merge(local: keep, remote: aFav).index.items.count == 3, "android favourites restore deletes nothing on iOS")
} else { check(false, "android favourites fixture missing") }
if let (aMemes, mFiles) = readAndroid("android-3.2.1-Memes.zip") {
    check(aMemes.items.count == 2 && aMemes.folders.map(\.name) == ["Memes"] && aMemes.tombstones.isEmpty && mFiles.count == 3, "android per-folder zip restores on its own")
} else { check(false, "android Memes fixture missing") }

// Inflate (Linux fallback) matches python's deflate
let py4 = Process(); py4.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
let dz = tmp.appendingPathComponent("d.zip")
py4.arguments = ["-c", "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); z.writestr('a.json', ('{\"k\":\"stickers\"}'*500).encode()); z.writestr('b.bin', bytes(range(256))*40); z.close()", dz.path]
try! py4.run(); py4.waitUntilExit()
let de = try? Zip.read(Data(contentsOf: dz))
check(de?.first?.data == Data(String(repeating: "{\"k\":\"stickers\"}", count: 500).utf8) && de?.last?.data.count == 10240, "deflate entries read")


// ---- v3.1 build 3: streaming restore + ZIP64 ----
let enc2: (VaultIndex) throws -> Data = { try isoEnc.encode($0) }
let dec2: (Data) throws -> VaultIndex = { try isoDec.decode(VaultIndex.self, from: $0) }
func restoreInto(_ zipURL: URL, _ local: inout VaultIndex, dir: URL, progress: @escaping (UInt64, UInt64) -> Bool = { _, _ in true }) throws -> BackupRestore.Result {
    var l = local
    defer { local = l }
    return try BackupRestore.restore(zip: ZipReader(url: zipURL), decode: dec2, current: { l }, commit: { body in body(&l) },
                                     fileURL: { dir.appendingPathComponent($0) }, progress: progress)
}
func pyCheck(_ script: String, _ args: [String]) -> String? {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = ["-c", script] + args
    let pp = Pipe(); p.standardOutput = pp; try? p.run(); p.waitUntilExit()
    return p.terminationStatus == 0 ? String(data: pp.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
}

// Forced ZIP64: every record uses the ZIP64 fields; our reader, python and (run-tests.sh) Java's ZipInputStream read it.
let z64URL = outDir.appendingPathComponent("ios-3.1-forced-zip64.zip")
do {
    let sink = try! FileSink(url: z64URL)
    _ = try! BackupWriter.write(job: everyJ[0], index: V, settings: Data("{\"sendMode\":\"hold\"}".utf8), fileURL: { vdir.appendingPathComponent($0) },
                                encode: enc2, to: sink, forceZip64: true)
    try! sink.close()
}
let z64r = try! ZipReader(url: z64URL)
check(z64r.isZip64 && z64r.entries.count == 2 + V.items.filter { FileManager.default.fileExists(atPath: vdir.appendingPathComponent($0.file).path) }.count, "forced ZIP64 zip reads back: \(z64r.entries.map(\.name))")
check(pyCheck("import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(len(z.namelist()))", [z64URL.path]) == "\(z64r.entries.count)", "python validates forced ZIP64 zip")
var z64Local = VaultIndex()
let z64Dir = tmp.appendingPathComponent("v64"); try! FileManager.default.createDirectory(at: z64Dir, withIntermediateDirectories: true)
let z64Res = try! restoreInto(z64URL, &z64Local, dir: z64Dir)
check(z64Res.zip64 && z64Res.added == z64Local.items.count && z64Res.settings != nil && (try! dec2(z64r.data(z64r.entries[0]))).tombstones["z"] != nil
      && z64Local.items.allSatisfy { (try? Data(contentsOf: z64Dir.appendingPathComponent($0.file))) == (try? Data(contentsOf: vdir.appendingPathComponent($0.file))) },
      "forced ZIP64 backup restores byte-for-byte with tombstones + settings (full backup)")

// Real ZIP64 by offset: zip starts 4.5 GB into a sparse file, so every entry offset needs the 64-bit fields.
let sparseURL = tmp.appendingPathComponent("sparse64.zip")
do {
    FileManager.default.createFile(atPath: sparseURL.path, contents: nil)
    let h = try! FileHandle(forWritingTo: sparseURL)
    let gap: UInt64 = 4_500_000_000
    try! h.truncate(atOffset: gap); try! h.seek(toOffset: gap); try! h.close()
    final class AppendSink: ZipSink { let h: FileHandle; init(_ u: URL) throws { h = try FileHandle(forWritingTo: u); _ = try h.seekToEnd() }; func write(_ d: Data) throws { try h.write(contentsOf: d) } }
    let s = try! AppendSink(sparseURL)
    let w = ZipStreamWriter(sink: s, startOffset: gap)
    try! w.addDeflated("sticker-vault-manifest.json", try! enc2(BackupPlanner.manifest(for: pj[1], index: V)))
    for rel in ["c.gif", "d.gif"] { try! w.addStored("files/" + rel, try! Data(contentsOf: vdir.appendingPathComponent(rel))) }
    try! w.finish(); try! s.h.close()
    check(w.usedZip64, "writer switches to ZIP64 past 4 GB on its own")
}
let rssBefore = peakRSS()
let sp = try! ZipReader(url: sparseURL)
check(sp.isZip64 && sp.entries.count == 3 && sp.entries.allSatisfy { $0.localOffset > 0xFFFF_FFFF }, "reader follows EOCD64 + 64-bit offsets: \(sp.entries.map(\.localOffset))")
var spLocal = VaultIndex()
let spDir = tmp.appendingPathComponent("vsp"); try! FileManager.default.createDirectory(at: spDir, withIntermediateDirectories: true)
let spRes = try! restoreInto(sparseURL, &spLocal, dir: spDir)
check(spRes.added == 2 && spLocal.folders.map(\.name) == ["Memes"] && spLocal.tombstones.isEmpty, "4.5 GB-offset per-folder zip restores (partial: no tombstones)")
check(peakRSS() - rssBefore < 16 << 20, "4.5 GB zip opened without loading it (peak grew \((peakRSS() - rssBefore) >> 20) MB)")
check(pyCheck("import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print('ok')", [sparseURL.path]) == "ok", "python validates the 4.5 GB-offset zip")
try? FileManager.default.removeItem(at: sparseURL)

// Memory-bounded extraction: a 192 MB stored entry streams through with ~1 MB chunks.
let bigZ = tmp.appendingPathComponent("big.zip")
check(pyCheck("""
import zipfile,sys,os,json
m={'version':1,'folders':[],'items':[],'recent':[],'tombstones':{},'pendingReview':[]}
z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_STORED)
z.writestr('x.json','{}')
with z.open('files/big.bin','w',force_zip64=True) as f:
    blk=os.urandom(1<<20)
    for i in range(192): f.write(blk)
z.close(); print('ok')
""", [bigZ.path]) == "ok", "python wrote a 192 MB zip")
let bz = try! ZipReader(url: bigZ)
let bigOut = tmp.appendingPathComponent("big.out")
let rss0 = peakRSS()
var ticks = 0
try! bz.extract(bz.entries.first { $0.name == "files/big.bin" }!, to: bigOut) { _ in ticks += 1; return true }
let grew = peakRSS() - rss0
check(((try? FileManager.default.attributesOfItem(atPath: bigOut.path))?[.size] as? NSNumber)?.intValue == 192 << 20 && ticks >= 192, "192 MB entry extracted in chunks (\(ticks) ticks)")
check(grew < 24 << 20, "extraction memory bounded: peak grew \(grew >> 20) MB for a 192 MB entry")
try? FileManager.default.removeItem(at: bigOut)
// Cancel mid-extract leaves nothing behind
do { try bz.extract(bz.entries.first { $0.name == "files/big.bin" }!, to: bigOut) { $0 < 8 << 20 }; check(false, "extract cancel should throw") }
catch { check(error is ZipReader.Cancelled && !FileManager.default.fileExists(atPath: bigOut.path) && !FileManager.default.fileExists(atPath: bigOut.path + ".part"), "cancelled extract removes the partial file") }
try? FileManager.default.removeItem(at: bigZ)

// Android 3.2.1 fixtures through the streaming restore
let aDir = tmp.appendingPathComponent("va"); try! FileManager.default.createDirectory(at: aDir, withIntermediateDirectories: true)
var aLocal = VaultIndex(); aLocal.folders = [Folder(id: "ios-1", name: "memes", createdAt: Date(), modifiedAt: nil)]
let aRes = try! restoreInto(fixtures.appendingPathComponent("android-3.2.1-everything.zip"), &aLocal, dir: aDir)
check(aRes.added == 5 && aRes.settings != nil && aLocal.tombstones.count == 1 && aLocal.folders.map(\.name) == ["memes", "Ships"]
      && aLocal.items.allSatisfy { (try? Data(contentsOf: aDir.appendingPathComponent($0.file)))?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) },
      "android everything zip: streaming restore (deflated manifest+settings, stored media)")
let again = try! restoreInto(fixtures.appendingPathComponent("android-3.2.1-everything.zip"), &aLocal, dir: aDir)
check(again.added == 0 && again.bytes == 0 && aLocal.items.count == 5, "restoring the same backup twice adds and copies nothing")
var keepL = VaultIndex(); keepL.items = [st("keepme", mod: 1)]
let kDir = tmp.appendingPathComponent("vk"); try! FileManager.default.createDirectory(at: kDir, withIntermediateDirectories: true)
let favRes = try! restoreInto(fixtures.appendingPathComponent("android-3.2.1-favourites.zip"), &keepL, dir: kDir)
check(favRes.added == 2 && favRes.settings == nil && keepL.items.count == 3 && keepL.tombstones.isEmpty, "android favourites zip: partial restore deletes nothing, no settings")
var memL = VaultIndex()
let mRes = try! restoreInto(fixtures.appendingPathComponent("android-3.2.1-Memes.zip"), &memL, dir: kDir)
check(mRes.added == 2 && memL.folders.map(\.name) == ["Memes"], "android per-folder zip: streaming restore")
// Cancel during restore: vault unchanged, extracted files removed
var cL = VaultIndex()
let cDir = tmp.appendingPathComponent("vc"); try! FileManager.default.createDirectory(at: cDir, withIntermediateDirectories: true)
do { _ = try restoreInto(fixtures.appendingPathComponent("android-3.2.1-everything.zip"), &cL, dir: cDir) { d, _ in d == 0 }; check(false, "restore cancel should throw") }
catch { check(error is ZipReader.Cancelled && cL.items.isEmpty && ((try? FileManager.default.contentsOfDirectory(atPath: cDir.path)) ?? ["x"]).isEmpty, "cancelled restore changes nothing") }
// A zip without a manifest is refused before anything is written
do { _ = try restoreInto(zurl, &cL, dir: cDir); check(false, "non-backup should throw") } catch { check(error is BackupRestore.NotABackup, "non-backup zip refused") }
// Round trip: Android stickers → iOS forced-ZIP64 backup → streaming restore into a fresh vault
let rtURL = outDir.appendingPathComponent("ios-3.1-android-roundtrip-zip64.zip")
do {
    let sink = try! FileSink(url: rtURL)
    _ = try! BackupWriter.write(job: BackupPlanner.jobs(.everythingScope(), index: aLocal)[0], index: aLocal, settings: Data("{}".utf8),
                                fileURL: { aDir.appendingPathComponent($0) }, encode: enc2, to: sink, forceZip64: true)
    try! sink.close()
}
var rtL = VaultIndex()
let rtDir = tmp.appendingPathComponent("vrt"); try! FileManager.default.createDirectory(at: rtDir, withIntermediateDirectories: true)
let rtRes = try! restoreInto(rtURL, &rtL, dir: rtDir)
check(rtRes.added == 5 && Set(rtL.items.map(\.id)) == Set(aLocal.items.map(\.id)) && Set(rtL.items.map(\.hash)) == Set(aLocal.items.map(\.hash)), "android → iOS ZIP64 → iOS round trip")


// ---- v3.1.2: keyboard animation budget ----
let aSmall = AnimPlan.decide(width: 512, height: 512, frameCount: 30, fileBytes: 400_000, cellPixels: 186)
check(aSmall.animate && aSmall.bytes < 3 << 20, "typical 512² GIF: animates, ~\(aSmall.bytes >> 10) KB per player")
check(!AnimPlan.decide(width: 512, height: 512, frameCount: 1, fileBytes: 1000, cellPixels: 186).animate, "still image is not animated")
check(!AnimPlan.decide(width: 2000, height: 2000, frameCount: 20, fileBytes: 1_000_000, cellPixels: 186).animate, "4 MP animation stays a still thumbnail (decoder canvas too big)")
check(!AnimPlan.decide(width: 512, height: 512, frameCount: 20, fileBytes: 20 << 20, cellPixels: 186).animate, "20 MB file stays still")
var usedB = 0, started = 0
for _ in 0..<40 where AnimPlan.canStart(activePlayers: started, usedBytes: usedB, adding: aSmall.bytes) { started += 1; usedB += aSmall.bytes }
check(started == AnimPlan.maxPlayers && usedB <= AnimPlan.budgetBytes, "a few dozen animated cells: \(started) players, \(usedB >> 20) MB total (budget \(AnimPlan.budgetBytes >> 20) MB)")
let big = AnimPlan.decide(width: 1264, height: 1264, frameCount: 30, fileBytes: 3 << 20, cellPixels: 256)
var cnt = 0, tot = 0
for _ in 0..<40 where AnimPlan.canStart(activePlayers: cnt, usedBytes: tot, adding: big.bytes) { cnt += 1; tot += big.bytes }
check(big.animate && tot <= AnimPlan.budgetBytes && cnt >= 1, "worst-case 1264² stickers: \(cnt) players, \(tot >> 20) MB (budget cap holds)")
check(AnimPlan.frame(at: 0, delays: [0.1, 0.2, 0.1]) == 0 && AnimPlan.frame(at: 0.15, delays: [0.1, 0.2, 0.1]) == 1 && AnimPlan.frame(at: 0.35, delays: [0.1, 0.2, 0.1]) == 2 && AnimPlan.frame(at: 0.41, delays: [0.1, 0.2, 0.1]) == 0, "frame clock follows each frame's own delay and loops")

// ---- v3.1.3: offline tagging rules ----
check(TagMap.friendly("water_bottle") == "water bottle" && TagMap.friendly("structure") == nil && TagMap.friendly("people") == "person" && TagMap.friendly("x") == nil, "vision identifiers map to friendly tags, generic ones dropped")
var ev = TagMap.Evidence()
ev.addLabel("cat", 0.9); ev.addLabel("cat", 0.4); ev.addLabel("structure", 0.95); ev.addLabel("indoor", 0.8); ev.addLabel("couch", 0.65); ev.addLabel("blur", 0.3)
ev.addAnimal("Cat", 0.8); ev.faces = 0; ev.text = "THE funny cat says LOL 2024!"
let evTags = TagMap.tags(ev)
check(evTags == ["cat", "couch", "funny", "says", "lol"], "tags from labels + animals + OCR, deduped, stopwords out: \(evTags)")
var ev2 = TagMap.Evidence(); ev2.faces = 3
check(TagMap.tags(ev2) == ["faces", "group", "people"], "several faces → group tags")
var ev3 = TagMap.Evidence(); ev3.addLabel("dog", 0.5); ev3.addLabel("grass", 0.4); ev3.addLabel("tree", 0.37); ev3.addLabel("leaf", 0.36); ev3.addLabel("noise", 0.2)
check(TagMap.tags(ev3) == ["dog", "grass", "tree"], "low-confidence stickers keep their best 3 labels: \(TagMap.tags(ev3))")
check(TagMap.tags(TagMap.Evidence()).isEmpty, "nothing recognised → no tags")
var evBig = TagMap.Evidence(); for i in 0..<40 { evBig.addLabel("label\(i)", 0.9) }; evBig.text = (0..<30).map { "word\($0)abc" }.joined(separator: " ")
check(TagMap.tags(evBig).count <= TagMap.maxTags, "tag count capped")
// merge with manual / removed tags + backup manifest round trip
var tagged = st("t1", mod: 100)
tagged.manualTags = ["mine"]; tagged.removedTags = ["couch"]; tagged.offlineTags = ["old"]
let retag = TagMap.apply(tagged, auto: ["Cat", "couch", "cat", "  "], now: Date(timeIntervalSince1970: 500))
check(retag.offlineTags == ["cat", "couch"] && retag.manualTags == ["mine"] && retag.removedTags == ["couch"] && retag.offlineTagged && retag.modifiedAt == Date(timeIntervalSince1970: 500), "retag replaces only auto tags, keeps manual + removed")
check(TagText.effective(offline: retag.offlineTags, online: [], manual: retag.manualTags, removed: retag.removedTags, folder: nil) == ["mine", "cat"], "removed auto tag stays hidden, manual first")
let emoAdded = TagMap.adding(["laughing", "cat", "love"], to: retag)
check(emoAdded.offlineTags == ["cat", "couch", "laughing", "love"], "emotion tags append to auto tags without duplicates: \(emoAdded.offlineTags)")
var tIdx = VaultIndex(); tIdx.items = [retag]
let tManifest = try! isoEnc.encode(tIdx)
let tJSON = try! JSONSerialization.jsonObject(with: tManifest) as! [String: Any]
let tItem = (tJSON["items"] as! [[String: Any]])[0]
check((tItem["offlineTags"] as? [String]) == ["cat", "couch"] && (tItem["manualTags"] as? [String]) == ["mine"] && (tItem["removedTags"] as? [String]) == ["couch"] && tItem["offlineTagged"] as? Bool == true, "manifest fields match Android's (offlineTags/manualTags/removedTags/offlineTagged)")
let tBack = try! isoDec.decode(VaultIndex.self, from: tManifest)
check(tBack.items[0].offlineTags == retag.offlineTags && tBack.items[0].manualTags == ["mine"], "tags survive a manifest round trip")
// Android → iOS: tags from the Android fixture survive merge; a newer iOS retag wins, manual stays
if let (aAll2, _) = readAndroid("android-3.2.1-everything.zip") {
    check(aAll2.items.contains { !$0.offlineTags.isEmpty || !$0.manualTags.isEmpty }, "android fixture carries tags")
    var iosSide = aAll2
    let target = iosSide.items[0]
    iosSide.items[0] = TagMap.apply(target, auto: ["vision tag"], now: Date(timeIntervalSinceNow: 3600))
    let (m1, _) = VaultMerge.merge(local: aAll2, remote: iosSide)
    check(m1.items[0].offlineTags == ["vision tag"] && m1.items[0].manualTags == target.manualTags, "newer iOS auto-tag wins over Android's on merge, manual tags unchanged")
    let (m2, _) = VaultMerge.merge(local: iosSide, remote: aAll2)
    check(m2.items[0].offlineTags == ["vision tag"], "older Android copy doesn't overwrite fresh iOS tags")
}
// Apple Intelligence reply parsing
check(EmotionPrompt.parse("Laughing, sarcastic,  LOVE!\nfacepalm; the") == ["laughing", "sarcastic", "love", "facepalm"], "emotion reply parsed: \(EmotionPrompt.parse("Laughing, sarcastic,  LOVE!\nfacepalm; the"))")
check(EmotionPrompt.parse("Sure! Here are some tags for this sticker: happy, a very long rambling sentence about feelings, none, 123, tag") == ["happy"], "sentences, junk and banned words filtered")
check(EmotionPrompt.parse("a, b, c, d, e, f, g, h").count == 0 && EmotionPrompt.parse("joy, rage, awe, fear, calm, glee, love, hope").count == 6, "capped at 6, single letters dropped")
check(EmotionPrompt.prompt(tags: ["cat", "funny"], text: "LOL the cat").contains("cat, funny") && EmotionPrompt.prompt(tags: ["x1"], text: "").hasSuffix("Emotion and meme tags:"), "prompt built from tags + words")
// batch planning
let tb = [st("u1", mod: 1), tagged, retag]
check(TagBatch.todo(tb, retagAll: false).map(\.id) == ["u1", "t1"] && TagBatch.todo(tb, retagAll: true).count == 3, "batch todo: untagged only, or everything on re-tag")
check(TagBatch.concurrency(cores: 6, thermal: 0, lowPower: false) == 3 && TagBatch.concurrency(cores: 6, thermal: 1, lowPower: false) == 2 && TagBatch.concurrency(cores: 6, thermal: 2, lowPower: false) == 1
      && TagBatch.concurrency(cores: 6, thermal: 3, lowPower: false) == 0 && TagBatch.concurrency(cores: 6, thermal: 0, lowPower: true) == 1 && TagBatch.concurrency(cores: 2, thermal: 0, lowPower: false) == 2, "concurrency follows cores, heat and Low Power Mode")

// ---- v3.1.3: theme + glass maths ----
check(ThemeMath.parseHex("#6d1a2c") == 0x6D1A2C && ThemeMath.parseHex("abc") == 0xAABBCC && ThemeMath.parseHex("#12345") == nil && ThemeMath.parseHex("zzzzzz") == nil && ThemeMath.hexString(0x0A0B0C) == "#0A0B0C", "hex parsing/formatting")
check(ThemeMath.brand(custom: nil) == ThemeMath.brand(custom: ThemeMath.defaultBrandHex) && ThemeMath.brand(custom: nil).light == 0x6B7A3E && ThemeMath.brand(custom: nil).dark == 0xA9B97A && ThemeMath.brand(custom: nil).softLight == 0xE4E9D3, "default theme is exactly the shipped olive")
let burg = ThemeMath.brand(custom: 0x6D1A2C)
check(burg.light == 0x6D1A2C && burg.dark != burg.light && burg.deepLight != burg.light && burg.onBrandLight == 0xFFFFFF, "custom colour derives dark/deep/soft shades")
check(ThemeMath.brand(custom: 0xF5E663).onBrandLight == 0x1B1E15, "light themes get dark text on brand fills")
let derivedOlive = RGB(hex: 0x6B7A3E)
check(abs(Int(derivedOlive.mixed(with: RGB(1, 1, 1), 0.82).hex) - Int(0xE4E9D3)) < 0x050505 && abs(Int(derivedOlive.mixed(with: RGB(0, 0, 0), 0.27).hex) - Int(0x4E5A2E)) < 0x050505, "derivation ratios reproduce the olive's own shades")
check(ThemeMath.halo(custom: nil, follow: true).ring.light == 0x6D1A2C && ThemeMath.halo(custom: 0x1F6FA8, follow: false).ring.light == 0x6D1A2C && ThemeMath.halo(custom: 0x1F6FA8, follow: true).ring.light == 0x1F6FA8, "halo burgundy unless it follows a custom theme")
let rgbT = RGB(hex: 0x3A7BD5)
check(RGB(h: rgbT.hsb.h, s: rgbT.hsb.s, v: rgbT.hsb.v).hex == 0x3A7BD5 && RGB(h: 0, s: 1, v: 1).hex == 0xFF0000 && RGB(h: 1.0 / 3, s: 1, v: 1).hex == 0x00FF00, "HSB ↔ RGB round trip")
check(ThemeMath.presets.first!.hex == ThemeMath.defaultBrandHex && ThemeMath.presets.contains { $0.hex == ThemeMath.burgundyHex }, "presets include default olive and burgundy")
check(GlassLevel.style(0.5) == .regular && GlassLevel.frost(0.5) == 0 && GlassLevel.tintScale(0.5) == 1 && GlassLevel.material(0.5) == .ultraThin, "glass default (0.5) is exactly the current look")
check(GlassLevel.style(0.8) == .clear && GlassLevel.tintScale(1) < 0.4 && GlassLevel.frost(0) == 1 && GlassLevel.tintScale(0) > 1.5 && GlassLevel.material(0.1) == .thick && GlassLevel.material(0.9) == .clearer, "glass slider extremes")
check(GlassLevel.clamp(-1) == 0 && GlassLevel.clamp(3) == 1, "glass clamp")
// Settings exported in backups carry the theme/glass keys (Android only reads its own whitelist and ignores the rest)
check(Credits.madeBy == "Made by Bright" && Credits.telegramURL == (Credits.TELEGRAM_HANDLE.isEmpty ? nil : URL(string: "https://t.me/" + Credits.TELEGRAM_HANDLE)), "credits")

// ---- v3.1.4: selection ring + clipboard countdown ----
check(ClipTimer.default == .s30 && ClipTimer.allCases.map(\.rawValue) == [15, 30, 60, 120, 300] && ClipTimer.m2.title == "2 min" && ClipTimer.s15.title == "15 s", "clipboard timer options, default 30 s")
check(SelectionRing.holdProgress(0) == 0 && abs(SelectionRing.holdProgress(0.75) - 0.5) < 1e-9 && SelectionRing.holdProgress(SendGesture.holdSend) == 1 && SelectionRing.holdProgress(9) == 1 && SelectionRing.holdProgress(-1) == 0, "hold ring proportional to the hold duration")
check(SelectionRing.holdProgress(1, duration: 2) == 0.5 && SelectionRing.holdProgress(1, duration: 0) == 1, "custom hold duration")
check(SelectionRing.firstTapProgress == 0.5 && SelectionRing.doubleTapWindow == SendGesture.doubleTapGap, "first tap draws half; unwinds after the double-tap window")
check(SelectionRing.drainFraction(now: 100, start: 100, expiry: 130) == 1 && abs(SelectionRing.drainFraction(now: 115, start: 100, expiry: 130) - 0.5) < 1e-9 && SelectionRing.drainFraction(now: 140, start: 100, expiry: 130) == 0, "ring unwinds over the timer")
check(SelectionRing.counterText(remaining: 30) == "30" && SelectionRing.counterText(remaining: 29.2) == "30" && SelectionRing.counterText(remaining: 0.3) == "1" && SelectionRing.counterText(remaining: 0) == "0" && SelectionRing.remaining(now: 50, expiry: 40) == 0, "corner counter rounds up")
check(SelectionRing.check(now: 10, expiry: 30, changeCount: 5, ours: 5) == .keep, "zoom keeps while ours and time left")
check(SelectionRing.check(now: 30, expiry: 30, changeCount: 5, ours: 5) == .expired(clearClipboard: true), "timer drained: close + clear (still ours)")
check(SelectionRing.check(now: 31, expiry: 30, changeCount: 6, ours: 5) == .replaced && SelectionRing.check(now: 10, expiry: 30, changeCount: 6, ours: 5) == .replaced, "something else copied: end zoom, never clear")
check(SelectionRing.check(now: 10, expiry: 30, changeCount: 5, ours: 5, tapped: true) == .tapped, "early tap: close only (clipboard keeps its expiry)")
let rp0 = SelectionRing.point(at: 0, width: 100, height: 100, radius: 10), rpH = SelectionRing.point(at: 0.5, width: 100, height: 100, radius: 10)
let rpQ = SelectionRing.point(at: 0.25, width: 100, height: 100, radius: 10), rp1 = SelectionRing.point(at: 1, width: 100, height: 100, radius: 10)
check(abs(rp0.x - 10) < 1e-9 && rp0.y == 0 && abs(rpH.x - 90) < 1e-6 && abs(rpH.y - 100) < 1e-6 && abs(rpQ.x - 100) < 1e-6 && abs(rpQ.y - 10) < 1e-6 && abs(rp1.x - 10) < 1e-6 && abs(rp1.y) < 1e-6, "ring head follows the rounded square clockwise from the top-left: \(rpQ) \(rpH)")
let rpSq = SelectionRing.point(at: 0.125, width: 80, height: 80, radius: 0)
check(abs(rpSq.x - 40) < 1e-9 && rpSq.y == 0, "square corners")

// ---- v3.1.4: detailed tagger rules + minor blocklist ----
for t in ["loli", "shota", "child", "aged_down", "younger", "toddler", "baby", "kindergarten_uniform", "tomoeda_elementary_school_uniform", "tokyo-3_middle_school_uniform", "onee-shota", "oppai_loli", "child_on_child", "randoseru", "young_link", "Teen", "little girl", "age_regression"] {
    check(DetailedTags.isMinorSignal(t) && DetailedTags.isBlocked(t) && DetailedTags.readable(t) == nil, "minor tag \(t) is a signal and never emitted")
}
for t in ["school_uniform", "serafuku", "gym_uniform", "school_swimsuit", "teacher_and_student", "flat_chest", "petite", "gothic_lolita", "mother_and_daughter"] {
    check(DetailedTags.isBlocked(t) && DetailedTags.readable(t) == nil, "ambiguous tag \(t) never emitted")
}
for t in ["babydoll", "cat_girl", "1girl", "cowboy_hat", "large_breasts", "smile", "aki_minoriko"] { check(!DetailedTags.isMinorSignal(t), "\(t) is not a minor signal") }
check(DetailedTags.readable("1girl") == "female" && DetailedTags.readable("multiple_boys") == "males" && DetailedTags.readable("hat_(object)") == "hat" && DetailedTags.readable("long_hair") == "long hair", "readable words")
check(DetailedTags.readable("solo") == nil && DetailedTags.readable("white_background") == nil && DetailedTags.readable("photoshop_(medium)") == nil && DetailedTags.readable("highres") == nil && DetailedTags.readable("explicit") == nil, "meta/noise dropped")
check(DetailedTags.wdRating(general: 0.9, sensitive: 0.1, questionable: 0, explicit: 0) == .safe && DetailedTags.wdRating(general: 0.2, sensitive: 0.5, questionable: 0.1, explicit: 0) == .suggestive
      && DetailedTags.wdRating(general: 0.1, sensitive: 0.2, questionable: 0.6, explicit: 0.1) == .suggestive && DetailedTags.wdRating(general: 0, sensitive: 0.1, questionable: 0.3, explicit: 0.7) == .explicit, "WD rating mapping")
typealias DC = DetailedTags.Candidate
let dAdult = DetailedTags.combine([DC("1girl", 0.9, wd: true), DC("nude", 0.8, wd: true), DC("sex", 0.7), DC("long_hair", 0.6, wd: true), DC("long_hair", 0.5), DC("white_background", 0.9, wd: true), DC("smile", 0.3, wd: true), DC("hatsune_miku", 0.9, wd: true, category: 4)],
                                  wdRating: (0.05, 0.1, 0.25, 0.6))
check(dAdult.rating == .explicit && !dAdult.suppressed && dAdult.tags.first == "explicit" && dAdult.tags.contains("female") && dAdult.tags.contains("sex") && dAdult.tags.contains("long hair")
      && !dAdult.tags.contains("smile") && !dAdult.tags.contains("hatsune miku") && dAdult.tags.filter { $0 == "long hair" }.count == 1, "adult explicit sticker: rating + acts, thresholds, no characters/meta: \(dAdult.tags)")
let dUp = DetailedTags.combine([DC("penis", 0.7)], wdRating: (0.9, 0.05, 0.03, 0.02))
check(dUp.rating == .explicit, "explicit acts upgrade the WD rating")
let dSug = DetailedTags.combine([DC("cleavage", 0.6, wd: true)], wdRating: nil)
check(dSug.rating == .suggestive && dSug.tags == ["suggestive", "cleavage"], "suggestive without WD: \(dSug.tags)")
let dMinor = DetailedTags.combine([DC("1girl", 0.9, wd: true), DC("nude", 0.8, wd: true), DC("loli", 0.22, wd: true)], wdRating: (0, 0, 0.2, 0.8))
check(dMinor.suppressed && dMinor.tags.isEmpty && dMinor.rating == nil, "any minor signal (even at 0.22) suppresses every detailed tag")
let dSchool = DetailedTags.combine([DC("school_uniform", 0.5, wd: true), DC("panties", 0.7, wd: true)], wdRating: (0.1, 0.3, 0.5, 0.1))
check(dSchool.suppressed && dSchool.tags.isEmpty, "school uniform + suggestive → suppressed")
let dSchoolSafe = DetailedTags.combine([DC("school_uniform", 0.5, wd: true), DC("smile", 0.8, wd: true)], wdRating: (0.9, 0.05, 0.03, 0.02))
check(!dSchoolSafe.suppressed && dSchoolSafe.tags == ["safe", "smile"], "safe school sticker keeps safe tags, uniform tag stripped: \(dSchoolSafe.tags)")
check(DetailedTags.combine([DC("nude", 0.8, wd: true)], wdRating: (0, 0.1, 0.8, 0.1), vision: ["kid", "smile"]).suppressed, "Vision kid/baby label suppresses detailed tags")
check(DetailedTags.combine((0..<60).map { DC("tag_\($0)x", 0.9 - Float($0) * 0.001, wd: true) }, wdRating: (1, 0, 0, 0)).tags.count == DetailedTags.maxTags + 1, "capped at maxTags + rating")
// The real model vocabularies: nothing minor-related can ever come out of readable().
let tagDir = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/tagger")
if let joyTxt = try? String(contentsOf: tagDir.appendingPathComponent("JoyTag-tags.txt"), encoding: .utf8), let wdTxt = try? String(contentsOf: tagDir.appendingPathComponent("WDTagger-tags.csv"), encoding: .utf8) {
    let joy = joyTxt.split(whereSeparator: \.isNewline).map(String.init)
    let wd = DetailedTags.parseWDCSV(wdTxt)
    check(joy.count == 5813 && wd.names.count == 10861 && wd.categories.count == 10861 && wd.names[0] == "general" && wd.categories[0] == 9 && wd.categories[4] == 0, "vocab files: JoyTag 5813, WD 10861 with categories")
    let all = Set(joy + wd.names)
    let minorWords: Set<String> = ["child", "children", "kid", "kids", "baby", "babies", "toddler", "young", "younger", "teen", "teens", "school", "elementary", "kindergarten", "infant", "minor", "underage", "serafuku", "student", "schoolgirl", "schoolboy", "lolita", "petite"]
    let leak = all.compactMap { DetailedTags.readable($0) }.filter { r in r.contains("loli") || r.contains("shota") || r.split(whereSeparator: { !$0.isLetter }).contains { minorWords.contains($0.lowercased()) } }
    check(leak.isEmpty, "no readable tag from either vocabulary mentions a minor term: \(leak.prefix(10))")
    let signals = all.filter(DetailedTags.isMinorSignal).count, emitted = all.compactMap(DetailedTags.readable).count
    check(signals > 30 && emitted > 10000, "vocab coverage: \(signals) minor-signal tags, \(emitted) emittable")
    print("detailed vocab: \(all.count) tags, \(signals) minor signals, \(emitted) emittable")
} else { check(false, "tagger vocab files missing at \(tagDir.path)") }

// ---- v3.1.4: Share extension intake ----
let utTree: [String: [String]] = ["public.mpeg-4": ["public.movie"], "com.apple.quicktime-movie": ["public.movie"], "public.movie": ["public.data"], "org.webmproject.webm": ["public.movie"],
    "public.jpeg": ["public.image"], "public.heic": ["public.image"], "public.png": ["public.image"], "com.compuserve.gif": ["public.image"], "org.webmproject.webp": ["public.image"],
    "public.file-url": ["public.url"], "public.url": [], "public.zip-archive": ["public.data"], "public.image": ["public.data"]]
func utConforms(_ a: String, _ b: String) -> Bool { a == b || (utTree[a] ?? []).contains { utConforms($0, b) } }
func cls(_ t: [String]) -> ShareIntake.Kind? { ShareIntake.classify(t, conforms: utConforms) }
check(cls(["com.apple.live-photo", "public.heic", "public.jpeg"]) == .livePhoto && cls(["com.apple.live-photo-bundle", "public.jpeg"]) == .livePhoto, "Live Photo beats its own still")
check(cls(["public.mpeg-4"]) == .movie && cls(["com.apple.quicktime-movie"]) == .movie && cls(["org.webmproject.webm"]) == .webm, "videos and WebM")
check(cls(["com.compuserve.gif", "public.url"]) == .gif && cls(["public.png", "public.url"]) == .image && cls(["org.webmproject.webp"]) == .webp, "images (originals) beat their link")
check(cls(["public.url"]) == .webLink && cls(["public.file-url"]) == .fileURL && cls(["public.zip-archive"]) == .zip && cls(["public.plain-text"]) == nil, "links, files, zips, unsupported")
check(ShareIntake.isDownloadable(URL(string: "https://example.com/a.gif")!) && ShareIntake.isDownloadable(URL(string: "http://x.org/b")!) && !ShareIntake.isDownloadable(URL(string: "file:///etc/passwd")!) && !ShareIntake.isDownloadable(URL(string: "ftp://x/y.png")!) && !ShareIntake.isDownloadable(URL(string: "data:image/png;base64,AA")!), "only http(s) links download")
let gifBytes = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1, 0, 1, 0]), pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0])
check(ShareIntake.judge(status: 200, mime: "image/gif", bytes: gifBytes) == .ok(kind: "gif") && ShareIntake.judge(status: 200, mime: "application/octet-stream", bytes: pngBytes) == .ok(kind: "png"), "image downloads accepted by their bytes")
if case .notImage = ShareIntake.judge(status: 200, mime: "text/html; charset=utf-8", bytes: Data("<!doctype html><html>".utf8)) {} else { check(false, "web page rejected") }
if case .notImage = ShareIntake.judge(status: 200, mime: "image/png", bytes: Data("<html>not really</html>".utf8)) {} else { check(false, "fake image/* rejected by sniffing") }
check(ShareIntake.judge(status: 404, mime: "image/png", bytes: pngBytes) == .httpError(404) && ShareIntake.judge(status: 200, mime: "image/png", bytes: Data(count: ShareIntake.maxDownloadBytes + 1)) == .tooBig, "HTTP errors and >25 MB rejected")
check(ImageSniff.isWebM(Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F])) && !ImageSniff.isWebM(gifBytes), "WebM magic")
let vp6 = VideoPlan.attempts(duration: 30), vp3 = VideoPlan.attempts(duration: 3), vpShort = VideoPlan.attempts(duration: 0.5)
check(vp6.allSatisfy { $0.frameBytes <= VideoPlan.frameBudgetBytes } && vp3.allSatisfy { $0.frameBytes <= VideoPlan.frameBudgetBytes }, "every attempt fits the share-extension frame budget (40 MB)")
check(vp6.first!.frames == 90 && vp6.first!.fps == 15 && vp6.allSatisfy { Double($0.frames) / Double($0.fps) <= 6.0001 }, "long videos trimmed to the first 6 s: \(vp6.first!)")
check(vp3.first!.side > vp6.first!.side && vp3.first!.side <= 512 && vpShort.first!.side == 512, "shorter clips get bigger frames: \(vp3.first!) \(vpShort.first!)")
check(vp6.last!.side < vp6.first!.side && Set(vp6.map { "\($0)" }).count == vp6.count, "fallbacks get smaller, no repeats")
check(VideoPlan.times(VideoPlan.Attempt(side: 256, fps: 10, frames: 4)) == [0, 0.1, 0.2, 0.3] && VideoPlan.delay(fps: 15) == 0.07 && VideoPlan.delay(fps: 10) == 0.1, "frame times + GIF delays")
check(VideoPlan.maxFileBytes < AnimPlan.maxFileBytes && VideoPlan.attempts(duration: .nan).first!.frames == 90, "video stickers stay under the keyboard's 12 MB animation cap")

// ---- v3.1.5: inflate driver (the 12 GB "inflate truncated" bug) + skip damaged entries ----
// A decoder that swallows all input at once and hands output back 1000 B per call, even after the input is gone
// (what Apple Compression does on multi-block streams). 3.1.4's loop gave up one call after the input ran out.
final class LaggyEngine {
    var held = Data(), sent = 0, ends: Bool
    init(ends: Bool = true) { self.ends = ends }
    func step(_ d: Data, _ fin: Bool, _ out: inout Data) -> InflateDriver.Step {
        held.append(d)
        let n = min(1000, held.count - sent)
        if n > 0 { out.append(held.subdata(in: sent..<(sent + n))); sent += n }
        return InflateDriver.Step(consumed: d.count, produced: n, ended: ends && fin && sent == held.count)
    }
}
let drvIn = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
var drvOut = Data(), drvReads = 0
let lag = LaggyEngine()
try! InflateDriver.run(total: UInt64(drvIn.count), chunk: 4096, read: { off, n in drvReads += 1; return drvIn.subdata(in: Int(off)..<(Int(off) + n)) },
                       step: { lag.step($0, $1, &drvOut) })
check(drvOut == drvIn && drvReads == 13, "driver keeps calling after the input is consumed until the decoder ends (\(drvOut.count) B, \(drvReads) reads)")
var drvOut2 = Data()
let never = LaggyEngine(ends: false)
do { try InflateDriver.run(total: 10_000, chunk: 4096, read: { off, n in drvIn.subdata(in: Int(off)..<(Int(off) + n)) }, step: { never.step($0, $1, &drvOut2) }); check(false, "never-ending stream should throw") }
catch { check((error as? InflateDriver.Failure) == .truncated(10_000) && drvOut2.count == 10_000, "really truncated data still reported: \(error)") }
do { try InflateDriver.run(total: 100, chunk: 64, read: { _, n in Data(count: n) }, step: { _, _ in InflateDriver.Step(consumed: 0, produced: 0, ended: false) }); check(false, "stall should throw") }
catch { check((error as? InflateDriver.Failure) == .stalled, "decoder that makes no progress → stalled, not a hang") }
do { try InflateDriver.run(total: 100, chunk: 64, read: { _, n in Data(count: n - 1) }, step: { d, _ in InflateDriver.Step(consumed: d.count, produced: 0, ended: false) }); check(false, "short read should throw") }
catch { check("\(error)".contains("short read"), "short read reported") }
// Multi-MB deflated manifest-like entry through the real reader (several 1 MB chunks, many deflate blocks).
let bigJSONZip = tmp.appendingPathComponent("bigjson.zip")
check(pyCheck("""
import zipfile,sys,json,random
random.seed(7)
items=[{"id":"x%d"%i,"tags":[random.choice(["cat","dog","lol","wow","meme"]) for _ in range(5)],"n":random.random()} for i in range(120000)]
with zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED) as z: z.writestr('m.json',json.dumps(items))
i=zipfile.ZipFile(sys.argv[1]).infolist()[0]; print('ok' if i.compress_size > 1500000 else 'small %d'%i.compress_size)
""", [bigJSONZip.path]) == "ok", "python wrote a deflated entry > 1.5 MB compressed")
if let bj = try? ZipReader(url: bigJSONZip), let e0 = bj.entries.first {
    let d = try? bj.data(e0, limit: 256 << 20)
    check(d?.count == Int(e0.size) && d?.first == UInt8(ascii: "["), "multi-chunk deflated entry streams through the driver: \(e0.compressedSize) → \(d?.count ?? -1) B")
}
try? FileManager.default.removeItem(at: bigJSONZip)
// One damaged sticker file: restore skips it, reports it with name + offset, and restores the rest.
let dmgURL = tmp.appendingPathComponent("damaged.zip")
try! FileManager.default.copyItem(at: fixtures.appendingPathComponent("android-3.2.1-everything.zip"), to: dmgURL)
let dmgR = try! ZipReader(url: dmgURL)
let victim = dmgR.entries.first { $0.name.hasPrefix("files/") && $0.size > 16 }!
let victimAt = try! dmgR.dataOffset(victim)
let fh = try! FileHandle(forUpdating: dmgURL); try! fh.seek(toOffset: victimAt + 8); let vb = try! fh.read(upToCount: 1)!; try! fh.seek(toOffset: victimAt + 8); try! fh.write(contentsOf: Data([vb[0] ^ 0xFF])); try! fh.close()
do { _ = try ZipReader(url: dmgURL).data(victim); check(false, "damaged entry should throw") }
catch { let m = (error as? LocalizedError)?.errorDescription ?? ""; check(m.contains(victim.name) && m.contains("local header at byte \(victim.localOffset)") && m.contains("checksum"), "entry error names the file and offsets: \(m)") }
let dmgDir = tmp.appendingPathComponent("vdmg"); try! FileManager.default.createDirectory(at: dmgDir, withIntermediateDirectories: true)
var dmgLocal = VaultIndex()
let dmgRes = try! restoreInto(dmgURL, &dmgLocal, dir: dmgDir)
check(dmgRes.skipped == 1 && dmgRes.added == 4 && dmgLocal.items.count == 4 && dmgRes.firstError?.contains(victim.name) == true
      && !FileManager.default.fileExists(atPath: dmgDir.appendingPathComponent(String(victim.name.dropFirst(6))).path), "damaged file skipped, the other 4 restored: \(dmgRes.skipped) \(dmgRes.added)")
try? FileManager.default.removeItem(at: dmgURL)

// ---- v3.1.6: time sliders + Wi-Fi share protocol ----
check(ClipTimer.clamp(-3) == 0 && ClipTimer.clamp(400) == 300 && ClipTimer.clamp(7) == 7, "clipboard seconds clamp 0…300")
check(ClipTimer.sliderValue(7) == 7 && ClipTimer.sliderValue(0) == 0 && ClipTimer.sliderValue(30) == 30 && ClipTimer.sliderValue(60) == 30 && ClipTimer.sliderValue(300) == 30, "slider 0–30, pinned at max for longer presets")
check(!ClipTimer.sliderPinned(30) && ClipTimer.sliderPinned(60) && ClipTimer.sliderPinned(120) && ClipTimer.sliderPinned(300) && !ClipTimer.sliderPinned(0), "presets >30 s pin the slider")
check(ClipTimer.title(0) == "Off" && ClipTimer.title(7) == "7 s" && ClipTimer.title(15) == "15 s" && ClipTimer.title(60) == "1 min" && ClipTimer.title(120) == "2 min", "clipboard titles")
check(!ClipTimer.usesZoom(0) && !ClipTimer.expiresClipboard(0) && ClipTimer.usesZoom(1) && ClipTimer.expiresClipboard(30), "0 s: no zoom, no auto-clear")
check(ClipTimer.preset(for: 15) == .s15 && ClipTimer.preset(for: 7) == nil && ClipTimer.preset(for: 300) == .m5, "preset match")
check(abs(SendGesture.clampHold(0) - 0.3) < 1e-9 && abs(SendGesture.clampHold(9) - 3) < 1e-9 && abs(SendGesture.clampHold(1.52) - 1.5) < 1e-9 && abs(SendGesture.clampHold(1.55) - 1.55) < 1e-9, "hold duration 0.3–3.0 s in 0.05 s steps")
check(abs(SendGesture.holdArm(for: 1.5) - 1.0) < 1e-9 && abs(SendGesture.holdArm(for: 3) - 2.0) < 1e-9 && SendGesture.holdArm(for: 0.3) < 0.3, "hold arm stays 2/3 of the send time")
check(SendGesture.holdProgress(0.2, arm: 0.2, send: 0.3) == 0 && SendGesture.holdProgress(0.25, arm: 0.2, send: 0.3)! - 0.5 < 1e-9 && SendGesture.holdProgress(0.3, arm: 0.2, send: 0.3) == 1, "hold progress with a custom duration")
check(SendGesture.clampGap(0) == 0.2 && SendGesture.clampGap(2) == 1 && abs(SendGesture.clampGap(0.42) - 0.4) < 1e-9, "double-tap window 0.2–1.0 s")
var dt2 = SendGesture.DoubleTap()
check(!dt2.tap("a", at: 0, gap: 0.8) && dt2.tap("a", at: 0.7, gap: 0.8) && !{ var x = SendGesture.DoubleTap(); _ = x.tap("b", at: 0, gap: 0.2); return x.tap("b", at: 0.3, gap: 0.2) }(), "custom double-tap window")
check(EmotionBudget.clamp(0) == 1 && EmotionBudget.clamp(8) == 8 && EmotionBudget.clamp(99) == 15 && EmotionBudget.seconds(8) == 8 * 60 && EmotionBudget.title(8) == "8 min", "emotion-tag cap 1–15 min, default 8")

// Share merge: never overwrite, keep the receiver's tags and Favourites; ignore remote tombstones.
var shareL = st("keep", mod: 10); shareL.manualTags = ["mine"]; shareL.favourite = true; shareL.favouriteAt = Date(timeIntervalSince1970: 50)
var shareR = st("keep", mod: 99); shareR.manualTags = ["theirs"]; shareR.favourite = false; shareR.favouriteAt = Date(timeIntervalSince1970: 5)
var shareNew = st("fresh", mod: 1)
var shareDup = st("other", mod: 1); shareDup.hash = shareL.hash
var sLocal = VaultIndex(), sRemote = VaultIndex()
sLocal.items = [shareL]; sRemote.items = [shareR, shareNew, shareDup]; sRemote.tombstones = ["keep": now]
let sMerge = VaultMerge.merge(local: sLocal, remote: sRemote, now: now, policy: .share)
check(sMerge.newIds == ["fresh"] && sMerge.index.items.count == 2, "share adds only new stickers (hash/id already present are skipped): \(sMerge.newIds)")
check(sMerge.index.items.first { $0.id == "keep" }?.manualTags == ["mine"] && sMerge.index.items.first { $0.id == "keep" }?.favourite == true, "share keeps the receiver's tags and Favourites even if the incoming sticker is newer")
check(sMerge.index.items.contains(where: { $0.id == "keep" }), "share ignores the sender's tombstones")
let sBack = VaultMerge.merge(local: sLocal, remote: sRemote, now: now, policy: .backup)
check(!sBack.index.items.contains(where: { $0.id == "keep" }), "backup policy still applies tombstones (contrast)")

// Protocol: codes, auth, info JSON, Range, HTTP, URLs, SharePick.
let code = ShareNet.randomCode { 3 }
check(code.count == 6 && code.allSatisfy(\.isNumber) && code != "000000" && ShareNet.isCode(code) && !ShareNet.isCode("12345") && !ShareNet.isCode("12345a"), "6-digit share code")
check(ShareNet.authorized(code: "123456", header: "123456", query: [:]) && ShareNet.authorized(code: "123456", header: nil, query: ["code": "123456"]) && ShareNet.authorized(code: "123456", header: " 123456 ", query: [:]), "auth: header or ?code=")
check(!ShareNet.authorized(code: "123456", header: "000000", query: ["code": "123456"]), "header, when present and wrong, does not fall back to the query")
// Wait, my authorized() uses header if non-empty else query. Wrong header should fail even if query is right. Let me check implementation:
// let got = header trimmed non-empty ?? query["code"]
// Yes, wrong header fails. Good. But the test above says header 000000, query 123456 — should be false. Good.
check(!ShareNet.authorized(code: "123456", header: nil, query: [:]) && !ShareNet.authorized(code: "123456", header: "12345", query: [:]), "missing or short code is 403")
let inf = ShareNet.Info(platform: "ios", version: "3.1.6", name: "Bright's iPhone", count: 12, bytes: 99_999)
let infData = try! ShareNet.infoJSON(inf)
let inf2 = ShareNet.parseInfo(infData)
check(inf2 == inf && (String(data: infData, encoding: .utf8) ?? "").contains("\"app\":\"stickervault\"") && (String(data: infData, encoding: .utf8) ?? "").contains("\"proto\":1"), "info JSON round-trip: \(String(data: infData, encoding: .utf8) ?? "")")
check(ShareNet.parseRange(nil, total: 1000) == .all && ShareNet.parseRange("bytes=0-99", total: 1000) == .part(start: 0, end: 99) && ShareNet.parseRange("bytes=500-", total: 1000) == .part(start: 500, end: 999) && ShareNet.parseRange("bytes=-100", total: 1000) == .part(start: 900, end: 999), "Range: all, start-end, open end, suffix")
check(ShareNet.parseRange("bytes=1000-2000", total: 1000) == .unsatisfiable && ShareNet.parseRange("bytes=20-10", total: 1000) == .unsatisfiable, "unsatisfiable ranges")
let reqInfo = ShareNet.parseRequest(Data("GET /info?code=123456 HTTP/1.1\r\nHost: 10.0.0.2:8770\r\n\r\n".utf8))!
check(reqInfo.method == "GET" && reqInfo.path == "/info" && reqInfo.query["code"] == "123456", "parse /info")
let reqZip = ShareNet.parseRequest(Data("GET /share.zip HTTP/1.1\r\nX-SV-Code: 123456\r\nRange: bytes=0-9\r\n\r\n".utf8))!
check(reqZip.path == "/share.zip" && reqZip.headers["x-sv-code"] == "123456" && reqZip.headers["range"] == "bytes=0-9", "parse /share.zip with header + Range")
check(ShareNet.parseRequest(Data("GET /info HTTP/1.1\r\nHost: x\r\n".utf8)) == nil, "incomplete headers wait")
let okInfo = ShareNet.handle(request: reqInfo, code: "123456", info: inf, zipBytes: inf.bytes, allowBody: true)
check(okInfo.status == 200 && okInfo.body.flatMap { ShareNet.parseInfo($0) } == inf, "/info 200 with matching code")
var bad = reqInfo; bad.query = ["code": "000000"]
check(ShareNet.handle(request: bad, code: "123456", info: inf, zipBytes: inf.bytes, allowBody: true).status == 403, "wrong code → 403")
let zipAll = ShareNet.handle(request: { var r = reqZip; r.headers["range"] = nil; return r }(), code: "123456", info: inf, zipBytes: 1000, allowBody: true)
check(zipAll.status == 200 && zipAll.fileOffset == 0 && zipAll.fileLength == 1000 && zipAll.headers.contains(where: { $0.0 == "Accept-Ranges" && $0.1 == "bytes" }) && zipAll.headers.contains(where: { $0.0 == "Content-Length" && $0.1 == "1000" }), "GET /share.zip 200 + Content-Length + Accept-Ranges")
let zipPart = ShareNet.handle(request: reqZip, code: "123456", info: inf, zipBytes: 1000, allowBody: true)
check(zipPart.status == 206 && zipPart.fileOffset == 0 && zipPart.fileLength == 10 && zipPart.headers.contains(where: { $0.0 == "Content-Range" && $0.1 == "bytes 0-9/1000" }), "GET /share.zip Range → 206")
let zipHead = ShareNet.parseRequest(Data("HEAD /share.zip HTTP/1.1\r\nX-SV-Code: 123456\r\n\r\n".utf8))!
let zipH = ShareNet.handle(request: zipHead, code: "123456", info: inf, zipBytes: 1000, allowBody: true)
check(zipH.status == 200 && zipH.fileLength == 0 && zipH.headers.contains(where: { $0.0 == "Content-Length" && $0.1 == "1000" }), "HEAD /share.zip has Content-Length and no body")
let u = ShareNet.shareURL(host: "192.168.1.8", port: 8770, code: "654321")
check(u.absoluteString == "http://192.168.1.8:8770/share.zip?code=654321" && ShareNet.parseShareURL(u)?.code == "654321" && ShareNet.parseShareURL(u)?.port == 8770, "share URL + QR target")
check(ShareNet.parseAddress("192.168.1.8:8770", code: "654321")?.host == "192.168.1.8" && ShareNet.parseAddress("http://10.0.0.2:9000/share.zip?code=111222", code: "")?.code == "111222", "typed address + code")
var idxP = VaultIndex(); idxP.items = [st("a", mod: 1), st("b", mod: 1, fav: true)]
check(SharePick.all.itemIds(idxP).count == 2 && SharePick.favourites.itemIds(idxP) == ["b"] && SharePick.selected(["a", "nope"]).itemIds(idxP) == ["a"] && !SharePick.all.job(idxP).full, "share pick: All / Favourites / Selected, partial zip (no settings, no tombstones)")
try? FileManager.default.removeItem(at: tmp)
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
