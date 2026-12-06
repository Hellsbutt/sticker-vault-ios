import Foundation
#if canImport(Compression)
import Compression
#endif

/// ZIP support. Reading streams through a random-access source (a FileHandle for backups of any size, or Data for
/// small sticker packs), understands ZIP64 (EOCD64 locator/record, 0x0001 extra fields), STORED and DEFLATE.
public enum Zip {
    public struct Entry { public let name: String; public let data: Data }
    public enum ZipError: Error, LocalizedError {
        case badArchive, unsupported(UInt16), corrupt(String), tooBig(String)
        /// One entry is unreadable: which one and where, so reports are actionable.
        case entry(name: String, offset: UInt64, compressed: UInt64, size: UInt64, why: String)
        public var errorDescription: String? {
            switch self {
            case .badArchive: return "That file isn't a zip (no end record). If it's still copying, wait until it finishes."
            case .unsupported(let m): return "The zip uses compression method \(m), which isn't supported."
            case .corrupt(let w): return "The zip is damaged or incomplete (\(w))."
            case .tooBig(let n): return "\(n) is too big to read into memory."
            case .entry(let n, let off, let c, let u, let why):
                return "\(n) can't be read (\(why); local header at byte \(off), \(c) B compressed, \(u) B)."
            }
        }
    }

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func crc32(_ d: Data) -> UInt32 { crc32Update(0, d) }
    /// Incremental CRC-32 (pass the previous result; start with 0).
    public static func crc32Update(_ prev: UInt32, _ d: Data) -> UInt32 {
        var c: UInt32 = prev ^ 0xFFFFFFFF
        crcTable.withUnsafeBufferPointer { t in
            d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in for b in p { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
        }
        return c ^ 0xFFFFFFFF
    }

    /// Small stored zip from files on disk (kept for simple callers; backups use BackupWriter).
    public static func write(entries: [(name: String, url: URL)], extra: [Entry], to url: URL) throws {
        let sink = try FileSink(url: url)
        let w = ZipStreamWriter(sink: sink)
        for e in extra { try w.addStored(e.name, e.data) }
        for e in entries { if let d = try? Data(contentsOf: e.url) { try w.addStored(e.name, d) } }
        try w.finish(); try sink.close()
    }

    /// Whole-archive read into memory: only for small archives (sticker packs, tests). Backups use ZipReader.
    public static func read(_ d: Data) throws -> [Entry] {
        let r = try ZipReader(source: DataSource(d))
        return try r.entries.filter { !$0.isDirectory }.map { Entry(name: $0.name, data: try r.data($0, limit: Int.max)) }
    }

    static func inflate(_ raw: Data, expected: Int) throws -> Data {
        #if canImport(Compression)
        if expected == 0 { return Data() }
        var dst = Data(count: expected)
        let got = dst.withUnsafeMutableBytes { (dp: UnsafeMutableRawBufferPointer) -> Int in
            raw.withUnsafeBytes { (sp: UnsafeRawBufferPointer) -> Int in
                compression_decode_buffer(dp.bindMemory(to: UInt8.self).baseAddress!, expected,
                                          sp.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard got == expected else { throw ZipError.corrupt("inflate") }
        return dst
        #else
        let out = try Inflate.raw(raw)
        guard out.count == expected else { throw ZipError.corrupt("inflate") }
        return out
        #endif
    }

    /// Runs `body` inside an autorelease pool where one exists, so per-chunk Data buffers are freed right away.
    @inline(__always) static func pool<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool { try body() }
        #else
        return try body()
        #endif
    }
}

/// Random-access bytes for ZipReader.
public protocol ZipSource: AnyObject {
    var size: UInt64 { get }
    func read(at offset: UInt64, count: Int) throws -> Data
}

public final class FileSource: ZipSource {
    let handle: FileHandle
    public let size: UInt64
    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        size = try handle.seekToEnd()
    }
    deinit { try? handle.close() }
    public func read(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: count) ?? Data()
    }
}

public final class DataSource: ZipSource {
    let data: Data
    public var size: UInt64 { UInt64(data.count) }
    public init(_ d: Data) { data = d }
    public func read(at offset: UInt64, count: Int) throws -> Data {
        let s = data.startIndex + Int(min(offset, size)), e = min(s + count, data.endIndex)
        return Data(data[s..<e])
    }
}

/// Streaming ZIP reader. Memory: the central directory entry list (~100 B per file) plus one chunk (1 MB) at a time,
/// whatever the archive size.
public final class ZipReader {
    public struct Entry {
        public let name: String
        public let method: UInt16
        public let crc: UInt32
        public let compressedSize: UInt64
        public let size: UInt64
        public let localOffset: UInt64
        public var isDirectory: Bool { name.hasSuffix("/") }
    }
    public struct Cancelled: Error, LocalizedError { public init() {}; public var errorDescription: String? { "Cancelled" } }

