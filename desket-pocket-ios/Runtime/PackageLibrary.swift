import Foundation
import ImageIO

nonisolated struct ArchiveDocument: Identifiable, Hashable {
    let id: String
    let title: String
    let relative: String
    let file: String
}

nonisolated struct ResourcePack: Identifiable {
    let folder: URL
    let id: String
    let outer: JSON
    let manifest: JSON
    let base: URL
    private let publisherSource: PublisherSource
    var isCollection: Bool { outer.string("packageType") == "collection" }
    var packageType: String { outer.string("packageType") }
    var packageID: String { outer.string("packageId") }
    var name: String { manifest.string("name") }
    var version: String { isCollection ? outer.string("version") : manifest.string("packageVersion") }
    var identity: String { manifest.string(isCollection ? "collectionId" : "characterId") }
    var installation: String { ["packageType", "packageId", "version"].map(outer.string).joined(separator: ":") }
    var avatar: URL? { try? resource(manifest.object("presentation").string("avatar")) }

    func contentHash() throws -> String {
        let m = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let f = try Data(contentsOf: folder.appendingPathComponent("files.json"))
        return PackageArchive.contentHash(manifest: m, files: f)
    }

    /// Reads optional package archive documentation catalog (entrypoints.archive -> files[]).
    func archiveDocuments() -> [ArchiveDocument] {
        let path = manifest.object("entrypoints").string("archive")
        guard !path.isEmpty, let url = try? resource(path),
            let doc = try? Self.document(url)
        else { return [] }
        let rows = doc.rows("files")
        var seen = Set<String>()
        var result: [ArchiveDocument] = []
        for row in rows.prefix(500) {
            let docID = row.string("id")
            let file = row.string("file")
            let rel = row.string("relative").isEmpty ? file : row.string("relative")
            guard !docID.isEmpty, seen.insert(docID).inserted,
                (try? PackageArchive.path(file)) != nil,
                let ext = file.split(separator: ".").last?.lowercased(),
                ["md", "txt", "json"].contains(ext)
            else { continue }
            let title = row.string("title").isEmpty ? rel : row.string("title")
            result.append(ArchiveDocument(id: docID, title: title, relative: rel, file: file))
        }
        return result
    }

    func readArchiveDocument(_ item: ArchiveDocument) throws -> String {
        let ext = item.file.split(separator: ".").last?.lowercased() ?? ""
        guard ["md", "txt", "json"].contains(ext) else { throw PocketError("不支持的文档格式") }
        let url = try resource(item.file)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= (1 << 20) else { throw PocketError("文档大小超过 1 MiB 上限") }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw PocketError("文档不是有效的 UTF-8 文本") }
        return text
    }

    /// Resolves character's collection theme overlay artwork URL and optional 240x135 1-bit hit mask.
    func collectionLayerData(for group: ResourcePack) -> (url: URL, mask: Data?)? {
        guard !isCollection, group.isCollection else { return nil }
        let uiPath = manifest.object("presentation").string("ui")
        guard !uiPath.isEmpty, let uiURL = try? resource(uiPath),
            let doc = try? Self.document(uiURL)
        else { return nil }
        let scope = doc.object("scope")
        guard scope.string("characterId") == identity, scope.string("collectionId") == group.identity else {
            return nil
        }
        let layer = doc.object("collectionLayer")
        let assetKey = layer.string("asset")
        let file = doc.object("assets").object(assetKey).string("file")
        guard !assetKey.isEmpty, !file.isEmpty, let url = try? resource(file) else { return nil }
        let maskB64 = layer.string("mask")
        let mask = Data(base64Encoded: maskB64).flatMap { $0.count == 4050 ? $0 : nil }
        return (url, mask)
    }

    /// Resolves character's collection theme overlay artwork URL when belonging to `group`.
    func collectionLayerURL(for group: ResourcePack) -> URL? {
        collectionLayerData(for: group)?.url
    }

    /// Fallback portrait image URL (avatar or default standing body asset).
    func portraitImageURL() -> URL? {
        if let avatar, FileManager.default.fileExists(atPath: avatar.path) { return avatar }
        let entries = manifest.object("entrypoints")
        guard let appearanceURL = try? resource(entries.string("appearance")),
            let rulesURL = try? resource(entries.string("appearanceRules")),
            let appearance = try? Self.document(appearanceURL),
            let rules = try? Self.document(rulesURL)
        else { return nil }
        let art = appearance.object("composition")
        let defaults = rules.object("defaults")
        let body = art.object("poses").object(defaults.string("pose")).object("bodies")
            .object(defaults.string("outfit")).string("default")
        let file = art.object("assets").object(body).string("file")
        guard !file.isEmpty else { return nil }
        return try? resource(file)
    }

    init(_ folder: URL, key: String? = nil, publisherSource: PublisherSource = PublisherSource()) throws {
        self.folder = folder
        self.publisherSource = publisherSource
        id = key ?? folder.lastPathComponent
        outer = try Self.document(folder.appendingPathComponent("manifest.json"))
        let path = try PackageArchive.path(outer.string("contentManifest"))
        guard path.hasPrefix("payload/") else { throw PocketError("缺少资源清单") }
        let target = folder.appendingPathComponent(path)
        manifest = try Self.document(target)
        base = target.deletingLastPathComponent()
    }

    static func document(_ url: URL) throws -> JSON {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 8 << 20 else {
            throw PocketError("资料大小超限")
        }
        return try Data(contentsOf: url).object()
    }

    func resource(_ path: String) throws -> URL {
        let safe = try PackageArchive.path(path)
        guard !isCollection || safe.hasPrefix("payload/") else { throw PocketError("集合路径无效") }
        return (isCollection ? folder : base).appendingPathComponent(safe)
    }

    func documents(checkImages: Bool = false) throws -> JSON {
        try checkInstalledTrust()
        var pack: JSON = ["manifest": manifest]
        let entries = manifest.object("entrypoints")
        let common = ["appearance", "profile", "persona", "behavior", "interactionRules", "appearanceRules"]
        let bunji = [
            "dialogue", "canonContext", "facts", "presets", "interactionDialogue", "layeredDialogue", "relationship",
            "canonRules",
        ]
        let adapter = manifest.object("runtime").string("adapter")
        let invalid = PocketError("角色包格式无效，或缺少运行所需资料")
        guard !isCollection, manifest.number("formatVersion") == 2, manifest.string("packageType") == "character",
            ["layered-v1", "bunji-v1"].contains(adapter),
            Set(common + (adapter == "bunji-v1" ? bunji : [])).isSubset(of: entries.keys)
        else { throw invalid }
        for key in common + bunji + ["wardrobe", "clothing", "storyStates"] where entries[key] != nil {
            pack[key] = try Self.document(resource(entries.string(key)))
        }
        let art = pack.object("appearance").object("composition")
        let assets = art.object("assets")
        let defaults = pack.object("appearanceRules").object("defaults")
        let body = art.object("poses").object(defaults.string("pose")).object("bodies").object(
            defaults.string("outfit")
        ).string("default")
        guard assets[body] != nil else { throw invalid }
        if checkImages {
            for key in assets.keys {
                let url = try resource(assets.object(key).string("file"))
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
                    let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? JSON,
                    info.number(kCGImagePropertyPixelWidth as String) > 0,
                    info.number(kCGImagePropertyPixelHeight as String) > 0
                else { throw PocketError("缺失或无法识别图层素材：" + key) }
            }
        }
        return pack
    }

    func collection(enabled: Bool, spoilers: Bool) throws -> JSON {
        try checkInstalledTrust()
        let entries = manifest.object("entrypoints")
        let members = manifest.rows("members").map { $0.string("characterId") }
        guard isCollection, manifest.string("format") == "desket-collection-package", manifest.number("version") == 1,
            !entries.isEmpty, (1...512).contains(members.count), Set(members).count == members.count,
            !members.contains(""), identity != "ungrouped"
        else { throw PocketError("集合资料格式无效") }
        var result: JSON = [
            "id": identity, "revision": id, "name": name, "enabled": enabled, "spoilers": spoilers,
            "members": manifest.rows("members"),
        ]
        for key in entries.keys {
            guard ["relations", "worldbook", "timeline", "theme", "ui", "scenes", "archive"].contains(key) else {
                throw PocketError("未知的集合入口")
            }
            let url = try resource(entries.string(key))
            guard FileManager.default.fileExists(atPath: url.path) else { throw PocketError("集合资料缺失") }
            if key == "archive" { continue }
            let doc = try Self.document(url)
            guard doc.string("collectionId") == identity else { throw PocketError("集合资料归属不符") }
            if key == "worldbook" {
                guard let items = doc["entries"] as? [JSON], items.count <= 200,
                    Set(items.map { $0.string("id") }).count == items.count,
                    items.allSatisfy({ item in
                        ["id", "title", "content"].allSatisfy {
                            !item.string($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                    })
                else { throw PocketError("集合世界书条目无效") }
                result[key] = doc
            }
            if key == "timeline" {
                result[key] = doc
            }
            if key == "scenes" { _ = try scenes() }
            if key == "relations" {
                let nodes = doc.rows("nodes")
                let edges = doc.rows("edges")
                let ids = Set(nodes.map { $0.string("id") })
                guard ids.count == nodes.count, ids.count <= 300, !ids.contains(""), edges.count <= 2000,
                    edges.allSatisfy({
                        ids.contains($0.string("source")) && ids.contains($0.string("target"))
                            && !$0.string("label").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    })
                else {
                    throw PocketError("集合关系资料无效")
                }
                let visible = nodes.filter { spoilers || !$0.flag("spoiler") }
                let visibleIDs = Set(visible.map { $0.string("id") })
                result["nodes"] = visible
                result["edges"] = edges.filter {
                    (spoilers || !$0.flag("spoiler")) && visibleIDs.contains($0.string("source"))
                        && visibleIDs.contains($0.string("target"))
                }
            }
        }
        return result
    }

    private func checkInstalledTrust() throws {
        // Staged packages are checked by PackageLibrary before they can be installed.
        guard folder.lastPathComponent.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("signature.json").path) else { return }
        guard try PackagePublishers(root: folder.deletingLastPathComponent(), source: publisherSource).inspect(folder).status == .verified else {
            throw packageError("请在资源包中核对发布者公钥并重新导入")
        }
    }
}

