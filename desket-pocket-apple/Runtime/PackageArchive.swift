import CryptoKit
import Foundation
import zlib

/// Pocket v4 only uses regular ZIP32 files, stored or raw DEFLATE.
/// Never materialize archive permissions, links or absolute paths.
nonisolated struct PackageArchive {
    private let bytes: Data
    private static let invalid = PocketError("资源包损坏，或使用了不支持的 ZIP 格式")
    private static let mib = 1 << 20

    init(_ url: URL) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (22...540 * Self.mib).contains(size) else { throw Self.invalid }
        bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    }

    static func crc32Checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { ptr in
            guard let base = ptr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    /// Computes canonical desktop/Android v4 package content hash:
    /// SHA-256("pet-platform-package-v4\0" || uint64_be(manifest.len) || manifest || uint64_be(files.len) || files)
    static func contentHash(manifest: Data, files: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("pet-platform-package-v4\0".utf8))
        var mLen = UInt64(manifest.count).bigEndian
        withUnsafeBytes(of: &mLen) { hasher.update(bufferPointer: $0) }
        hasher.update(data: manifest)
        var fLen = UInt64(files.count).bigEndian
        withUnsafeBytes(of: &fLen) { hasher.update(bufferPointer: $0) }
        hasher.update(data: files)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Both object transfer directions use the index covered by the v4 content hash.
    static func objectIndex(manifest: Data, files: Data, type: String, hash: String) throws -> [JSON] {
        guard contentHash(manifest: manifest, files: files) == hash else { throw PocketError("资源包清单摘要不匹配") }
        guard let outer = try strictPackageJSON(manifest) as? JSON, outer.string("packageType") == type,
              outer.object("fileIndex").string("sha256") == files.digest,
              let rows = try strictPackageJSON(files) as? [JSON], (1...10_000).contains(rows.count) else { throw invalid }
        var total: Int64 = 0
        var paths = Set<String>()
        for row in rows {
            let rel = try path(row.string("path"))
            guard rel.hasPrefix("payload/"), paths.insert(rel.lowercased()).inserted,
                  row.string("sha256").range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                  let size = strictPackageInteger(row["bytes"]), size >= 0, size <= 64 * mib else { throw invalid }
            total += size
            guard total <= 512 * mib else { throw invalid }
        }
        return rows
    }

    /// Writes a standard ZIP32 archive (stored method 0) from an installed v4 package folder.
    static func pack(folder: URL, to destination: URL) throws {
        let fm = FileManager.default
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let filesURL = folder.appendingPathComponent("files.json")
        let indexData = try Data(contentsOf: filesURL)
        guard let rows = try JSONSerialization.jsonObject(with: indexData) as? [JSON] else {
            throw PocketError("文件索引格式无效")
        }
        var entries: [(name: String, url: URL)] = []
        for top in ["manifest.json", "files.json", "signature.json"] {
            let url = folder.appendingPathComponent(top)
            if fm.fileExists(atPath: url.path) { entries.append((top, url)) }
        }
        guard fm.fileExists(atPath: manifestURL.path) else { throw PocketError("缺少资源清单") }
        for row in rows {
            let rel = try path(row.string("path"))
            entries.append((rel, folder.appendingPathComponent(rel)))
        }

        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        fm.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        struct CentralEntry {
            let name: Data
            let crc: UInt32
            let size: UInt32
            let offset: UInt32
        }

        func appendLE16(_ buf: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendLE32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }

        var offset: UInt64 = 0
        var central: [CentralEntry] = []
        for entry in entries {
            let data = try Data(contentsOf: entry.url, options: .mappedIfSafe)
            guard data.count <= Int(UInt32.max), offset <= UInt64(UInt32.max) else {
                throw PocketError("资源包超出 ZIP32 容量上限")
            }
            let nameData = Data(entry.name.utf8)
            let crc = crc32Checksum(data)
            let size = UInt32(data.count)
            let localOffset = UInt32(offset)

            var header = Data(capacity: 30 + nameData.count)
            appendLE32(&header, 0x0403_4b50) // local file header sig
            appendLE16(&header, 20)          // version needed
            appendLE16(&header, 0x0800)      // UTF-8 flag
            appendLE16(&header, 0)           // method: stored
            appendLE16(&header, 0)           // mod time
            appendLE16(&header, 0)           // mod date
            appendLE32(&header, crc)
            appendLE32(&header, size)
            appendLE32(&header, size)
            appendLE16(&header, UInt16(nameData.count))
            appendLE16(&header, 0)           // extra len
            header.append(nameData)

            try handle.write(contentsOf: header)
            if !data.isEmpty { try handle.write(contentsOf: data) }
            offset += UInt64(header.count) + UInt64(data.count)
            central.append(CentralEntry(name: nameData, crc: crc, size: size, offset: localOffset))
        }

        guard offset <= UInt64(UInt32.max) else { throw PocketError("资源包超出 ZIP32 容量上限") }
        let cdOffset = UInt32(offset)
        var cd = Data()
        for item in central {
            appendLE32(&cd, 0x0201_4b50) // central file header sig
            appendLE16(&cd, 20)          // version made by
            appendLE16(&cd, 20)          // version needed
            appendLE16(&cd, 0x0800)      // UTF-8 flag
            appendLE16(&cd, 0)           // method: stored
            appendLE16(&cd, 0)           // mod time
            appendLE16(&cd, 0)           // mod date
            appendLE32(&cd, item.crc)
            appendLE32(&cd, item.size)
            appendLE32(&cd, item.size)
            appendLE16(&cd, UInt16(item.name.count))
            appendLE16(&cd, 0)           // extra len
            appendLE16(&cd, 0)           // comment len
            appendLE16(&cd, 0)           // disk start
            appendLE16(&cd, 0)           // internal attrs
            appendLE32(&cd, 0)           // external attrs
            appendLE32(&cd, item.offset)
            cd.append(item.name)
        }
        var eocd = Data(capacity: 22)
        appendLE32(&eocd, 0x0605_4b50)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, UInt16(central.count))
        appendLE16(&eocd, UInt16(central.count))
        appendLE32(&eocd, UInt32(cd.count))
        appendLE32(&eocd, cdOffset)
        appendLE16(&eocd, 0)
        try handle.write(contentsOf: cd)
        try handle.write(contentsOf: eocd)
    }

    private func read(_ offset: Int, _ count: Int = 4) throws -> Int {
        guard offset >= 0, offset + count <= bytes.count else { throw Self.invalid }
        return bytes[offset..<(offset + count)].reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    private func expand(_ range: Range<Int>, length: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Self.invalid
        }
        defer { inflateEnd(&stream) }
        var data = Data(count: max(1, length))
        let result = bytes.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            data.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(
                    mutating: source.bindMemory(to: UInt8.self).baseAddress?.advanced(by: range.lowerBound))
                stream.avail_in = UInt32(range.count)
                stream.next_out = output.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(output.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.total_out == length, stream.avail_in == 0 else { throw Self.invalid }
        data.count = length
        return data
    }

    static func path(_ value: String) throws -> String {
        let forbidden = CharacterSet(charactersIn: "\\:<>\"|?*").union(.controlCharacters)
        guard (1...240).contains(value.utf16.count),
            value.utf8.elementsEqual(value.precomposedStringWithCanonicalMapping.utf8),
            value.rangeOfCharacter(from: forbidden) == nil,
            value.components(separatedBy: "/").allSatisfy({ !$0.isEmpty && !$0.hasSuffix(".") && !$0.hasSuffix(" ") })
        else { throw PocketError("归档相对路径无效") }
        return value
    }

    func extract(to folder: URL) throws -> Set<String> {
        let end = bytes.count - 22
        guard try read(end) == 0x0605_4b50, try read(end + 4) == 0, try read(end + 20, 2) == 0 else {
            throw Self.invalid
        }
        let count = try read(end + 10, 2)
        var cursor = try read(end + 16)
        let directory = cursor
        guard count <= 10003, try read(end + 8, 2) == count, try read(end + 12) + cursor == end else {
            throw Self.invalid
        }
        var paths = Set<String>()
        var folded = Set<String>()
        var total = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            guard try read(cursor) == 0x0201_4b50, try read(cursor + 8, 2) & 1 == 0 else { throw Self.invalid }
            let method = try read(cursor + 10, 2)
            let crc = try read(cursor + 16)
            let compressed = try read(cursor + 20)
            let length = try read(cursor + 24)
            let nameSize = try read(cursor + 28, 2)
            let nameStart = cursor + 46
            let local = try read(cursor + 42)
            cursor = try nameStart + nameSize + read(cursor + 30, 2) + read(cursor + 32, 2)
            guard cursor <= end, try read(local) == 0x0403_4b50, try read(local + 8, 2) == method,
                try read(local + 26, 2) == nameSize
            else { throw Self.invalid }
            let start = try local + 30 + nameSize + read(local + 28, 2)
            guard start + compressed <= directory else { throw Self.invalid }
            let nameBytes = bytes[nameStart..<(nameStart + nameSize)]
            guard nameBytes == bytes[(local + 30)..<(local + 30 + nameSize)],
                let name = String(data: nameBytes, encoding: .utf8)
            else { throw Self.invalid }
            if name.hasSuffix("/") {
                _ = try Self.path(String(name.dropLast()))
                continue
            }
            let path = try Self.path(name)
            let content = path.hasPrefix("payload/")
            total += length
            guard content || ["manifest.json", "files.json", "signature.json"].contains(path),
                paths.insert(path).inserted, folded.insert(path.lowercased()).inserted,
                length <= (content ? 64 : 8) * Self.mib, total <= 512 * Self.mib
            else { throw PocketError("文件重复、未知或大小超限") }
            let data: Data
            switch method {
            case 0 where compressed == length: data = bytes.subdata(in: start..<(start + length))
            case 8: data = try expand(start..<(start + compressed), length: length)
            default: throw Self.invalid
            }
            let checksum = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(length)) }
            guard checksum == crc else { throw Self.invalid }
            let target = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .withoutOverwriting)
        }
        guard cursor == end else { throw Self.invalid }
        return paths
    }
}
