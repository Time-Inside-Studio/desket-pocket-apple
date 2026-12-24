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

// MARK: - Collection Hero Banner (Theme Background + Layered Members)

private enum SceneHitMask {
    static let width = 240
    static let height = 135
    static let byteCount = 4050

    static func hit(layers: [(member: ResourcePack, image: CGImage, mask: Data?)], x: Double, y: Double) -> ResourcePack? {
        guard x >= 0, y >= 0, x < 1, y < 1 else { return nil }
        let index = Int(floor(y * Double(height))) * width + Int(floor(x * Double(width)))
        let byteIdx = index >> 3
        let bit = UInt8(1 << (index & 7))
        for layer in layers.reversed() {
            if let mask = layer.mask, mask.count == byteCount, byteIdx < mask.count {
                if (mask[byteIdx] & bit) != 0 {
                    return layer.member
                }
            }
        }
        return nil
    }
}

struct CollectionHeroBanner: View {
    let group: ResourcePack
    let members: [ResourcePack]
    var onLaunch: ((ResourcePack) -> Void)? = nil
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground
    @State private var background: CGImage?
    @State private var overlays: [(member: ResourcePack, image: CGImage, mask: Data?)] = []

    var body: some View {
        let palette = ConversationPalette.from(collection: group)
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let background {
                    Image(decorative: background, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: [
                            (palette?.accent?.color ?? themeAccent).opacity(0.28),
                            (palette?.background?.color ?? .teal).opacity(0.18),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                ForEach(overlays.indices, id: \.self) { idx in
                    Image(decorative: overlays[idx].image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                LinearGradient(
                    colors: [.clear, .black.opacity(0.55)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name)
                        .font(.headline)
                        .foregroundStyle(.white)
                }
                .padding(14)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let onLaunch, geo.size.width > 0, geo.size.height > 0 else { return }
                let x = location.x / geo.size.width
                let y = location.y / geo.size.height
                if let target = SceneHitMask.hit(layers: overlays, x: x, y: y) {
                    onLaunch(target)
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityHint(onLaunch != nil ? "轻点图上人物可启动对应角色" : "")
        .task(id: group.id + String(members.count)) {
            let groupCopy = group
            let membersCopy = members
            let loaded = await Task.detached(priority: .utility) { () -> (CGImage?, [(member: ResourcePack, image: CGImage, mask: Data?)]) in
                let bgURL = (try? groupCopy.backgrounds())?.first?.url
                let bgImg = bgURL.flatMap { Textures.decode($0, maxSize: 1024) }

                let theme = try? groupCopy.collectionDocument("theme")
                let order = theme?.object("scene")["layerOrder"] as? [String] ?? []
                let sorted = membersCopy.sorted { a, b in
                    let ia = order.firstIndex(of: a.identity) ?? Int.max
                    let ib = order.firstIndex(of: b.identity) ?? Int.max
                    return ia == ib ? a.name < b.name : ia < ib
                }
                var items: [(member: ResourcePack, image: CGImage, mask: Data?)] = []
                for m in sorted.prefix(12) {
                    if let data = m.collectionLayerData(for: groupCopy),
                        let img = Textures.decode(data.url, maxSize: 720)
                    {
                        items.append((member: m, image: img, mask: data.mask))
                    }
                }
                return (bgImg, items)
            }.value
            if !Task.isCancelled {
                background = loaded.0
                overlays = loaded.1
            }
        }
    }
}

// MARK: - Interactive Radial Relationship Graph

struct RelationshipOrbitCanvas: View {
    let centerName: String
    let peers: [RelationshipMap.Person]
    let selectedPeerID: String?
    let onSelect: (RelationshipMap.Person) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground

    var body: some View {
        let displayed = Array(peers.prefix(14))
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = min(center.x, center.y) * 0.68
            let accentColor = themeAccent

            Canvas { ctx, size in
                // Guide orbit circle
                let orbitRect = CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2)
                ctx.stroke(
                    Path(ellipseIn: orbitRect),
                    with: .color(.secondary.opacity(0.24)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                // Edges & Peer nodes
                for (idx, peer) in displayed.enumerated() {
                    let angle = Double(idx) * 2.0 * .pi / Double(max(1, displayed.count)) - .pi / 2.0
                    let pos = CGPoint(
                        x: center.x + radius * cos(angle),
                        y: center.y + radius * sin(angle))
                    let isSelected = peer.id == selectedPeerID

                    var edge = Path()
                    edge.move(to: center)
                    edge.addLine(to: pos)
                    ctx.stroke(
                        edge,
                        with: .color(isSelected ? accentColor : .secondary.opacity(0.32)),
                        lineWidth: isSelected ? 2.5 : 1.2)

                    if isSelected {
                        let halo = CGRect(x: pos.x - 18, y: pos.y - 18, width: 36, height: 36)
                        ctx.fill(Path(ellipseIn: halo), with: .color(accentColor.opacity(0.18)))
                    }
                    let nodeR: CGFloat = isSelected ? 12 : 9
                    let nodeRect = CGRect(x: pos.x - nodeR, y: pos.y - nodeR, width: nodeR * 2, height: nodeR * 2)
                    ctx.fill(
                        Path(ellipseIn: nodeRect),
                        with: .color(isSelected ? accentColor : .secondary.opacity(0.75)))
                    let core = CGRect(x: pos.x - 3, y: pos.y - 3, width: 6, height: 6)
                    ctx.fill(Path(ellipseIn: core), with: .color(.white))

                    let shortName = String(peer.name.prefix(5))
                    let labelText = Text(shortName)
                        .font(.caption2.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? accentColor : .primary)
                    let labelY = pos.y < center.y ? max(12, pos.y - 22) : min(size.height - 12, pos.y + 22)
                    let labelX = min(size.width - 28, max(28, pos.x))
                    ctx.draw(ctx.resolve(labelText), at: CGPoint(x: labelX, y: labelY))
                }

                // Center node
                let haloR: CGFloat = 25
                ctx.fill(
                    Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                    with: .color(accentColor.opacity(0.16)))
                let centerR: CGFloat = 18
                ctx.fill(
                    Path(ellipseIn: CGRect(x: center.x - centerR, y: center.y - centerR, width: centerR * 2, height: centerR * 2)),
                    with: .color(accentColor))
                let initial = String(centerName.prefix(1))
                let centerLabel = Text(initial).font(.subheadline.bold()).foregroundStyle(themeAccentForeground)
                ctx.draw(ctx.resolve(centerLabel), at: center)
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { value in
                    let pt = value.location
                    var best: (RelationshipMap.Person, CGFloat)?
                    for (idx, peer) in displayed.enumerated() {
                        let angle = Double(idx) * 2.0 * .pi / Double(max(1, displayed.count)) - .pi / 2.0
                        let pos = CGPoint(
                            x: center.x + radius * cos(angle),
                            y: center.y + radius * sin(angle))
                        let dist = hypot(pt.x - pos.x, pt.y - pos.y)
                        if dist <= 34, best == nil || dist < best!.1 {
                            best = (peer, dist)
                        }
                    }
                    if let hit = best?.0 {
                        #if os(iOS)
                            UISelectionFeedbackGenerator().selectionChanged()
                        #endif
                        onSelect(hit)
                    }
                }
            )
        }
        .frame(height: 244)
    }
}

struct Relationships: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground
    var initialPack: ResourcePack? = nil
    @State private var graph: RelationshipMap?
    @State private var focus = ""
    @State private var selectedPeer = ""
    @State private var problem: String?

    private var targetPack: ResourcePack? { initialPack ?? app.inspectedPack ?? app.current }

    var body: some View {
        Group {
            if let graph {
                let nearby = graph.links.filter { $0.from == focus || $0.to == focus }
                let peerIDs = Array(NSOrderedSet(array: nearby.map { $0.from == focus ? $0.to : $0.from })) as? [String] ?? []
                let peers = peerIDs.compactMap { pid in graph.people.first { $0.id == pid } }
                let focusedPerson = graph.people.first { $0.id == focus }

                List {
                    Section {
                        if !peers.isEmpty {
                            RelationshipOrbitCanvas(
                                centerName: focusedPerson?.name ?? "角色",
                                peers: peers,
                                selectedPeerID: selectedPeer.isEmpty ? peers.first?.id : selectedPeer
                            ) { tapped in
                                withAnimation(.snappy) {
                                    if selectedPeer == tapped.id {
                                        focus = tapped.id
                                        selectedPeer = ""
                                    } else {
                                        selectedPeer = tapped.id
                                    }
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
                        }
                        Picker("中心人物", selection: $focus) {
                            ForEach(graph.people) { person in Text(person.name).tag(person.id) }
                        }
                        .onChange(of: focus) { selectedPeer = "" }

                        if let selected = focusedPerson,
                            let pack = app.characters.first(where: { $0.identity == selected.characterID }),
                            pack.id != app.current?.id
                        {
                            Button("与 \(pack.name) 一起陪伴", systemImage: "heart.fill") {
                                app.start(pack)
                            }
                            .disabled(app.busy)
                        }
                    } footer: {
                        if !peers.isEmpty {
                            Text("轻点图上节点查看详情，再次轻点可将其设为中心人物")
                        }
                    }

                    Section("相关人物（\(nearby.count)）") {
                        if nearby.isEmpty {
                            ContentUnavailableView("暂无人物关系", systemImage: "person.2", description: Text("当前角色包没有收录关联人物资料"))
                                .listRowBackground(Color.clear)
                        }
                        ForEach(nearby.indices, id: \.self) { i in
                            let edge = nearby[i]
                            let peerID = edge.from == focus ? edge.to : edge.from
                            if let person = graph.people.first(where: { $0.id == peerID }) {
                                let isHighlighted = peerID == selectedPeer
                                Button {
                                    withAnimation(.snappy) {
                                        focus = peerID
                                        selectedPeer = ""
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Label(
                                                person.name,
                                                systemImage: edge.from == focus ? "arrow.up.right" : "arrow.down.left"
                                            )
                                            .font(.headline)
                                            .foregroundStyle(isHighlighted ? themeAccent : .primary)
                                            Spacer()
                                            Text(edge.title)
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(
                                                    (isHighlighted ? themeAccent : .secondary).opacity(0.14),
                                                    in: Capsule())
                                        }
                                        if !edge.details.isEmpty {
                                            Text(edge.details)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("切换中心人物")
                            }
                        }
                    }
                }.grouped()
            } else if let problem {
                ContentUnavailableView("暂时无法读取关系", systemImage: "person.2", description: Text(problem))
            } else {
                ProgressView()
            }
        }
        .task(id: "\(app.collectionRevision)-\(targetPack?.id ?? "")") {
            problem = nil
            graph = nil
            guard let pack = targetPack else {
                problem = "请先启动或选择一位角色"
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
                    focus = result.people.first { $0.characterID == pack.identity }?.id ?? result.people.first?.id ?? ""
                    graph = result
                }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
