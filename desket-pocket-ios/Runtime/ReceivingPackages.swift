import Foundation
import Network

/// Files belong to one authenticated foreground session. Archive operations run away from the UI actor.
actor ReceivingPackages {
    nonisolated private struct Transfer {
        let file: URL
        let type: String
        let size: Int
        let sha: String
        var preview: PackageLibrary.Preview?
        var written: Int { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    }
    private let library: PackageLibrary
    private let directory: URL
    private var uploads: [String: Transfer] = [:]
    private var downloads: [String: Transfer] = [:]
    private var busy = false
    private var closed = false

    init(library: PackageLibrary, directory: URL? = nil) throws {
        self.library = library
        self.directory = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    func close() {
        closed = true
        for transfer in uploads.values { transfer.preview?.discard() }
        try? FileManager.default.removeItem(at: directory)
    }

    func request(_ body: JSON, allowed: Set<String>) throws -> JSON {
        guard !closed, !busy else { throw PocketError("资源传输正忙") }
        let scopes = allowed.intersection(body["categories"] as? [String] ?? [])
        let invalid = PocketError("资源请求无效")
        func enabled(_ type: String) -> Bool {
            (type == "collection" && scopes.contains("collections")) || (type == "character" && scopes.contains("characters"))
        }
        let id = body.string("id")
        switch body.string("op") {
        case "list":
            let items = try library.installed().filter { enabled($0.packageType) }
            guard let offset = body["offset"] as? Int, (0...2048).contains(offset) else { throw invalid }
            let revision = Data(items.map(\.id).sorted().joined(separator: ",").utf8).digest
            var result: JSON = ["categories": Array(scopes), "revision": revision]
            if offset == 0 && revision == body.string("knownRevision") { result["unchanged"] = true }
            else if offset < items.count {
                let item = items[offset]
                result["item"] = ["type": item.packageType, "id": item.packageID, "version": item.outer.string("version"), "hash": try item.contentHash()]
                result["next"] = offset + 1
            }
            return result
        case "download":
            let hash = body.string("hash")
            guard let item = try library.installed().first(where: { enabled($0.packageType) && (try? $0.contentHash()) == hash }) else { throw invalid }
            for previous in downloads.values { try? FileManager.default.removeItem(at: previous.file) }
            downloads.removeAll()
            let key = UUID().uuidString.lowercased()
            let file = directory.appendingPathComponent(key)
            try PackageArchive.pack(folder: item.folder, to: file)
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (22...SyncProtocol.maxArchiveBytes).contains(size) else { throw invalid }
            let sha = try PocketPeerClient.sha256File(file)
            downloads[key] = Transfer(file: file, type: item.packageType, size: size, sha: sha)
            return ["id": key, "stream": true, "size": size, "archiveSha256": sha]
        case "release":
            if let item = downloads.removeValue(forKey: id) { try? FileManager.default.removeItem(at: item.file) }
            return ["ok": true]
        case "begin":
            let type = body.string("type"), sha = body.string("sha256")
            guard enabled(type), let size = body["size"] as? Int, (22...SyncProtocol.maxArchiveBytes).contains(size),
                  sha.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw invalid }
            if let (key, item) = uploads.first(where: { $0.value.sha == sha && $0.value.size == size && $0.value.type == type }) {
                return ["id": key, "written": item.written, "size": size, "stream": true]
            }
            guard uploads.count < SyncProtocol.maxBatchItems, uploads.values.reduce(size, { $0 + $1.size }) <= SyncProtocol.maxArchiveBytes else { throw invalid }
            let key = UUID().uuidString.lowercased()
            let file = directory.appendingPathComponent(key)
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw invalid }
            uploads[key] = Transfer(file: file, type: type, size: size, sha: sha)
            return ["id": key, "written": 0, "size": size, "stream": true]
        case "finish":
            guard let item = uploads[id], enabled(item.type), item.written == item.size else { throw invalid }
            guard try PocketPeerClient.sha256File(item.file) == item.sha else {
                uploads[id] = nil
                try? FileManager.default.removeItem(at: item.file)
                throw PocketError("资源包校验失败")
            }
            if item.preview == nil {
                let preview = try library.preview(item.file)
                guard preview.pack.packageType == item.type else { preview.discard(); throw invalid }
                uploads[id]?.preview = preview
            }
            return ["ok": true]
        case "commit":
            let staged = uploads.filter { enabled($0.value.type) && $0.value.preview != nil }
            try library.validateDependencies(staged: staged.values.compactMap { $0.preview?.pack })
            var added = 0
            var pending = 0
            let needsReview = staged.values.contains { $0.preview?.trust.status != .verified }
            for (key, item) in staged.sorted(by: { $0.value.type < $1.value.type }) {
                guard let preview = item.preview else { continue }
                if library.isRemoved(type: item.type, packageID: preview.pack.packageID, version: preview.pack.version) { preview.discard() }
                else if needsReview {
                    try library.queueReview(preview, archive: item.file)
                    preview.discard()
                    pending += 1
                } else { _ = try library.install(preview); added += 1 }
                uploads[key] = nil
                try? FileManager.default.removeItem(at: item.file)
            }
            return ["added": added, "pending": pending]
        default: throw invalid
        }
    }

    private func write(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { completion.resume(throwing: error) } else { completion.resume() }
            })
        }
    }

    func stream(_ connection: NWConnection, method: String, id: String, headers: [String: String], initial: Data) async throws -> JSON? {
        let invalid = PocketError("资源传输无效")
        guard !closed, !busy else { throw invalid }
        busy = true
        defer { busy = false }
        if method == "GET" {
            guard let item = downloads[id] else { throw invalid }
            let range = headers["range"] ?? "bytes=0-"
            guard range.hasPrefix("bytes="), range.hasSuffix("-"), let offset = Int(range.dropFirst(6).dropLast()),
                  (0..<item.size).contains(offset) else { throw invalid }
            let status = offset == 0 ? "200 OK" : "206 Partial Content\r\nContent-Range: bytes \(offset)-\(item.size - 1)/\(item.size)"
            let header = "HTTP/1.1 \(status)\r\nContent-Length: \(item.size - offset)\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nETag: \"\(item.sha)\"\r\nConnection: close\r\n\r\n"
            let file = try FileHandle(forReadingFrom: item.file)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(offset))
            try await write(Data(header.utf8), to: connection)
            while let chunk = try file.read(upToCount: 262144), !chunk.isEmpty {
                guard !closed else { throw invalid }
                try await write(chunk, to: connection)
            }
            return nil
        }
        guard method == "PUT", let item = uploads[id], item.preview == nil, headers["content-type"] == "application/octet-stream",
              let offset = Int(headers["x-upload-offset"] ?? ""), offset == item.written,
              let count = Int(headers["content-length"] ?? ""), count == item.size - offset, count >= initial.count else { throw invalid }
        if headers["expect"]?.lowercased() == "100-continue" {
            try await write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), to: connection)
        }
        let file = try FileHandle(forWritingTo: item.file)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: initial)
        var remaining = count - initial.count
        while remaining > 0 {
            let length = min(remaining, 262144)
            let bytes: Data = try await withCheckedThrowingContinuation { completion in
                connection.receive(minimumIncompleteLength: min(length, 65536), maximumLength: length) { chunk, _, _, error in
                    if let chunk, !chunk.isEmpty { completion.resume(returning: chunk) }
                    else if let error { completion.resume(throwing: error) }
                    else { completion.resume(throwing: invalid) }
                }
            }
            guard !closed else { throw invalid }
            try file.write(contentsOf: bytes)
            remaining -= bytes.count
        }
        return ["written": item.size, "complete": true]
    }
}
