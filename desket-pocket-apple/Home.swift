import SwiftUI

struct CompanionEmptyPrompt: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(themeAccent.opacity(0.18))
                        .frame(width: 56, height: 56)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(themeAccent)
                }
                .accessibilityHidden(true)

                Text("选择一位伙伴")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text("从角色库选择伙伴，继续上次的陪伴与对话")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("打开角色库") {
                    app.open(.characters)
                }
                .buttonStyle(.themeProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
            .padding(.horizontal, 20)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StartPrompt: View {
    @Environment(GuideController.self) private var guide
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground

    var body: some View {
        let first = app.characters.isEmpty
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [themeAccent.opacity(0.22), themeAccent.opacity(0.08), .clear],
                                    center: .center, startRadius: 0, endRadius: 64))
                            .frame(width: 128, height: 128)
                        Image("desket_icon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 22))
                    }
                    .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        if first {
                            Text("欢迎来到")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Image("desket_pocket_wordmark")
                                .resizable()
                                .scaledToFit()
                                .frame(height: 26)
                                .accessibilityLabel("Desket Pocket")
                        } else {
                            Text("选择一位伙伴")
                                .font(.title2.bold())
                        }
                        Text(
                            first
                                ? "导入角色包，或连接其他设备同步已有角色，随时在手机上聊天、互动与换装"
                                : "从角色库选择伙伴，继续上次的陪伴与对话"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    }

                    if first {
                        VStack(alignment: .leading, spacing: 12) {
                            stepRow(number: "1", title: "导入或同步角色包", detail: "支持从本地选取角色包，或连接其他设备自动补齐")
                            Divider()
                            stepRow(number: "2", title: "启动角色开始陪伴", detail: "轻触立绘互动、换装试穿，离线也能使用包内本地台词")
                            Divider()
                            stepRow(number: "3", title: "按需接入模型与同步", detail: "配置 AI 聊天服务解锁逐字回复、主动关心与长期记忆")
                        }
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .frame(maxWidth: 420)
                    }

                    VStack(spacing: 10) {
                        Button {
                            if first { app.importing = true } else { app.open(.characters) }
                        } label: {
                            Label(first ? "导入角色包" : "打开角色库", systemImage: first ? "folder.badge.plus" : "person.2")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.themeProminent)
                        .controlSize(.large)
                        .disabled(app.busy)

                        if first {
                            Button {
                                app.open(.sync)
                            } label: {
                                Label("连接设备同步角色", systemImage: "laptopcomputer.and.iphone")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                    .frame(maxWidth: 360)
                    .guideTarget("home-primary")
                    .id("home-primary")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: guide.activeTask) { _, task in
                if task == .home { proxy.scrollTo("home-primary", anchor: .center) }
            }
        }
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.bold())
                .foregroundStyle(themeAccentForeground)
                .frame(width: 22, height: 22)
                .background(themeAccent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct Home: View {
    @Environment(Pocket.self) private var app
    @Environment(GuideController.self) private var guide
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.themeAccentForeground) private var themeAccentForeground

    var body: some View {
        if let pack = app.current, let textures = app.textures {
            let asleep = app.view.flag("sleeping")
            let palette = app.activePalette
            let accent = palette?.accent?.color ?? (asleep ? themeAccent : .pink)

            List {
                Section {
                    VStack(spacing: 18) {
                        let layout =
                            type.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 18))
                        layout {
                            ZStack {
                                RadialGradient(
                                    colors: [accent.opacity(scheme == .dark ? 0.24 : 0.16), .clear],
                                    center: .center, startRadius: 6, endRadius: 64)
                                Portrait(
                                    frame: app.player.frame,
                                    textures: textures,
                                    started: app.player.started,
                                    tracks: app.player.tracks,
                                    active: app.tab == .home && app.path.isEmpty && app.homePortraitVisible && !app.showingWardrobe,
                                    idleFPSCap: 8
                                )
                            }
                            .frame(width: 104, height: 122)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .onScrollVisibilityChange(threshold: 0.15) { app.homePortraitVisible = $0 }

                            VStack(alignment: .leading, spacing: 8) {
                                Text(pack.name).font(.title2.bold())
                                HStack(spacing: 6) {
                                    Label(asleep ? "休息中" : "正在陪伴", systemImage: asleep ? "moon.zzz.fill" : "heart.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(asleep ? themeAccent : .pink)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background((asleep ? themeAccent : .pink).opacity(0.13), in: Capsule())

                                    if app.service.enabled {
                                        Label("在线", systemImage: "sparkles")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.teal)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(.teal.opacity(0.12), in: Capsule())
                                    }
                                }
                                if let work = app.collectionPack(for: pack) {
                                    Label(work.name, systemImage: "square.stack.3d.up")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if !app.bubble.isEmpty {
                                    Text(app.bubble)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Meters()
                        layout {
                            Button {
                                app.open(.stage)
                            } label: {
                                Label("进入陪伴", systemImage: "heart.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.themeProminent)
                            Button {
                                app.open(.stage, chat: true)
                            } label: {
                                Label("对话", systemImage: "bubble.left.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .controlSize(.large)
                        .guideTarget("home-primary")
                    }
                    .padding(.vertical, 10)
                }

                if app.hasSyncGroup {
                    syncStatusBanner
                }

                Section("快捷陪伴") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        quickCard(title: "衣柜试穿", subtitle: "搭配与表情", symbol: Page.wardrobe.symbol, tint: .pink) {
                            app.open(.wardrobe)
                        }
                        quickCard(
                            title: "长期记忆",
                            subtitle: "\(app.view.rows("memories").count) 条记忆",
                            symbol: Page.memory.symbol, tint: .purple
                        ) {
                            app.open(.memory)
                        }
                        quickCard(
                            title: "重要日程",
                            subtitle: "\(app.view.rows("events").count) 项日程",
                            symbol: Page.events.symbol, tint: .orange
                        ) {
                            app.open(.events)
                        }
                        quickCard(
                            title: "背景资料",
                            subtitle: "\(app.view.object("book").rows("entries").count) 条设定",
                            symbol: Page.book.symbol, tint: .teal
                        ) {
                            app.open(.book)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
                    .listRowBackground(Color.clear)
                }

                Section("空间管理") {
                    Button {
                        app.open(.characters)
                    } label: {
                        HStack(spacing: 12) {
                            Label("角色库", systemImage: Page.characters.symbol)
                            Spacer()
                            if !app.characters.isEmpty {
                                Text("\(app.characters.count)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    NavigationLink(value: Page.resources) {
                        Label("资源包", systemImage: Page.resources.symbol)
                    }
                    NavigationLink(value: Page.model) {
                        HStack {
                            Label("AI 聊天服务", systemImage: Page.model.symbol)
                            Spacer()
                            if app.service.enabled {
                                Text("已启用")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    NavigationLink(value: Page.settings) {
                        Label("设置", systemImage: Page.settings.symbol)
                    }
                }
            }
            .grouped()
            .scrollContentBackground(.hidden)
            .onDisappear { guide.cancel(.home) }
            .task(id: "\(app.current?.id ?? "")-\(app.characters.count)-\(guide.skipped)-\(guide.dismissed.count)") {
                guard guide.isEligible(.home), app.page == .home else { return }
                try? await Task.sleep(for: .milliseconds(380))
                guard !Task.isCancelled else { return }
                guide.startIfEligible(.home, steps: [
                    GuideStep(
                        targetID: "home-primary",
                        title: "陪伴与对话",
                        body: "轻触角色互动，或直接聊天"
                    ),
                    GuideStep(
                        targetID: "top-settings-btn",
                        title: "AI 聊天与设备同步",
                        body: "打开设置，配置 AI 聊天和设备同步。可在「帮助与关于」重看引导"
                    ),
                ])
            }
        } else if app.initializing {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            StartPrompt()
                .onDisappear { guide.cancel(.home) }
                .task(id: "empty-\(app.characters.count)-\(guide.skipped)-\(guide.dismissed.count)") {
                    guard guide.isEligible(.home), app.page == .home else { return }
                    try? await Task.sleep(for: .milliseconds(380))
                    guard !Task.isCancelled else { return }
                    let firstStep = app.characters.isEmpty
                        ? GuideStep(
                            targetID: "home-primary",
                            title: "导入或同步角色",
                            body: "选择本地角色包，或连接电脑同步已有角色"
                        )
                        : GuideStep(
                            targetID: "home-primary",
                            title: "启动一位角色",
                            body: "前往角色库选择已安装的角色包即可开始陪伴，离线也能互动与换装"
                        )
                    guide.startIfEligible(.home, steps: [
                        firstStep,
                        GuideStep(
                            targetID: "top-settings-btn",
                            title: "AI 聊天与设备同步",
                            body: "打开设置，配置 AI 聊天和设备同步。可在「帮助与关于」重看引导"
                        ),
                    ])
                }
        }
    }

    private var syncStatusBanner: some View {
        Section {
            NavigationLink(value: Page.sync) {
                HStack(spacing: 12) {
                    Circle()
                        .fill(syncDotColor)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("设备同步")
                            .font(.subheadline.weight(.semibold))
                        Text(syncSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    syncStatusBadge
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var syncSubtitle: String {
        if app.sync.pendingID != nil || app.sync.needsReview { return "有变更等待确认" }
        if app.sync.running { return "正在同步最新内容" }
        if app.syncRealtime || app.syncOnlineCount > 0 { return "已连接，修改会自动同步" }
        if !app.sync.automatic { return "自动同步已暂停" }
        return app.sync.lastSync.isEmpty ? "等待其他设备上线" : "上次同步 \(app.sync.lastSync)"
    }

    private var syncDotColor: Color {
        if app.sync.pendingID != nil || app.sync.needsReview { return .orange }
        if app.sync.running { return .blue }
        if app.syncRealtime || app.syncOnlineCount > 0 { return .green }
        return .secondary.opacity(0.45)
    }

    @ViewBuilder private var syncStatusBadge: some View {
        if !app.hasSyncGroup {
            Text("未配置").font(.caption).foregroundStyle(.secondary)
        } else if app.sync.pendingID != nil || app.sync.needsReview {
            Text("待确认").font(.caption.weight(.medium)).foregroundStyle(.orange)
        } else if app.sync.running {
            Text("同步中").font(.caption.weight(.medium)).foregroundStyle(.blue)
        } else if app.syncRealtime || app.syncOnlineCount > 0 {
            Text("已连接").font(.caption.weight(.medium)).foregroundStyle(.green)
        } else if !app.sync.automatic {
            Text("已暂停").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("未连接").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func quickCard(
        title: String, subtitle: String, symbol: String, tint: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.headline)
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(app.busy)
    }
}