nonisolated struct PackageLibrary {
    let root: URL
    var publisherSource = PublisherSource()
    private let files = FileManager.default
    private static let installLock = NSRecursiveLock()
    struct Preview: Identifiable {
        let pack: ResourcePack
        let count: Int
        let trust: PackageTrust
        let token: String
        var id: String { token }
        func discard() { try? FileManager.default.removeItem(at: pack.folder) }
    }

    private func publishers() throws -> PackagePublishers { try PackagePublishers(root: root, source: publisherSource) }

    func trustedPublishers() throws -> [PublisherKey] { try publishers().active() }
    func signatureStatus(_ pack: ResourcePack) -> SignatureStatus {
        (try? publishers().inspect(pack.folder).status) ?? .invalid
    }
    func trustPublisher(_ key: PublisherKey) throws {
        Self.installLock.lock(); defer { Self.installLock.unlock() }
        var store = try publishers(); try store.trust(key)
    }
    func revokePublisher(_ keyID: String) throws {
        Self.installLock.lock(); defer { Self.installLock.unlock() }
        var store = try publishers(); try store.revoke(keyID)
    }
    func supplyKey(_ preview: Preview, key: PublisherKey) throws -> Preview {
        guard preview.trust.status == .missingKey else { throw packageError("请重新预览资源包") }
        let trust = try publishers().inspect(preview.pack.folder, supplied: key)
        return Preview(pack: preview.pack, count: preview.count, trust: trust, token: UUID().uuidString)
    }
    func pendingFile(_ id: String) throws -> URL {
        guard id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw packageError("待确认资源包标识无效") }
        return root.appendingPathComponent(".pending-" + id + ".petpkg")
    }
    func pendingKeys() throws -> [String] {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.lastPathComponent.range(of: "^[.]pending-[a-f0-9]{64}[.]petpkg$", options: .regularExpression) != nil }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .map { String($0.lastPathComponent.dropFirst(".pending-".count).dropLast(".petpkg".count)) }
    }
    func queueReview(_ preview: Preview, archive: URL) throws {
        Self.installLock.lock(); defer { Self.installLock.unlock() }
        let target = try pendingFile(preview.pack.id)
        if files.fileExists(atPath: target.path) { return }
        let keys = try pendingKeys()
        let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let queuedSize = try keys.reduce(0) { total, id in
            total + (try pendingFile(id).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        guard keys.count < 64, size > 0, queuedSize + size <= 512 * 1024 * 1024 else {
            throw packageError("请先处理资源包中的待确认项目")
        }
        let temporary = root.appendingPathComponent(".pending-stage-" + UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try files.copyItem(at: archive, to: temporary)
        try files.moveItem(at: temporary, to: target)
    }
    func ignorePending(_ id: String) throws {
        Self.installLock.lock(); defer { Self.installLock.unlock() }
        try files.removeItem(at: pendingFile(id))
    }

    func installed() throws -> [ResourcePack] {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.lastPathComponent.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
            .map { try ResourcePack($0, publisherSource: publisherSource) }.sorted {
                $0.name == $1.name
                    ? $0.version.localizedStandardCompare($1.version) == .orderedDescending : $0.name < $1.name
            }
    }

    func preview(_ url: URL) throws -> Preview {
        try preparePreview { stage in
            try files.createDirectory(at: stage, withIntermediateDirectories: true)
            return try PackageArchive(url).extract(to: stage)
        }
    }

    private func preparePreview(_ populate: (URL) throws -> Set<String>) throws -> Preview {
        let stage = root.appendingPathComponent(".preview-" + UUID().uuidString)
        do {
            let paths = try populate(stage)
            let metadata = try Data(contentsOf: stage.appendingPathComponent("manifest.json"))
            let index = try Data(contentsOf: stage.appendingPathComponent("files.json"))
            guard try strictPackageJSON(metadata) is JSON else { throw packageError("资源包清单格式无效") }
            let pack = try ResourcePack(stage, key: (metadata + index).digest, publisherSource: publisherSource)
            let outer = pack.outer
            let type = outer.string("packageType")
            func valid(_ id: String, group: Bool = false) -> Bool {
                let pattern = group ? "^[a-z][a-z0-9]*([.-][a-z0-9]+)*$" : "^[a-z][a-z0-9]*([.-][a-z0-9]+)+$"
                return id.count <= 100 && id.range(of: pattern, options: .regularExpression) != nil
            }
            guard outer.number("packageFormatVersion") == 4, ["character", "collection"].contains(type),
                type == outer.string("contentKind"), valid(outer.string("packageId")),
                valid(pack.identity, group: pack.isCollection),
                !pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                [pack.version, outer.string("version")].allSatisfy({
                    $0.range(of: "^[0-9A-Za-z.+-]{1,80}$", options: .regularExpression) != nil
                }),
                let dependencies = outer["dependencies"] as? [JSON],
                dependencies.count <= 64,
                dependencies.allSatisfy({
                    $0.flag("optional") || (pack.isCollection && $0.string("packageType") == "character")
                })
            else { throw PocketError("请选择受支持的 v4 角色包或集合包") }
            guard Set(outer.object("fileIndex").keys) == Set(["path", "sha256"]),
                outer.object("fileIndex").string("path") == "files.json",
                index.digest == outer.object("fileIndex").string("sha256"),
                let rows = try strictPackageJSON(index) as? [JSON], (1...10_000).contains(rows.count)
            else { throw PocketError("文件索引校验失败") }
            var remaining = paths.filter { $0.hasPrefix("payload/") }
            for row in rows {
                try Task.checkCancellation()
                let path = try PackageArchive.path(row.string("path"))
                guard remaining.remove(path) != nil else { throw PocketError("索引路径重复或文件缺失") }
                let data = try Data(contentsOf: stage.appendingPathComponent(path), options: .mappedIfSafe)
                guard Set(row.keys) == Set(["path", "bytes", "sha256"]),
                      strictPackageInteger(row["bytes"]) == Int64(data.count), row.string("sha256") == data.digest else {
                    throw PocketError("文件摘要不匹配：" + path)
                }
            }
            guard remaining.isEmpty else { throw PocketError("发现未列入索引的文件") }
            if pack.isCollection {
                _ = try pack.collection(enabled: true, spoilers: false)
            } else {
                _ = try pack.documents(checkImages: true)
            }
            let trust = try publishers().inspect(stage)
            return Preview(pack: pack, count: rows.count, trust: trust, token: UUID().uuidString)
        } catch {
            try? files.removeItem(at: stage)
            throw error
        }
    }

    func install(_ preview: Preview, approval: String? = nil, trustedSync: Bool = false) throws -> ResourcePack {
        Self.installLock.lock(); defer { Self.installLock.unlock() }
        let pack = preview.pack
        guard pack.folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              pack.folder.lastPathComponent.hasPrefix(".preview-") else { throw packageError("请重新预览资源包") }
        var store = try publishers()
        let trust = try store.inspect(pack.folder, supplied: preview.trust.key)
        if !trustedSync {
            guard trust == preview.trust, trust.status != .missingKey else { throw packageError("签名状态已变化，请重新预览") }
            guard trust.status == .verified || approval == preview.token else { throw packageError("请再次确认信任和安装风险") }
        }
        let manifest = try Data(contentsOf: pack.folder.appendingPathComponent("manifest.json"))
        let index = try Data(contentsOf: pack.folder.appendingPathComponent("files.json"))
        guard (manifest + index).digest == pack.id, let rows = try strictPackageJSON(index) as? [JSON] else { throw packageError("预览内容已变化") }
        for row in rows {
            let path = try PackageArchive.path(row.string("path"))
            let data = try Data(contentsOf: pack.folder.appendingPathComponent(path), options: .mappedIfSafe)
            guard strictPackageInteger(row["bytes"]) == Int64(data.count), data.digest == row.string("sha256") else { throw packageError("资源包内容已变化") }
        }
        let existing = try installed()
        for previous in existing where previous.packageType == pack.packageType && previous.packageID == pack.packageID {
            guard previous.outer.string("publisherId") == pack.outer.string("publisherId") else { throw packageError("已安装包的发布者不同") }
        }
        if let previous = existing.first(where: { $0.installation == pack.installation }) {
            guard previous.id == pack.id else { throw PocketError("同版本已安装且内容有差异，请核对版本") }
            if !trustedSync, trust.status == .signed, let key = trust.key { try store.trust(key) }
            try? files.removeItem(at: pendingFile(pack.id))
            preview.discard()
            clearRemoved(type: pack.packageType, packageID: pack.packageID, version: pack.version)
            return previous
        }
        try validateDependencies(staged: [pack])
        let target = root.appendingPathComponent(pack.id)
        try files.moveItem(at: pack.folder, to: target)
        do {
            if !trustedSync, trust.status == .signed, let key = trust.key { try store.trust(key) }
        } catch {
            try files.moveItem(at: target, to: pack.folder)
            throw error
        }
        try? files.removeItem(at: pendingFile(pack.id))
        clearRemoved(type: pack.packageType, packageID: pack.packageID, version: pack.version)
        return try ResourcePack(target, publisherSource: publisherSource)
    }

    func installStagedObjects(stage: URL, expectedType: String, expectedContentHash: String) throws -> ResourcePack {
        let manifest = try Data(contentsOf: stage.appendingPathComponent("manifest.json"))
        let index = try Data(contentsOf: stage.appendingPathComponent("files.json"))
        guard PackageArchive.contentHash(manifest: manifest, files: index) == expectedContentHash else {
            throw packageError("资源包清单摘要不匹配")
        }
        // Share local IDs, payload validation and installation with the archive path.
        let preview = try preparePreview { destination in
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            try files.moveItem(at: stage, to: destination)
            return Set(try files.subpathsOfDirectory(atPath: destination.path).filter { path in
                try destination.appendingPathComponent(path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            })
        }
        defer { preview.discard() }
        guard preview.pack.packageType == expectedType else { throw packageError("资源包类型不匹配") }
        return try install(preview, trustedSync: true)
    }

    private func tombstoneURL(type: String, packageID: String, version: String) -> URL {
        let key = "\(type):\(packageID):\(version)"
        let hash = Data(key.utf8).digest
        return root.appendingPathComponent(".removed-" + hash)
    }

    func isRemoved(type: String, packageID: String, version: String) -> Bool {
        files.fileExists(atPath: tombstoneURL(type: type, packageID: packageID, version: version).path)
    }

    func clearRemoved(type: String, packageID: String, version: String) {
        let marker = tombstoneURL(type: type, packageID: packageID, version: version)
        try? files.removeItem(at: marker)
    }

    /// Atomically uninstalls a package while leaving an empty `.removed-<sha256>` tombstone
    /// so bidirectional resource sync will not silently re-download it.
    func uninstall(_ pack: ResourcePack) throws {
        let marker = tombstoneURL(type: pack.packageType, packageID: pack.packageID, version: pack.version)
        try? files.removeItem(at: marker)
        try files.moveItem(at: pack.folder, to: marker)
        if let contents = try? files.contentsOfDirectory(at: marker, includingPropertiesForKeys: nil) {
            for item in contents { try? files.removeItem(at: item) }
        }
    }

    /// Validates required non-optional dependencies across already installed and staged packages.
    func validateDependencies(staged: [ResourcePack]) throws {
        let existing = try installed()
        let available = Set((existing + staged).map { "\($0.packageType):\($0.packageID)" })
        for pack in staged {
            let deps = pack.outer["dependencies"] as? [JSON] ?? []
            for dep in deps where !dep.flag("optional") {
                let key = "\(dep.string("packageType")):\(dep.string("packageId"))"
                guard available.contains(key) else {
                    throw PocketError("缺少必需依赖资源包：\(dep.string("packageId"))")
                }
            }
        }
    }
}
