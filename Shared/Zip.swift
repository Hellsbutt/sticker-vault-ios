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
        throw ZipError.unsupported(8)
        #endif
    }
}
