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
    print("big: zip \(zsize) B, zip64=\(r.zip64), entries=\(zr.entries.count), added=\(r.added), extracted=\(r.bytes) B, sizes=\(sizes), \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    print("big: peak RSS before \(before / 1048576) MB, after \(after / 1048576) MB, growth \((after - before) / 1048576) MB")
    let ok = r.zip64 && r.added == idx.items.count && r.added > 0 && sizes.allSatisfy { $0 > 0 } && after - before < 48 << 20
    print(ok ? "big: PASS" : "big: FAIL")
    exit(ok ? 0 : 1)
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
try? FileManager.default.removeItem(at: tmp)
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