    public static let chunk = 1 << 20
    public let source: ZipSource
    public private(set) var entries: [Entry] = []
    public private(set) var isZip64 = false

    // Small read-ahead window used while parsing headers.
    private var winStart: UInt64 = 0
    private var win = [UInt8]()

    public convenience init(url: URL) throws { try self.init(source: FileSource(url: url)) }

    public init(source: ZipSource) throws {
        self.source = source
        try parseDirectory()
    }

    private func bytes(_ off: UInt64, _ n: Int) throws -> ArraySlice<UInt8> {
        if off < winStart || off + UInt64(n) > winStart + UInt64(win.count) {
            guard off + UInt64(n) <= source.size else { throw Zip.ZipError.corrupt("past end") }
            win = [UInt8](try source.read(at: off, count: max(n, 256 * 1024)))
            winStart = off
            guard win.count >= n else { throw Zip.ZipError.corrupt("short read") }
        }
        let i = Int(off - winStart)
        return win[i..<(i + n)]
    }
    private static func u16(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64 { let s = b.startIndex + i; return UInt64(b[s]) | UInt64(b[s + 1]) << 8 }
    private static func u32(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64 { u16(b, i) | u16(b, i + 2) << 16 }
    private static func u64(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt64 { u32(b, i) | u32(b, i + 4) << 32 }

    private func parseDirectory() throws {
        let size = source.size
        guard size >= 22 else { throw Zip.ZipError.badArchive }
        let tailLen = Int(min(size, 22 + 65_535 + 20))
        let tailStart = size - UInt64(tailLen)
        let tail = [UInt8](try source.read(at: tailStart, count: tailLen))
        guard tail.count == tailLen else { throw Zip.ZipError.corrupt("tail") }
        let t = tail[...]
        var e = tailLen - 22
        while e >= 0 && !(tail[e] == 0x50 && tail[e + 1] == 0x4b && tail[e + 2] == 5 && tail[e + 3] == 6) { e -= 1 }
        guard e >= 0 else { throw Zip.ZipError.badArchive }
        var count = Self.u16(t, e + 10), cdSize = Self.u32(t, e + 12), cdOffset = Self.u32(t, e + 16)
        // ZIP64: locator sits right before the EOCD.
        let locAt = UInt64(e) + tailStart
        if locAt >= 20 {
            let loc = try bytes(locAt - 20, 20)
            if Self.u32(loc, 0) == 0x07064b50 {
                let recAt = Self.u64(loc, 8)
                let rec = try bytes(recAt, 56)
                guard Self.u32(rec, 0) == 0x06064b50 else { throw Zip.ZipError.corrupt("zip64 end record") }
                count = Self.u64(rec, 32); cdSize = Self.u64(rec, 40); cdOffset = Self.u64(rec, 48)
                isZip64 = true
            }
        }
        guard cdOffset + cdSize <= size else { throw Zip.ZipError.corrupt("central directory offset") }
        var p = cdOffset
        var out: [Entry] = []
        out.reserveCapacity(Int(min(count, 1_000_000)))
        for _ in 0..<count {
            let h = try bytes(p, 46)
            guard Self.u32(h, 0) == 0x02014b50 else { throw Zip.ZipError.corrupt("central") }
            let method = UInt16(Self.u16(h, 10)), crc = UInt32(Self.u32(h, 16))
            var csize = Self.u32(h, 20), usize = Self.u32(h, 24)
            let nlen = Int(Self.u16(h, 28)), xlen = Int(Self.u16(h, 30)), clen = Int(Self.u16(h, 32))
            var loff = Self.u32(h, 42)
            let var_ = try bytes(p + 46, nlen + xlen)
            let name = String(decoding: var_.prefix(nlen), as: UTF8.self)
            if usize == 0xFFFF_FFFF || csize == 0xFFFF_FFFF || loff == 0xFFFF_FFFF {
                var x = nlen
                while x + 4 <= nlen + xlen {
                    let id = Self.u16(var_, x), len = Int(Self.u16(var_, x + 2))
                    if id == 0x0001 {
                        var q = x + 4
                        let end = q + len
                        if usize == 0xFFFF_FFFF, q + 8 <= end { usize = Self.u64(var_, q); q += 8 }
                        if csize == 0xFFFF_FFFF, q + 8 <= end { csize = Self.u64(var_, q); q += 8 }
                        if loff == 0xFFFF_FFFF, q + 8 <= end { loff = Self.u64(var_, q); q += 8 }
                        isZip64 = true
                        break
                    }
                    x += 4 + len
                }
            }
            out.append(Entry(name: name, method: method, crc: crc, compressedSize: csize, size: usize, localOffset: loff))
            p += UInt64(46 + nlen + xlen + clen)
        }
        entries = out
    }

    func fail(_ e: Entry, _ why: String) -> Zip.ZipError {
        .entry(name: e.name, offset: e.localOffset, compressed: e.compressedSize, size: e.size, why: why)
    }

    /// Where the entry's bytes start (after its local header). Sizes always come from the central directory (the local
    /// header may hold zeros + a data descriptor, or 0xFFFFFFFF + a ZIP64 extra of a different length).
    public func dataOffset(_ e: Entry) throws -> UInt64 {
        guard e.localOffset + 30 <= source.size else { throw fail(e, "local header past the end of the file (\(source.size) B)") }
        let h = try bytes(e.localOffset, 30)
        guard Self.u32(h, 0) == 0x04034b50 else { throw fail(e, "no local header signature") }
        let start = e.localOffset + 30 + Self.u16(h, 26) + Self.u16(h, 28)
        guard start + e.compressedSize <= source.size else { throw fail(e, "data runs past the end of the file (\(source.size) B)") }
        return start
    }

    /// Streams the entry's uncompressed bytes to `write` in chunks and checks the CRC.
    /// `progress(bytesOfThisEntryConsumed)` returning false cancels.
    public func stream(_ e: Entry, to write: (Data) throws -> Void, progress: (UInt64) -> Bool = { _ in true }) throws {
        var pos = try dataOffset(e)
        var left = e.compressedSize
        var crc: UInt32 = 0, produced: UInt64 = 0
        func emit(_ d: Data) throws { crc = Zip.crc32Update(crc, d); produced += UInt64(d.count); try write(d) }
        switch e.method {
        case 0:
            while left > 0 {
                try Zip.pool {
                    let n = Int(min(left, UInt64(Self.chunk)))
                    let d = try source.read(at: pos, count: n)
                    guard d.count == n else { throw fail(e, "short read: \(d.count) of \(n) B at byte \(pos)") }
                    try emit(d)
                    pos += UInt64(n); left -= UInt64(n)
                }
                if !progress(e.compressedSize - left) { throw Cancelled() }
            }
        case 8:
            do { try inflateStream(from: pos, count: e.compressedSize, emit: emit, progress: progress) }
            catch let InflateDriver.Failure.truncated(consumed) { throw fail(e, "inflate truncated: deflate stream didn't end after all \(consumed) compressed bytes, \(produced) B out") }
            catch InflateDriver.Failure.stalled { throw fail(e, "inflate stalled after \(produced) B out") }
            catch let Zip.ZipError.corrupt(w) { throw fail(e, w + " after \(produced) B out") }
        default: throw Zip.ZipError.unsupported(e.method)
        }
        guard produced == e.size else { throw fail(e, "got \(produced) B, expected \(e.size)") }
        guard crc == e.crc else { throw fail(e, String(format: "checksum %08x, expected %08x", crc, e.crc)) }
    }

    /// Inflates `count` compressed bytes from `start` through a step-wise engine (Apple Compression on iOS, a pure-Swift
    /// engine on Linux) with the same driver, so the Linux tests exercise the loop the iPhone runs.
    private func inflateStream(from start: UInt64, count: UInt64, emit: (Data) throws -> Void, progress: (UInt64) -> Bool) throws {
        #if canImport(Compression)
        var engine = try AppleInflateEngine()
        #else
        guard count <= 256 << 20 else { throw Zip.ZipError.tooBig("deflated entry") }
        var engine = BufferedInflateEngine()
        #endif
        try InflateDriver.run(total: count, chunk: Self.chunk, read: { off, n in try self.source.read(at: start + off, count: n) },
                              step: { try engine.step($0, finalize: $1, emit: emit) }, progress: progress)
    }

    /// Small entry into memory (manifest, settings, pack images). Refuses anything bigger than `limit`.
    public func data(_ e: Entry, limit: Int = 128 << 20) throws -> Data {
        guard e.size <= UInt64(limit) else { throw Zip.ZipError.tooBig(e.name) }
        var out = Data(); out.reserveCapacity(Int(e.size))
        try stream(e, to: { out.append($0) })
        return out
    }

    /// Streams the entry into `url` via `url.part`, then moves it into place. Removes the partial file on failure.
    public func extract(_ e: Entry, to url: URL, progress: (UInt64) -> Bool = { _ in true }) throws {
        let fm = FileManager.default
        let part = url.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: part.path])
        }
        do {
            let h = try FileHandle(forWritingTo: part)
            do {
                try stream(e, to: { try h.write(contentsOf: $0) }, progress: progress)
                try h.close()
            } catch { try? h.close(); throw error }
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            try fm.moveItem(at: part, to: url)
        } catch { try? fm.removeItem(at: part); throw error }
    }

