import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Binding var betaNoticePending: Bool
    @State private var app = Pocket()
    @State private var guide = GuideController()
    @Environment(\.scenePhase) private var phase
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("brandIntroSeen") private var brandIntroSeen = false
    @State private var showingBrandIntro = !UserDefaults.standard.bool(forKey: "brandIntroSeen")
    @State private var remoteAnnouncement: GithubAnnouncementText?
    @State private var loaded = false
    @State private var homeBrandIconRect: CGRect = .zero
    @State private var hideHomeBrandIcon = false

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var colorScheme

    private var activeThemeAccent: Color {
        app.themeAccentColor(for: colorScheme)
    }

    private var activeThemeAccentForeground: Color {
        app.themeAccentForegroundColor(for: colorScheme)
    }

    private var inActiveStage: Bool {
        app.tab == .stage && app.current != nil
    }

    private var showsMini: Bool {
        mini && !hidden && app.current != nil && !app.showingWardrobe && !inActiveStage
            && ![Page.stage, .chats, .direct, .groups, .menu, .model, .settings, .preferences, .sync, .assist, .care, .usage, .feedback, .changelog, .about]
                .contains(app.page)
            && (app.page != .home || !app.homePortraitVisible)
    }

    var body: some View {
        @Bindable var app = app
        ZStack {
            TabView(selection: $app.tab) {
                Tab("我的空间", systemImage: Page.home.symbol, value: Page.home) { stack(.home) }
                Tab("陪伴", systemImage: Page.stage.symbol, value: Page.stage) { stack(.stage) }
                Tab("聊天", systemImage: Page.chats.symbol, value: Page.chats) { stack(.chats) }
                Tab("角色库", systemImage: Page.characters.symbol, value: Page.characters) { stack(.characters) }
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
                .environment(\.themeAccentForeground, activeThemeAccentForeground)
        }
        .fileImporter(isPresented: $app.importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let file): app.importPackage(file)
            case .failure(let error): app.failure = error.localizedDescription
            }
        }
        .sheet(item: $app.preview) { item in
            PackageReview(item: item).environment(app).presentationDetents([.medium, .large])
        }
        .alert(
            "Desket Pocket", isPresented: Binding(get: { app.failure != nil && !betaNoticePending }, set: { if !$0 { app.failure = nil } })
        ) {
            Button("好") { app.failure = nil }
        } message: {
            Text(app.failure ?? "")
        }
        .overlay {
            if showingBrandIntro {
                BrandIntroOverlay(
                    targetIconRect: $homeBrandIconRect,
                    onFlyingChanged: { hideHomeBrandIcon = $0 }
                ) {
                    hideHomeBrandIcon = false
                    showingBrandIntro = false
                    brandIntroSeen = true
                }
            }
        }
        .onChange(of: app.brandIntroReplayToken) { _, _ in
            showingBrandIntro = true
        }
        .alert(
            "beta_notice_title",
            isPresented: Binding(
                get: { betaNoticePending && !showingBrandIntro },
                set: { if !$0 { betaNoticePending = false } }
            )
        ) {
            Button("beta_notice_confirm") { betaNoticePending = false; UserDefaults.standard.set(AppVersionInfo.shortVersion, forKey: "betaNoticeVersion") }
        } message: {
            Text("beta_notice_description")
        }
        .alert("公告", isPresented: Binding(get: { remoteAnnouncement != nil && !showingBrandIntro && !betaNoticePending }, set: { if !$0 { remoteAnnouncement = nil } })) {
            Button("我知道了") { remoteAnnouncement = nil }
        } message: {
            Text(remoteAnnouncement?.body ?? "")
        }
        .environment(app)
        .environment(guide)
        .tint(activeThemeAccent)
        .environment(\.themeAccent, activeThemeAccent)
        .environment(\.themeAccentForeground, activeThemeAccentForeground)
        .guideSpotlightOverlay(controller: guide, suppressed: showingBrandIntro || betaNoticePending)
        .task {
            if !loaded {
                loaded = true
                await app.loadAsync()
            }
            remoteAnnouncement = await AnnouncementService.pending()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if phase == .active && !app.busy { app.command("role.refresh") }
            }
        }
        .onChange(of: phase) { _, new in if loaded { app.activity(new == .active) } }
        #if os(iOS)
            .onOpenURL { url in
                guard url == CompanionSnapshot.link || url == CompanionSnapshot.companionLink || url == CompanionSnapshot.wardrobeLink || url == CompanionSnapshot.settingsLink || url == CompanionSnapshot.groupsLink || url == CompanionSnapshot.syncLink else { return }
                Task {
                    if !loaded {
                        loaded = true
                        await app.loadAsync()
                    }
                    switch url {
                    case CompanionSnapshot.wardrobeLink:
                        if app.current != nil { app.open(.wardrobe) } else { app.open(.home) }
                    case CompanionSnapshot.settingsLink:
                        app.open(.settings)
                    case CompanionSnapshot.companionLink:
                        if app.current != nil { app.open(.stage) } else { app.open(.home) }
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
                        .help("返回")
                        .accessibilityLabel("返回")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            app.showingConversation = false
                            app.open(.menu)
                        } label: {
                            Image(systemName: Page.menu.symbol)
                                .guideToolbarTarget("companion-menu-btn")
                        }
                        .help("陪伴菜单")
                        .accessibilityLabel("陪伴菜单")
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
            .navigationTitle("")
            .compactTitle()
            .toolbar {
                #if os(iOS)
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 10) {
                            if tab == .home {
                                Image("desket_icon")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 30, height: 30)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .opacity(hideHomeBrandIcon ? 0 : 1)
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .global)
                                    } action: { rect in
                                        homeBrandIconRect = rect
                                    }
                                    .accessibilityHidden(true)
                            }
                            Text(tab.rawValue)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                    .sharedBackgroundVisibility(.hidden)
                #else
                    ToolbarItem(placement: .navigation) {
                        HStack(spacing: 8) {
                            if tab == .home {
                                Image("desket_icon")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 26, height: 26)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .opacity(hideHomeBrandIcon ? 0 : 1)
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .global)
                                    } action: { rect in
                                        homeBrandIconRect = rect
                                    }
                                    .accessibilityHidden(true)
                            }
                            Text(tab.rawValue)
                                .font(.headline)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                #endif
                if tab == .home || tab == .manage {
                    ToolbarItem(placement: .primaryAction) {
                        Button { app.open(.settings) } label: {
                            Image(systemName: Page.settings.symbol)
                                .guideToolbarTarget("top-settings-btn", enabled: tab == .home)
                        }
                        .help("设置")
                        .accessibilityLabel("设置")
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
        if page == .direct || (page == .groups && app.groups.selected != nil) { return "" }
        if page == .profile, let inspected = app.inspectedPack { return inspected.name }
        if page == .preferences, let inspected = app.inspectedPack { return inspected.name + " 设置" }
        return page.rawValue
    }

    @ViewBuilder private func root(_ tab: Page) -> some View {
        switch tab {
        case .home: Home()
        case .chats: ChatList()
        case .characters: Library(resources: false)
        case .manage:
            List {
                Section("角色与内容") {
                    NavigationLink(value: Page.groups) {
                        Label(Page.groups.rawValue, systemImage: Page.groups.symbol)
                    }
                    NavigationLink(value: Page.relations) {
                        Label(Page.relations.rawValue, systemImage: Page.relations.symbol)
                    }
                    .disabled(app.current == nil)
                }
                if let pack = app.current {
                    Section(pack.name) {
                        links([.profile, .preferences, .sessions, .memory, .events, .book])
                    }
                }
            }
            .grouped()
            .scrollContentBackground(.hidden)
        case .stage: CompanionEmptyPrompt()
        default: StartPrompt()
        }
    }

    @ViewBuilder private func destination(_ page: Page) -> some View {
        switch page {
        case .direct: Conversation()
        case .groups: GroupPage()
        case .resources: Library(resources: true)
        case .settings: SettingsPage()
        case .model: ModelPage()
        case .assist: AssistSettingsPage()
        case .care: ProactiveCarePage()
        case .sync: SyncPage()
        case .usage: UsagePage()
        case .feedback: FeedbackPage()
        case .changelog: ChangelogPage()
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
                .scrollContentBackground(.hidden)
        #else
            listStyle(.inset)
                .scrollContentBackground(.hidden)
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
