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
    nonisolated private struct ObjectTransfer: @unchecked Sendable {
        let id: String
        let hash: String
        let type: String
        let dir: URL
        let expectedBySha: [String: Int]
        let pathsBySha: [String: [String]]
        var present: Set<String>
    }
    private let library: PackageLibrary
    private let directory: URL
    private var uploads: [String: Transfer] = [:]
    private var downloads: [String: Transfer] = [:]
    private var objectUploads: [String: ObjectTransfer] = [:]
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
        for transfer in objectUploads.values { try? FileManager.default.removeItem(at: transfer.dir) }
        objectUploads.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func localBlobMap(allowed: Set<String>) -> [String: URL] {
        var map: [String: URL] = [:]
        guard let items = try? library.installed() else { return map }
        for item in items {
            let cat = item.isCollection ? "collections" : "characters"
            guard allowed.contains(cat) else { continue }
            let indexURL = item.folder.appendingPathComponent("files.json")
            guard let data = try? Data(contentsOf: indexURL),
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [JSON] else { continue }
            for row in rows {
                let sha = row.string("sha256")
                let rel = row.string("path")
                if sha.count == 64, rel.hasPrefix("payload/"), map[sha] == nil {
                    let full = item.folder.appendingPathComponent(rel)
                    if FileManager.default.fileExists(atPath: full.path) { map[sha] = full }
                }
            }
        }
        return map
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
        case "plan":
            let hash = body.string("hash")
            guard let item = try library.installed().first(where: { enabled($0.packageType) && (try? $0.contentHash()) == hash }) else { throw invalid }
            let manifestData = try Data(contentsOf: item.folder.appendingPathComponent("manifest.json"))
            let filesData = try Data(contentsOf: item.folder.appendingPathComponent("files.json"))
            let sigURL = item.folder.appendingPathComponent("signature.json")
            let sigData = try? Data(contentsOf: sigURL)
            let rows = try JSONSerialization.jsonObject(with: filesData) as? [JSON] ?? []
            var out: JSON = [
                "hash": hash,
                "type": item.packageType,
                "manifest": manifestData.base64EncodedString(),
                "files": filesData.base64EncodedString(),
                "items": rows,
            ]
            if let sigData { out["signature"] = sigData.base64EncodedString() }
            return out
        case "missing":
            let type = body.string("type")
            let hash = body.string("hash")
            guard enabled(type), hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                  let manifestData = Data(base64Encoded: body.string("manifest")),
                  let filesData = Data(base64Encoded: body.string("files")),
                  manifestData.count <= 1024 * 1024, filesData.count <= 1024 * 1024 else { throw invalid }
            let rows = try PackageArchive.objectIndex(manifest: manifestData, files: filesData, type: type, hash: hash)
            let tid = UUID().uuidString.lowercased()
            let dir = directory.appendingPathComponent("obj-" + tid, isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try manifestData.write(to: dir.appendingPathComponent("manifest.json"))
            try filesData.write(to: dir.appendingPathComponent("files.json"))
            if let sigData = Data(base64Encoded: body.string("signature")), !sigData.isEmpty {
                try sigData.write(to: dir.appendingPathComponent("signature.json"))
            }
            var expectedBySha: [String: Int] = [:]
            var pathsBySha: [String: [String]] = [:]
            for row in rows {
                let rel = try PackageArchive.path(row.string("path"))
                let sha = row.string("sha256")
                guard rel.hasPrefix("payload/"), sha.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                      let bytes = strictPackageInteger(row["bytes"]) else { throw invalid }
                expectedBySha[sha] = Int(bytes)
                pathsBySha[sha, default: []].append(rel)
            }
            let existing = localBlobMap(allowed: ["characters", "collections"])
            var present = Set<String>()
            var missing: [String] = []
            for (sha, rels) in pathsBySha {
                if let localURL = existing[sha] {
                    for rel in rels {
                        let dst = dir.appendingPathComponent(rel)
                        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                        try fm.copyItem(at: localURL, to: dst)
                    }
                    present.insert(sha)
                } else {
                    missing.append(sha)
                }
            }
            objectUploads[tid] = ObjectTransfer(id: tid, hash: hash, type: type, dir: dir, expectedBySha: expectedBySha, pathsBySha: pathsBySha, present: present)
            return ["id": tid, "missing": missing]
        case "commit-objects":
            guard let transfer = objectUploads[id], enabled(transfer.type) else { throw invalid }
            guard transfer.present.count == transfer.expectedBySha.count else { throw PocketError("仍有未完成的文件对象") }
            objectUploads.removeValue(forKey: id)
            defer { try? FileManager.default.removeItem(at: transfer.dir) }
            let manifestData = try Data(contentsOf: transfer.dir.appendingPathComponent("manifest.json"))
            let outer = try JSONSerialization.jsonObject(with: manifestData) as? JSON ?? [:]
            if library.isRemoved(type: transfer.type, packageID: outer.string("packageId"), version: outer.string("version")) {
                return ["added": 0, "pending": 0]
            }
            _ = try library.installStagedObjects(stage: transfer.dir, expectedType: transfer.type, expectedContentHash: transfer.hash)
            return ["added": 1, "pending": 0]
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
            for (key, item) in staged.sorted(by: { $0.value.type < $1.value.type }) {
                guard let preview = item.preview else { continue }
                if library.isRemoved(type: item.type, packageID: preview.pack.packageID, version: preview.pack.version) { preview.discard() }
                else { _ = try library.install(preview, trustedSync: true); added += 1 }
                uploads[key] = nil
                try? FileManager.default.removeItem(at: item.file)
            }
            return ["added": added, "pending": 0]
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

    func streamObject(
        _ connection: NWConnection,
        method: String,
        query: [String: String],
        headers: [String: String],
        initial: Data,
        allowed: Set<String>
    ) async throws -> JSON? {
        let invalid = PocketError("对象传输无效")
        guard !closed, let sha = query["sha"], sha.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw invalid }
        if method == "GET" {
            guard let pkgHash = query["hash"], pkgHash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw invalid }
            let item = try library.installed().first {
                allowed.contains($0.isCollection ? "collections" : "characters") && (try? $0.contentHash()) == pkgHash
            }
            guard let item else { throw invalid }
            let indexData = try Data(contentsOf: item.folder.appendingPathComponent("files.json"))
            guard let rows = try JSONSerialization.jsonObject(with: indexData) as? [JSON],
                  let row = rows.first(where: { $0.string("sha256") == sha }) else { throw invalid }
            let rel = try PackageArchive.path(row.string("path"))
            let fileURL = item.folder.appendingPathComponent(rel)
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let header = "HTTP/1.1 200 OK\r\nContent-Length: \(size)\r\nContent-Type: application/octet-stream\r\nETag: \"\(sha)\"\r\nConnection: close\r\n\r\n"
            try await write(Data(header.utf8), to: connection)
            let fh = try FileHandle(forReadingFrom: fileURL)
            defer { try? fh.close() }
            while let chunk = try fh.read(upToCount: 262144), !chunk.isEmpty {
                guard !closed else { throw invalid }
                try await write(chunk, to: connection)
            }
            return nil
        }
        guard method == "PUT", let tid = query["id"], let transfer = objectUploads[tid],
              allowed.contains(transfer.type == "collection" ? "collections" : "characters"),
              let expectedBytes = transfer.expectedBySha[sha],
              let rels = transfer.pathsBySha[sha], !rels.isEmpty,
              let contentLen = Int(headers["content-length"] ?? ""), contentLen == expectedBytes,
              contentLen >= initial.count else { throw invalid }
        if headers["expect"]?.lowercased() == "100-continue" {
            try await write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), to: connection)
        }
        let fm = FileManager.default
        let tmp = transfer.dir.appendingPathComponent(".blob-\(sha)-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw invalid }
        do {
            let fh = try FileHandle(forWritingTo: tmp)
            defer { try? fh.close() }
            if !initial.isEmpty { try fh.write(contentsOf: initial) }
            var remaining = contentLen - initial.count
            while remaining > 0 {
                let length = min(remaining, 262144)
                let bytes: Data = try await withCheckedThrowingContinuation { completion in
                    connection.receive(minimumIncompleteLength: min(length, 65536), maximumLength: length) { chunk, _, _, error in
                        if let chunk, !chunk.isEmpty { completion.resume(returning: chunk) }
                        else if let error { completion.resume(throwing: error) }
                        else { completion.resume(throwing: invalid) }
                    }
                }
                guard bytes.count <= remaining else { throw invalid }
                try fh.write(contentsOf: bytes)
                remaining -= bytes.count
            }
            guard try PocketPeerClient.sha256File(tmp) == sha else { throw PocketError("对象校验失败") }
            let firstDest = transfer.dir.appendingPathComponent(rels[0])
            try fm.createDirectory(at: firstDest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: firstDest.path) { try? fm.removeItem(at: firstDest) }
            try fm.moveItem(at: tmp, to: firstDest)
            for rel in rels.dropFirst() {
                let dup = transfer.dir.appendingPathComponent(rel)
                try fm.createDirectory(at: dup.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dup.path) { try? fm.removeItem(at: dup) }
                try fm.copyItem(at: firstDest, to: dup)
            }
            objectUploads[tid]?.present.insert(sha)
            return ["sha256": sha, "bytes": expectedBytes, "complete": true]
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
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