    /// Entry names that are safe to place under a folder (no absolute paths, no "..").
    public static func isSafe(_ name: String) -> Bool {
        let n = name.replacingOccurrences(of: "\\", with: "/")
        return !n.hasPrefix("/") && !n.split(separator: "/").contains("..") && !n.isEmpty
    }
}

/// Drives a step-wise inflater over a compressed range read in chunks. Robust to decoders that consume input early and
/// hand back output over several later calls (Apple's Compression does this for multi-block streams): it keeps calling
/// with FINALIZE until the decoder reports the end, and only calls the data truncated when a call with all input given
/// makes no progress at all. (3.1.4 stopped one call too early there: "inflate truncated" on big manifests.)
public enum InflateDriver {
    public enum Failure: Error, Equatable { case truncated(UInt64), stalled }
    public struct Step { public var consumed: Int; public var produced: Int; public var ended: Bool
        public init(consumed: Int, produced: Int, ended: Bool) { self.consumed = consumed; self.produced = produced; self.ended = ended }
    }

    /// - read(offset, count): compressed bytes relative to the start of the range.
    /// - step(buffer, finalize): feed `buffer` (unconsumed input; empty when none is left); emit output; report progress.
    public static func run(total: UInt64, chunk: Int, read: (UInt64, Int) throws -> Data,
                           step: (Data, Bool) throws -> Step, progress: (UInt64) -> Bool = { _ in true }) throws {
        var off: UInt64 = 0
        var pending = Data()
        var idle = 0
        while true {
            if pending.isEmpty && off < total {
                let n = Int(min(total - off, UInt64(chunk)))
                pending = try read(off, n)
                guard pending.count == n else { throw Zip.ZipError.corrupt("short read: \(pending.count) of \(n) B at +\(off)") }
                off += UInt64(n)
                if !progress(off) { throw ZipReader.Cancelled() }
            }
            let finalize = off == total
            let r = try Zip.pool { try step(pending, finalize) }
            if r.consumed > 0 { pending = r.consumed >= pending.count ? Data() : Data(pending.dropFirst(r.consumed)) }
            if r.ended { return }
            if r.consumed == 0 && r.produced == 0 {
                idle += 1
                if finalize && pending.isEmpty { if idle >= 3 { throw Failure.truncated(total) } }
                else if idle >= 64 { throw Failure.stalled }
            } else { idle = 0 }
        }
    }
}

#if canImport(Compression)
/// Apple Compression raw-DEFLATE decoder, one call per step.
final class AppleInflateEngine {
    private var s: compression_stream
    private let cap = 256 * 1024
    private let dst: UnsafeMutablePointer<UInt8>
    init() throws {
        dst = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        s = compression_stream(dst_ptr: dst, dst_size: cap, src_ptr: UnsafePointer(dst), src_size: 0, state: nil)
        guard compression_stream_init(&s, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { dst.deallocate(); throw Zip.ZipError.corrupt("inflate init") }
    }
    deinit { compression_stream_destroy(&s); dst.deallocate() }
    func step(_ input: Data, finalize: Bool, emit: (Data) throws -> Void) throws -> InflateDriver.Step {
        let flags = finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        let (st, consumed, produced): (compression_status, Int, Int) = input.withUnsafeBytes { (sp: UnsafeRawBufferPointer) in
            let base = sp.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(dst)
            s.src_ptr = base; s.src_size = input.count
            s.dst_ptr = dst; s.dst_size = cap
            let st = compression_stream_process(&s, flags)
            return (st, input.count - s.src_size, cap - s.dst_size)
        }
        guard st != COMPRESSION_STATUS_ERROR else { throw Zip.ZipError.corrupt("inflate data error") }
        if produced > 0 { try emit(Data(bytes: dst, count: produced)) }
        return InflateDriver.Step(consumed: consumed, produced: produced, ended: st == COMPRESSION_STATUS_END)
    }
}
#else
/// Linux test host: collects the input, inflates it with the pure-Swift decoder at FINALIZE, then hands the output back
/// 64 KB per call: the same "input gone, output still coming" pattern that broke 3.1.4 on the iPhone.
struct BufferedInflateEngine {
    var input = Data(), out: Data?, sent = 0
    static let piece = 64 * 1024
    mutating func step(_ d: Data, finalize: Bool, emit: (Data) throws -> Void) throws -> InflateDriver.Step {
        input.append(d)
        guard finalize else { return InflateDriver.Step(consumed: d.count, produced: 0, ended: false) }
        if out == nil {
            do { out = try Inflate.raw(input) } catch { throw InflateDriver.Failure.truncated(UInt64(input.count)) }
            input = Data()
        }
        let o = out!
        let n = min(Self.piece, o.count - sent)
        if n > 0 { try emit(o.subdata(in: (o.startIndex + sent)..<(o.startIndex + sent + n))); sent += n }
        return InflateDriver.Step(consumed: d.count, produced: n, ended: sent == o.count)
    }
}
#endif

#if !canImport(Compression)
/// Small pure-Swift DEFLATE decoder (RFC 1951) for platforms without Apple's Compression framework (the Linux
/// test host), so Android-made backups (deflated JSON) can be read in tests.
enum Inflate {
    struct Huffman { var counts = [Int](repeating: 0, count: 16); var symbols: [Int] = [] }
    static func build(_ lengths: [Int]) -> Huffman {
        var h = Huffman()
        for l in lengths { h.counts[l] += 1 }
        h.counts[0] = 0
        var offs = [Int](repeating: 0, count: 16)
        for i in 1..<16 { offs[i] = offs[i - 1] + h.counts[i - 1] }
        h.symbols = [Int](repeating: 0, count: lengths.count)
        for (s, l) in lengths.enumerated() where l != 0 { h.symbols[offs[l]] = s; offs[l] += 1 }
        return h
    }
    static let lbase = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
    static let lext = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0]
    static let dbase = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577]
    static let dext = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13]

    static func raw(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        var pos = 0, bitbuf = 0, bitcnt = 0
        var out = [UInt8]()
        func bits(_ n: Int) throws -> Int {
            var v = bitbuf
            while bitcnt < n {
                guard pos < b.count else { throw Zip.ZipError.corrupt("inflate eof") }
                v |= Int(b[pos]) << bitcnt; pos += 1; bitcnt += 8
            }
            bitbuf = v >> n; bitcnt -= n
            return v & ((1 << n) - 1)
        }
        func decode(_ h: Huffman) throws -> Int {
            var code = 0, first = 0, index = 0
            for len in 1..<16 {
                code |= try bits(1)
                let count = h.counts[len]
                if code - count < first { return h.symbols[index + (code - first)] }
                index += count; first += count; first <<= 1; code <<= 1
            }
            throw Zip.ZipError.corrupt("inflate code")
        }
        func codes(_ lit: Huffman, _ dist: Huffman) throws {
            while true {
                var sym = try decode(lit)
                if sym < 256 { out.append(UInt8(sym)); continue }
                if sym == 256 { return }
                sym -= 257
                guard sym < 29 else { throw Zip.ZipError.corrupt("inflate len") }
                let len = lbase[sym] + (try bits(lext[sym]))
                let ds = try decode(dist)
                guard ds < 30 else { throw Zip.ZipError.corrupt("inflate dist") }
                let d = dbase[ds] + (try bits(dext[ds]))
                guard d <= out.count else { throw Zip.ZipError.corrupt("inflate back") }
                for _ in 0..<len { out.append(out[out.count - d]) }
            }
        }
        var last = 0
        repeat {
            last = try bits(1)
            let type = try bits(2)
            switch type {
            case 0:
                bitbuf = 0; bitcnt = 0
                guard pos + 4 <= b.count else { throw Zip.ZipError.corrupt("inflate stored") }
                let len = Int(b[pos]) | Int(b[pos + 1]) << 8; pos += 4
                guard pos + len <= b.count else { throw Zip.ZipError.corrupt("inflate stored len") }
                out.append(contentsOf: b[pos..<(pos + len)]); pos += len
            case 1:
                var l = [Int](repeating: 8, count: 288)
                for i in 144..<256 { l[i] = 9 }
                for i in 256..<280 { l[i] = 7 }
                try codes(build(l), build([Int](repeating: 5, count: 30)))
            case 2:
                let nlen = try bits(5) + 257, ndist = try bits(5) + 1, ncode = try bits(4) + 4
                let order = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<ncode { cl[order[i]] = try bits(3) }
                let ch = build(cl)
                var lens = [Int]()
                while lens.count < nlen + ndist {
                    let s = try decode(ch)
                    if s < 16 { lens.append(s) }
                    else if s == 16 { guard let p = lens.last else { throw Zip.ZipError.corrupt("inflate rep") }; for _ in 0..<(3 + (try bits(2))) { lens.append(p) } }
                    else if s == 17 { for _ in 0..<(3 + (try bits(3))) { lens.append(0) } }
                    else { for _ in 0..<(11 + (try bits(7))) { lens.append(0) } }
                }
                try codes(build(Array(lens[0..<nlen])), build(Array(lens[nlen..<(nlen + ndist)])))
            default: throw Zip.ZipError.corrupt("inflate type")
            }
        } while last == 0
        return Data(out)
    }
}
#endif

