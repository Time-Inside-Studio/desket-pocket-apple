import Foundation

nonisolated struct Backdrop: Identifiable {
    let id: String
    let name: String
    let url: URL
}

nonisolated extension ResourcePack {
    func collectionDocument(_ key: String) throws -> JSON {
        let path = manifest.object("entrypoints").string(key)
        guard isCollection, !path.isEmpty else { return [:] }
        let data = try Self.document(resource(path))
        guard data.string("collectionId") == identity else { throw PocketError("集合资料归属不符") }
        return data
    }

    func backgrounds() throws -> [Backdrop] {
        var items = try scenes()
        let theme = try collectionDocument("theme")
        let key = theme.object("scene").string("background")
        let file = theme.object("assets").object(key).string("file")
        guard !key.isEmpty, !file.isEmpty,
            let url = try? resource(file.hasPrefix("payload/") ? file : "payload/" + file),
            !items.contains(where: { $0.url == url }),
            let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            properties.isRegularFile == true, (1...16 * 1024 * 1024).contains(properties.fileSize ?? 0)
        else { return items }
        var id = "theme:" + key
        while items.contains(where: { $0.id == id }) { id += "_" }
        items.insert(Backdrop(id: id, name: "集合主题", url: url), at: 0)
        return items
    }

    func scenes() throws -> [Backdrop] {
        guard !manifest.object("entrypoints").string("scenes").isEmpty else { return [] }
        let rows = try collectionDocument("scenes").rows("scenes")
        guard (1...128).contains(rows.count) else { throw PocketError("场景数量无效") }
        var ids: Set<String> = []
        return try rows.map { row in
            let id = row.string("id")
            let name = row.string("name")
            let url = try resource(row.object("scenery").string("background"))
            guard !id.isEmpty, ids.insert(id).inserted,
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else {
                throw PocketError("场景标识重复或背景文件缺失")
            }
            return Backdrop(id: id, name: name.isEmpty ? id : name, url: url)
        }
    }
}

nonisolated struct RelationshipMap {
    struct Person: Identifiable {
        let id: String
        let characterID: String
        let name: String
    }
    struct Link {
        let from: String
        let to: String
        let title: String
        let details: String
    }
    var people: [Person] = []
    var links: [Link] = []

    init(group: ResourcePack?, members: [ResourcePack], spoilers: Bool) throws {
        let graph = try group?.collectionDocument("relations") ?? [:]
        let entities = Dictionary(grouping: group?.manifest.rows("members") ?? []) { $0.string("entityId") }
        var entityIDs: [String: String] = [:]
        var profiles: [(String, JSON)] = []
        for node in graph.rows("nodes") where spoilers || !node.flag("spoiler") {
            let id = node.string("id")
            let entity = node.string("entityId")
            guard !id.isEmpty, !people.contains(where: { $0.id == id }) else { throw PocketError("关系节点无效") }
            var character = node.string("characterId")
            if !entity.isEmpty {
                entityIDs[entity] = id
                if character.isEmpty, let matches = entities[entity], matches.count == 1 {
                    character = matches[0].string("characterId")
                }
            }
            let member = members.first { $0.identity == character }
            let name = node.string("name")
            people.append(Person(id: id, characterID: character, name: member?.name ?? (name.isEmpty ? id : name)))
        }
        for member in members {
            let profile = try ResourcePack.document(
                member.resource(member.manifest.object("entrypoints").string("profile")))
            let entity = profile.object("identity").string("entityId")
            var key = "role:" + member.identity
            if let existing = people.first(where: { $0.characterID == member.identity }) {
                key = existing.id
            } else if let found = entityIDs[entity],
                let index = people.firstIndex(where: { $0.id == found && $0.characterID.isEmpty })
            {
                key = found
                people[index] = Person(id: found, characterID: member.identity, name: member.name)
            } else {
                while people.contains(where: { $0.id == key }) { key += "_" }
                people.append(Person(id: key, characterID: member.identity, name: member.name))
            }
            if !entity.isEmpty { entityIDs[entity] = key }
            profiles.append((key, profile))
        }
        let ids = Set(people.map(\.id))
        for edge in graph.rows("edges") where spoilers || !edge.flag("spoiler") {
            let from = edge.string("source")
            let to = edge.string("target")
            guard ids.contains(from), ids.contains(to) else { continue }
            links.append(Link(from: from, to: to, title: edge.string("label"), details: edge.string("text")))
        }
        for (from, profile) in profiles {
            for row in profile.rows("relationships") {
                if !spoilers && (row.flag("spoiler") || row.string("tier") == "story") { continue }
                if let conditions = row["conditions"] as? [Any], !conditions.isEmpty { continue }
                let character = row.string("characterId")
                let destination =
                    people.first { !character.isEmpty && $0.characterID == character }?.id
                    ?? entityIDs[row.string("entityId")]
                guard let to = destination, to != from else { continue }
                let title = row.string("relation")
                let text = row.string("attitude")
                links.append(
                    Link(
                        from: from, to: to, title: title.isEmpty ? row.string("role") : title,
                        details: text.isEmpty ? row.string("summary") : text))
            }
        }
    }
}
