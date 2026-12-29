import SwiftUI
import UserNotifications

#if os(iOS)
    import UIKit
#endif

struct SettingsPage: View {
    @Environment(Pocket.self) private var app
    @Environment(GuideController.self) private var guide
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("motionFPS") private var fps = 24
    @AppStorage("immersiveBgMode") private var backdropModeRaw = BackdropMode.recent.rawValue
    @AppStorage("showChatDebugInfo") private var showChatDebugInfo = false

    private var performanceLabel: String {
        switch fps {
        case 30: "流畅"
        case 15: "省电"
        default: "均衡"
        }
    }

    var body: some View {
        Form {
            Section("外观与显示") {
                NavigationLink {
                    ThemeAccentSettingsPage()
                } label: {
                    HStack {
                        Label("主题与颜色", systemImage: "paintpalette")
                        Spacer()
                        Text(ThemeAccentStore.label(for: app.themeAccent))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .guideTarget("settings-global-group")
                NavigationLink {
                    BackdropSettingsPage()
                } label: {
                    HStack {
                        Label("应用背景", systemImage: "photo")
                        Spacer()
                        Text(backdropModeRaw)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("陪伴与交互") {
                NavigationLink {
                    MiniCompanionSettingsPage()
                } label: {
                    HStack {
                        Label("应用内迷你陪伴", systemImage: "rectangle.on.rectangle")
                        Spacer()
                        Text(mini ? (hidden ? "已隐藏" : "已开启") : "未开启")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    DisplayPerformanceSettingsPage()
                } label: {
                    HStack {
                        Label("画面与流畅度", systemImage: "speedometer")
                        Spacer()
                        Text(performanceLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    SoundRemindersSettingsPage()
                } label: {
                    Label("声音与提醒", systemImage: "speaker.wave.2")
                }
                #if os(iOS)
                    NavigationLink {
                        ExternalCompanionSettingsPage()
                    } label: {
                        Label("主屏幕小组件", systemImage: "square.grid.2x2")
                    }
                #endif
            }

            Section("聊天与智能") {
                links([.model, .assist, .usage])
                Toggle("显示聊天调试信息", isOn: $showChatDebugInfo)
            }

            Section("内容与多设备") {
                links([.sync, .resources])
            }

            Section("帮助与关于") {
                GuideHelpSection {
                    app.open(.home)
                }
                links([.feedback])
                NavigationLink(value: Page.changelog) {
                    Label(Page.changelog.rawValue, systemImage: Page.changelog.symbol)
                }
                NavigationLink(value: Page.about) {
                    HStack {
                        Label(Page.about.rawValue, systemImage: Page.about.symbol)
                        Spacer()
                        Text("\(AppVersionInfo.shortVersion)（构建号 \(AppVersionInfo.buildNumber)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            #if DEBUG
                SettingsDevToolsSection()
            #endif
        }
        .scrollContentBackground(.hidden)
        .onDisappear { guide.cancel(.settings) }
        .task(id: "settings-\(guide.skipped)-\(guide.dismissed.count)") {
            guard guide.isEligible(.settings), app.page == .settings else { return }
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            guide.startIfEligible(.settings, steps: [
                GuideStep(
                    targetID: "settings-global-group",
                    title: "设置范围",
                    body: "外观和 AI 聊天全局生效。称呼在「角色设置」中调整"
                ),
            ])
        }
    }
}

#if DEBUG
    private struct SettingsDevToolsSection: View {
        @Environment(Pocket.self) private var app
        @Environment(GuideController.self) private var guide
        @AppStorage("brandIntroSeen") private var brandIntroSeen = false

        var body: some View {
            Section("DevTools") {
                Button {
                    app.open(.home)
                    app.brandIntroReplayToken += 1
                } label: {
                    Label("播放 Brand Intro", systemImage: "play.circle")
                }

                Toggle(
                    "下次启动播放 Brand Intro",
                    isOn: Binding(
                        get: { !brandIntroSeen },
                        set: { playOnLaunch in
                            brandIntroSeen = !playOnLaunch
                        }
                    )
                )

                ForEach(GuideTask.allCases) { task in
                    Toggle(
                        isOn: Binding(
                            get: { guide.isEligible(task) },
                            set: { guide.setTaskVisible(task, visible: $0) }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.label)
                            Text(guide.isEligible(task) ? "进入对应页面时显示" : "已隐藏")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
#endif

private struct ThemeAccentSettingsPage: View {
    var body: some View {
        ZStack {
            ImmersiveBackdropLayer(page: .settings)
            Form {
                ThemeAccentSettingsSection()
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("主题与颜色")
        .compactTitle()
    }
}

private struct BackdropSettingsPage: View {
    var body: some View {
        ZStack {
            ImmersiveBackdropLayer(page: .settings)
            Form {
                BackdropSettingsSection()
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("应用背景")
        .compactTitle()
    }
}

private struct MiniCompanionSettingsPage: View {
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("miniLocked") private var locked = false

    var body: some View {
        Form {
            Section {
                Toggle("应用内迷你陪伴", isOn: $mini).onChange(of: mini) { if mini { hidden = false } }
                if mini {
                    HStack {
                        Picker("显示方式", selection: $floating) {
                            Text("底部陪伴栏").tag(false)
                            Text("悬浮角色").tag(true)
                        }
                        if floating {
                            InfoTip(
                                title: "悬浮角色手势",
                                detail: "拖向左右边缘可贴边探头，推至底边可坐下；长按打开快捷菜单，双击隐藏，解锁后可双指缩放"
                            )
                        }
                    }
                    if floating { Toggle("锁定位置和大小", isOn: $locked) }
                    Button(hidden ? "恢复显示" : "暂时隐藏") { hidden.toggle() }
                }
            } header: {
                Text("应用内迷你陪伴")
            } footer: {
                Text(
                    floating
                        ? "支持贴边探头、底边坐下与长按快捷菜单"
                        : "轻点陪伴栏返回角色，切换应用时暂停"
                )
            }
        }
        .scrollContentBackground(.hidden)
        .background { ImmersiveBackdropLayer(page: .settings) }
        .navigationTitle("应用内迷你陪伴")
        .compactTitle()
    }
}

private struct PreferenceSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    var preview: (Double) -> Void = { _ in }
    @State private var pending: Double?
    @State private var dragging = false
    @Environment(\.scenePhase) private var phase

    private func commit() {
        if let pending { value = pending }
        pending = nil
    }

    var body: some View {
        LabeledContent(title, value: (pending ?? value).formatted(.percent.precision(.fractionLength(0))))
        Slider(value: Binding(get: { pending ?? value }, set: { next in
            pending = next
            preview(next)
            if !dragging { commit() }
        }), in: 0...1, step: 0.01) { editing in
            dragging = editing
            if !editing { commit() }
        }
        .accessibilityLabel(Text(title))
        .onDisappear { commit() }
        .onChange(of: phase) { if phase != .active { commit() } }
    }
}

private struct DisplayPerformanceSettingsPage: View {
    @AppStorage("meters") private var meters = false
    @AppStorage("opacity") private var opacity = 0.72
    @AppStorage("limitScale") private var limit = false
    @AppStorage("motionFPS") private var fps = 24

    var body: some View {
        Form {
            Section("画面显示") {
                Toggle("显示状态条", isOn: $meters)
                HStack {
                    Toggle("防止立绘模糊放大", isOn: $limit)
                    InfoTip(
                        title: "防止立绘模糊放大",
                        detail: "开启后立绘最高按原图 1:1 像素尺寸显示，画面更清晰但尺寸可能偏小"
                    )
                }
                PreferenceSlider(title: "对话背景不透明度", value: $opacity)
            }

            Section {
                HStack {
                    Picker("省电与流畅度", selection: $fps) {
                        Text("流畅").tag(30)
                        Text("均衡").tag(24)
                        Text("省电").tag(15)
                    }
                    InfoTip(
                        title: "省电与流畅度",
                        detail: "流畅（30 帧，动作更顺滑）、均衡（24 帧，推荐日常使用）、省电（15 帧，降低绘制功耗以节省电量）"
                    )
                }
            } footer: {
                Text("降低帧率可显著减少前台陪伴时的电量消耗")
            }
        }
        .scrollContentBackground(.hidden)
        .background { ImmersiveBackdropLayer(page: .settings) }
        .navigationTitle("画面与流畅度")
        .compactTitle()
    }
}

private struct SoundRemindersSettingsPage: View {
    @Environment(Pocket.self) private var app
    @AppStorage("muteVoice") private var mute = false
    @AppStorage("voiceVolume") private var volume = 0.45
    @AppStorage("eventReminders") private var reminders = false

    var body: some View {
        Form {
            Section {
                Toggle(
                    "角色短语音",
                    isOn: Binding(
                        get: { !mute },
                        set: {
                            mute = !$0
                            if mute { app.effects.stopVoice() }
                        }))
                if !mute {
                    PreferenceSlider(title: "音量", value: $volume) { app.effects.previewVolume($0) }
                }
                HStack {
                    Toggle("重要日程提醒", isOn: $reminders).onChange(of: reminders) {
                        if !reminders {
                            app.refreshReminders(force: true)
                            return
                        }
                        Task {
                            do {
                                if try await UNUserNotificationCenter.current().requestAuthorization(options: [
                                    .alert, .sound,
                                ]) {
                                    app.refreshReminders(force: true)
                                } else {
                                    reminders = false
                                    app.failure = "请在系统设置中允许通知"
                                }
                            } catch {
                                reminders = false
                                app.failure = error.localizedDescription
                            }
                        }
                    }
                    InfoTip(
                        title: "重要日程提醒",
                        detail: "为当前陪伴角色安排最近 60 个提醒，支持在通知中直接回复；切换或停止陪伴时会撤销之前的提醒"
                    )
                }
            } header: {
                Text("声音与提醒")
            } footer: {
                Text("支持在通知中直接回复，仅对当前陪伴角色生效")
            }
        }
        .scrollContentBackground(.hidden)
        .background { ImmersiveBackdropLayer(page: .settings) }
        .navigationTitle("声音与提醒")
        .compactTitle()
    }
}

#if os(iOS)
    private struct ExternalCompanionSettingsPage: View {
        var body: some View {
            Form {
                ExternalSettings()
            }
            .scrollContentBackground(.hidden)
            .background { ImmersiveBackdropLayer(page: .settings) }
            .navigationTitle("主屏幕小组件")
            .compactTitle()
        }
    }
#endif

struct ModelPage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var service = ModelService.load()
    @State private var key = ""
    @State private var clear = false
    @State private var saving = false
    @State private var fetchedModels: [String] = []
    @State private var fetchingModels = false
    @State private var requestTask: Task<Void, Never>?
    @State private var listStatus = ""
    @State private var initialized = false
    @State private var testing = false
    @State private var testStatus = ""
    @State private var confirmTestMemory: Bool?
    @State private var showGuide = false
    @State private var guideStep = 0
    @State private var guideUseMain = false
    @State private var guideMode = ""
    @State private var guideSecondary = ""
    @State private var providerID = ""
    @State private var providerName = "当前服务"
    @State private var advanced = false
    @State private var samplingDraft: [String: String] = [:]

    private static let vendor: JSON = (try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("vendor.json")).object()) ?? [:]

    private func newService(_ preset: JSON = [:]) {
        resetRequest()
        service = app.service
        service.base = preset.string("baseUrl")
        service.wireProtocol = preset["protocol"] as? String ?? "chat"
        service.model = ""
        service.memory = ""
        service.enabled = false
        service.hasKey = false
        providerID = ""
        providerName = service.base.isEmpty ? "新模型服务" : preset.string("name")
        key = ""
        clear = false
    }

    private var providerMenus: some View {
        let presets = Self.vendor.rows("modelProviders")
        let protocols = Self.vendor.object("modelProtocols")
        let match = presets.first { !$0.string("baseUrl").isEmpty && $0.string("baseUrl") == service.base && $0.string("protocol") == service.wireProtocol }
        return Group {
            Menu {
                ForEach(presets.indices, id: \.self) { index in
                    let name = presets[index].string("name")
                    Button(name == "custom" ? "自定义" : name) { newService(presets[index]) }
                }
            } label: {
                LabeledContent("提供商", value: match?.string("name") ?? "自定义")
            }
            Picker("接口类型", selection: $service.wireProtocol) {
                ForEach(ModelService.routes.keys.sorted(), id: \.self) { kind in
                    Text(protocols.string(kind)).tag(kind)
                }
            }
        }
    }

    var body: some View {
        Form {
            Section("模型服务提供商") {
                if !service.providers.isEmpty {
                    ForEach(service.providers) { provider in
                        Button { selectProvider(provider.id) } label: {
                            HStack {
                                Text(provider.name)
                                Spacer()
                                if provider.id == providerID { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } else {
                    Text(providerName)
                }
                Button("添加模型服务") { newService() }
            }
            Section("AI 聊天服务") {
                providerMenus
                TextField("服务名称", text: $providerName).autocorrectionDisabled()
                HStack {
                    TextField("服务地址", text: $service.base).autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never).keyboardType(.URL)
                        #endif
                    InfoTip(
                        title: "服务地址",
                        detail: "公网服务使用 HTTPS，例如 https://api.example.com/v1。本机和局域网 IP 地址可使用 HTTP，省略协议时自动补全 http://"
                    )
                }
                HStack {
                    SecureField(service.hasKey ? "已保存访问密钥，留空保持不变" : "访问密钥", text: $key).disabled(clear)
                    InfoTip(
                        title: "访问密钥",
                        detail: "访问密钥保存在系统安全凭据库，不会写入日志或诊断报告。开启自动同步后，访问密钥随模型配置同步到已配对设备"
                    )
                }
                if service.hasKey { Toggle("清除已保存密钥", isOn: $clear) }
                Button {
                    fetchModelList()
                } label: {
                    HStack {
                        Label("检索服务可用模型", systemImage: "list.bullet.rectangle")
                        Spacer()
                        if fetchingModels { ProgressView() }
                    }
                }
                .disabled(fetchingModels || testing || service.base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                if !listStatus.isEmpty { Text(listStatus).font(.footnote).foregroundStyle(.secondary) }
            }

            Section {
                HStack {
                    Toggle("在线聊天", isOn: $service.enabled)
                    InfoTip(
                        title: "在线聊天",
                        detail: "开启后，当前消息、角色资料、可用搭配和相关记忆会发送给所选模型服务"
                    )
                }
                HStack {
                    TextField("文字聊天模型", text: $service.model)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                    if !fetchedModels.isEmpty {
                        Menu("选择") {
                            ForEach(fetchedModels, id: \.self) { id in
                                Button(id) { service.model = id }
                            }
                        }
                    }
                }
                HStack {
                    Toggle("逐字显示回复", isOn: $service.streaming)
                    InfoTip(
                        title: "逐字显示回复",
                        detail: "回复边生成边显示，减少等待感。底层启用流式传输（Streaming），若所选接口不支持可关闭"
                    )
                }
                HStack {
                    TextField("记忆整理模型（可选）", text: $service.memory)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                    if !fetchedModels.isEmpty {
                        Menu("选择") {
                            Button("不使用") { service.memory = "" }
                            ForEach(fetchedModels, id: \.self) { id in
                                Button(id) { service.memory = id }
                            }
                        }
                    }
                }
            } header: {
                Text("模型用途")
            } footer: {
                Text("可直接检索或测试当前填写的服务，从下一次请求开始生效")
            }

            Section {
                DisclosureGroup("sampling_advanced", isExpanded: $advanced) {
                    Text("sampling_help").font(.footnote).foregroundStyle(.secondary)
                    ForEach(ModelService.samplingParameters, id: \.name) { parameter in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(parameter.name + " (" + parameter.rangeLabel + ")")
                                InfoTip(title: parameter.name, detail: NSLocalizedString(parameter.tip, comment: ""))
                            }
                            TextField("sampling_default", text: Binding(
                                get: { samplingDraft[parameter.name] ?? "" },
                                set: { samplingDraft[parameter.name] = $0 }
                            )).autocorrectionDisabled()
                                .accessibilityLabel(parameter.name)
                                #if os(iOS)
                                    .keyboardType(.numbersAndPunctuation)
                                #endif
                        }
                    }
                    Button("sampling_reset") { samplingDraft = [:] }
                }
            }

            Section {
                Button {
                    guideStep = 0
                    guideMode = ""
                    showGuide = true
                } label: {
                    Label("模型配置引导", systemImage: "sparkles")
                }
                .disabled(saving || app.busy)
            } footer: {
                Text("通过分步引导快速设置主力生成模型与对话辅助模型")
            }

            Section("接口连通性测试") {
                Button {
                    confirmTestMemory = false
                } label: {
                    HStack {
                        Label("测试文字聊天模型", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing || fetchingModels || service.model.isEmpty || service.base.isEmpty)

                if !service.memory.isEmpty {
                    Button("测试记忆整理模型", systemImage: "brain.head.profile") {
                        confirmTestMemory = true
                    }
                    .disabled(testing || fetchingModels || service.base.isEmpty)
                }

                if !testStatus.isEmpty {
                    Text(testStatus)
                        .font(.footnote)
                        .foregroundStyle(testStatus.hasPrefix("测试成功") ? .green : .red)
                }
            }

            Section("更多智能设置") {
                links([.assist, .care, .usage])
            }
        }
        .scrollContentBackground(.hidden)
        .onChange(of: service.base) { _, _ in resetRequest() }
        .onChange(of: service.wireProtocol) { _, _ in resetRequest() }
        .onChange(of: key) { _, _ in resetRequest() }
        .onChange(of: clear) { _, _ in resetRequest() }
        .onDisappear { resetRequest() }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            samplingDraft = (service.sampling ?? [:]).mapValues { String($0) }
            providerID = service.activeProviderID
            providerName = service.providers.first(where: { $0.id == providerID })?.name ?? "当前服务"
        }
        .disabled(saving || app.savingModel || app.busy)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }.disabled(saving || app.busy)
            }
        }
        .sheet(isPresented: $showGuide) {
            NavigationStack {
                Form {
                    if guideStep == 0 {
                        Section {
                            HStack {
                                TextField("主力生成模型", text: $service.model)
                                    .autocorrectionDisabled()
                                    #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                    #endif
                                if !fetchedModels.isEmpty {
                                    Menu("选择") {
                                        ForEach(fetchedModels, id: \.self) { id in
                                            Button(id) { service.model = id }
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text("步骤 1/3：主力生成模型")
                        } footer: {
                            Text("推荐配置一个主力生成模型，再选择是否补充轻量生成模型")
                        }
                        Section {
                            Button("下一步") {
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 1 }
                            }
                            .disabled(service.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else if guideStep == 1 {
                        Section {
                            Button("是，只配置一个模型") {
                                guideMode = "one"
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 2 }
                            }
                            Button("否，补充轻量生成模型") {
                                guideMode = "two"
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 2 }
                            }
                        } header: {
                            Text("步骤 2/3：只配置一个模型？")
                        } footer: {
                            Text("配置第二个轻量模型后，自动生成标题和回复推荐将默认使用轻量模型")
                        }
                        Section {
                            Button("上一步") {
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 0 }
                            }
                        }
                    } else if guideMode == "one" {
                        Section {
                            Toggle("开启自动生成标题和回复推荐", isOn: $guideUseMain)
                            Button("保存") {
                                showGuide = false
                                saveGuide(mode: "one", useMain: guideUseMain)
                            }
                            .disabled(saving || app.busy || service.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } header: {
                            Text("步骤 3/3：使用主力模型开启自动生成标题和回复推荐？")
                        } footer: {
                            Text("对话辅助会向模型发送近期对话，可能产生额外用量")
                        }
                        Section {
                            Button("上一步") {
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 1 }
                            }
                        }
                    } else {
                        Section {
                            HStack {
                                TextField("轻量生成模型", text: $guideSecondary)
                                    .autocorrectionDisabled()
                                    #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                    #endif
                                if !fetchedModels.isEmpty {
                                    Menu("选择") {
                                        ForEach(fetchedModels, id: \.self) { id in
                                            Button(id) { guideSecondary = id }
                                        }
                                    }
                                }
                            }
                        } header: {
                            Text("步骤 3/3：轻量生成模型")
                        } footer: {
                            Text("将用轻量模型自动生成标题和回复推荐，可能产生额外用量")
                        }
                        Section {
                            Button("保存") {
                                showGuide = false
                                saveGuide(mode: "two", useMain: true)
                            }
                            .disabled(
                                saving || app.busy ||
                                    service.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                    guideSecondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                            Button("上一步") {
                                withAnimation(.easeInOut(duration: 0.2)) { guideStep = 1 }
                            }
                        }
                    }
                }
                .navigationTitle("模型配置引导")
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showGuide = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "发送测试请求？",
            isPresented: Binding(get: { confirmTestMemory != nil }, set: { if !$0 { confirmTestMemory = nil } }),
            titleVisibility: .visible,
            presenting: confirmTestMemory
        ) { isMemory in
            Button("发送简短测试（可能产生少量费用）") {
                runTest(memory: isMemory)
            }
        } message: { isMemory in
            Text("将向当前填写的\(isMemory ? "记忆整理" : "文字聊天")模型发送一条简短请求并记录本次用量与耗时")
        }
    }

    private func saveGuide(mode: String, useMain: Bool) {
        var next = app.assistSettings
        let useAssist = mode == "two" || useMain
        let assistModel = mode == "two" ? guideSecondary.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        next[.title] = AssistFeatureOption(enabled: useAssist, model: assistModel)
        next[.suggest] = AssistFeatureOption(enabled: useAssist, model: assistModel)
        save(guide: next)
    }

    private func save(guide: AssistSettings? = nil) {
        guard !app.savingModel else { return }
        resetRequest()
        if !providerID.isEmpty && service.providers.first(where: { $0.id == providerID }) != app.service.providers.first(where: { $0.id == providerID }) {
            testStatus = "模型服务已更新，请重新选择后再保存"
            return
        }
        let sampling: [String: Double]
        do { sampling = try ModelService.validatedSampling(samplingDraft) }
        catch { app.failure = error.localizedDescription; return }
        app.savingModel = true
        saving = true
        var updatedService = service
        updatedService.sampling = sampling.isEmpty ? nil : sampling
        updatedService.providers = app.service.providers
        if guide != nil { updatedService.enabled = true }
        let pending = updatedService
        let token = key
        let remove = clear
        let targetID = providerID
        let targetName = providerName
        Task {
            defer { saving = false; app.savingModel = false }
            do {
                app.service = try await Task.detached { try pending.saving(key: token, clear: remove, providerID: targetID, providerName: targetName) }.value
                service = app.service
                providerID = app.service.activeProviderID
                providerName = app.service.providers.first(where: { $0.id == providerID })?.name ?? providerName
                if let guide {
                    app.assistSettings = guide
                    guide.save()
                }
                key = ""
                clear = false
                if app.current != nil { app.command("model.settings", app.service.settings) }
                app.receivedSyncChange(kind: "model")
                app.sync.scheduleMutationSync(kind: "model", app: app)
                dismiss()
            } catch {
                app.failure = error.localizedDescription
                app.recordIssue("model.save", error: error)
            }
        }
    }

    private func selectProvider(_ id: String) {
        do {
            resetRequest()
            let next = try app.service.selectingProvider(id)
            app.service = next
            service = next
            providerID = next.activeProviderID
            providerName = next.providers.first(where: { $0.id == providerID })?.name ?? "当前服务"
            key = ""
            clear = false
            if app.current != nil { app.command("model.settings", next.settings) }
            app.receivedSyncChange(kind: "model")
            app.sync.scheduleMutationSync(immediate: true, kind: "model", app: app)
        } catch {
            app.failure = error.localizedDescription
            app.recordIssue("model.provider.select", error: error)
        }
    }

    private func resetRequest() {
        requestTask?.cancel()
        requestTask = nil
        fetchingModels = false
        testing = false
        fetchedModels = []
        listStatus = ""
        testStatus = ""
    }

    private func fetchModelList() {
        resetRequest()
        fetchingModels = true
        requestTask = Task { [service, providerID, key, clear] in
            defer { if !Task.isCancelled { fetchingModels = false } }
            do {
                let (draft, token) = try service.requestDraft(providerID: providerID, key: key, clear: clear)
                let list = try await draft.listModels(key: token)
                guard !Task.isCancelled else { return }
                fetchedModels = list
                listStatus = list.isEmpty ? "服务返回了空的模型列表" : "已获取 \(list.count) 个模型，可在下方选择"
            } catch {
                guard !Task.isCancelled else { return }
                listStatus = error.localizedDescription
                app.recordIssue("model.list", error: error)
            }
        }
    }

    private func runTest(memory: Bool) {
        testing = true
        testStatus = "正在测试连接…"
        requestTask = Task { [service, providerID, key, clear] in
            defer { if !Task.isCancelled { testing = false } }
            do {
                let (draft, token) = try service.requestDraft(providerID: providerID, key: key, clear: clear)
                let ms = try await draft.test(memory: memory, key: token)
                guard !Task.isCancelled else { return }
                testStatus = "测试成功（\(ms) ms）"
            } catch {
                guard !Task.isCancelled else { return }
                testStatus = "测试失败：\(error.localizedDescription)"
                app.recordIssue("model.test", error: error)
            }
        }
    }
}

struct Profile: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    let edit: Bool
    @State private var values: [String: String] = [:]
    @State private var confirmAdultContent = false
    @State private var docQuery = ""
    @State private var readingDoc: ArchiveDocument?
    @State private var docContent = ""

    private var activePack: ResourcePack? { app.inspectedPack ?? app.current }
    private var activeView: JSON { app.inspectedPack != nil ? app.inspectedView : app.view }

    private func field(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    var body: some View {
        let role = activeView.object("character")
        let docs = activePack?.archiveDocuments() ?? []
        let filteredDocs = docs.filter {
            docQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(docQuery)
                || $0.relative.localizedCaseInsensitiveContains(docQuery)
        }

        Form {
            if edit {
                Section {
                    TextField("称呼", text: field("address"))
                    TextField("相处关系", text: field("relationship"))
                    TextField("口头禅", text: field("catchphrase"))
                    TextField("备注", text: field("notes"), axis: .vertical).lineLimit(2...6)
                } header: {
                    Text("相处设定")
                } footer: {
                    if app.inspectedPack != nil {
                        Text("修改将直接写入该角色的本机存档，不影响当前陪伴中的伙伴")
                    }
                }
                if let pack = activePack {
                    RealitySettings(role: pack.identity).id(pack.identity)
                    let available = activeView.flag("hasAdultContent") || activeView.flag("adultMode")
                    Section {
                        Toggle("成人内容", isOn: Binding(
                            get: { activeView.flag("adultMode") },
                            set: { enabled in
                                if enabled { confirmAdultContent = true }
                                else { setAdultContent(false, for: pack) }
                            }
                        ))
                        .disabled(!available)
                        .alert("开启成人内容？", isPresented: $confirmAdultContent) {
                            Button("取消", role: .cancel) {}
                            Button("我已满 18 岁，开启") { setAdultContent(true, for: pack) }
                        } message: {
                            Text("开启后，衣柜和对话可使用「\(pack.name)」的成人搭配。使用在线模型时，可选搭配名称会发送给模型服务")
                        }
                    } header: {
                        Text("素材显示")
                    } footer: {
                        if available {
                            Text("仅对本机的「\(pack.name)」生效")
                        } else {
                            Text("此选项适用于包含成人素材的角色包")
                        }
                    }
                }
            } else {
                Section(activeView.string("name").isEmpty ? (activePack?.name ?? "角色档案") : activeView.string("name")) {
                    let summary = role.object("identity").string("summary")
                    if !summary.isEmpty {
                        Text(summary).textSelection(.enabled)
                    }
                    LabeledContent("版本", value: role.string("version"))
                    LabeledContent("角色标识", value: role.string("id"))
                    if let pack = app.inspectedPack, pack.id != app.current?.id {
                        Button("启动此角色陪伴", systemImage: "heart.fill") {
                            app.start(pack)
                        }
                    }
                    links([.preferences, .relations])
                }

                if !docs.isEmpty {
                    Section("随包资料（\(docs.count)）") {
                        if docs.count > 4 {
                            TextField("搜索文档名或路径", text: $docQuery)
                        }
                        if filteredDocs.isEmpty {
                            Text("没有匹配的随包资料")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(filteredDocs) { doc in
                            Button {
                                openDocument(doc)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.title).font(.subheadline.weight(.medium))
                                    Text(doc.relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                let facts = role.rows("facts")
                ForEach(facts.indices, id: \.self) { index in
                    Section(facts[index].string("topic")) {
                        Text(facts[index].string("text")).textSelection(.enabled)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .task(id: activePack?.id) {
            confirmAdultContent = false
            values = role["preferences"] as? [String: String] ?? [:]
        }
        .disabled(app.busy)
        .toolbar {
            if edit {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if app.updateCharacterSettings("character.preferences", values) { dismiss() }
                    }
                    .disabled(app.busy)
                }
            }
        }
        .sheet(item: $readingDoc) { doc in
            NavigationStack {
                ScrollView {
                    Text(docContent)
                        .font(.system(.callout, design: doc.file.hasSuffix(".json") ? .monospaced : .default))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(doc.title)
                .compactTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { readingDoc = nil } }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: docContent) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func setAdultContent(_ enabled: Bool, for pack: ResourcePack) {
        guard pack.id == activePack?.id else { return }
        app.updateCharacterSettings("character.privacy", ["characterId": pack.identity, "enabled": enabled])
    }

    private func openDocument(_ doc: ArchiveDocument) {
        guard let pack = activePack else { return }
        do {
            docContent = try pack.readArchiveDocument(doc)
            readingDoc = doc
        } catch {
            app.failure = error.localizedDescription
        }
    }
}

struct Records: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    let page: Page
    var onSelect: (() -> Void)? = nil
    @State private var editor: RecordDraft?
    @State private var deleting: String?
    @State private var query = ""
    @State private var bookBudget: Double = 2400

    private var entries: [JSON] {
        switch page {
        case .sessions: app.view.rows("sessions")
        case .events: app.view.rows("events")
        case .memory: app.view.rows("memories")
        default: app.view.object("book").rows("entries")
        }
    }

    var body: some View {
        if page == .sessions {
            SessionsView(onSelect: onSelect)
        } else {
            recordsBody
        }
    }

    private var recordsBody: some View {
        let items = entries
        return List {
            if page == .book {
                Section("触发设置") {
                    HStack {
                        Toggle(
                            "启用背景资料",
                            isOn: Binding(
                                get: { app.view.object("book").flag("enabled") },
                                set: { app.command("book.settings", ["enabled": $0]) }))
                        InfoTip(
                            title: "背景资料",
                            detail: "俗称「世界书」：勾选「始终生效」的条目每轮对话都会带入，其余条目在聊到关键词时按优先级触发"
                        )
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("单次带入字数上限")
                            InfoTip(
                                title: "单次带入字数上限",
                                detail: "字数上限越高，角色一次能参考的设定越多，但也会增加模型单次输入用量"
                            )
                            Spacer()
                            Text("\(Int(bookBudget)) 字")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $bookBudget, in: 400...8000, step: 200) { editing in
                            if !editing {
                                app.command("book.settings", ["budget": Int(bookBudget)])
                            }
                        }
                    }
                }
            }

            if page == .memory {
                let memSettings = app.view.object("memorySettings")
                let pending = Int(memSettings.number("pending"))
                Section("记忆整理") {
                    TextField("搜索记忆关键词", text: $query)
                        .onSubmit { app.command("memory.list", ["query": query]) }
                    Toggle(
                        "自动记录长期记忆",
                        isOn: Binding(
                            get: { memSettings.flag("automatic") },
                            set: { app.command("memory.settings", ["enabled": $0]) }))
                    if !app.service.memory.isEmpty {
                        Button {
                            app.command("memory.extract")
                        } label: {
                            HStack {
                                Label(
                                    pending > 0 ? "立即整理 \(pending) 条待处理记忆" : "用模型整理记忆",
                                    systemImage: "sparkles")
                                Spacer()
                                if pending > 0 {
                                    Text("\(pending)")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(.tint.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }

            if items.isEmpty {
                let emptyCopy: (title: String, detail: String) = {
                    switch page {
                    case .memory: return ("暂无长期记忆", "记录重要偏好或事实，聊天时伙伴会自动召回")
                    case .events: return ("暂无重要日程", "记录生日、纪念日或约定时间，伙伴会按北京时间提醒你")
                    case .book: return ("暂无背景资料", "添加背景设定、人物约定或关键词触发的设定，丰富对话上下文")
                    default: return ("暂无" + page.rawValue, "轻点右上角加号新建")
                    }
                }()
                ContentUnavailableView(emptyCopy.title, systemImage: page.symbol, description: Text(emptyCopy.detail))
                    .listRowBackground(Color.clear)
            }

            ForEach(items.indices, id: \.self) { i in
                let row = items[i]
                let id = row.string("id")
                HStack {
                    Button {
                        edit(row)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.string(page == .memory ? "text" : "title")).lineLimit(4)
                            if page == .memory, !row.string("category").isEmpty {
                                Text(row.string("category"))
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.tint.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.tint)
                            }
                            if page == .events {
                                Text(row.string("when").replacingOccurrences(of: "T", with: " ") + " 北京时间")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)

                    if row.flag("pinned") { Image(systemName: "pin.fill").foregroundStyle(.tint) }
                    Menu {
                        Button("编辑", systemImage: "pencil") { edit(row) }
                        Button("删除", systemImage: "trash", role: .destructive) { deleting = id }
                    } label: {
                        Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .tooltipIcon("更多操作", systemImage: "ellipsis.circle")
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button("删除", systemImage: "trash", role: .destructive) { deleting = id }
                    Button("编辑", systemImage: "pencil") { edit(row) }.tint(themeAccent)
                }
            }
        }
        .grouped()
        .scrollContentBackground(.hidden)
        .disabled(app.busy)
        .onAppear {
            if page == .book {
                bookBudget = max(400, min(8000, app.view.object("book").number("budget", 2400)))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("新建", systemImage: "plus") { editor = RecordDraft([:]) }
                    .disabled(app.busy)
                    .help("新建")
                    .accessibilityLabel("新建")
            }
        }
        .sheet(item: $editor) { draft in
            RecordEditor(page: page, draft: draft, onCreateSession: {}).environment(app)
        }
        .confirmationDialog(
            "删除后无法恢复", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { id in
            Button("确认删除", role: .destructive) {
                let method = [Page.events: "event", .memory: "memory", .book: "book"][page]!
                app.command(method + ".delete", ["id": id])
            }
        }
    }

    private func edit(_ row: JSON) {
        if page == .events && EventTime.read(row.string("when")) == nil {
            app.failure = "事件日期无效，请核对原始记录"
            return
        }
        if page == .book {
            if app.command("book.entry", ["id": row.string("id")]) {
                editor = RecordDraft(app.view.object("selectedEntry"))
            }
        } else {
            editor = RecordDraft(row)
        }
    }
}

private struct SessionShareItem: Identifiable {
    let id: String
    let title: String
}

private struct SessionRenameDraft: Identifiable {
    let id: String
    var title: String
    var summary: String
    var archived: Bool
    var policy: String
    let messageCount: Int
}

private struct SessionsView: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    var onSelect: (() -> Void)? = nil

    @State private var creating = false
    @State private var newTitle = ""
    @State private var newTemporary = false
    @State private var renaming: SessionRenameDraft?
    @State private var sharing: SessionShareItem?
    @State private var deletingID: String?
    @State private var deleteForget = false

    private var activeID: String { app.view.object("session").string("id") }

    private var sortedSessions: [JSON] {
        app.view.rows("sessions").sorted { lhs, rhs in
            let la = lhs.flag("archived"), ra = rhs.flag("archived")
            if la != ra { return !la }
            let lp = lhs.flag("pinned"), rp = rhs.flag("pinned")
            if lp != rp { return lp }
            let lt = lhs.number("updatedAt", lhs.number("createdAt"))
            let rt = rhs.number("updatedAt", rhs.number("createdAt"))
            return lt > rt
        }
    }

    private var groupedSessions: [(group: String, items: [JSON])] {
        let cal = Calendar.current
        let order = ["置顶", "今天", "昨天", "更早", "已归档"]
        var buckets: [String: [JSON]] = [:]
        for row in sortedSessions {
            let group: String
            if row.flag("archived") {
                group = "已归档"
            } else if row.flag("pinned") {
                group = "置顶"
            } else {
                let ms = row.number("updatedAt", row.number("createdAt"))
                let date = Date(timeIntervalSince1970: ms / 1000.0)
                if cal.isDateInToday(date) {
                    group = "今天"
                } else if cal.isDateInYesterday(date) {
                    group = "昨天"
                } else {
                    group = "更早"
                }
            }
            buckets[group, default: []].append(row)
        }
        return order.compactMap { key in
            guard let items = buckets[key], !items.isEmpty else { return nil }
            return (key, items)
        }
    }

    private func formatSessionTime(_ row: JSON) -> String {
        let ms = row.number("updatedAt", row.number("createdAt"))
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000.0)
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd"
        return f.string(from: date)
    }

    var body: some View {
        let allSessions = sortedSessions
        let groups = groupedSessions
        List {
            Section {
                Button {
                    newTitle = ""
                    newTemporary = false
                    creating = true
                } label: {
                    Label("新建会话", systemImage: "plus.bubble")
                }

                HStack {
                    Button {
                        if app.command("session.create", ["title": "", "memoryPolicy": "isolated"]) {
                            selectedSession()
                        }
                    } label: {
                        Label("临时对话", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    }
                    Spacer()
                    InfoTip(
                        title: "临时对话",
                        detail: "仅参考本次对话内容，不读取也不写入长期记忆，聊天记录仍保留在列表中"
                    )
                }

                if let pack = app.current {
                    ChatFileSection(
                        source: ChatFiles(
                            file: app.profile(pack),
                            owner: pack.identity,
                            session: activeID,
                            name: pack.name,
                            user: String(localized: "我"),
                            avatar: pack.avatar
                        )
                    )
                    .id(pack.id + "/" + activeID)
                }
            }

            if allSessions.isEmpty {
                ContentUnavailableView(
                    "暂无会话",
                    systemImage: Page.sessions.symbol,
                    description: Text("新建会话后，可按话题分开聊天与管理记忆范围")
                )
                .listRowBackground(Color.clear)
            }

            ForEach(groups, id: \.group) { section in
                Section(section.group) {
                    ForEach(section.items.indices, id: \.self) { index in
                        let row = section.items[index]
                        let id = row.string("id")
                        let title = row.string("title")
                        let isCurrent = id == activeID
                        let isPinned = row.flag("pinned")
                        let isArchived = row.flag("archived")
                        let isIsolated = row.string("memoryPolicy") == "isolated"
                        let count = Int(row.number("messageCount"))
                        let timeText = formatSessionTime(row)

                        Button {
                            if app.command("session.select", ["id": id]) {
                                selectedSession()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(title)
                                            .font(.body.weight(isCurrent ? .semibold : .regular))
                                            .lineLimit(1)
                                        if isCurrent {
                                            Text("当前")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(themeAccent.opacity(0.14), in: Capsule())
                                                .foregroundStyle(themeAccent)
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text(timeText.isEmpty ? "\(count) 条消息" : "\(count) 条消息 / \(timeText)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        let storyKey = row.string("storyKey")
                                        if !storyKey.isEmpty {
                                            let nodeName = app.storyChoices.first { $0.key == storyKey }?.name ?? "故事进度"
                                            Text(nodeName)
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(.tint.opacity(0.12), in: Capsule())
                                                .foregroundStyle(.tint)
                                        }
                                        if isIsolated {
                                            Text("独立记忆")
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(.secondary.opacity(0.14), in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                        if isArchived {
                                            Text("已归档")
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(.orange.opacity(0.14), in: Capsule())
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(themeAccent)
                                }
                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(themeAccent)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if allSessions.count > 1 {
                                Button("删除", systemImage: "trash", role: .destructive) {
                                    deleteForget = false
                                    deletingID = id
                                }
                            }
                            Button("分享", systemImage: "square.and.arrow.up") {
                                sharing = SessionShareItem(id: id, title: title)
                            }
                            .tint(.teal)
                            Button("重命名", systemImage: "pencil") {
                                openRename(row)
                            }
                            .tint(.indigo)
                            Button(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin") {
                                app.command("session.update", ["id": id, "patch": ["pinned": !isPinned]])
                            }
                            .tint(themeAccent)
                        }
                        .contextMenu {
                            Button(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin") {
                                app.command("session.update", ["id": id, "patch": ["pinned": !isPinned]])
                            }
                            Button("重命名", systemImage: "pencil") {
                                openRename(row)
                            }
                            Button("分享", systemImage: "square.and.arrow.up") {
                                sharing = SessionShareItem(id: id, title: title)
                            }
                            if allSessions.count > 1 {
                                Divider()
                                Button("删除", systemImage: "trash", role: .destructive) {
                                    deleteForget = false
                                    deletingID = id
                                }
                            }
                        }
                    }
                }
            }

            if !allSessions.isEmpty {
                Section {} footer: {
                    Text("左滑或长按会话可置顶、重命名、分享或删除")
                }
            }
        }
        .grouped()
        .scrollContentBackground(.hidden)
        .disabled(app.busy)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("新建会话", systemImage: "plus") {
                    newTitle = ""
                    newTemporary = false
                    creating = true
                }
                .disabled(app.busy)
                .help("新建会话")
                .accessibilityLabel("新建会话")
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack {
                Form {
                    Section {
                        TextField("会话名称（可留空，对话后可自动生成）", text: $newTitle)
                        HStack {
                            Toggle("设为临时对话", isOn: $newTemporary)
                            InfoTip(
                                title: "临时对话",
                                detail: "仅参考本次对话内容，不读取也不写入长期记忆，聊天记录仍保留在列表中"
                            )
                        }
                    }
                }
                .navigationTitle("新建会话")
                .compactTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { creating = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("创建") {
                            var params: JSON = ["title": newTitle]
                            if newTemporary { params["memoryPolicy"] = "isolated" }
                            if app.command("session.create", params) {
                                creating = false
                                selectedSession()
                            }
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .sheet(item: $renaming) { draft in
            SessionRenameSheet(draft: draft).environment(app)
        }
        .sheet(item: $sharing) { item in
            if let pack = app.current {
                ChatShareSheet(
                    source: ChatFiles(
                        file: app.profile(pack),
                        owner: pack.identity,
                        session: item.id,
                        name: pack.name,
                        user: String(localized: "我"),
                        avatar: pack.avatar
                    ),
                    sessionTitle: item.title
                )
                .environment(app)
            }
        }
        .sheet(
            isPresented: Binding(get: { deletingID != nil }, set: { if !$0 { deletingID = nil } })
        ) {
            if let id = deletingID {
                NavigationStack {
                    Form {
                        Section {
                            Text("删除后无法恢复，未整理的记忆草稿也会一并清理")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Toggle("同时忘记由此会话产生的长期记忆", isOn: $deleteForget)
                        }
                        Section {
                            Button("确认删除", role: .destructive) {
                                if app.command("session.delete", ["id": id, "forget": deleteForget]) {
                                    deletingID = nil
                                }
                            }
                        }
                    }
                    .navigationTitle("删除会话")
                    .compactTitle()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { deletingID = nil }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
        }
    }

    private func openRename(_ row: JSON) {
        renaming = SessionRenameDraft(
            id: row.string("id"),
            title: row.string("title"),
            summary: row.string("summary"),
            archived: row.flag("archived"),
            policy: row.string("memoryPolicy").isEmpty ? "timeline" : row.string("memoryPolicy"),
            messageCount: Int(row.number("messageCount"))
        )
    }

    private func selectedSession() {
        if let onSelect {
            onSelect()
            return
        }
        if !app.path.isEmpty { app.path.removeLast() }
        if app.page == .stage { app.showingConversation = true }
    }
}

private struct SessionRenameSheet: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var draft: SessionRenameDraft
    @State private var generating = false
    @State private var showMore = false

    private var canGenerate: Bool {
        app.service.enabled && !generating && !app.busy && draft.messageCount >= 2
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("输入会话名称", text: $draft.title)
                        .disabled(generating)

                    Button {
                        generateTitle()
                    } label: {
                        HStack {
                            if generating {
                                ProgressView()
                                Text("正在生成…")
                            } else {
                                Label("生成标题", systemImage: "sparkles")
                            }
                        }
                    }
                    .disabled(!canGenerate)
                } header: {
                    Text("会话名称")
                } footer: {
                    if !canGenerate && !generating {
                        Text(!app.service.enabled ? "开启在线聊天后可根据对话自动生成标题" : "完成一轮对话后可根据内容自动生成标题")
                    }
                }

                Section {
                    DisclosureGroup("更多会话设置", isExpanded: $showMore) {
                        TextField("会话摘要", text: $draft.summary, axis: .vertical)
                            .lineLimit(2...6)
                        Toggle("归档会话", isOn: $draft.archived)
                        HStack {
                            Picker("记忆范围", selection: $draft.policy) {
                                Text("顺延").tag("timeline")
                                Text("独立").tag("isolated")
                                Text("互通").tag("global")
                            }
                            InfoTip(
                                title: "记忆范围",
                                detail: "顺延（时间线）：仅参考此会话时间点之前的记忆；独立（隔离）：不读取其他会话的记忆，也不对外共享；互通（全局）：共享该角色的全部长期记忆"
                            )
                        }
                    }
                }
            }
            .navigationTitle("重命名会话")
            .compactTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(generating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        if app.command(
                            "session.update",
                            [
                                "id": draft.id,
                                "patch": [
                                    "title": trimmed,
                                    "summary": draft.summary,
                                    "archived": draft.archived,
                                    "memoryPolicy": draft.policy,
                                ] as JSON,
                            ]
                        ) {
                            dismiss()
                        }
                    }
                    .disabled(generating || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func generateTitle() {
        guard canGenerate else { return }
        generating = true
        Task {
            defer { generating = false }
            do {
                _ = try await app.assist(.title, sessionID: draft.id, forceEnable: true)
                if let updated = app.view.rows("sessions").first(where: { $0.string("id") == draft.id })?.string("title"),
                   !updated.isEmpty {
                    draft.title = updated
                }
            } catch {
                app.failure = error.localizedDescription
            }
        }
    }
}

private struct RecordDraft: Identifiable {
    var id: String
    var title, content, keywords, lead: String
    var date: Date
    var pinned, enabled, annual, always, archived, isolated: Bool
    init(_ row: JSON) {
        id = row.string("id")
        title = row.string("title")
        content = ["content", "text", "summary"].map(row.string).first { !$0.isEmpty } ?? ""
        keywords = (row["keywords"] as? [String] ?? []).joined(separator: "，")
        date = EventTime.read(row.string("when")) ?? Date().addingTimeInterval(3600)
        lead = String(Int(row.number("remindMinutes")))
        pinned = row.flag("pinned")
        enabled = row["enabled"] as? Bool ?? true
        annual = row.flag("annual")
        always = row.flag("always")
        archived = row.flag("archived")
        isolated = row.string("memoryPolicy") == "isolated"
    }
}

private struct RecordEditor: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    let page: Page
    @State var draft: RecordDraft
    let onCreateSession: () -> Void
    var body: some View {
        NavigationStack {
            Form {
                if page != .memory { TextField("标题", text: $draft.title) }
                if page == .sessions && !draft.id.isEmpty {
                    TextField("会话摘要", text: $draft.content, axis: .vertical)
                    Toggle("置顶", isOn: $draft.pinned)
                    Toggle("归档", isOn: $draft.archived)
                    HStack {
                        Toggle("独立记忆（隔离）", isOn: $draft.isolated)
                        InfoTip(
                            title: "记忆范围",
                            detail: "关闭时为顺延（时间线）：仅参考此会话时间点之前的记忆。开启后为独立（隔离）：不读取其他会话的记忆，也不对外共享"
                        )
                    }
                }
                if page == .events {
                    DatePicker("北京时间", selection: $draft.date)
                        .environment(\.timeZone, EventTime.zone)
                        .environment(\.calendar, Calendar(identifier: .gregorian))
                    LabeledContent("提前提醒（分钟）") {
                        TextField("0", text: $draft.lead).multilineTextAlignment(.trailing)
                            #if os(iOS)
                                .keyboardType(.numberPad)
                            #endif
                    }
                    if !validLead { Text("请输入 0 到 43,200 之间的整数").foregroundStyle(.red) }
                    Toggle("每年重复", isOn: $draft.annual)
                    Toggle("启用", isOn: $draft.enabled)
                }
                if page == .book || page == .memory {
                    TextField("正文", text: $draft.content, axis: .vertical).lineLimit(3...12)
                }
                if page == .book {
                    TextField("关键词，用逗号分隔", text: $draft.keywords)
                    Toggle("始终生效", isOn: $draft.always)
                    Toggle("启用", isOn: $draft.enabled)
                }
                if page == .memory { Toggle("置顶", isOn: $draft.pinned) }
                if let failure = app.failure { Text(failure).foregroundStyle(.red) }
            }.navigationTitle(page.rawValue).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(page == .events && !validLead)
                }
            }
        }
    }
    private var validLead: Bool { (0...43200).contains(Int(draft.lead) ?? -1) }
    private func save() {
        let d = draft
        var params: JSON = [:]
        if !d.id.isEmpty { params["id"] = d.id }
        let method: String
        switch page {
        case .sessions:
            if d.id.isEmpty {
                method = "session.create"
                params["title"] = d.title
            } else {
                method = "session.update"
                params["patch"] =
                    [
                        "title": d.title, "summary": d.content, "archived": d.archived, "pinned": d.pinned,
                        "memoryPolicy": d.isolated ? "isolated" : "timeline",
                    ] as JSON
            }
        case .events:
            method = "event.save"
            params["title"] = d.title
            params["when"] = EventTime.write(d.date)
            params["annual"] = d.annual
            params["remindMinutes"] = Int(d.lead) ?? 0
            params["enabled"] = d.enabled
            params["generate"] = false
        case .memory:
            method = d.id.isEmpty ? "memory.add" : "memory.update"
            params["text"] = d.content
            params["pinned"] = d.pinned
        default:
            method = "book.save"
            params["title"] = d.title
            params["content"] = d.content
            params["always"] = d.always
            params["enabled"] = d.enabled
            params["keywords"] = d.keywords.split { $0 == "," || $0 == "，" }.map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
        if app.command(method, params) {
            dismiss()
            if method == "session.create" { onCreateSession() }
        }
    }
}