/// Where a streamed ZIP goes (a file in a picked folder, a temp file for Share, or memory in tests).
public protocol ZipSink: AnyObject {
    func write(_ d: Data) throws
}

public final class FileSink: ZipSink {
    let handle: FileHandle
    public let url: URL
    public init(url: URL) throws {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
    }
    public func write(_ d: Data) throws {
        if #available(iOS 13.4, macOS 10.15.4, *) { try handle.write(contentsOf: d) } else { handle.write(d) }
    }
    public func close() throws {
        if #available(iOS 13.4, macOS 10.15.4, *) { try handle.synchronize(); try handle.close() } else { handle.synchronizeFile(); handle.closeFile() }
    }
}

public final class DataSink: ZipSink {
    public private(set) var data = Data()
    public init() {}
    public func write(_ d: Data) throws { data.append(d) }
}

/// v3.1 streaming ZIP writer (same layout as Android 3.2.1): media STORED with a precomputed CRC, JSON DEFLATED
/// (stored on platforms without the Compression framework — still a valid zip). No data descriptors.
/// Switches to ZIP64 records automatically past 4 GB / 65,535 entries (or always with `forceZip64`, for tests).
/// Local headers only get a ZIP64 extra when an entry itself is ≥ 4 GB (or forced), so Android's streaming
/// ZipInputStream reads every normal backup exactly as before.
public final class ZipStreamWriter {
    private let sink: ZipSink
    private let force64: Bool
    private var central = Data()
    private var count = 0
    public private(set) var bytesWritten: UInt64 = 0
    public private(set) var usedZip64 = false

