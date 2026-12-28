import SwiftUI

@Observable final class GroupChats {
    private let file = URL.applicationSupportDirectory.appendingPathComponent(
        "Pocket/pocket-profile-_group-history.json")
    private(set) var records: [JSON] = []
    private var loaded = false
    var current = ""
    private var revision = 0
    @ObservationIgnored private var unsent: [JSON] = []
    private(set) var typing = ""
    private(set) var replying = false
    private(set) var waiting = false
    var canSend: Bool { task == nil || replying }
    var task: Task<Void, Never>?
    var selected: JSON? { records.first { $0.string("id") == current } }
    private var now: Int { Int(Date().timeIntervalSince1970 * 1000) }

    func load() throws {
        if loaded { return }
        if FileManager.default.fileExists(atPath: file.path) {
            records = try Data(contentsOf: file).object().rows("sessions").map { row in
                var item = row
                if item.string("status") == "active" {
                    item["status"] = "interrupted"
                    item["ended"] = item.rows("lines").last?["time"]
                }
                return item
            }
        }
        records = byActivity(records)
        loaded = true
    }
    private func persist(_ items: [JSON]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: ["sessions": items])
        guard items.count <= 100, bytes.count <= 8 << 20 else { throw PocketError("共同记录已满，请先清理") }
        try bytes.write(to: file, options: .atomic)
        records = byActivity(items)
    }
    private func byActivity(_ rows: [JSON]) -> [JSON] {
        func latest(_ row: JSON) -> Double { row.rows("lines").last?.number("time") ?? row.number("started") }
        return rows.sorted { latest($0) > latest($1) }
    }
    private func save(_ item: JSON) throws {
        var items = records
        if let index = items.firstIndex(where: { $0.string("id") == item.string("id") }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
        try persist(items)
    }
    func remove(app: Pocket) throws {
        let removingID = current
        try persist(records.filter { $0.string("id") != removingID })
        if !removingID.isEmpty {
            var hidden = app.sync.coordinator.store.hiddenGroups
            hidden.insert(removingID)
            app.sync.coordinator.store.hiddenGroups = hidden
        }
        current = ""
    }

    func importSynced(_ record: JSON) throws -> Bool {
        try load()
        let id = record.string("id")
        let local = records.first { $0.string("id") == id }
        guard local?.string("status") != "active", current != id || task == nil else { return false }
        var params: JSON = ["record": record]
        params["local"] = local
        let host = try PocketCore(resources: Bundle.main.bundleURL)
        let merged = try host.call("group.merge", params).view
        guard merged.flag("changed") else { return false }
        var next = merged.object("record")
        if !merged.flag("appended") {
            next["candidate"] = local?["candidate"]
            next["confirmed"] = local?["confirmed"]
        }
        try save(next)
        return true
    }

    func rename(_ name: String, app: Pocket) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard task == nil, var item = selected, (1...500).contains(title.utf16.count) else { throw PocketError("群名限 1–500 字") }
        item["topic"] = title
        item["renamedAt"] = now
        try save(item)
        app.sync.scheduleMutationSync(app: app)
    }

    private func generate(_ record: JSON, _ speaker: JSON?, service: ModelService, host: PocketCore) async throws
        -> String
    {
        guard service.enabled else { throw PocketError("请先启用在线文字聊天") }
        var params: JSON = ["record": record, "prompt": ""]
        params["speaker"] = speaker
        var body = try host.call("group.prompt", params).view
        body.removeValue(forKey: "collectMs")
        body["model"] = speaker == nil && !service.memory.isEmpty ? service.memory : service.model
        body["max_tokens"] = 700
        let speakerID = speaker?.string("characterId") ?? ""
        let result = try await service.request(body, character: speakerID, feature: "group") { _ in }
        try Task.checkCancellation()
        let text =
            result.rows("choices").first?.object("message").string("content").trimmingCharacters(
                in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw PocketError("模型返回空白") }
        return String(text.prefix(speaker == nil ? 500 : 240))
    }
    func start(_ packs: [ResourcePack], topic: String, app: Pocket) {
        guard task == nil, loaded, (2...4).contains(packs.count), Set(packs.map(\.identity)).count == packs.count,
              topic.utf16.count <= 500, records.count < 100 else {
            app.failure = "请核对话题、成员和记录数量"
            return
        }
        let id = UUID().uuidString
        let title = topic.isEmpty ? packs.map(\.name).joined(separator: "、") : topic
        let record: JSON = ["id": id, "participants": packs.map { ["characterId": $0.identity, "version": $0.version, "name": $0.name] },
                            "topic": String(title.prefix(500)), "started": now, "persistent": true,
                            "lines": [JSON](), "status": topic.isEmpty ? "completed" : "active"]
        do {
            try save(record)
            current = id
            if !topic.isEmpty { respond(record, app: app) }
        } catch { app.failure = error.localizedDescription }
    }

    func send(_ text: String, app: Pocket) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, var record = selected, !text.isEmpty else { return false }
        var lines = record.rows("lines")
        guard text.utf16.count <= 500, lines.count < 2000 else {
            app.failure = "单条消息限 500 字，群聊记录已满时请新建群聊"
            return false
        }
        lines.append(["id": UUID().uuidString, "kind": "user", "speaker": "user", "name": "你", "text": text, "time": now])
        record["lines"] = lines
        record["status"] = "active"
        record["ended"] = nil
        record["candidate"] = nil
        record["confirmed"] = nil
        do { try save(record) } catch { app.failure = error.localizedDescription; return false }
        respond(record, app: app)
        return true
    }

    func retry(app: Pocket) {
        guard task == nil, let record = selected else { return }
        respond(record, app: app)
    }

    private func respond(_ source: JSON, app: Pocket) {
        revision += 1
        let ticket = revision
        task?.cancel()
        typing = ""
        replying = true
        waiting = false
        let service = app.service
        let speed = ReplySpeed.group
        let id = source.string("id")
        task = Task {
            #if os(iOS)
                let bgTask = app.external.beginBackgroundWork("desket.group")
            #endif
            defer {
                #if os(iOS)
                    app.external.endBackgroundWork(bgTask)
                #endif
                if ticket == revision {
                    task = nil
                    unsent = []
                    replying = false
                    waiting = false
                    typing = ""
                    #if os(iOS)
                        app.external.endProgress(kind: .group)
                    #endif
                }
            }
            var record = source
            record["status"] = "active"
            var lines = source.rows("lines")
            do {
                try Task.checkCancellation()
                guard service.enabled else { throw PocketError("请先启用在线文字聊天") }
                let host = try PocketCore(resources: Bundle.main.bundleURL)
                let speakers: [JSON] = try record.rows("participants").map { person in
                    guard let pack = app.characters.first(where: {
                        $0.identity == person.string("characterId") && $0.version == person.string("version")
                    }) else { throw PocketError("请先安装参与角色的对应版本") }
                    let documents = try pack.documents()
                    var speaker = person
                    speaker["profile"] = documents["profile"]
                    speaker["persona"] = documents["persona"]
                    speaker["collection"] = try app.collection(for: pack)
                    if FileManager.default.fileExists(atPath: app.profile(pack).path) {
                        let saved = try Data(contentsOf: app.profile(pack)).object()
                        speaker["book"] = saved["book"]
                        speaker["preferences"] = saved.object("state")["character"]
                    }
                    return speaker
                }
                var more = true
                while more {
                    try Task.checkCancellation()
                    var body = try host.call("group.prompt", ["record": record, "participantsContext": speakers, "replySpeed": speed, "unsent": unsent]).view
                    let collect = body.number("collectMs")
                    body["collectMs"] = nil
                    body["model"] = service.model
                    body["max_tokens"] = 1200
                    try await Task.sleep(for: .milliseconds(collect))
                    try Task.checkCancellation()
                    unsent = []
                    let result = try await service.request(body, character: speakers[0].string("characterId"), feature: "group") { _ in }
                    try Task.checkCancellation()
                    guard let choice = result.rows("choices").first, choice.string("finish_reason") != "length" else {
                        throw PocketError("群聊回复不完整")
                    }
                    let plan = try host.call("group.delivery", ["record": record, "replySpeed": speed, "content": choice.object("message").string("content")]).view
                    let beats = plan.rows("beats")
                    unsent = beats.map { ["speaker": $0.string("speaker"), "text": $0.string("text")] }
                    more = plan.flag("continue") && !beats.isEmpty
                    for beat in beats {
                        typing = beat.string("name")
                        #if os(iOS)
                            let pack = app.characters.first { $0.identity == beat.string("speaker") }
                            app.external.startOrUpdateProgress(kind: .group, accentHex: app.activePalette?.accent?.hexString ?? app.themeAccentPair.darkHex,
                                state: .init(title: String(record.string("topic").prefix(40)), subtitle: String(localized: "\(typing) 正在输入…"),
                                    detail: ExternalCompanion.snippet(lines.last?.string("text") ?? ""),
                                    avatarFile: pack.flatMap { app.external.prepareAvatarFile(for: $0) }, step: nil, totalSteps: nil, progress: nil, completed: false))
                        #endif
                        try await Task.sleep(for: .milliseconds(beat.number("delayMs")))
                        try Task.checkCancellation()
                        guard revision == ticket, current == id else { return }
                        lines.append(["id": UUID().uuidString, "kind": "assistant", "speaker": beat.string("speaker"), "name": typing,
                                      "text": beat.string("text"), "mode": beat.string("mode"), "time": now])
                        unsent.removeFirst()
                        typing = ""
                        record["lines"] = lines
                        try save(record)
                    }
                    if more && plan.number("followUpMs") > 0 {
                        waiting = true
                        #if os(iOS)
                            app.external.endProgress(kind: .group)
                        #endif
                        try await Task.sleep(for: .milliseconds(plan.number("followUpMs")))
                        try Task.checkCancellation()
                        waiting = false
                    }
                }
                record["status"] = "completed"
            } catch {
                guard revision == ticket else { return }
                record["status"] = Task.isCancelled ? "interrupted" : "failed"
                if !Task.isCancelled { app.failure = error.localizedDescription }
            }
            guard revision == ticket else { return }
            record["ended"] = now
            do {
                try save(record)
                app.sync.scheduleMutationSync(app: app)
            } catch { app.failure = error.localizedDescription }
        }
    }
    func summarize(_ item: JSON, app: Pocket) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                var updated = item
                let host = try PocketCore(resources: Bundle.main.bundleURL)
                updated["candidate"] = try await generate(item, nil, service: app.service, host: host)
                try save(updated)
            } catch { if !Task.isCancelled { app.failure = error.localizedDescription } }
        }
    }
    func remember(_ text: String, for person: JSON, app: Pocket) throws {
        guard !app.busy, var item = selected, !text.isEmpty, text.count <= 500,
            let pack = app.characters.first(where: {
                $0.identity == person.string("characterId") && $0.version == person.string("version")
            })
        else { throw PocketError("请检查角色版本和摘要（1–500 字）") }
        let names = item.rows("participants").map { String($0.string("name").prefix(20)) }.joined(separator: "、")
        let params: JSON = [
            "source": "multi-chat:" + current + ":" + (item.rows("lines").last?.string("id") ?? ""), "characterId": pack.identity, "text": "共同互动（" + names + "）：" + text,
        ]
        var confirmed = item["confirmed"] as? [String] ?? []
        guard !confirmed.contains(pack.identity), confirmed.isEmpty || item.string("candidate") == text else {
            throw PocketError("本场已有确认摘要")
        }
        if app.current?.identity == pack.identity {
            guard app.current?.id == pack.id, app.command("group.remember", params) else {
                throw PocketError("请切换到参与聊天时的角色版本")
            }
        } else {
            let host = try PocketCore(resources: Bundle.main.bundleURL)
            var start: JSON = [
                "instanceId": UUID().uuidString, "assetRevision": pack.id, "pack": try pack.documents(),
                "textOnly": true,
            ]
            if FileManager.default.fileExists(atPath: app.profile(pack).path) {
                start["saved"] = try Data(contentsOf: app.profile(pack)).object()
            }
            _ = try host.call("runtime.start", start)
            try app.save(host.call("group.remember", params), for: pack)
        }
        confirmed.append(pack.identity)
        item["candidate"] = text
        item["confirmed"] = confirmed
        try save(item)
        app.sync.scheduleMutationSync(app: app)
    }
}

