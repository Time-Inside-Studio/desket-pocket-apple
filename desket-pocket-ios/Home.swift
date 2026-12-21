import SwiftUI

struct StartPrompt: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent

    var body: some View {
        let first = app.characters.isEmpty
        ScrollView {
            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [themeAccent.opacity(0.24), .teal.opacity(0.08), .clear],
                                center: .center, startRadius: 8, endRadius: 72))
                        .frame(width: 140, height: 140)
                    Image("desket_icon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 92, height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                        .shadow(color: themeAccent.opacity(0.18), radius: 14, y: 6)
                }
                .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text(first ? "欢迎来到 Desket Pocket" : "选择一位伙伴")
                        .font(.title2.bold())
                    Text(
                        first
                            ? "导入 .petpkg 角色包，或连接其他设备同步已有角色，随时在手机上聊天、互动与换装。"
                            : "从角色库选择伙伴，继续上次的陪伴与对话。"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                }

                if first {
                    VStack(alignment: .leading, spacing: 12) {
                        stepRow(number: "1", title: "导入或同步角色包", detail: "支持从“文件”选取 v4 .petpkg，或连接电脑端自动补齐。")
                        Divider()
                        stepRow(number: "2", title: "启动角色开始陪伴", detail: "轻触立绘互动、换装试穿，离线也能使用包内本地台词。")
                        Divider()
                        stepRow(number: "3", title: "按需接入模型与同步", detail: "配置 HTTPS 模型解锁流式长聊、主动关心与记忆总结。")
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .frame(maxWidth: 420)
                }

                VStack(spacing: 10) {
                    Button {
                        if first { app.importing = true } else { app.open(.characters) }
                    } label: {
                        Label(first ? "从“文件”导入角色包" : "打开角色库", systemImage: first ? "folder.badge.plus" : "person.2")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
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
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.bold())
                .foregroundStyle(.white)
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
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeAccent) private var themeAccent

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
                            .buttonStyle(.borderedProminent)
                            Button {
                                app.open(.stage, chat: true)
                            } label: {
                                Label("对话", systemImage: "bubble.left.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .controlSize(.large)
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
                            title: "记忆总结",
                            subtitle: "\(app.view.rows("memories").count) 条记忆",
                            symbol: Page.memory.symbol, tint: .purple
                        ) {
                            app.open(.memory)
                        }
                        quickCard(
                            title: "重要事件",
                            subtitle: "\(app.view.rows("events").count) 项日程",
                            symbol: Page.events.symbol, tint: .orange
                        ) {
                            app.open(.events)
                        }
                        quickCard(
                            title: "个人世界书",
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
                        Label("切换角色", systemImage: Page.characters.symbol)
                    }
                    NavigationLink(value: Page.sync) {
                        HStack {
                            Label(Page.sync.rawValue, systemImage: Page.sync.symbol)
                            Spacer()
                            syncStatusBadge
                        }
                    }
                    links([.model, .resources, .usage])
                }
            }
            .grouped()
            .scrollContentBackground(.hidden)
        } else if app.initializing {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            StartPrompt()
        }
    }

    private var syncStatusBanner: some View {
        Section {
            NavigationLink(value: Page.sync) {
                HStack(spacing: 12) {
                    Circle()
                        .fill(syncDotColor)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("设备组 · \(app.syncOnlineCount)/\(max(1, app.syncTotalCount)) 台在线")
                            .font(.subheadline.weight(.semibold))
                        Text(
                            app.sync.running
                                ? "正在同步设备组数据…"
                                : (app.syncRealtime
                                    ? "实时长连接已建立，修改自动合并"
                                    : (app.sync.lastSync.isEmpty ? "点击查看设备组与同步设置" : app.sync.lastSync))
                        )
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
            Text("同步中…").font(.caption.weight(.medium)).foregroundStyle(.blue)
        } else if app.syncRealtime {
            Text("实时在线").font(.caption.weight(.medium)).foregroundStyle(.green)
        } else if app.syncOnlineCount > 0 {
            Text("\(app.syncOnlineCount) 台在线").font(.caption.weight(.medium)).foregroundStyle(.green)
        } else if !app.sync.automatic {
            Text("已暂停").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("等待上线").font(.caption).foregroundStyle(.secondary)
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
