import SwiftUI

enum Assistance: String, CaseIterable, Identifiable {
    case title, suggest, complete
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: "生成会话标题"
        case .suggest: "推荐回复"
        case .complete: "补全草稿"
        }
    }
    var shortLabel: String {
        switch self {
        case .title: "自动标题"
        case .suggest: "回复推荐"
        case .complete: "输入补全"
        }
    }
    var detail: String {
        switch self {
        case .title: "首轮对话后自动起名，也可手动刷新"
        case .suggest: "角色回复后提供最多 3 条推荐回复"
        case .complete: "停顿后预测续写，点击即可填入编辑"
        }
    }
    var icon: String {
        switch self {
        case .title: "textformat"
        case .suggest: "text.bubble"
        case .complete: "pencil.line"
        }
    }
    var notice: String {
        switch self {
        case .title: "将向所选模型发送角色资料、摘要和近期对话，并替换当前会话标题。可能产生费用"
        case .suggest: "将向所选模型发送角色资料、摘要和近期对话。选择的回复会放入草稿。可能产生费用"
        case .complete: "将向所选模型发送这段未发送的草稿、角色资料、摘要和近期对话。确认后才会添加补全文字。可能产生费用"
        }
    }
}

nonisolated struct AssistFeatureOption: Codable, Equatable, Sendable {
    var enabled = false
    var model = ""
}

nonisolated struct AssistPromptSet: Codable, Equatable, Sendable {
    var title = ""
    var suggest = ""
    var complete = ""

    subscript(_ kind: Assistance) -> String {
        get {
            switch kind {
            case .title: title
            case .suggest: suggest
            case .complete: complete
            }
        }
        set {
            let cleaned = String(newValue.replacingOccurrences(of: "\0", with: "").prefix(2000))
            switch kind {
            case .title: title = cleaned
            case .suggest: suggest = cleaned
            case .complete: complete = cleaned
            }
        }
    }
}

nonisolated struct AssistSettings: Codable, Equatable, Sendable {
    var title = AssistFeatureOption()
    var suggest = AssistFeatureOption()
    var complete = AssistFeatureOption()

    subscript(_ kind: Assistance) -> AssistFeatureOption {
        get {
            switch kind {
            case .title: title
            case .suggest: suggest
            case .complete: complete
            }
        }
        set {
            var opt = newValue
            opt.model = String(
                opt.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\0", with: "")
                    .filter { !$0.isNewline }
                    .prefix(500))
            switch kind {
            case .title: title = opt
            case .suggest: suggest = opt
            case .complete: complete = opt
            }
        }
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "pocket.assist.options"),
            let decoded = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "pocket.assist.options")
        }
    }

    static func loadGlobalPrompts() -> AssistPromptSet {
        guard let data = UserDefaults.standard.data(forKey: "pocket.assist.global"),
            let decoded = try? JSONDecoder().decode(AssistPromptSet.self, from: data)
        else { return AssistPromptSet() }
        return decoded
    }

    static func saveGlobalPrompts(_ prompts: AssistPromptSet) {
        if let data = try? JSONEncoder().encode(prompts) {
            UserDefaults.standard.set(data, forKey: "pocket.assist.global")
        }
    }

    static func loadCharacterPrompts(_ characterID: String) -> AssistPromptSet {
        guard !characterID.isEmpty,
            let data = UserDefaults.standard.data(forKey: "pocket.assist.role." + characterID),
            let decoded = try? JSONDecoder().decode(AssistPromptSet.self, from: data)
        else { return AssistPromptSet() }
        return decoded
    }

    static func saveCharacterPrompts(_ prompts: AssistPromptSet, for characterID: String) {
        guard !characterID.isEmpty else { return }
        if let data = try? JSONEncoder().encode(prompts) {
            UserDefaults.standard.set(data, forKey: "pocket.assist.role." + characterID)
        }
    }

    func hostPayload(for kind: Assistance, forceEnable: Bool = false) -> JSON {
        let opt = self[kind]
        return [
            kind.rawValue: [
                "enabled": forceEnable ? true : opt.enabled,
                "model": opt.model,
            ] as JSON,
        ]
    }

    static func promptsPayload(for kind: Assistance, characterID: String) -> JSON {
        let globalText = loadGlobalPrompts()[kind].trimmingCharacters(in: .whitespacesAndNewlines)
        let roleText = loadCharacterPrompts(characterID)[kind].trimmingCharacters(in: .whitespacesAndNewlines)
        var out: JSON = [:]
        if !globalText.isEmpty { out["global"] = globalText }
        if !roleText.isEmpty { out["character"] = roleText }
        return out
    }
}

