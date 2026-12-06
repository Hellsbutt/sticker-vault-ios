import Foundation
#if canImport(Compression)
import Compression
#endif

/// Minimal ZIP support: write (stored) for backups, read (stored + deflate) for backups and .wastickers packs.
public enum Zip {
    public struct Entry { public let name: String; public let data: Data }
    public enum ZipError: Error { case badArchive, unsupported(UInt16), corrupt(String) }

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in for b in p { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
        return c ^ 0xFFFFFFFF
    }

    private static func le16(_ v: UInt16, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
    private static func le32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }

    /// Streams a stored (uncompressed) ZIP to `url`. Stickers are already compressed, so storing is fastest.
    public static func write(entries: [(name: String, url: URL)], extra: [Entry], to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        var central = Data(), offset: UInt32 = 0, count: UInt16 = 0
        func add(_ name: String, _ data: Data) {
            let nameData = Data(name.utf8), crc = crc32(data)
            var local = Data()
            le32(0x04034b50, &local); le16(20, &local); le16(0x0800, &local); le16(0, &local); le16(0, &local); le16(0x21, &local)
            le32(crc, &local); le32(UInt32(data.count), &local); le32(UInt32(data.count), &local)
            le16(UInt16(nameData.count), &local); le16(0, &local); local.append(nameData)
            h.write(local); h.write(data)
            var c = Data()
            le32(0x02014b50, &c); le16(20, &c); le16(20, &c); le16(0x0800, &c); le16(0, &c); le16(0, &c); le16(0x21, &c)
            le32(crc, &c); le32(UInt32(data.count), &c); le32(UInt32(data.count), &c)
            le16(UInt16(nameData.count), &c); le16(0, &c); le16(0, &c); le16(0, &c); le16(0, &c); le32(0, &c); le32(offset, &c)
            c.append(nameData); central.append(c)
            offset += UInt32(local.count + data.count); count += 1
        }
        for e in extra { add(e.name, e.data) }
        for e in entries { if let d = try? Data(contentsOf: e.url) { add(e.name, d) } }
        var end = Data()
        le32(0x06054b50, &end); le16(0, &end); le16(0, &end); le16(count, &end); le16(count, &end)
        le32(UInt32(central.count), &end); le32(offset, &end); le16(0, &end)
        h.write(central); h.write(end)
    }

    public static func read(_ d: Data) throws -> [Entry] {
        let b = [UInt8](d)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count >= 22 else { throw ZipError.badArchive }
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65557) { if u32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { throw ZipError.badArchive }
        let n = u16(eocd + 10)
        var p = u32(eocd + 16)
        var out: [Entry] = []
        for _ in 0..<n {
            guard p + 46 <= b.count, u32(p) == 0x02014b50 else { throw ZipError.corrupt("central") }
            let method = UInt16(u16(p + 10)), csize = u32(p + 20), usize = u32(p + 24)
            let nlen = u16(p + 28), xlen = u16(p + 30), clen = u16(p + 32), loff = u32(p + 42)
            let name = String(decoding: b[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + xlen + clen
            guard loff + 30 <= b.count, u32(loff) == 0x04034b50 else { throw ZipError.corrupt("local") }
            let start = loff + 30 + u16(loff + 26) + u16(loff + 28)
            guard start + csize <= b.count else { throw ZipError.corrupt("size") }
            if name.hasSuffix("/") { continue }
            let raw = Data(b[start..<(start + csize)])
            switch method {
            case 0: out.append(Entry(name: name, data: raw))
            case 8: out.append(Entry(name: name, data: try inflate(raw, expected: usize)))
            default: throw ZipError.unsupported(method)
            }
        }
        return out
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
}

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
/// (stored on platforms without the Compression framework — still a valid zip). No data descriptors, no ZIP64.
public final class ZipStreamWriter {
    public enum WriteError: Error, LocalizedError {
        case tooLarge, tooManyEntries
        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "The backup is bigger than 4 GB. Back up fewer folders at a time (One file per folder)."
            case .tooManyEntries: return "Too many files for one backup. Use One file per folder."
            }
        }
    }
    private let sink: ZipSink
    private var central = Data()
    private var count = 0
    public private(set) var bytesWritten: UInt64 = 0

    public init(sink: ZipSink) { self.sink = sink }

    private static func le16(_ v: UInt16, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
    private static func le32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }

    public func addStored(_ name: String, _ data: Data) throws { try add(name, raw: data, payload: data, method: 0) }

    public func addDeflated(_ name: String, _ data: Data) throws {
        if let z = Self.deflate(data), z.count < data.count { try add(name, raw: data, payload: z, method: 8) }
        else { try add(name, raw: data, payload: data, method: 0) }
    }

    private func add(_ name: String, raw: Data, payload: Data, method: UInt16) throws {
        guard count < 65_535 else { throw WriteError.tooManyEntries }
        let offset = bytesWritten
        let nameData = Data(name.utf8), crc = Zip.crc32(raw)
        guard offset + UInt64(30 + nameData.count + payload.count) < 0xFFFF_FFFF else { throw WriteError.tooLarge }
        var local = Data()
        Self.le32(0x04034b50, &local); Self.le16(20, &local); Self.le16(0x0800, &local); Self.le16(method, &local)
        Self.le16(0, &local); Self.le16(0x21, &local)
        Self.le32(crc, &local); Self.le32(UInt32(payload.count), &local); Self.le32(UInt32(raw.count), &local)
        Self.le16(UInt16(nameData.count), &local); Self.le16(0, &local); local.append(nameData)
        try sink.write(local); try sink.write(payload)
        var c = Data()
        Self.le32(0x02014b50, &c); Self.le16(20, &c); Self.le16(20, &c); Self.le16(0x0800, &c); Self.le16(method, &c)
        Self.le16(0, &c); Self.le16(0x21, &c)
        Self.le32(crc, &c); Self.le32(UInt32(payload.count), &c); Self.le32(UInt32(raw.count), &c)
        Self.le16(UInt16(nameData.count), &c); Self.le16(0, &c); Self.le16(0, &c); Self.le16(0, &c); Self.le16(0, &c)
        Self.le32(0, &c); Self.le32(UInt32(offset), &c)
        c.append(nameData); central.append(c)
        bytesWritten += UInt64(local.count + payload.count); count += 1
    }

    public func finish() throws {
        guard bytesWritten + UInt64(central.count) + 22 < 0xFFFF_FFFF else { throw WriteError.tooLarge }
        var end = Data()
        Self.le32(0x06054b50, &end); Self.le16(0, &end); Self.le16(0, &end); Self.le16(UInt16(count), &end); Self.le16(UInt16(count), &end)
        Self.le32(UInt32(central.count), &end); Self.le32(UInt32(bytesWritten), &end); Self.le16(0, &end)
        try sink.write(central); try sink.write(end)
        bytesWritten += UInt64(central.count + end.count)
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