struct GroupPage: View {
    @Environment(Pocket.self) private var app
    @State private var selected: [String] = []
    @State private var topic = ""
    private var groups: GroupChats { app.groups }

    var body: some View {
        Group {
            if let record = groups.selected {
                GroupConversation(record: record)
                    .id(record.string("id"))
            } else {
                picker
            }
        }
        .onAppear { do { try groups.load() } catch { app.failure = error.localizedDescription } }
    }

    private var picker: some View {
        let contacts = app.chatCharacters.sorted { $0.name < $1.name }
        return List {
            Section {
                ForEach(contacts) { pack in
                    let order = selected.firstIndex(of: pack.identity)
                    Button {
                        if let order { selected.remove(at: order) }
                        else if selected.count < 4 { selected.append(pack.identity) }
                    } label: {
                        HStack(spacing: 12) {
                            ChatAvatar(pack: pack, active: app.current?.id == pack.id).accessibilityHidden(true)
                            Text(pack.name).foregroundStyle(.primary)
                            Spacer()
                            if let order {
                                Text(String(order + 1)).font(.subheadline.bold())
                                    .frame(width: 28, height: 28).background(.tint.opacity(0.18), in: Circle())
                            } else {
                                Circle().stroke(.secondary).frame(width: 26, height: 26)
                            }
                        }.contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(order == nil ? [] : .isSelected)
                    .disabled(order == nil && selected.count >= 4)
                }
                if contacts.count < 2 {
                    Button("导入角色包") { app.importing = true }
                }
            } header: {
                HStack {
                    Text("选择 2–4 位角色")
                    Spacer()
                    Text(verbatim: "\(selected.count) / 4")
                }
            }
            Section {
                TextField("话题（可选）", text: $topic)
                Button("创建群聊") {
                    let packs = selected.compactMap { id in contacts.first { $0.identity == id } }
                    groups.start(packs, topic: topic.trimmingCharacters(in: .whitespacesAndNewlines), app: app)
                }.disabled(selected.count < 2 || !app.service.enabled || groups.task != nil)
                if !app.service.enabled { Route(page: .model) }
            }
            if !groups.records.isEmpty {
                Section("共同记录") {
                    ForEach(groups.records.indices, id: \.self) { i in
                        let row = groups.records[i]
                        Button { groups.current = row.string("id") } label: {
                            HStack(spacing: 12) {
                                GroupAvatarMosaic(participants: row.rows("participants"), characters: app.characters)
                                Text(row.string("topic")).lineLimit(1)
                            }
                        }
                    }
                }
            }
        }.grouped()
    }
}

private struct GroupConversation: View {
    @Environment(Pocket.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    let record: JSON
    @State private var comment = ""
    @State private var atBottom = true
    @State private var memoryOpen = false
    @State private var removing = false
    @State private var renaming = false
    @State private var groupName = ""
    @State private var avatars: [String: CGImage] = [:]
    @FocusState private var focused: Bool
    private var groups: GroupChats { app.groups }
    private var typing: Bool { groups.replying && !groups.waiting }
    private var people: [JSON] { record.rows("participants") }
    private var lines: [JSON] { record.rows("lines") }
    private var headerPlacement: ToolbarItemPlacement {
        #if os(iOS)
            .topBarLeading
        #else
            .principal
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.bottom, 6)
                .frame(maxWidth: 680)
        }
        .frame(maxWidth: 800)
        .compactTitle()
        .toolbar {
            ToolbarItem(placement: headerPlacement) {
                HStack(spacing: 10) {
                    GroupAvatarMosaic(participants: people, characters: app.characters)
                        .scaleEffect(0.75).frame(width: 36, height: 36).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.string("topic")).font(.headline)
                        if !groups.typing.isEmpty {
                            Text("\(groups.typing) 正在输入…").font(.caption2).foregroundStyle(.tint)
                        } else {
                            Text("\(people.count) 位成员").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).frame(maxWidth: 170, alignment: .leading)
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            #if os(iOS)
                .sharedBackgroundVisibility(.hidden)
            #endif
        }
        .task {
            for person in people {
                let id = person.string("characterId")
                if let url = app.characters.first(where: { $0.identity == id && $0.version == person.string("version") })?.avatar {
                    avatars[id] = Textures.decode(url, maxSize: 96)
                }
            }
        }
        .onDisappear {
            if groups.current == record.string("id") && groups.replying { groups.task?.cancel() }
        }
        .sheet(isPresented: $memoryOpen) { GroupMemoryPanel().environment(app) }
        .alert("修改群名", isPresented: $renaming) {
            TextField("群名", text: $groupName)
            Button("保存") {
                do { try groups.rename(groupName, app: app) } catch { app.failure = error.localizedDescription }
            }.disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || groupName.utf16.count > 500)
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除本机共同记录？", isPresented: $removing, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                do { try groups.remove(app: app) } catch { app.failure = error.localizedDescription }
            }
        } message: { Text("已确认的角色记忆和其他设备上的记录将保留") }
    }

    private var transcript: some View {
        let messages = lines
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if messages.isEmpty && !typing {
                            Text("发条消息开始群聊").font(.subheadline).foregroundStyle(.secondary).padding(.top, 44)
                        }
                        ForEach(messages.indices, id: \.self) { index in
                            let line = messages[index]
                            let previous = index == 0 ? nil : messages[index - 1]
                            message(line, after: previous).id(line.string("id"))
                        }
                        if typing {
                            TypingIndicator().frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 42).padding(.top, 6)
                        }
                        Color.clear.frame(height: 8).id("group-end")
                    }.padding(.horizontal, 14).padding(.top, 6)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(atBottom ? .bottom : nil, for: .sizeChanges)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxY >= geometry.contentSize.height - 24
                } action: { _, visible in atBottom = visible }
                .onChange(of: messages.last?.string("id")) {
                    if atBottom || messages.last?.string("kind") == "user" { proxy.scrollTo("group-end", anchor: .bottom) }
                }
                if !atBottom {
                    Button {
                        withAnimation(reducedMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("group-end", anchor: .bottom) }
                    } label: {
                        Label("回到底部", systemImage: "arrow.down").font(.caption.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
                    }.buttonStyle(.plain).padding(.trailing, 14).padding(.bottom, 10)
                }
            }
        }
    }

    private func message(_ line: JSON, after previous: JSON?) -> some View {
        let user = line.string("kind") == "user"
        let name = line.string("name")
        let speaker = line.string("speaker")
        let text = line.string("text")
        let divider = previous == nil || line.number("time") - (previous?.number("time") ?? 0) >= 300_000
        let startsCluster = divider || previous?.string("speaker") != speaker
            || previous?.string("name") != name || previous?.string("kind") != line.string("kind")
        let snippet = String(text.split(separator: "\n").last?.prefix(48) ?? "")
        let quote = "「" + name + " · " + snippet + "」\n"
        return VStack(spacing: 6) {
            if divider {
                Text(formatImDividerTime(line.number("time"))).font(.caption2).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(.thinMaterial, in: Capsule())
                    .padding(.vertical, 6)
            }
            HStack(alignment: .top, spacing: 8) {
                if !user {
                    Group {
                        if !startsCluster { Color.clear }
                        else if let avatar = avatars[speaker] {
                            Image(decorative: avatar, scale: 1).resizable().scaledToFill().clipShape(Circle())
                        } else {
                            Text(String(name.prefix(1))).frame(width: 34, height: 34).background(.quaternary, in: Circle())
                        }
                    }.frame(width: 34, height: 34).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if !user && startsCluster {
                        Text(name).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                    ChatBubble(text: text, user: user, speaker: name)
                        .contextMenu {
                            Button("引用回复", systemImage: "arrowshape.turn.up.left") {
                                comment = quote + comment
                                focused = true
                            }.disabled(quote.utf16.count + comment.utf16.count > 500)
                            if !user {
                                Button("@" + name) { comment += "@" + name + " "; focused = true }
                                    .disabled(comment.utf16.count + name.utf16.count + 2 > 500)
                            }
                            #if os(iOS)
                                Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                            #endif
                        }
                }
            }.padding(.top, startsCluster && !divider ? 8 : 0)
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if comment.hasSuffix("@") {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(people.indices, id: \.self) { index in
                            let name = people[index].string("name")
                            Button("@" + name) { comment += name + " "; focused = true }
                                .buttonStyle(.bordered).disabled(comment.utf16.count + name.utf16.count >= 500)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    if groups.task != nil {
                        Button("停止回复", systemImage: "stop.circle", role: .destructive) { groups.task?.cancel() }
                    } else {
                        if ["failed", "interrupted", "cancelled"].contains(record.string("status")) {
                            Button("重试回复", systemImage: "arrow.clockwise") { groups.retry(app: app) }
                        }
                        Button("共同记忆", systemImage: "bookmark") { focused = false; memoryOpen = true }
                            .disabled(lines.isEmpty)
                        Button("修改群名", systemImage: "pencil") {
                            focused = false
                            groupName = record.string("topic")
                            renaming = true
                        }
                        Divider()
                        Button("删除本机记录", systemImage: "trash", role: .destructive) { focused = false; removing = true }
                    }
                } label: {
                    Label("群聊选项", systemImage: "plus").labelStyle(.iconOnly)
                }
                .tooltipIcon(String(localized: "群聊选项"), systemImage: "plus")
                .glassEffect(.regular.interactive(), in: .circle)
                HStack(alignment: .bottom, spacing: 2) {
                    TextField("发送消息，输入 @ 提及成员", text: $comment, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                        .padding(.vertical, 11).padding(.leading, 16)
                    Button {
                        if groups.send(comment, app: app) { comment = "" }
                    } label: {
                        Label("发送", systemImage: "arrow.up.circle.fill").labelStyle(.iconOnly).font(.title).frame(width: 44, height: 44)
                    }
                    .tooltipIcon(String(localized: "发送"), systemImage: "arrow.up.circle.fill", minTouchTarget: false)
                    .disabled(!groups.canSend || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.glassEffect(.regular, in: .rect(cornerRadius: 23))
            }
        }
    }
}

private struct GroupMemoryPanel: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var summary = ""
    @State private var recipient: JSON?
    private var groups: GroupChats { app.groups }

    var body: some View {
        NavigationStack {
            Form {
                if let row = groups.selected {
                    let confirmed = row["confirmed"] as? [String] ?? []
                    let people = row.rows("participants")
                    Section {
                        TextField("手填或生成摘要", text: $summary, axis: .vertical).lineLimit(3...8)
                            .disabled(!confirmed.isEmpty || groups.task != nil)
                        if groups.task != nil {
                            Button("停止生成", role: .destructive) { groups.task?.cancel() }
                        } else if confirmed.isEmpty {
                            Button("用模型生成摘要") { groups.summarize(row, app: app) }
                        }
                    }
                    Section("写入长期记忆") {
                        ForEach(people.indices, id: \.self) { index in
                            let person = people[index]
                            let done = confirmed.contains(person.string("characterId"))
                            Button { recipient = person } label: {
                                HStack {
                                    Text(person.string("name"))
                                    Spacer()
                                    if done { Text("已写入").foregroundStyle(.secondary) }
                                }
                            }.disabled(done || groups.task != nil || summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .navigationTitle("共同记忆").compactTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onChange(of: groups.selected?.string("candidate"), initial: true) { _, value in summary = value ?? "" }
            .confirmationDialog("确认写入角色长期记忆？", isPresented: Binding(get: { recipient != nil }, set: { if !$0 { recipient = nil } }), presenting: recipient) { person in
                Button("写入\(person.string("name"))的记忆") {
                    do { try groups.remember(summary, for: person, app: app) } catch { app.failure = error.localizedDescription }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { if !groups.replying { groups.task?.cancel() } }
    }
}