/// Deduplicating LRU cache (max 32 entries) for automatic reply suggestions.
final class SuggestionCache {
    private var entries: [String: Task<[String], Error>] = [:]
    private var order: [String] = []

    func get(key: String, generate: @escaping () async throws -> [String]) async throws -> [String] {
        if let existing = entries[key], !existing.isCancelled {
            touch(key)
            return try await existing.value
        }
        let task = Task { try await generate() }
        entries[key] = task
        touch(key)
        while order.count > 32 {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)?.cancel()
        }
        do {
            return try await task.value
        } catch {
            entries.removeValue(forKey: key)
            throw error
        }
    }

    func clear() {
        for task in entries.values { task.cancel() }
        entries.removeAll()
        order.removeAll()
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

struct AssistanceMenu: View {
    @Environment(Pocket.self) private var app
    @Binding var selection: Assistance?
    var body: some View {
        if app.service.enabled {
            Section("对话辅助") {
                ForEach(Assistance.allCases, id: \.self) { kind in
                    Button(kind.label, systemImage: kind.icon) { selection = kind }
                        .disabled(!available(kind))
                }
            }
        }
    }
    private func available(_ kind: Assistance) -> Bool {
        switch kind {
        case .title: app.view.rows("messages").count >= 2
        case .suggest: app.draft.isEmpty && app.action.isEmpty
        case .complete:
            !app.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && app.draft.utf16.count < 2000
        }
    }
}

struct AssistanceDialogs: ViewModifier {
    @Environment(Pocket.self) private var app
    @Binding var selection: Assistance?
    @State private var choices: [String] = []
    @State private var prefix = ""
    @State private var session = ""
    @State private var character = ""
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            selection?.label ?? "对话辅助",
            isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
            titleVisibility: .visible, presenting: selection
        ) { kind in
            Button(kind.label) {
                prefix = app.draft
                session = app.view.object("session").string("id")
                character = app.current?.id ?? ""
                task = Task {
                    do {
                        let answers = try await app.assist(kind, forceEnable: true)
                        if !Task.isCancelled { choices = answers }
                    } catch { if !Task.isCancelled { app.failure = error.localizedDescription } }
                }
            }
        } message: { kind in
            Text(kind.notice)
        }
        .confirmationDialog(
            "选择文字加入草稿", isPresented: Binding(get: { !choices.isEmpty }, set: { if !$0 { choices = [] } }),
            titleVisibility: .visible
        ) {
            ForEach(choices, id: \.self) { text in
                Button(text) {
                    guard app.current?.id == character, app.view.object("session").string("id") == session,
                        app.draft == prefix
                    else { return }
                    app.draft += text
                }
            }
        }
        .onDisappear {
            task?.cancel()
            choices = []
            selection = nil
        }
    }
}

enum ReplySpeed {
    static let directKey = "chat.directSpeed"
    static let groupKey = "chat.groupSpeed"
    static func normalized(_ value: String?) -> String { value == "fast" ? "fast" : "slow" }
    static func migrate(_ key: String) -> String {
        let value = normalized(UserDefaults.standard.string(forKey: key))
        if UserDefaults.standard.string(forKey: key) != value { UserDefaults.standard.set(value, forKey: key) }
        return value
    }
    static var direct: String { migrate(directKey) }
    static var group: String { migrate(groupKey) }
}

struct AssistSettingsPage: View {
    @AppStorage(ReplySpeed.directKey) private var directSpeed: String
    @AppStorage(ReplySpeed.groupKey) private var groupSpeed: String
    @Environment(Pocket.self) private var app
    @State private var settings = AssistSettings.load()
    @State private var editingPromptKind: Assistance?
    @State private var globalPrompts = AssistSettings.loadGlobalPrompts()
    @State private var rolePrompts = AssistPromptSet()

