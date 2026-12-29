import SwiftUI
import UniformTypeIdentifiers

struct Library: View {
    @Environment(Pocket.self) private var app
    let resources: Bool
    @State private var removing: ResourcePack?
    @State private var query = ""
    @State private var kind = 0
    @State private var choosingKey = false
    @State private var revoking: PublisherKey?

    private var matches: [ResourcePack] {
        (resources ? app.packages : app.characters).filter { item in
            (kind == 0 || item.isCollection == (kind == 2))
                && (query.isEmpty
                    || [item.name, item.version, item.identity].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    private var groupedCharacters: [(group: ResourcePack?, members: [ResourcePack])] {
        let chars = matches.filter { !$0.isCollection }
        var byGroup: [String: (group: ResourcePack, members: [ResourcePack])] = [:]
        var ungrouped: [ResourcePack] = []
        for pack in chars {
            if let group = app.collectionPack(for: pack) {
                var bucket = byGroup[group.id] ?? (group, [])
                bucket.members.append(pack)
                byGroup[group.id] = bucket
            } else {
                ungrouped.append(pack)
            }
        }
        var sections: [(ResourcePack?, [ResourcePack])] = byGroup.values
            .sorted { $0.group.name < $1.group.name }
            .map { ($0.group, $0.members) }
        if !ungrouped.isEmpty {
            sections.append((nil, ungrouped))
        }
        return sections
    }

    var body: some View {
        List {
            if resources {
                if !app.pendingPackages.isEmpty {
                    Section("待确认的同步资源包") {
                        ForEach(app.pendingPackages, id: \.self) { id in
                            HStack {
                                Button { app.importPending(id) } label: {
                                    Text("查看 \(String(id.prefix(12)))…")
                                }
                                Spacer()
                                Button("移除", role: .destructive) { app.ignorePending(id) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section {
                    Button("导入作者验证文件", systemImage: "key") { choosingKey = true }
                    ForEach(app.publishers) { key in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(key.publisherID).font(.headline)
                            Text(key.keyID).font(.caption).foregroundStyle(.secondary)
                            Text(key.fingerprint).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                            Button("撤销信任", role: .destructive) { revoking = key }.buttonStyle(.borderless)
                        }
                    }
                } header: {
                    HStack(spacing: 4) {
                        Text("受信任的发布者")
                        InfoTip(
                            title: "来源验证",
                            detail: "底层使用 Ed25519 数字签名与 SHA-256 指纹校验资源包真实性与完整性。首次信任作者时建议通过作者官方发布页核对作者指纹"
                        )
                    }
                }
            }
            if resources && !app.packages.isEmpty {
                Section {
                    Picker("资源类型", selection: $kind) {
                        Text("全部").tag(0)
                        Text("角色").tag(1)
                        Text("合集").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }

            if matches.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView {
                        Label(resources ? "还没有已安装的资源包" : "还没有角色", systemImage: resources ? "shippingbox" : "person.2")
                    } description: {
                        Text("从本地选择资源包，或连接其他设备同步已有角色")
                    } actions: {
                        Button("选择资源包") { app.importing = true }.buttonStyle(.themeProminent)
                        Button("设备同步") { app.open(.sync) }.buttonStyle(.bordered)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ContentUnavailableView {
                        Label(resources ? "没有匹配的资源包" : "没有匹配的角色", systemImage: resources ? "shippingbox" : "person.2")
                    } description: {
                        Text("换个关键词试试，或清除当前筛选")
                    } actions: {
                        Button("清除筛选") {
                            query = ""
                            kind = 0
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowBackground(Color.clear)
                }
            } else if !resources {
                ForEach(groupedCharacters.indices, id: \.self) { idx in
                    let bucket = groupedCharacters[idx]
                    Section {
                        if let group = bucket.group {
                            CollectionHeroBanner(group: group, members: bucket.members) { pack in
                                if !app.busy { app.start(pack) }
                            }
                                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                            if let representative = bucket.members.first {
                                Button {
                                    app.inspect(representative, open: .relations)
                                } label: {
                                    Label("查看 \(group.name) 人物关系", systemImage: Page.relations.symbol)
                                        .font(.subheadline)
                                }
                            }
                        }
                        ForEach(bucket.members) { pack in
                            characterRow(pack)
                        }
                    } header: {
                        Text(bucket.group?.name ?? "独立角色")
                    }
                }
            } else {
                ForEach(matches) { pack in
                    Section {
                        resourceRow(pack)
                        if pack.isCollection {
                            CollectionOptions(pack: pack)
                        } else {
                            characterActionBar(pack)
                        }
                    }
                }
            }
        }
        .grouped()
        .scrollContentBackground(.hidden)
        .searchable(text: $query, prompt: "名称、版本或标识符")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("导入资源包", systemImage: "plus") { app.importing = true }
                    .disabled(app.busy)
                    .help("导入资源包")
                    .accessibilityLabel("导入资源包")
            }
        }
        .disabled(app.busy)
        .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.json, .data]) { result in
            switch result {
            case .success(let url): app.importPublisher(url)
            case .failure(let error): app.failure = error.localizedDescription
            }
        }
        .sheet(item: Binding(get: { app.publisherPreview }, set: { app.publisherPreview = $0 })) { key in
            PublisherReview(key: key).environment(app)
        }
        .confirmationDialog("撤销发布者信任？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { key in
            Button("撤销信任", role: .destructive) { app.revokePublisher(key); revoking = nil }
        } message: { _ in
            Text("撤销后，本机会拦截使用此密钥的资源包。当前陪伴将先停止")
        }
        .confirmationDialog(
            "卸载资源包？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { item in
            Button("卸载 \(item.name) \(item.version)", role: .destructive) { app.uninstall(item) }
        } message: { _ in
            Text("将保留本机存档、聊天记录和其他版本，且同步不会自动回装此已卸载版本")
        }
    }

    private func characterRow(_ pack: ResourcePack) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            resourceRow(pack)
            characterActionBar(pack)
        }
        .padding(.vertical, 4)
    }

    private func resourceRow(_ pack: ResourcePack) -> some View {
        let isActive = app.current?.id == pack.id
        return HStack(spacing: 14) {
            if let avatar = pack.avatar, let image = Textures.decode(avatar, maxSize: 200) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 60)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Image(systemName: pack.isCollection ? "square.stack.3d.up.fill" : "person.crop.circle.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                    .frame(width: 52, height: 60)
                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(pack.name).font(.headline)
                    if isActive {
                        Text("陪伴中")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.pink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.pink.opacity(0.12), in: Capsule())
                    }
                }
                Text((pack.isCollection ? "合集包 " : "角色包 ") + pack.version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if resources {
                    Text(pack.identity)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    if let status = app.signatures[pack.id] { SignatureBadge(status: status) }
                }
            }
            Spacer()
            Menu {
                if !pack.isCollection {
                    Button("角色档案", systemImage: Page.profile.symbol) { app.inspect(pack, open: .profile) }
                    Button("相处设定", systemImage: Page.preferences.symbol) { app.inspect(pack, open: .preferences) }
                    Button("人物关系", systemImage: Page.relations.symbol) { app.inspect(pack, open: .relations) }
                    Divider()
                }
                Button("卸载此版本", systemImage: "trash", role: .destructive) { removing = pack }
            } label: {
                Label("管理" + pack.name, systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .tooltipIcon("管理" + pack.name, systemImage: "ellipsis.circle")
            .buttonStyle(.borderless)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("卸载", systemImage: "trash", role: .destructive) { removing = pack }
        }
    }

    private func characterActionBar(_ pack: ResourcePack) -> some View {
        let isActive = app.current?.id == pack.id
        return HStack(spacing: 8) {
            Button {
                app.start(pack)
            } label: {
                Label(isActive ? "返回陪伴" : "启动角色", systemImage: isActive ? "heart.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.themeProminent)
            .controlSize(.small)

            Button {
                app.inspect(pack, open: .profile)
            } label: {
                Label("档案", systemImage: Page.profile.symbol)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                app.inspect(pack, open: .preferences)
            } label: {
                Label("设置", systemImage: Page.preferences.symbol)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

private struct CollectionOptions: View {
    @Environment(Pocket.self) private var app
    let pack: ResourcePack
    @AppStorage private var selected: String
    @AppStorage private var spoilers: Bool
    @AppStorage private var disabled: Bool
    init(pack: ResourcePack) {
        self.pack = pack
        _selected = AppStorage(wrappedValue: "", "version." + pack.identity)
        _spoilers = AppStorage(wrappedValue: false, "spoilers." + pack.identity)
        _disabled = AppStorage(wrappedValue: false, "disabled." + pack.identity)
    }
    var body: some View {
        let versions = app.packages.filter { $0.isCollection && $0.identity == pack.identity }
        let active = versions.first { $0.id == selected } ?? versions.first
        let members = pack.manifest.rows("members")
        if !pack.manifest.string("description").isEmpty {
            Text(pack.manifest.string("description"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if !members.isEmpty {
            LabeledContent("成员数量", value: "\(members.count) 位角色")
        }
        if active?.id == pack.id {
            Toggle(
                "合集背景资料",
                isOn: Binding(
                    get: { !disabled },
                    set: {
                        disabled = !$0
                        app.reloadCollection()
                    }))
            HStack {
                Toggle(
                    "显示剧透内容",
                    isOn: Binding(
                        get: { spoilers },
                        set: {
                            spoilers = $0
                            app.reloadCollection()
                        }))
                InfoTip(
                    title: "显示剧透内容",
                    detail: "关闭后将隐藏标记为剧透的设定与剧情条目，避免提前看到关键情节"
                )
            }
        } else {
            Button("启用此版本") {
                selected = pack.id
                app.reloadCollection()
            }
        }
    }
}
