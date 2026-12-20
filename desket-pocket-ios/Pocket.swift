import SwiftUI

enum Page: String, Hashable, CaseIterable {
    case home = "我的空间"
    case stage = "陪伴"
    case chats = "聊天"
    case characters = "角色库"
    case manage = "管理"
    case resources = "资源包"
    case settings = "设置"
    case model = "链接与模型"
    case menu = "陪伴菜单"
    case wardrobe = "衣柜"
    case memory = "记忆总结"
    case events = "重要事件"
    case book = "个人世界书"
    case groups = "一起聊天"
    case direct = "对话"
    case relations = "人物关系"
    case profile = "角色档案"
    case preferences = "角色设置"
    case sessions = "会话管理"
    var symbol: String {
        switch self {
        case .home: "house"
        case .stage: "heart"
        case .chats, .direct: "bubble.left.and.bubble.right"
        case .characters: "person.2"
        case .manage: "square.grid.2x2"
        case .resources: "shippingbox"
        case .settings: "gearshape"
        case .model: "link"
        case .menu: "ellipsis.circle"
        case .relations: "person.2.wave.2"
        case .wardrobe: "tshirt"
        case .memory: "brain.head.profile"
        case .events: "calendar"
        case .book: "books.vertical"
        case .groups: "person.3"
        case .profile: "person.text.rectangle"
        case .preferences: "slider.horizontal.3"
        case .sessions: "bubble.left"
        }
    }
}

