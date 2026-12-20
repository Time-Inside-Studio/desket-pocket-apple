import Foundation
import ImageIO

nonisolated struct ResourcePack: Identifiable {
    let folder: URL
    let id: String
    let outer: JSON
    let manifest: JSON
    let base: URL
    var isCollection: Bool { outer.string("packageType") == "collection" }
    var name: String { manifest.string("name") }
    var version: String { isCollection ? outer.string("version") : manifest.string("packageVersion") }
    var identity: String { manifest.string(isCollection ? "collectionId" : "characterId") }
    var installation: String { ["packageType", "packageId", "version"].map(outer.string).joined(separator: ":") }
    var avatar: URL? { try? resource(manifest.object("presentation").string("avatar")) }

    init(_ folder: URL, key: String? = nil) throws {
        self.folder = folder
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
        for key in common + bunji + ["wardrobe", "clothing"] where entries[key] != nil {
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
        let entries = manifest.object("entrypoints")
        let members = manifest.rows("members").map { $0.string("characterId") }
        guard isCollection, manifest.string("format") == "desket-collection-package", manifest.number("version") == 1,
            !entries.isEmpty, (1...512).contains(members.count), Set(members).count == members.count,
            !members.contains(""), identity != "ungrouped"
        else { throw PocketError("集合资料格式无效") }
        var result: JSON = ["id": identity, "revision": id, "name": name, "enabled": enabled, "spoilers": spoilers]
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
}

nonisolated struct PackageLibrary {
    let root: URL
    private let files = FileManager.default
    struct Preview: Identifiable {
        let pack: ResourcePack
        let count: Int
        var id: String { pack.id }
        func discard() { try? FileManager.default.removeItem(at: pack.folder) }
    }

    func installed() throws -> [ResourcePack] {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.lastPathComponent.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
            .map { try ResourcePack($0) }.sorted {
                $0.name == $1.name
                    ? $0.version.localizedStandardCompare($1.version) == .orderedDescending : $0.name < $1.name
            }
    }

    func preview(_ url: URL) throws -> Preview {
        let stage = root.appendingPathComponent(".preview-" + UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        do {
            let paths = try PackageArchive(url).extract(to: stage)
            let metadata = try Data(contentsOf: stage.appendingPathComponent("manifest.json"))
            let index = try Data(contentsOf: stage.appendingPathComponent("files.json"))
            let pack = try ResourcePack(stage, key: (metadata + index).digest)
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
                dependencies.allSatisfy({
                    $0.flag("optional") || (pack.isCollection && $0.string("packageType") == "character")
                })
            else { throw PocketError("请选择受支持的 v4 角色包或集合包") }
            guard outer.object("fileIndex").string("path") == "files.json",
                index.digest == outer.object("fileIndex").string("sha256"),
                let rows = try JSONSerialization.jsonObject(with: index) as? [JSON]
            else { throw PocketError("文件索引校验失败") }
            var remaining = paths.filter { $0.hasPrefix("payload/") }
            for row in rows {
                try Task.checkCancellation()
                let path = try PackageArchive.path(row.string("path"))
                guard remaining.remove(path) != nil else { throw PocketError("索引路径重复或文件缺失") }
                let data = try Data(contentsOf: stage.appendingPathComponent(path), options: .mappedIfSafe)
                guard row["bytes"] as? Int == data.count, row.string("sha256") == data.digest else {
                    throw PocketError("文件摘要不匹配：" + path)
                }
            }
            guard remaining.isEmpty else { throw PocketError("发现未列入索引的文件") }
            if pack.isCollection {
                _ = try pack.collection(enabled: true, spoilers: false)
            } else {
                _ = try pack.documents(checkImages: true)
            }
            return Preview(pack: pack, count: rows.count)
        } catch {
            try? files.removeItem(at: stage)
            throw error
        }
    }

    func install(_ preview: Preview) throws -> ResourcePack {
        let pack = preview.pack
        if let previous = try installed().first(where: { $0.installation == pack.installation }) {
            guard previous.id == pack.id else { throw PocketError("同版本已安装且内容有差异，请核对版本") }
            preview.discard()
            return previous
        }
        let target = root.appendingPathComponent(pack.id)
        try files.moveItem(at: pack.folder, to: target)
        return try ResourcePack(target)
    }
}