    init() {
        _directSpeed = AppStorage(wrappedValue: ReplySpeed.migrate(ReplySpeed.directKey), ReplySpeed.directKey)
        _groupSpeed = AppStorage(wrappedValue: ReplySpeed.migrate(ReplySpeed.groupKey), ReplySpeed.groupKey)
    }

    @ViewBuilder private var speedOptions: some View {
        Text("速度优先").tag("fast")
        Text("体验优先").tag("slow")
    }

    private var characterID: String { app.current?.identity ?? "" }

    var body: some View {
        Form {
            Section("回复速度风格") {
                Picker("单聊", selection: $directSpeed) { speedOptions }
                Picker("群聊", selection: $groupSpeed) { speedOptions }
            } footer: {
                Text("速度优先会立即处理消息，体验优先会留出思考时间，再间隔发送每条回复。两种风格都可以随时插话，角色会在下一轮参考未发出的台词")
            }
            Section {
                if !app.service.enabled {
                    Label("请先开启在线聊天以使用对话辅助", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Text("默认跟随聊天模型，也可单独指定")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(Assistance.allCases) { kind in
                Section {
                    HStack {
                        Toggle(kind.shortLabel, isOn: Binding(
                            get: { settings[kind].enabled },
                            set: { val in
                                settings[kind].enabled = val
                                settings.save()
                                app.assistSettings = settings
                                app.clearAssistSuggestions()
                            }
                        ))
                        if kind == .complete {
                            InfoTip(
                                title: "输入补全隐私提示",
                                detail: "停顿约 1.2 秒后预测续写。开启后，尚未发送的草稿会实时发给所选模型，并产生额外用量"
                            )
                        }
                    }
                    TextField("模型（留空跟随聊天模型）", text: Binding(
                        get: { settings[kind].model },
                        set: { val in
                            settings[kind].model = val
                            settings.save()
                            app.assistSettings = settings
                        }
                    ))
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    Button {
                        editingPromptKind = kind
                    } label: {
                        HStack {
                            Label("编辑补充提示词", systemImage: "text.quote")
                            Spacer()
                            let hasCustom = !globalPrompts[kind].isEmpty || !rolePrompts[kind].isEmpty
                            if hasCustom {
                                Text("已配置")
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                } header: {
                    Label(kind.shortLabel, systemImage: kind.icon)
                } footer: {
                    Text(kind.detail)
                }
            }
        }
        .onAppear {
            settings = AssistSettings.load()
            globalPrompts = AssistSettings.loadGlobalPrompts()
            rolePrompts = AssistSettings.loadCharacterPrompts(characterID)
        }
        .sheet(item: $editingPromptKind) { kind in
            PromptEditorSheet(
                kind: kind,
                characterName: app.current?.name,
                globalText: Binding(
                    get: { globalPrompts[kind] },
                    set: { globalPrompts[kind] = $0 }
                ),
                roleText: Binding(
                    get: { rolePrompts[kind] },
                    set: { rolePrompts[kind] = $0 }
                ),
                onSave: {
                    AssistSettings.saveGlobalPrompts(globalPrompts)
                    if !characterID.isEmpty {
                        AssistSettings.saveCharacterPrompts(rolePrompts, for: characterID)
                    }
                    app.clearAssistSuggestions()
                }
            )
        }
    }
}

private struct PromptEditorSheet: View {
    let kind: Assistance
    let characterName: String?
    @Binding var globalText: String
    @Binding var roleText: String
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $globalText)
                        .frame(minHeight: 110)
                } header: {
                    Text("全局补充提示词")
                } footer: {
                    Text("\(globalText.count) / 2000 字，适用于所有角色")
                }

                if let name = characterName {
                    Section {
                        TextEditor(text: $roleText)
                            .frame(minHeight: 110)
                    } header: {
                        Text("\(name) 专属补充")
                    } footer: {
                        Text("\(roleText.count) / 2000 字，追加在全局补充之后")
                    }
                }
            }
            .navigationTitle("\(kind.shortLabel) 提示词")
            .compactTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave()
                        dismiss()
                    }
                }
            }
        }
    }
}
