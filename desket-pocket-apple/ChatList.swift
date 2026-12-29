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

extension Pocket {
    var chatCharacters: [ResourcePack] {
        Dictionary(grouping: characters, by: \.identity).values.compactMap { versions in
            versions.first { $0.id == current?.id } ?? versions.first
        }
    }
}

struct ChatList: View {
    @Environment(Pocket.self) private var app
    @State private var query = ""
    @State private var other: ResourcePack?
    @State private var previews: [String: ChatPreview] = [:]
    @State private var filter = 0

    private func preview(_ pack: ResourcePack) -> ChatPreview? {
        if pack.id == app.current?.id {
            return ChatPreview(info: app.view.object("session"), messages: app.view.rows("messages"))
        }
        return previews[pack.identity]
    }

    private func draft(_ pack: ResourcePack) -> String? {
        app.draftPreview(character: pack.identity, session: preview(pack)?.session ?? "")
    }

    private var characters: [ResourcePack] {
        app.chatCharacters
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

    private var filteredGroups: [JSON] {
        app.groups.records.filter {
            query.isEmpty || $0.string("topic").localizedCaseInsensitiveContains(query)
                || $0.rows("lines").last?.string("text").localizedCaseInsensitiveContains(query) == true
        }
    }

    var body: some View {
        List {
            Section {
                Picker("筛选", selection: $filter) {
                    Text("全部").tag(0)
                    Text("单聊").tag(1)
                    Text("群聊").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if filter != 2 {
                Section(filter == 0 && !filteredGroups.isEmpty ? "单人对话" : "") {
                    ForEach(characters) { pack in
                        let info = preview(pack)
                        let active = pack.id == app.current?.id
                        Button {
                            if active { app.open(.direct) } else { other = pack }
                        } label: {
                            HStack(spacing: 14) {
                                ChatAvatar(pack: pack, active: active)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(pack.name).font(.headline).lineLimit(1)
                                        if active {
                                            Text("陪伴中")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.pink)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.pink.opacity(0.12), in: Capsule())
                                        }
                                        Spacer(minLength: 4)
                                        if let ts = info?.time, ts > 0 {
                                            Text(Date(timeIntervalSince1970: ts / 1000), style: .relative)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                    }
                                    if let draftText = draft(pack) {
                                        HStack(spacing: 4) {
                                            Text("[草稿]").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                                            Text(draftText).foregroundStyle(.secondary)
                                        }
                                        .lineLimit(1)
                                        .font(.subheadline)
                                    } else {
                                        Text(info?.text ?? "开始对话")
                                            .lineLimit(1)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(app.busy)
                    }
                    if app.characters.isEmpty {
                        ContentUnavailableView {
                            Label("还没有角色", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("导入角色包，或连接其他设备同步已有角色")
                        } actions: {
                            Button("导入角色包") { app.importing = true }.buttonStyle(.themeProminent)
                            Button("连接设备同步角色") { app.open(.sync) }.buttonStyle(.bordered)
                        }
                        .listRowBackground(Color.clear)
                    } else if characters.isEmpty && !query.isEmpty && filter == 1 {
                        ContentUnavailableView {
                            Label("没有找到匹配的会话", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("换个关键词试试，或清除筛选查看全部聊天")
                        } actions: {
                            Button("清除筛选") {
                                query = ""
                                filter = 0
                            }
                            .buttonStyle(.bordered)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }

            if filter != 1 {
                Section("群聊") {
                    Button {
                        if app.groups.task == nil { app.groups.current = "" }
                        app.open(.groups)
                    } label: {
                        Label("发起群聊", systemImage: "person.3.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    ForEach(filteredGroups.indices, id: \.self) { index in
                        let row = filteredGroups[index]
                        let participants = row.rows("participants")
                        let lastLine = row.rows("lines").last
                        Button {
                            app.groups.current = row.string("id")
                            app.open(.groups)
                        } label: {
                            HStack(spacing: 14) {
                                GroupAvatarMosaic(participants: participants, characters: app.characters)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(row.string("topic"))
                                            .font(.headline)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        let ended = lastLine?.number("time") ?? row.number("started")
                                        if ended > 0 {
                                            Text(Date(timeIntervalSince1970: ended / 1000), style: .relative)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    if let lastLine {
                                        Text("\(lastLine.string("name"))：\(lastLine.string("text"))")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    } else {
                                        Text("\(participants.count) 位角色参与")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(app.groups.task != nil && app.groups.current != row.string("id"))
                    }
                    if filteredGroups.isEmpty && !query.isEmpty && filter == 2 {
                        ContentUnavailableView {
                            Label("没有找到匹配的会话", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("换个关键词试试，或清除筛选查看全部聊天")
                        } actions: {
                            Button("清除筛选") {
                                query = ""
                                filter = 0
                            }
                            .buttonStyle(.bordered)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            if !app.characters.isEmpty && !query.isEmpty && filter == 0 && characters.isEmpty && filteredGroups.isEmpty {
                ContentUnavailableView {
                    Label("没有找到匹配的会话", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("换个关键词试试，或清除筛选查看全部聊天")
                } actions: {
                    Button("清除筛选") {
                        query = ""
                        filter = 0
                    }
                    .buttonStyle(.bordered)
                }
                .listRowBackground(Color.clear)
            }
        }
        .grouped()
        .scrollContentBackground(.hidden)
        .searchable(text: $query, prompt: "搜索角色、话题或最近消息")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("发起群聊", systemImage: "person.3.sequence") {
                    if app.groups.task == nil { app.groups.current = "" }
                    app.open(.groups)
                }
                .help("发起群聊")
                .accessibilityLabel("发起群聊")
            }
        }
        .task(id: other?.id) {
            guard other == nil else { return }
            do { try app.groups.load() } catch { app.failure = error.localizedDescription }
            let files = app.characters.map { ($0.identity, app.profile($0)) }
            previews = await Task.detached {
                var result: [String: ChatPreview] = [:]
                for (id, file) in files {
                    guard let saved = try? TranscriptStore(file: file, owner: id).load(preview: true) else { continue }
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

struct ChatAvatar: View {
    let pack: ResourcePack
    let active: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let url = pack.avatar, let image = Textures.decode(url, maxSize: 144) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable()
                        .foregroundStyle(.tint.opacity(0.6))
                }
            }
            .frame(width: 48, height: 48)
            .background(.quaternary)
            .clipShape(Circle())

            if active {
                Circle()
                    .fill(.green)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(Color.pocketBackground, lineWidth: 2))
            }
        }
    }
}

struct GroupAvatarMosaic: View {
    let participants: [JSON]
    let characters: [ResourcePack]

    var body: some View {
        let avatars: [CGImage?] = participants.prefix(4).map { p in
            let id = p.string("characterId")
            guard let pack = characters.first(where: { $0.identity == id && $0.version == p.string("version") }),
                let url = pack.avatar
            else { return nil }
            return Textures.decode(url, maxSize: 96)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(21), spacing: 2), count: 2), spacing: 2) {
            ForEach(avatars.indices, id: \.self) { idx in
                if idx < avatars.count, let img = avatars[idx] {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 21, height: 21)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.tint.opacity(0.16))
                        .frame(width: 21, height: 21)
                        .overlay {
                            Text(String(participants[idx].string("name").prefix(1)))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.tint)
                        }
                }
            }
        }
        .frame(width: 48, height: 48)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Only inactive characters use an independent text-only host. The sheet stays
/// open during a write so the same profile can't be opened by a second host.
private struct DirectChat: View {
    let pack: ResourcePack
    let owner: Pocket
    @State private var chat = Pocket()
    @Environment(GuideController.self) private var guide
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var chat = chat
        NavigationStack(path: $chat.path) {
            Conversation(inSheet: true)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(chat.busy) }
                }
                .navigationDestination(for: Page.self) { _ in Records(page: .sessions).navigationTitle("会话管理") }
        }.environment(chat).environment(guide).guideSpotlightOverlay(controller: guide, inSheet: true).interactiveDismissDisabled(chat.busy)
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