@Observable final class Pocket {
    var tab: Page = .home
    var paths: [Page: [Page]] = [:]
    var path: [Page] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }
    var showingWardrobe = false
    var showingConversation = false
    var homePortraitVisible = true
    var importing = false
    var preview: PackageLibrary.Preview?
    var failure: String?
    var packages: [ResourcePack] = []
    var current: ResourcePack?
    var textures: Textures?
    var player = Player()
    var view: JSON = [:]
    var busy = false
    var draft = ""
    var action = ""
    var sending = ""
    var streaming = ""
    var service = ModelService.load()
    #if os(iOS)
        let external = ExternalCompanion()
        func updateWidget() {
            let enabled = UserDefaults.standard.bool(forKey: "widgetSharing")
            do { try external.publish(current, view: view, enabled: enabled) } catch {
                failure = error.localizedDescription
            }
        }
    #endif
    let effects = CompanionEffects()
    let groups = GroupChats()
    private var textOnly = false
    private var drafts: [String: (String, String)] = [:]
    private var draftKey: String { view.object("character").string("id") + "/" + view.object("session").string("id") }

    func draftPreview(character: String, session: String) -> String? {
        let key = character + "/" + session
        guard let (text, action) = key == draftKey ? (draft, self.action) : drafts[key] else { return nil }
        let preview = [text, action].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? nil : preview
    }

    // Only one independent conversation sheet can own the inactive character's drafts.
    func transferDrafts(for character: String, to recipient: Pocket) {
        let prefix = character + "/"
        for key in drafts.keys.filter({ $0.hasPrefix(prefix) }) {
            recipient.drafts[key] = drafts.removeValue(forKey: key)
        }
        if draftKey.hasPrefix(prefix) { recipient.drafts[draftKey] = (draft, action) }
    }
    private var core: PocketCore?
    private var foreground = true
    private var previousMessageID = ""
    private var connected = true
    private let root = URL.applicationSupportDirectory.appendingPathComponent("Pocket")
    private var library: PackageLibrary { PackageLibrary(root: root.appendingPathComponent("Packages")) }
    var characters: [ResourcePack] { packages.filter { !$0.isCollection } }
    var page: Page { path.last ?? tab }
    var bubble: String { streaming.isEmpty ? view.string("status") : streaming }

    func load() {
        do {
            packages = try library.installed()
            let active = UserDefaults.standard.string(forKey: "activePack")
            if let pack = characters.first(where: { $0.id == active }) { start(pack, show: false) }
        } catch { failure = error.localizedDescription }
        #if os(iOS)
            if current == nil {
                external.restore(for: nil)
                updateWidget()
            }
        #endif
    }

    func open(_ page: Page, chat: Bool = false) {
        if page == .wardrobe {
            if !showingWardrobe && command("wardrobe.open") { showingWardrobe = true }
            return
        }
        if [.home, .stage, .chats, .characters, .manage].contains(page) {
            paths[page] = []
            tab = page
            showingConversation = page == .stage && chat
        } else {
            path.append(page)
        }
    }

    func importPackage(_ url: URL) {
        guard !busy else { return }
        busy = true
        let library = library
        Task {
            defer {
                busy = false
                syncActivity()
            }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try library.preview(url)
                }.value
            } catch { failure = error.localizedDescription }
        }
    }

    func install(_ item: PackageLibrary.Preview) {
        defer {
            item.discard()
            preview = nil
        }
        do {
            let pack = try library.install(item)
            packages = try library.installed()
            if pack.isCollection {
                reloadCollection()
                open(.manage)
                open(.resources)
            } else {
                open(.characters)
            }
        } catch { failure = error.localizedDescription }
    }

    func uninstall(_ item: ResourcePack) {
        guard !busy else { return }
        if current?.id == item.id && !stop() { return }
        do {
            try FileManager.default.removeItem(at: item.folder)
            packages.removeAll { $0.id == item.id }
            if item.isCollection { reloadCollection() }
        } catch { failure = error.localizedDescription }
    }

    private(set) var collectionRevision = 0
    func collectionPack(for pack: ResourcePack) -> ResourcePack? {
        _ = collectionRevision
        let requested = pack.manifest.object("presentation").string("collectionId")
        let groups = Dictionary(grouping: packages.filter(\.isCollection), by: \.identity)
        let matches = groups.values.compactMap { versions in
            versions.first { $0.id == UserDefaults.standard.string(forKey: "version." + $0.identity) } ?? versions.first
        }.filter { group in
            requested.isEmpty
                ? group.manifest.rows("members").contains { $0.string("characterId") == pack.identity }
                : requested == group.identity
        }
        return matches.count == 1 ? matches.first : nil
    }

    func collection(for pack: ResourcePack) throws -> JSON? {
        guard let group = collectionPack(for: pack) else { return nil }
        return try group.collection(
            enabled: !UserDefaults.standard.bool(forKey: "disabled." + group.identity),
            spoilers: UserDefaults.standard.bool(forKey: "spoilers." + group.identity))
    }

    func reloadCollection() {
        collectionRevision += 1
        guard let current else { return }
        do {
            let data: Any = try collection(for: current) as Any? ?? NSNull()
            command("collection.reload", ["group": data])
        } catch { failure = error.localizedDescription }
    }

    func profile(_ pack: ResourcePack) -> URL {
        root.appendingPathComponent("pocket-profile-" + pack.identity + ".json")
    }
    func save(_ reply: PocketCore.Reply, for pack: ResourcePack) throws {
        if let data = reply.save {
            try JSONSerialization.data(withJSONObject: data).write(to: profile(pack), options: .atomic)
        }
    }

    private func switchDraft(from old: JSON, to next: JSON) {
        let a = old.object("character").string("id") + "/" + old.object("session").string("id")
        let b = next.object("character").string("id") + "/" + next.object("session").string("id")
        guard a != b else { return }
        if a != "/" { drafts[a] = (draft, action) }
        (draft, action) = drafts.removeValue(forKey: b) ?? ("", "")
    }

    func start(_ pack: ResourcePack, show: Bool = true, textOnly: Bool = false) {
        guard !busy else { return }
        if current?.id == pack.id {
            if show { open(.stage) }
            return
        }
        if current != nil && !command("runtime.save") { return }
        do {
            guard let resources = Bundle.main.resourceURL else { throw PocketError("未找到 Core 资源") }
            let candidate = try PocketCore(resources: resources)
            var documents = try pack.documents()
            documents["collection"] = try collection(for: pack)
            var params: JSON = [
                "instanceId": UUID().uuidString, "assetRevision": pack.id, "pack": documents,
                "modelSettings": service.settings,
            ]
            if FileManager.default.fileExists(atPath: profile(pack).path) {
                params["saved"] = try Data(contentsOf: profile(pack)).object()
            }
            params["textOnly"] = textOnly
            let reply = try candidate.call("runtime.start", params)
            var next = Player()
            let images = Textures(pack, documents)
            try next.apply(reply.events) { images.image($0) != nil }
            guard textOnly || !next.frame.isEmpty else { throw PocketError("角色没有首帧") }
            try save(reply, for: pack)
            self.textOnly = textOnly
            switchDraft(from: view, to: reply.view)
            paths.removeAll()
            showingConversation = false
            current = pack
            textures = images
            player = next
            view = reply.view
            core = candidate
            if textOnly { return }
            #if os(iOS)
                external.restore(for: pack)
                updateWidget()
            #endif
            effects.prepare(pack)
            refreshReminders()
            connected = true
            UserDefaults.standard.set(pack.id, forKey: "activePack")
            if show { open(.stage) }
        } catch { failure = error.localizedDescription }
    }

    @discardableResult func stop() -> Bool {
        guard !busy, command("runtime.save") else { return false }
        core = nil
        effects.prepare(nil)
        effects.schedule([:], force: true) { [weak self] in self?.failure = $0 }
        switchDraft(from: view, to: [:])
        paths.removeAll()
        current = nil
        textures = nil
        player = Player()
        view = [:]
        UserDefaults.standard.removeObject(forKey: "activePack")
        #if os(iOS)
            external.end()
            updateWidget()
        #endif
        open(.home)
        return true
    }

    private func publish(_ reply: PocketCore.Reply) throws {
        guard let current, let textures else { return }
        var next = player
        do { try next.apply(reply.events) { textures.image($0) != nil } } catch {
            guard let core else { throw error }
            try next.apply(core.call("presentation.resync").events) { textures.image($0) != nil }
        }
        try save(reply, for: current)
        let spoke = reply.view.string("replyId") != view.string("replyId")
        switchDraft(from: view, to: reply.view)
        player = next
        view = reply.view
        if !textOnly {
            refreshReminders()
            #if os(iOS)
                updateWidget()
            #endif
        }
        if !textOnly && spoke && foreground {
            effects.speak(
                view.string("status"), expression: player.frame.object("nativeAnimation").object("expression"))
        }
        if !view.string("notice").isEmpty { failure = view.string("notice") }
    }

    @discardableResult func command(_ name: String, _ params: JSON = [:]) -> Bool {
        guard !busy, let core else { return false }
        do {
            let reply = try core.call(name, params)
            if let body = reply.transport {
                busy = true
                Task {
                    defer {
                        busy = false
                        streaming = ""
                        sending = ""
                        syncActivity()
                    }
                    let result: JSON
                    do {
                        let response = try await service.request(body) { text in self.streaming = try core.delta(text) }
                        result = ["body": response]
                    } catch { result = ["error": error.localizedDescription] }
                    do {
                        let final = try core.finish(result)
                        try publish(final)
                        if name == "chat.send" { clearSentMessage(final) }
                    } catch { failure = error.localizedDescription }
                }
            } else {
                try publish(reply)
                if name == "chat.send" { clearSentMessage(reply) }
            }
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    func assist(_ kind: Assistance) async throws -> [String] {
        guard !busy, foreground, let core, service.enabled else { throw PocketError("当前无法使用对话辅助") }
        let prefix = kind == .complete ? draft : ""
        var params: JSON = [
            "kind": kind.rawValue, "sessionId": view.object("session").string("id"), "prefix": prefix,
            "settings": [kind.rawValue: ["enabled": true, "model": ""] as JSON],
        ]
        let prepared = try core.call("assist.prepare", params).view
        busy = true
        defer {
            busy = false
            syncActivity()
        }
        let response = try await service.request(prepared.object("body")) { _ in }
        try Task.checkCancellation()
        guard foreground, self.core === core else { throw PocketError("会话已切换") }
        params["revision"] = prepared.string("revision")
        params["response"] = response
        let answer = try core.call("assist.finish", params)
        switch kind {
        case .title:
            try publish(answer)
            return []
        case .suggest: return answer.view["suggestions"] as? [String] ?? []
        case .complete:
            let suffix = answer.view.string("suffix")
            guard !suffix.isEmpty else { throw PocketError("当前草稿没有可补充的内容") }
            return [suffix]
        }
    }

    func send() {
        guard !busy else { return }
        previousMessageID = view.rows("messages").last?.string("id") ?? ""
        sending = draft
        command("chat.send", ["text": draft, "action": action, "textOnly": textOnly || page == .direct])
        if !busy { sending = "" }
    }
    private func clearSentMessage(_ reply: PocketCore.Reply) {
        if let last = reply.view.rows("messages").last, last.string("role") == "assistant",
            last.string("id") != previousMessageID, reply.save != nil
        {
            draft = ""
            action = ""
        }
    }
    func touch(_ point: CGPoint) { command("role.touch", ["x": point.x, "y": point.y]) }
    func refreshReminders(force: Bool = false) {
        effects.schedule(view, force: force) { [weak self] in self?.failure = $0 }
    }
    func activity(_ active: Bool) {
        #if os(iOS)
            if active && !textOnly { external.restore(for: current) }
        #endif
        foreground = active
        if !active { effects.stopVoice() }
        syncActivity()
    }
    private func syncActivity() {
        guard !busy, core != nil, foreground != connected else { return }
        if command("runtime.activity", ["active": foreground]) { connected = foreground }
    }
}