    /// - startOffset: bytes already in the file before the zip starts (appending after other data).
    public init(sink: ZipSink, forceZip64: Bool = false, startOffset: UInt64 = 0) { self.sink = sink; force64 = forceZip64; bytesWritten = startOffset }

    private static func le16(_ v: UInt16, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
    private static func le32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    private static func le64(_ v: UInt64, _ d: inout Data) { for s in stride(from: 0, to: 64, by: 8) { d.append(UInt8((v >> UInt64(s)) & 0xFF)) } }
    private static let max32: UInt64 = 0xFFFF_FFFF

    public func addStored(_ name: String, _ data: Data) throws { try add(name, raw: data, payload: data, method: 0) }

    public func addDeflated(_ name: String, _ data: Data) throws {
        if let z = Self.deflate(data), z.count < data.count { try add(name, raw: data, payload: z, method: 8) }
        else { try add(name, raw: data, payload: data, method: 0) }
    }

    private func add(_ name: String, raw: Data, payload: Data, method: UInt16) throws {
        let offset = bytesWritten
        let nameData = Data(name.utf8), crc = Zip.crc32(raw)
        let usize = UInt64(raw.count), csize = UInt64(payload.count)
        let sizes64 = force64 || usize >= Self.max32 || csize >= Self.max32
        let off64 = force64 || offset >= Self.max32
        if sizes64 || off64 { usedZip64 = true }
        var local = Data()
        var lx = Data()
        if sizes64 { Self.le16(1, &lx); Self.le16(16, &lx); Self.le64(usize, &lx); Self.le64(csize, &lx) }
        Self.le32(0x04034b50, &local); Self.le16(sizes64 ? 45 : 20, &local); Self.le16(0x0800, &local); Self.le16(method, &local)
        Self.le16(0, &local); Self.le16(0x21, &local)
        Self.le32(crc, &local)
        Self.le32(sizes64 ? 0xFFFF_FFFF : UInt32(csize), &local); Self.le32(sizes64 ? 0xFFFF_FFFF : UInt32(usize), &local)
        Self.le16(UInt16(nameData.count), &local); Self.le16(UInt16(lx.count), &local); local.append(nameData); local.append(lx)
        try sink.write(local); try sink.write(payload)
        var cx = Data()
        if sizes64 || off64 {
            var body = Data()
            if sizes64 { Self.le64(usize, &body); Self.le64(csize, &body) }
            if off64 { Self.le64(offset, &body) }
            Self.le16(1, &cx); Self.le16(UInt16(body.count), &cx); cx.append(body)
        }
        let v: UInt16 = (sizes64 || off64) ? 45 : 20
        var c = Data()
        Self.le32(0x02014b50, &c); Self.le16(v, &c); Self.le16(v, &c); Self.le16(0x0800, &c); Self.le16(method, &c)
        Self.le16(0, &c); Self.le16(0x21, &c)
        Self.le32(crc, &c)
        Self.le32(sizes64 ? 0xFFFF_FFFF : UInt32(csize), &c); Self.le32(sizes64 ? 0xFFFF_FFFF : UInt32(usize), &c)
        Self.le16(UInt16(nameData.count), &c); Self.le16(UInt16(cx.count), &c); Self.le16(0, &c); Self.le16(0, &c); Self.le16(0, &c)
        Self.le32(0, &c); Self.le32(off64 ? 0xFFFF_FFFF : UInt32(offset), &c)
        c.append(nameData); c.append(cx); central.append(c)
        bytesWritten += UInt64(local.count) + csize; count += 1
    }

    public func finish() throws {
        let cdOffset = bytesWritten, cdSize = UInt64(central.count)
        let need64 = force64 || usedZip64 || count >= 0xFFFF || cdOffset >= Self.max32 || cdSize >= Self.max32
        var end = Data()
        if need64 {
            usedZip64 = true
            let recAt = cdOffset + cdSize
            Self.le32(0x06064b50, &end); Self.le64(44, &end); Self.le16(45, &end); Self.le16(45, &end)
            Self.le32(0, &end); Self.le32(0, &end)
            Self.le64(UInt64(count), &end); Self.le64(UInt64(count), &end); Self.le64(cdSize, &end); Self.le64(cdOffset, &end)
            Self.le32(0x07064b50, &end); Self.le32(0, &end); Self.le64(recAt, &end); Self.le32(1, &end)
        }
        let n16 = force64 ? 0xFFFF : UInt16(min(count, 0xFFFF))
        Self.le32(0x06054b50, &end); Self.le16(0, &end); Self.le16(0, &end); Self.le16(n16, &end); Self.le16(n16, &end)
        Self.le32(force64 || cdSize >= Self.max32 ? 0xFFFF_FFFF : UInt32(cdSize), &end)
        Self.le32(force64 || cdOffset >= Self.max32 ? 0xFFFF_FFFF : UInt32(cdOffset), &end); Self.le16(0, &end)
        try sink.write(central); try sink.write(end)
        bytesWritten += cdSize + UInt64(end.count)
    }

    static func deflate(_ d: Data) -> Data? {
        #if canImport(Compression)
        if d.isEmpty { return nil }
        let cap = d.count + 1024
        var dst = Data(count: cap)
        let n = dst.withUnsafeMutableBytes { (dp: UnsafeMutableRawBufferPointer) -> Int in
            d.withUnsafeBytes { (sp: UnsafeRawBufferPointer) -> Int in
                compression_encode_buffer(dp.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          sp.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? dst.prefix(n) : nil
        #else
        return nil
        #endif
    }
}
