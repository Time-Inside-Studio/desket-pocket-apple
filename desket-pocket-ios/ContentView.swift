import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var app = Pocket()
    @Environment(\.scenePhase) private var phase
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("brandIntroSeen") private var brandIntroSeen = false
    @State private var loaded = false

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var colorScheme

    private var activeThemeAccent: Color {
        app.themeAccentColor(for: colorScheme)
    }

    private var inActiveStage: Bool {
        app.tab == .stage && app.current != nil
    }

    private var showsMini: Bool {
        mini && !hidden && app.current != nil && !app.showingWardrobe && !inActiveStage
            && ![Page.stage, .direct, .menu, .model, .settings, .preferences, .sync, .assist, .care, .usage, .feedback, .about]
                .contains(app.page)
            && (app.page != .home || !app.homePortraitVisible)
    }

    var body: some View {
        @Bindable var app = app
        ZStack {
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
            .allowsHitTesting(!inActiveStage)
            .accessibilityHidden(inActiveStage)

            // Full-screen Android-aligned Companion Stage without bottom Tab Bar
            if inActiveStage {
                stageStack()
                    .background(Color.pocketBackground.ignoresSafeArea())
                    .transition(
                        reducedMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.97))
                    )
                    .zIndex(10)
            }
        }
        .animation(reducedMotion ? nil : .snappy(duration: 0.24), value: inActiveStage)
        .onChange(of: app.tab) { oldTab, newTab in
            if newTab == .stage && oldTab != .stage {
                app.previousTab = oldTab
            }
            if newTab != .stage { app.showingConversation = false }
            app.clearInspection()
        }
        .overlay(alignment: .top) {
            if app.busy && !app.initializing && app.page != .direct && !app.showingConversation {
                ProgressView()
                    .accessibilityLabel("正在处理")
                    .padding(10)
                    .background(.regularMaterial, in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $app.showingWardrobe, onDismiss: { app.command("wardrobe.close") }) {
            NavigationStack { Wardrobe().navigationTitle("衣柜").compactTitle() }
                .environment(app)
                .tint(activeThemeAccent)
                .environment(\.themeAccent, activeThemeAccent)
        }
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
                        Label("文件摘要与索引校验通过", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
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
        .overlay {
            if !brandIntroSeen || app.replayBrandIntro {
                BrandIntroOverlay {
                    brandIntroSeen = true
                    app.replayBrandIntro = false
                }
            }
        }
        .environment(app)
        .tint(activeThemeAccent)
        .environment(\.themeAccent, activeThemeAccent)
        .task {
            if !loaded {
                loaded = true
                await app.loadAsync()
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if phase == .active && !app.busy { app.command("role.refresh") }
            }
        }
        .onChange(of: phase) { _, new in if loaded { app.activity(new == .active) } }
        #if os(iOS)
            .onOpenURL { url in
                guard url == CompanionSnapshot.link || url == CompanionSnapshot.groupsLink || url == CompanionSnapshot.syncLink else { return }
                Task {
                    if !loaded {
                        loaded = true
                        await app.loadAsync()
                    }
                    switch url {
                    case CompanionSnapshot.groupsLink:
                        app.open(.groups)
                        if app.groups.task == nil { app.external.endProgress(kind: .group) }
                    case CompanionSnapshot.syncLink:
                        app.open(.sync)
                        if !app.sync.running { app.external.endProgress(kind: .sync) }
                    default:
                        if app.current != nil { app.open(.stage, chat: true) } else { app.open(.home) }
                    }
                }
            }
        #endif
    }

    private func stageStack() -> some View {
        let path = Binding(get: { app.paths[.stage] ?? [] }, set: { app.paths[.stage] = $0 })
        return NavigationStack(path: path) {
            Stage()
                .compactTitle()
                .navigationTitle(app.current?.name ?? Page.stage.rawValue)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("返回", systemImage: "chevron.backward") {
                            app.leaveStage()
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("陪伴菜单", systemImage: Page.menu.symbol) {
                            app.showingConversation = false
                            app.open(.menu)
                        }
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    ZStack {
                        ImmersiveBackdropLayer(page: page)
                        destination(page)
                    }
                    .navigationTitle(destinationTitle(for: page))
                }
        }
    }

    private func stack(_ tab: Page) -> some View {
        let path = Binding(get: { app.paths[tab] ?? [] }, set: { app.paths[tab] = $0 })
        return NavigationStack(path: path) {
            ZStack {
                ImmersiveBackdropLayer(page: tab)
                root(tab)
            }
            .navigationTitle(tab.rawValue)
            .toolbar {
                if tab == .home {
                    ToolbarItem(placement: .primaryAction) {
                        Button("设置", systemImage: Page.settings.symbol) { app.open(.settings) }
                    }
                }
            }
            .navigationDestination(for: Page.self) { page in
                ZStack {
                    ImmersiveBackdropLayer(page: page)
                    destination(page)
                }
                .navigationTitle(destinationTitle(for: page))
                .hideTabBar(page == .direct || page == .groups)
            }
        }
        .overlay { if showsMini && floating && app.tab == tab { MiniCompanion() } }
    }

    private func destinationTitle(for page: Page) -> String {
        if page == .direct { return app.current?.name ?? "对话" }
        if page == .profile, let inspected = app.inspectedPack { return inspected.name }
        if page == .preferences, let inspected = app.inspectedPack { return inspected.name + " · 设置" }
        return page.rawValue
    }

    @ViewBuilder private func root(_ tab: Page) -> some View {
        switch tab {
        case .home: Home()
        case .chats: ChatList()
        case .characters: Library(resources: false)
        case .manage:
            List {
                Section("连接与同步") {
                    NavigationLink(value: Page.sync) {
                        HStack {
                            Label(Page.sync.rawValue, systemImage: Page.sync.symbol)
                            Spacer()
                            if app.hasSyncGroup {
                                Text(
                                    app.sync.pendingID != nil || app.sync.needsReview
                                        ? "待确认"
                                        : (app.sync.running
                                            ? "同步中…"
                                            : (app.syncRealtime
                                                ? "实时在线"
                                                : (app.syncOnlineCount > 0
                                                    ? "\(app.syncOnlineCount) 台在线"
                                                    : (app.sync.automatic ? "等待上线" : "已暂停"))))
                                )
                                .font(.caption.weight(.medium))
                                .foregroundStyle(
                                    app.sync.pendingID != nil || app.sync.needsReview
                                        ? Color.orange
                                        : (app.sync.running
                                            ? Color.blue
                                            : (app.syncRealtime || app.syncOnlineCount > 0 ? Color.green : Color.secondary))
                                )
                            }
                        }
                    }
                    links([.model, .assist, .care])
                }
                Section("内容与空间") {
                    links([.resources, .groups])
                }
                if let pack = app.current {
                    Section(pack.name) {
                        links([.profile, .preferences, .relations, .sessions, .memory, .events, .book])
                    }
                }
                Section("诊断与设置") {
                    links([.usage, .feedback, .settings])
                }
            }
            .grouped()
            .scrollContentBackground(.hidden)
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
        case .assist: AssistSettingsPage()
        case .care: ProactiveCarePage()
        case .sync: SyncPage()
        case .usage: UsagePage()
        case .feedback: FeedbackPage()
        case .about: AboutPage()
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
    @ViewBuilder func hideTabBar(_ hidden: Bool) -> some View {
        #if os(iOS)
            toolbarVisibility(hidden ? .hidden : .visible, for: .tabBar)
        #else
            self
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
