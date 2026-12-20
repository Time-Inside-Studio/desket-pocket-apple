import SwiftUI

enum Assistance: String, CaseIterable {
    case title, suggest, complete
    var label: String {
        switch self {
        case .title: "生成会话标题"
        case .suggest: "推荐回复"
        case .complete: "补全草稿"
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
        case .title: "将向文字聊天模型发送角色资料、摘要和近期对话，并替换当前会话标题。可能产生费用。"
        case .suggest: "将向文字聊天模型发送角色资料、摘要和近期对话。选择的回复会放入草稿。可能产生费用。"
        case .complete: "将向文字聊天模型发送这段未发送的草稿、角色资料、摘要和近期对话。确认后才会添加补全文字。可能产生费用。"
        }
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
                        let answers = try await app.assist(kind)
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
