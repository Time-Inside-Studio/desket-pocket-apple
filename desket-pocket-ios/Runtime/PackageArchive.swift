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
