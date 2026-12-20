import SwiftUI

struct ScenePicker: View {
    let group: ResourcePack
    @AppStorage private var selected: String
    @State private var scenes: [Backdrop] = []
    init(group: ResourcePack) {
        self.group = group
        _selected = AppStorage(wrappedValue: "", "scene." + group.identity)
    }
    var body: some View {
        Section {
            if !scenes.isEmpty {
                Picker("情景背景", selection: $selected) {
                    Text("默认").tag("")
                    ForEach(scenes) { item in Text(item.name).tag(item.id) }
                }
            }
        }.task(id: group.id) {
            scenes = (try? group.backgrounds()) ?? []
            if !scenes.contains(where: { $0.id == selected }) { selected = "" }
        }
    }
}

struct SceneBackground: View {
    let group: ResourcePack
    @AppStorage private var selected: String
    @State private var image: CGImage?
    init(group: ResourcePack) {
        self.group = group
        _selected = AppStorage(wrappedValue: "", "scene." + group.identity)
    }
    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
            .task(id: group.id + selected) {
                image = nil
                guard !selected.isEmpty, let scene = try? group.backgrounds().first(where: { $0.id == selected }) else {
                    return
                }
                let next = await Task.detached { Textures.decode(scene.url) }.value
                if !Task.isCancelled { image = next }
            }
    }
}

struct Relationships: View {
    @Environment(Pocket.self) private var app
    @State private var graph: RelationshipMap?
    @State private var focus = ""
    @State private var problem: String?
    var body: some View {
        Group {
            if let graph {
                let nearby = graph.links.filter { $0.from == focus || $0.to == focus }
                List {
                    Section {
                        Picker("中心人物", selection: $focus) {
                            ForEach(graph.people) { person in Text(person.name).tag(person.id) }
                        }
                        if let selected = graph.people.first(where: { $0.id == focus }),
                            let pack = app.characters.first(where: { $0.identity == selected.characterID })
                        {
                            Button("与" + pack.name + "一起陪伴", systemImage: "heart") { app.start(pack) }.disabled(
                                app.busy)
                        }
                    }
                    Section("相关人物") {
                        if nearby.isEmpty { Text("暂无可见关系").foregroundStyle(.secondary) }
                        ForEach(nearby.indices, id: \.self) { i in
                            let edge = nearby[i]
                            let peer = edge.from == focus ? edge.to : edge.from
                            if let person = graph.people.first(where: { $0.id == peer }) {
                                Button {
                                    focus = peer
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Label(
                                            person.name,
                                            systemImage: edge.from == focus ? "arrow.up.right" : "arrow.down.left"
                                        ).font(.headline)
                                        Text(edge.title).foregroundStyle(.secondary)
                                        if !edge.details.isEmpty { Text(edge.details).font(.subheadline) }
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityHint("切换中心人物")
                            }
                        }
                    }
                }.grouped()
            } else if let problem {
                ContentUnavailableView("暂时无法读取关系", systemImage: "person.2", description: Text(problem))
            } else {
                ProgressView()
            }
        }.task(id: app.collectionRevision) {
            problem = nil
            graph = nil
            guard let pack = app.current else {
                problem = "请先启动角色"
                return
            }
            let group = app.collectionPack(for: pack)
            let spoilers = group.map { UserDefaults.standard.bool(forKey: "spoilers." + $0.identity) } ?? false
            var seen: Set<String> = [pack.identity]
            let members =
                [pack]
                + app.characters.filter {
                    group != nil && app.collectionPack(for: $0)?.id == group?.id && seen.insert($0.identity).inserted
                }
            do {
                let result = try await Task.detached {
                    try RelationshipMap(group: group, members: members, spoilers: spoilers)
                }.value
                if !Task.isCancelled {
                    focus = result.people.first { $0.characterID == pack.identity }?.id ?? ""
                    graph = result
                }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
