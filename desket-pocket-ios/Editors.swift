import SwiftUI
import UserNotifications

#if os(iOS)
    import UIKit
#endif

struct SettingsPage: View {
    @Environment(Pocket.self) private var app
    @AppStorage("muteVoice") private var mute = false
    @AppStorage("voiceVolume") private var volume = 0.45
    @AppStorage("eventReminders") private var reminders = false
    @AppStorage("meters") private var meters = false
    @AppStorage("miniEnabled") private var mini = false
    @AppStorage("miniHidden") private var hidden = false
    @AppStorage("floatingMini") private var floating = false
    @AppStorage("miniLocked") private var locked = false
    @AppStorage("opacity") private var opacity = 0.72
    @AppStorage("limitScale") private var limit = false
    @AppStorage("motionFPS") private var fps = 24

    var body: some View {
        Form {
            ThemeAccentSettingsSection()
            BackdropSettingsSection()

            Section("陪伴画布") {
                Toggle("显示状态条", isOn: $meters)
                Toggle("限制立绘放大", isOn: $limit)
                LabeledContent("对话背景不透明度", value: opacity.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $opacity, in: 0...1, step: 0.01).accessibilityLabel("对话背景不透明度")
                Picker("动画帧率", selection: $fps) {
                    Text("30 帧（流畅）").tag(30)
                    Text("24 帧（均衡）").tag(24)
                    Text("15 帧（省电）").tag(15)
                }
            }

            Section {
                Toggle("应用内迷你陪伴", isOn: $mini).onChange(of: mini) { if mini { hidden = false } }
                if mini {
                    Picker("显示方式", selection: $floating) {
                        Text("底部陪伴栏").tag(false)
                        Text("悬浮角色").tag(true)
                    }
                    if floating { Toggle("锁定位置和大小", isOn: $locked) }
                    Button(hidden ? "恢复显示" : "暂时隐藏") { hidden.toggle() }
                }
            } header: {
                Text("迷你陪伴")
            } footer: {
                Text(
                    floating
                        ? "拖向左右边缘可贴边探头，推至底边可坐下；长按打开快捷菜单，双击隐藏，解锁后可双指缩放。"
                        : "在其他页面轻点陪伴栏返回角色，用对话按钮继续聊天。切到其他应用时暂停。"
                )
            }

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
                    LabeledContent("音量", value: volume.formatted(.percent.precision(.fractionLength(0))))
                    Slider(value: $volume, in: 0...1, step: 0.01).accessibilityLabel("音量")
                }
                Toggle("重要事件提醒", isOn: $reminders).onChange(of: reminders) {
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
            } header: {
                Text("声音与通知")
            } footer: {
                Text("为当前陪伴角色安排最近 60 个提醒，支持在通知中直接回复伙伴。切换或停止陪伴时会撤销之前的提醒。")
            }

            #if os(iOS)
                ExternalSettings()
            #endif

            Section("服务、同步与诊断") {
                links([.sync, .model, .assist, .care, .resources, .usage, .feedback])
            }

            Section("关于") {
                NavigationLink(value: Page.about) {
                    HStack {
                        Label(Page.about.rawValue, systemImage: Page.about.symbol)
                        Spacer()
                        Text("\(AppVersionInfo.shortVersion) · 构建号 \(AppVersionInfo.buildNumber)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct ModelPage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var service = ModelService.load()
    @State private var key = ""
    @State private var clear = false
    @State private var saving = false
    @State private var fetchedModels: [String] = []
    @State private var fetchingModels = false
    @State private var testing = false
    @State private var testStatus = ""
    @State private var confirmTestMemory: Bool?

    var body: some View {
        Form {
            Section("HTTPS 服务") {
                TextField("HTTPS 接口地址（含 /v1 等路径）", text: $service.base).autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                SecureField(service.hasKey ? "已保存密钥，留空保持不变" : "API Key", text: $key).disabled(clear)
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
                .disabled(fetchingModels || app.service.base.isEmpty || saving)
            }

            Section {
                Toggle("在线文字聊天", isOn: $service.enabled)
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
                Toggle("流式回复", isOn: $service.streaming)
                HStack {
                    TextField("记忆总结模型（可选）", text: $service.memory)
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
                Text("用途与模型配置")
            } footer: {
                Text("在线对话会将消息、角色资料、可用搭配和相关记忆发送给所选服务。请先保存地址后再检索模型列表或测试接口。")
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
                .disabled(testing || app.service.model.isEmpty || app.service.base.isEmpty)

                if !app.service.memory.isEmpty {
                    Button("测试记忆总结模型", systemImage: "brain.head.profile") {
                        confirmTestMemory = true
                    }
                    .disabled(testing || app.service.base.isEmpty)
                }

                if !testStatus.isEmpty {
                    Text(testStatus)
                        .font(.footnote)
                        .foregroundStyle(testStatus.hasPrefix("测试成功") ? .green : .red)
                }
            }

            Section("高级智能功能") {
                links([.assist, .care, .usage])
            }
        }
        .scrollContentBackground(.hidden)
        .disabled(saving || app.busy)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }.disabled(saving || app.busy)
            }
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
            Text("将向已保存的\(isMemory ? "记忆总结" : "文字聊天")模型发送一条简短请求并记录本次用量与耗时。")
        }
    }

    private func save() {
        saving = true
        let pending = service
        let token = key
        let remove = clear
        Task {
            defer { saving = false }
            do {
                app.service = try await Task.detached { try pending.saving(key: token, clear: remove) }.value
                service = app.service
                key = ""
                clear = false
                if app.current != nil { app.command("model.settings", app.service.settings) }
                app.sync.scheduleMutationSync(app: app)
                dismiss()
            } catch {
                app.failure = error.localizedDescription
                app.recordIssue("model.save", error: error)
            }
        }
    }

    private func fetchModelList() {
        fetchingModels = true
        let svc = app.service
        Task {
            defer { fetchingModels = false }
            do {
                let list = try await svc.listModels()
                fetchedModels = list
                if list.isEmpty {
                    testStatus = "服务返回了空的模型列表。"
                } else {
                    testStatus = "已获取 \(list.count) 个可用模型，可在上方选择。"
                }
            } catch {
                testStatus = error.localizedDescription
                app.recordIssue("model.list", error: error)
            }
        }
    }

    private func runTest(memory: Bool) {
        testing = true
        testStatus = "正在测试连接…"
        let svc = app.service
        Task {
            defer { testing = false }
            do {
                let ms = try await svc.test(memory: memory)
                testStatus = "测试成功 · \(ms) ms"
            } catch {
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
                    Text("相处方式与设定")
                } footer: {
                    if app.inspectedPack != nil {
                        Text("修改将直接写入该角色的本机存档，不影响当前陪伴中的伙伴。")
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
                    Section("随包文档（\(docs.count)）") {
                        if docs.count > 4 {
                            TextField("搜索文档名或路径", text: $docQuery)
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
            values = role["preferences"] as? [String: String] ?? [:]
        }
        .disabled(app.busy)
        .toolbar {
            if edit {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let ok = app.inspectedPack != nil
                            ? app.saveInspectedPreferences(values)
                            : app.command("character.preferences", values)
                        if ok { dismiss() }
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
        let items = entries
        List {
            if page == .book {
                Section("检索设置") {
                    Toggle(
                        "启用个人世界书",
                        isOn: Binding(
                            get: { app.view.object("book").flag("enabled") },
                            set: { app.command("book.settings", ["enabled": $0]) }))
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("检索预算", value: "\(Int(bookBudget)) 字")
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
                        "自动整理对话记忆",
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
                ContentUnavailableView("暂无" + page.rawValue, systemImage: page.symbol, description: Text("轻点右上角加号新建。"))
                    .listRowBackground(Color.clear)
            }

            ForEach(items.indices, id: \.self) { i in
                let row = items[i]
                let id = row.string("id")
                HStack {
                    Button {
                        if page == .sessions {
                            if app.command("session.select", ["id": id]) {
                                selectedSession()
                            }
                        } else {
                            edit(row)
                        }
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
                                Text(row.string("when").replacingOccurrences(of: "T", with: " ") + " · 北京时间")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if page == .sessions {
                                Text(
                                    (row.flag("archived") ? "已归档 · " : "") + String(Int(row.number("messageCount")))
                                        + " 条消息"
                                ).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)

                    if row.flag("pinned") { Image(systemName: "pin.fill").foregroundStyle(.tint) }
                    if page == .sessions && app.view.object("session").string("id") == id {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    }
                    Menu {
                        if page == .sessions && app.service.enabled && Int(row.number("messageCount")) >= 2 {
                            Button("用模型刷新标题", systemImage: "textformat") {
                                Task {
                                    do { _ = try await app.assist(.title, sessionID: id, forceEnable: true) } catch {
                                        app.failure = error.localizedDescription
                                    }
                                }
                            }
                        }
                        Button("编辑", systemImage: "pencil") { edit(row) }
                        Button("删除", systemImage: "trash", role: .destructive) { deleting = id }
                    } label: {
                        Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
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
                Button("新建", systemImage: "plus") { editor = RecordDraft([:]) }.disabled(app.busy)
            }
        }
        .sheet(item: $editor) { draft in
            RecordEditor(page: page, draft: draft, onCreateSession: selectedSession).environment(app)
        }
        .confirmationDialog(
            "删除后无法恢复", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { id in
            Button("确认删除", role: .destructive) {
                let method = [Page.sessions: "session", .events: "event", .memory: "memory", .book: "book"][page]!
                app.command(method + ".delete", ["id": id])
            }
        }
    }

    private func selectedSession() {
        if let onSelect {
            onSelect()
            return
        }
        if !app.path.isEmpty { app.path.removeLast() }
        if app.page == .stage { app.showingConversation = true }
    }

    private func edit(_ row: JSON) {
        if page == .events && EventTime.read(row.string("when")) == nil {
            app.failure = "事件日期无效，请核对原始记录。"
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
                    Toggle("隔离记忆", isOn: $draft.isolated)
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
                    if !validLead { Text("请输入 0 到 43,200 之间的整数。").foregroundStyle(.red) }
                    Toggle("每年重复", isOn: $draft.annual)
                    Toggle("启用", isOn: $draft.enabled)
                }
                if page == .book || page == .memory {
                    TextField("正文", text: $draft.content, axis: .vertical).lineLimit(3...12)
                }
                if page == .book {
                    TextField("关键词，用逗号分隔", text: $draft.keywords)
                    Toggle("常驻", isOn: $draft.always)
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
