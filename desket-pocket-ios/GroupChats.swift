import SwiftUI

@Observable final class GroupChats {
    private let file = URL.applicationSupportDirectory.appendingPathComponent(
        "Pocket/pocket-profile-_group-history.json")
    private(set) var records: [JSON] = []
    private var loaded = false
    var current = ""
    var waiting = ""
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
        loaded = true
    }
    private func persist(_ items: [JSON]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: ["sessions": items])
        guard items.count <= 100, bytes.count <= 8 << 20 else { throw PocketError("共同记录已满，请先清理") }
        try bytes.write(to: file, options: .atomic)
        records = items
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

    func importSynced(_ record: JSON) throws {
        try load()
        guard !records.contains(where: { $0.string("id") == record.string("id") }) else { return }
        try save(record)
    }
    private func generate(_ record: JSON, _ speaker: JSON?, service: ModelService, host: PocketCore) async throws
        -> String
    {
        guard service.enabled else { throw PocketError("请先启用在线文字聊天") }
        var params: JSON = ["record": record, "prompt": ""]
        params["speaker"] = speaker
        var body = try host.call("group.prompt", params).view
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
            (1...500).contains(topic.count), records.count < 100
        else {
            app.failure = "请核对话题、成员和记录数量"
            return
        }
        let participants = packs.map { ["characterId": $0.identity, "version": $0.version, "name": $0.name] }
        current = UUID().uuidString
        var record: JSON = [
            "participants": participants, "id": current, "topic": topic, "started": now, "lines": [JSON](),
            "status": "active",
        ]
        let service = app.service
        let accentHex = app.activePalette?.accent?.hexString ?? app.themeAccentPair.darkHex
        #if os(iOS)
            let bgTask = app.external.beginBackgroundWork("desket.group")
            let avatarFiles = Dictionary(
                uniqueKeysWithValues: packs.map { ($0.identity, app.external.prepareAvatarFile(for: $0)) })
        #endif
        task = Task {
            defer {
                task = nil
                waiting = ""
                #if os(iOS)
                    app.external.endBackgroundWork(bgTask)
                #endif
            }
            var lines: [JSON] = []
            var lastSpeakerID = packs.first?.identity ?? ""
            var lastLine = ""
            do {
                let host = try PocketCore(resources: Bundle.main.bundleURL)
                let speakers: [JSON] = try packs.enumerated().map { index, pack in
                    var speaker: JSON = participants[index]
                    let documents = try pack.documents()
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
                for turn in 0..<8 {
                    try Task.checkCancellation()
                    let person = speakers[turn % speakers.count]
                    let speakerID = person.string("characterId")
                    let speakerName = person.string("name")
                    lastSpeakerID = speakerID
                    #if os(iOS)
                        app.external.startOrUpdateProgress(
                            kind: .group,
                            accentHex: accentHex,
                            state: .init(
                                title: String(topic.prefix(40)),
                                subtitle: "\(speakerName) 发言中 (\(turn + 1)/8)",
                                detail: ExternalCompanion.snippet(lastLine),
                                avatarFile: avatarFiles[speakerID] ?? nil,
                                step: turn + 1,
                                totalSteps: 8,
                                progress: Double(turn + 1) / 8.0,
                                completed: false))
                    #endif
                    let text = try await generate(record, person, service: service, host: host)
                    lastLine = text
                    lines.append([
                        "id": UUID().uuidString, "kind": "assistant", "name": speakerName,
                        "speaker": speakerID, "text": text, "time": now,
                    ])
                    if !waiting.isEmpty {
                        lines.append([
                            "id": UUID().uuidString, "kind": "user", "name": "你", "speaker": "user", "text": waiting,
                            "time": now,
                        ])
                        waiting = ""
                    }
                    record["lines"] = lines
                    try save(record)
                    #if os(iOS)
                        app.external.startOrUpdateProgress(
                            kind: .group,
                            accentHex: accentHex,
                            state: .init(
                                title: String(topic.prefix(40)),
                                subtitle: "\(speakerName) 已发言 (\(turn + 1)/8)",
                                detail: ExternalCompanion.snippet(text),
                                avatarFile: avatarFiles[speakerID] ?? nil,
                                step: turn + 1,
                                totalSteps: 8,
                                progress: Double(turn + 1) / 8.0,
                                completed: false))
                    #endif
                }
                record["status"] = "completed"
                #if os(iOS)
                    app.external.completeProgress(
                        kind: .group,
                        accentHex: accentHex,
                        state: .init(
                            title: String(topic.prefix(40)),
                            subtitle: "一起聊天已完成",
                            detail: ExternalCompanion.snippet(lastLine),
                            avatarFile: avatarFiles[lastSpeakerID] ?? nil,
                            step: 8,
                            totalSteps: 8,
                            progress: 1,
                            completed: true),
                        dismissAfter: 20)
                #endif
            } catch {
                record["status"] = Task.isCancelled ? "cancelled" : "failed"
                #if os(iOS)
                    app.external.endProgress(kind: .group)
                #endif
                if !Task.isCancelled { app.failure = error.localizedDescription }
            }
            if !lines.isEmpty {
                record["ended"] = now
                do {
                    try save(record)
                    app.sync.scheduleMutationSync(app: app)
                } catch { app.failure = error.localizedDescription }
            } else {
                current = ""
            }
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
            "source": "multi-chat:" + current, "characterId": pack.identity, "text": "共同互动（" + names + "）：" + text,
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
    @State private var comment = ""
    @State private var summary = ""
    @State private var removing = false
    @State private var recipient: JSON?
    private var groups: GroupChats { app.groups }
    var body: some View {
        List {
            if groups.current.isEmpty {
                Section("选择 2–4 位角色，按选择顺序发言") {
                    ForEach(app.characters) { pack in
                        Button {
                            if selected.contains(pack.id) {
                                selected.removeAll { $0 == pack.id }
                            } else if selected.count < 4 {
                                selected.append(pack.id)
                            }
                        } label: {
                            HStack {
                                Text(pack.name + " " + pack.version)
                                Spacer()
                                if let index = selected.firstIndex(of: pack.id) { Text(String(index + 1)) }
                            }
                        }
                    }
                    TextField("话题", text: $topic)
                    Button("开始聊天（调用 8 次模型）") {
                        let packs = selected.compactMap { id in app.characters.first { $0.id == id } }
                        groups.start(packs, topic: topic.trimmingCharacters(in: .whitespacesAndNewlines), app: app)
                    }.disabled(selected.count < 2 || topic.isEmpty || !app.service.enabled)
                    if !app.service.enabled { Route(page: .model) }
                }
                Section("共同记录") {
                    ForEach(groups.records.indices, id: \.self) { i in
                        let row = groups.records[i]
                        Button(row.string("topic")) {
                            groups.current = row.string("id")
                            summary = row.string("candidate")
                        }
                    }
                }
            } else {
                if groups.task != nil {
                    Section {
                        ProgressView("正在生成")
                        if groups.selected?.string("status") == "active" {
                            TextField("在这句之后插话", text: $comment)
                            Button(groups.waiting.isEmpty ? "插话" : "已排队") {
                                groups.waiting = String(comment.prefix(500))
                                comment = ""
                            }.disabled(comment.isEmpty || !groups.waiting.isEmpty)
                        }
                        Button("停止生成", role: .destructive) { groups.task?.cancel() }
                    }
                } else {
                    Button("返回共同记录") {
                        groups.current = ""
                        summary = ""
                        comment = ""
                    }
                }
                if let row = groups.selected { history(row) }
            }
        }.onAppear { do { try groups.load() } catch { app.failure = error.localizedDescription } }
            .onChange(of: groups.selected?.string("candidate")) { _, value in summary = value ?? "" }
            .confirmationDialog("删除这场共同记录？", isPresented: $removing) {
                Button("确认删除", role: .destructive) {
                    do { try groups.remove(app: app) } catch { app.failure = error.localizedDescription }
                }
            }
            .confirmationDialog(
                "确认写入角色长期记忆？", isPresented: Binding(get: { recipient != nil }, set: { if !$0 { recipient = nil } }),
                presenting: recipient
            ) { person in
                Button("写入" + person.string("name") + "的记忆") {
                    do { try groups.remember(summary, for: person, app: app) } catch {
                        app.failure = error.localizedDescription
                    }
                }
            }
    }
    @ViewBuilder private func history(_ row: JSON) -> some View {
        let lines = row.rows("lines")
        let people = row.rows("participants")
        let confirmed = row["confirmed"] as? [String] ?? []
        Section(row.string("topic")) {
            if lines.isEmpty {
                Text("等待角色开始讨论…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(lines.indices, id: \.self) { i in
                VStack(alignment: .leading) {
                    Text(lines[i].string("name")).font(.caption).foregroundStyle(.secondary)
                    Text(lines[i].string("text"))
                }
            }
        }
        if groups.task == nil {
            Section("共同记忆") {
                TextField("手填或生成摘要", text: $summary, axis: .vertical).disabled(!confirmed.isEmpty)
                if confirmed.isEmpty { Button("用模型生成摘要") { groups.summarize(row, app: app) } }
                ForEach(people.indices, id: \.self) { i in
                    let person = people[i]
                    let done = confirmed.contains(person.string("characterId"))
                    Button(person.string("name") + (done ? "（已写入）" : " - 写入长期记忆")) { recipient = person }.disabled(
                        done || summary.isEmpty)
                }
            }
            Button("删除共同记录", role: .destructive) { removing = true }
        }
    }
}
