import Foundation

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

try? FileManager.default.removeItem(at: tmp)
print("\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
