import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var app = Pocket()
    @Environment(\.scenePhase) private var phase
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @State private var loaded = false

    private var showsMini: Bool {
        mini && !hidden && app.current != nil && !app.showingWardrobe
            && ![Page.stage, .direct, .menu, .model, .settings, .preferences].contains(app.page)
            && (app.page != .home || !app.homePortraitVisible)
    }

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            Tab("空间", systemImage: Page.home.symbol, value: Page.home) { stack(.home) }
            Tab("陪伴", systemImage: Page.stage.symbol, value: Page.stage) { stack(.stage) }
            Tab("聊天", systemImage: Page.chats.symbol, value: Page.chats) { stack(.chats) }
            Tab("角色", systemImage: Page.characters.symbol, value: Page.characters) { stack(.characters) }
            Tab("管理", systemImage: Page.manage.symbol, value: Page.manage) { stack(.manage) }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(iOS)
            .tabViewBottomAccessory(isEnabled: showsMini && !floating) { CompanionBar() }
        #else
            .safeAreaInset(edge: .bottom) { if showsMini && !floating { CompanionBar().background(.bar) } }
        #endif
        .onChange(of: app.tab) { if app.tab != .stage { app.showingConversation = false } }
        .overlay(alignment: .top) {
            if app.busy && app.page != .direct && !app.showingConversation {
                ProgressView().accessibilityLabel("正在处理").padding(10).background(.regularMaterial, in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $app.showingWardrobe, onDismiss: { app.command("wardrobe.close") }) {
            NavigationStack { Wardrobe().navigationTitle("衣柜").compactTitle() }
                .environment(app)
        }
        .environment(app)
        .fileImporter(isPresented: $app.importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let file): app.importPackage(file)
            case .failure(let error): app.failure = error.localizedDescription
            }
        }
        .sheet(item: $app.preview) { item in
            NavigationStack {
                Form {
                    Section("请核对来源与版本") {
                        LabeledContent("名称", value: item.pack.name)
                        LabeledContent("类型", value: item.pack.isCollection ? "集合包" : "角色包")
                        LabeledContent("版本", value: item.pack.version)
                        LabeledContent("发布者声明", value: item.pack.outer.string("publisherId"))
                        LabeledContent("内容文件", value: String(item.count))
                    }
                    Section {
                        Label("文件摘要校验通过", systemImage: "checkmark.shield")
                    } footer: {
                        Text("发布者身份未经验证，请仅安装可信来源的资源包。")
                    }
                }.navigationTitle("安装资源包").compactTitle().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("安装") { app.install(item) } }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            item.discard()
                            app.preview = nil
                        }
                    }
                }
            }.presentationDetents([.medium, .large]).interactiveDismissDisabled()
        }
        .alert(
            "Desket Pocket", isPresented: Binding(get: { app.failure != nil }, set: { if !$0 { app.failure = nil } })
        ) {
            Button("好") { app.failure = nil }
        } message: {
            Text(app.failure ?? "")
        }
        .task {
            if !loaded {
                loaded = true
                app.load()
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if phase == .active && !app.busy { app.command("role.refresh") }
            }
        }
        .onChange(of: phase) { _, new in if loaded { app.activity(new == .active) } }
        #if os(iOS)
            .onOpenURL { url in
                guard url == CompanionSnapshot.link else { return }
                if !loaded {
                    loaded = true
                    app.load()
                }
                if app.current != nil { app.open(.stage, chat: true) } else { app.open(.home) }
            }
        #endif
    }

    private func stack(_ tab: Page) -> some View {
        let path = Binding(get: { app.paths[tab] ?? [] }, set: { app.paths[tab] = $0 })
        return NavigationStack(path: path) {
            root(tab)
                .navigationTitle(tab == .stage ? app.current?.name ?? tab.rawValue : tab.rawValue)
                .toolbar {
                    if tab == .stage && app.current != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button("陪伴菜单", systemImage: Page.menu.symbol) {
                                app.showingConversation = false
                                app.open(.menu)
                            }
                        }
                    } else if tab == .home {
                        ToolbarItem(placement: .primaryAction) {
                            Button("设置", systemImage: Page.settings.symbol) { app.open(.settings) }
                        }
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    destination(page).navigationTitle(page == .direct ? app.current?.name ?? "对话" : page.rawValue)
                }
        }
        .overlay { if showsMini && floating && app.tab == tab { MiniCompanion() } }
    }

    @ViewBuilder private func root(_ tab: Page) -> some View {
        switch tab {
        case .home: Home()
        case .stage where app.current != nil: Stage().compactTitle()
        case .chats: ChatList()
        case .characters: Library(resources: false)
        case .manage:
            List {
                Section { links([.resources, .groups, .model, .settings]) }
                if let pack = app.current {
                    Section(pack.name) {
                        links([.profile, .preferences, .relations, .sessions, .memory, .events, .book])
                    }
                }
            }.grouped()
        default: StartPrompt()
        }
    }

    @ViewBuilder private func destination(_ page: Page) -> some View {
        switch page {
        case .direct: Conversation().compactTitle()
        case .groups: GroupPage()
        case .resources: Library(resources: true)
        case .settings: SettingsPage()
        case .model: ModelPage()
        case .menu: CompanionMenu()
        case .relations: Relationships()
        case .profile, .preferences: Profile(edit: page == .preferences)
        case .memory, .events, .book, .sessions: Records(page: page)
        default: EmptyView()
        }
    }
}

extension View {
    func compactTitle() -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(.inline)
        #else
            self
        #endif
    }
    func grouped() -> some View {
        #if os(iOS)
            listStyle(.insetGrouped)
        #else
            listStyle(.inset)
        #endif
    }
}

struct Route: View {
    let page: Page
    var body: some View {
        NavigationLink(value: page) { Label(page.rawValue, systemImage: page.symbol) }
    }
}

func links(_ pages: [Page]) -> some View {
    ForEach(pages, id: \.self) { Route(page: $0) }
}
