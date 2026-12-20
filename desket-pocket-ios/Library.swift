import SwiftUI

struct Library: View {
    @Environment(Pocket.self) private var app
    let resources: Bool
    @State private var removing: ResourcePack?
    @State private var query = ""
    @State private var kind = 0
    private var matches: [ResourcePack] {
        (resources ? app.packages : app.characters).filter { item in
            (kind == 0 || item.isCollection == (kind == 2))
                && (query.isEmpty
                    || [item.name, item.version, item.identity].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }
    var body: some View {
        List {
            if resources && !app.packages.isEmpty {
                Picker("资源类型", selection: $kind) {
                    Text("全部").tag(0)
                    Text("角色").tag(1)
                    Text("集合").tag(2)
                }.pickerStyle(.segmented)
            }
            if matches.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView {
                        Label(resources ? "暂无匹配的资源包" : "还没有角色", systemImage: resources ? "shippingbox" : "person.2")
                    } description: {
                        Text("从“文件”选择 .petpkg 资源包，确认信息后安装。")
                    } actions: {
                        Button("选择资源包") { app.importing = true }.buttonStyle(.borderedProminent)
                    }.listRowBackground(Color.clear)
                } else {
                    ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
                }
            }
            ForEach(matches) { pack in
                Section {
                    HStack(spacing: 14) {
                        if let avatar = pack.avatar, let image = Textures.decode(avatar, maxSize: 200) {
                            Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 50, height: 60)
                        } else {
                            Image(systemName: pack.isCollection ? "square.stack.3d.up" : "person.crop.circle").font(
                                .title
                            ).foregroundStyle(.tint)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pack.name).font(.headline)
                            Text((pack.isCollection ? "集合包 · " : "角色包 · ") + pack.version).font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("卸载", systemImage: "trash", role: .destructive) { removing = pack }
                        } label: {
                            Label("管理" + pack.name, systemImage: "ellipsis.circle").labelStyle(.iconOnly).frame(
                                width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                    }.swipeActions(allowsFullSwipe: false) {
                        Button("卸载", systemImage: "trash", role: .destructive) { removing = pack }
                    }
                    if pack.isCollection {
                        CollectionOptions(pack: pack)
                    } else {
                        if app.current?.id == pack.id { links([.profile, .preferences]) }
                        Button(app.current?.id == pack.id ? "返回陪伴" : "启动角色") { app.start(pack) }
                    }
                }
            }
        }.grouped().searchable(text: $query, prompt: "名称、版本或标识符")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("选择资源包", systemImage: "plus") { app.importing = true }.disabled(app.busy)
                }
            }.disabled(app.busy)
            .confirmationDialog(
                "卸载资源包？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { item in
                Button("卸载 " + item.name + " " + item.version, role: .destructive) { app.uninstall(item) }
            } message: { _ in
                Text("将保留本机存档、聊天记录和其他版本。")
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
        if !pack.manifest.string("description").isEmpty { Text(pack.manifest.string("description")) }
        if active?.id == pack.id {
            Toggle(
                "集合世界书",
                isOn: Binding(
                    get: { !disabled },
                    set: {
                        disabled = !$0
                        app.reloadCollection()
                    }))
            Toggle(
                "显示剧透资料",
                isOn: Binding(
                    get: { spoilers },
                    set: {
                        spoilers = $0
                        app.reloadCollection()
                    }))
        } else {
            Button("启用此版本") {
                selected = pack.id
                app.reloadCollection()
            }
        }
    }
}
