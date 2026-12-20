import SwiftUI

private nonisolated struct ChatPreview {
    var session: String
    var text: String
    var time: Double
    init(info: JSON, messages: [JSON]) {
        session = info.string("id")
        text = messages.last?.string("text") ?? "开始对话"
        time = messages.last?.number("time") ?? 0
    }
}

struct ChatList: View {
    @Environment(Pocket.self) private var app
    @State private var query = ""
    @State private var other: ResourcePack?
    @State private var previews: [String: ChatPreview] = [:]
    private func preview(_ pack: ResourcePack) -> ChatPreview? {
        if pack.id == app.current?.id {
            return ChatPreview(info: app.view.object("session"), messages: app.view.rows("messages"))
        }
        return previews[pack.identity]
    }
    private func draft(_ pack: ResourcePack) -> String? {
        app.draftPreview(character: pack.identity, session: preview(pack)?.session ?? "")
    }
    @State private var filter = 0
    private var characters: [ResourcePack] {
        let choices = Dictionary(grouping: app.characters, by: \.identity)
        return choices.values.compactMap { versions in versions.first { $0.id == app.current?.id } ?? versions.first }
            .filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || preview($0)?.text.localizedCaseInsensitiveContains(query) == true
                    || draft($0)?.localizedCaseInsensitiveContains(query) == true
            }
            .sorted {
                let a = preview($0)?.time ?? 0
                let b = preview($1)?.time ?? 0
                return a == b ? $0.name < $1.name : a > b
            }
    }
    var body: some View {
        List {
            Picker("筛选", selection: $filter) {
                Text("全部").tag(0)
                Text("单聊").tag(1)
                Text("多人").tag(2)
            }.pickerStyle(.segmented)
            if filter != 2 {
                ForEach(characters) { pack in
                    Button {
                        if pack.id == app.current?.id { app.open(.direct) } else { other = pack }
                    } label: {
                        HStack(spacing: 14) {
                            if let url = pack.avatar, let image = Textures.decode(url, maxSize: 144) {
                                Image(decorative: image, scale: 1).resizable().scaledToFit().frame(
                                    width: 48, height: 48)
                            } else {
                                Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.tint)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(pack.name).font(.headline)
                                    if pack.id == app.current?.id { Text("陪伴中").font(.caption).foregroundStyle(.tint) }
                                }
                                if let draft = draft(pack) {
                                    HStack(spacing: 4) {
                                        Text("草稿").foregroundStyle(.orange)
                                        Text(draft).foregroundStyle(.secondary)
                                    }.lineLimit(1).font(.subheadline)
                                } else {
                                    Text(preview(pack)?.text ?? "开始对话").lineLimit(1).font(.subheadline).foregroundStyle(
                                        .secondary)
                                }
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(app.busy)
                }
                if app.characters.isEmpty { Button("选择资源包") { app.importing = true } }
            }
            if filter != 1 {
                Section {
                    Button("一起聊天", systemImage: "person.3") {
                        if app.groups.task == nil { app.groups.current = "" }
                        app.open(.groups)
                    }
                    ForEach(app.groups.records.indices, id: \.self) { index in
                        let row = app.groups.records[index]
                        if query.isEmpty || row.string("topic").localizedCaseInsensitiveContains(query) {
                            Button(row.string("topic")) {
                                app.groups.current = row.string("id")
                                app.open(.groups)
                            }.disabled(app.groups.task != nil)
                        }
                    }
                }
            }
        }.searchable(text: $query, prompt: "搜索角色或消息")
            .task(id: other?.id) {
                guard other == nil else { return }
                do { try app.groups.load() } catch { app.failure = error.localizedDescription }
                let files = app.characters.map { ($0.identity, app.profile($0)) }
                previews = await Task.detached {
                    var result: [String: ChatPreview] = [:]
                    for (id, file) in files {
                        guard let saved = try? Data(contentsOf: file).object() else { continue }
                        let session = saved.rows("sessions").first {
                            $0.object("info").string("id") == saved.string("activeSessionId")
                        }
                        if let session {
                            result[id] = ChatPreview(info: session.object("info"), messages: session.rows("messages"))
                        }
                    }
                    return result
                }.value
            }
            .sheet(item: $other) { pack in DirectChat(pack: pack, owner: app) }
    }
}

/// Only inactive characters use an independent text-only host. The sheet stays
/// open during a write so the same profile can't be opened by a second host.
private struct DirectChat: View {
    let pack: ResourcePack
    let owner: Pocket
    @State private var chat = Pocket()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var chat = chat
        NavigationStack(path: $chat.path) {
            Conversation().navigationTitle(pack.name)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(chat.busy) }
                }
                .navigationDestination(for: Page.self) { _ in Records(page: .sessions).navigationTitle("会话管理") }
        }.environment(chat).interactiveDismissDisabled(chat.busy)
            .onAppear {
                guard chat.current == nil else { return }
                owner.transferDrafts(for: pack.identity, to: chat)
                chat.packages = owner.packages
                chat.start(pack, show: false, textOnly: true)
            }
            .onDisappear { chat.transferDrafts(for: pack.identity, to: owner) }
            .onChange(of: phase) { chat.activity(phase == .active) }
            .alert(
                "Desket Pocket",
                isPresented: Binding(get: { chat.failure != nil }, set: { if !$0 { chat.failure = nil } })
            ) {
                Button("好") { if chat.current == nil { dismiss() } }
            } message: {
                Text(chat.failure ?? "")
            }
    }
}
