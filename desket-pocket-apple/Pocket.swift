import SwiftUI

enum Page: String, Hashable, CaseIterable {
    case home = "我的空间"
    case stage = "陪伴"
    case chats = "聊天"
    case characters = "角色库"
    case manage = "管理"
    case resources = "资源包"
    case settings = "设置"
    case model = "AI 聊天服务"
    case assist = "对话辅助"
    case care = "主动消息发送"
    case sync = "设备同步"
    case usage = "使用统计"
    case feedback = "日志与诊断"
    case changelog = "更新日志"
    case about = "关于 Desket Pocket"
    case menu = "陪伴菜单"
    case wardrobe = "衣柜"
    case memory = "长期记忆"
    case events = "重要日程"
    case book = "背景资料"
    case groups = "群聊"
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
        case .assist: "sparkles"
        case .care: "heart.text.square"
        case .sync: "laptopcomputer.and.iphone"
        case .usage: "chart.bar.xaxis"
        case .feedback: "stethoscope"
        case .changelog: "clock.arrow.circlepath"
        case .about: "info.circle"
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
    var previousTab: Page = .home
    var paths: [Page: [Page]] = [:]
    var path: [Page] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }
    var showingWardrobe = false
    var showingConversation = false
    var homePortraitVisible = true
    var brandIntroReplayToken = 0
    var importing = false
    var preview: PackageLibrary.Preview?
    var publisherPreview: PublisherKey?
    var publishers: [PublisherKey] = []
    var pendingPackages: [String] = []
    var signatures: [String: SignatureStatus] = [:]
    private var trustRefreshVersion = 0
    var failure: String?
    var packages: [ResourcePack] = []
    var current: ResourcePack?
    var textures: Textures?
    var player = Player()
    var view: JSON = [:]
    var busy = false
    var initializing = UserDefaults.standard.string(forKey: "activePack") != nil
    var draft = ""
    var action = ""
    var sending = ""
    var canSendMessage: Bool { !busy || !sending.isEmpty }
    @ObservationIgnored private var collectionTask: Task<Void, Never>?
    @ObservationIgnored private var transportTask: Task<Void, Never>?
    private var sendRevision = 0
    private var autoTitleSession: String?
    var streaming = ""
    var service = ModelService.load()
    let reality = PocketReality()
    var savingModel = false
    var assistSettings = AssistSettings.load()
    var suggestedReplies: [String] = []
    var draftCompletion = ""
    var inspectedPack: ResourcePack?
    var inspectedView: JSON = [:]
    private(set) var recentIssues: [String] = []
    var themeAccent = ThemeAccentStore.load()

    var themeAccentPair: ThemeAccentHexPair {
        ThemeAccentColorMath.resolvePair(for: themeAccent)
    }

    func themeAccentColor(for scheme: ColorScheme) -> Color {
        let pair = themeAccentPair
        return Color(accentHex: scheme == .dark ? pair.darkHex : pair.lightHex)
    }

    func themeAccentForegroundColor(for scheme: ColorScheme) -> Color {
        let pair = themeAccentPair
        let hex = scheme == .dark ? pair.darkHex : pair.lightHex
        let fg = ThemeAccentColorMath.readableForeground(on: hex)
        return Color(red: fg.r, green: fg.g, blue: fg.b)
    }

    func updateThemeAccent(_ next: ThemeAccentSettings) {
        themeAccent = next
        ThemeAccentStore.save(next)
    }

    #if os(iOS)
        let external = ExternalCompanion()
        func updateWidget() {
            let showMeters = UserDefaults.standard.object(forKey: "widgetShowMeters") as? Bool ?? true
            let tapAction = WidgetTapAction(rawValue: UserDefaults.standard.string(forKey: "widgetTapAction") ?? "") ?? .quickChat
            let avatarMode = WidgetAvatarMode(rawValue: UserDefaults.standard.string(forKey: "widgetAvatarMode") ?? "") ?? .bust
            external.publish(current, view: view, showMeters: showMeters, tapAction: tapAction,
                             avatarMode: avatarMode, sampled: player.widgetFrame(), textures: textures) { [weak self] error in
                self?.failure = error.localizedDescription
            }
        }
    #endif

    let effects = CompanionEffects()
    let groups = GroupChats()
    let sync = SyncManager()
    let deviceEvents = DeviceEvents()
    let receiver = PocketListener()
    var hasSyncGroup: Bool { sync.paired || !receiver.devices.isEmpty }
    var uniqueIncomingDevices: [String] {
        receiver.devices.filter { id in
            let pin = PocketGroup.shared.link(id)
            return pin.isEmpty || !sync.coordinator.store.contains(pin)
        }
    }
    func isOutboundDeviceOnline(_ id: String) -> Bool {
        if sync.memberOnline(id) { return true }
        let fp = id == "peer" ? sync.coordinator.store.serverFingerprint : id
        return !fp.isEmpty && receiver.connectedDevices.contains { PocketGroup.shared.link($0) == fp }
    }
    func isOutboundDeviceRealtime(_ id: String) -> Bool {
        if sync.memberRealtime(id) { return true }
        let fp = id == "peer" ? sync.coordinator.store.serverFingerprint : id
        return !fp.isEmpty && receiver.connectedDevices.contains { PocketGroup.shared.link($0) == fp }
    }
    var syncTotalCount: Int { sync.devices.count + uniqueIncomingDevices.count }
    var syncOnlineCount: Int {
        sync.devices.filter { isOutboundDeviceOnline($0) }.count +
        uniqueIncomingDevices.filter { receiver.connectedDevices.contains($0) }.count
    }
    var syncRealtime: Bool { sync.realtimeCount > 0 || !receiver.connectedDevices.isEmpty }

    func forgetDevice(outboundID: String? = nil, incomingID: String? = nil) async {
        guard !busy else { return }
        var pin = ""
        if let outboundID {
            pin = await sync.notifyAndForgetMember(outboundID, notify: true)
        }
        let inPin = await receiver.notifyAndForget(owner: incomingID, pin: pin.isEmpty ? nil : pin, notify: true)
        if pin.isEmpty { pin = inPin }
        if outboundID == nil && !pin.isEmpty && sync.coordinator.store.contains(pin) {
            _ = await sync.notifyAndForgetMember(pin, notify: true)
        }
        if !pin.isEmpty {
            PocketGroup.shared.forget(pin)
        }
        PocketGroup.shared.resetIfEmpty()
        sync.reloadFromStore()
        sync.message = "已将设备移出设备组"
        if receiver.active { receiver.changed() }
        receiver.restart(app: self)
        sync.restartSchedulers(app: self)
        if sync.automaticReady { sync.scheduleMutationSync(immediate: true, app: self) }
    }

    func handleRemoteRemoval(pin: String, owner: String = "") {
        Task {
            if !pin.isEmpty && sync.coordinator.store.contains(pin) {
                _ = await sync.notifyAndForgetMember(pin, notify: false)
            }
            _ = await receiver.notifyAndForget(owner: owner.isEmpty ? nil : owner, pin: pin.isEmpty ? nil : pin, notify: false)
            if !pin.isEmpty {
                PocketGroup.shared.removeLocally(pin)
            }
            PocketGroup.shared.resetIfEmpty()
            sync.reloadFromStore()
            sync.message = "对方设备已将本机移出设备组"
            receiver.restart(app: self)
            sync.restartSchedulers(app: self)
        }
    }
    let care = ProactiveCareScheduler()
    private let suggestionCache = SuggestionCache()
    private var suggestTask: Task<Void, Never>?
    private var completeTask: Task<Void, Never>?
    private var textOnly = false
    @ObservationIgnored private var messageTask: Task<Void, Never>?
    private var drafts: [String: (String, String)] = [:]
    private var draftKey: String { view.object("character").string("id") + "/" + view.object("session").string("id") }

    func draftPreview(character: String, session: String) -> String? {
        let key = character + "/" + session
        guard let (text, action) = key == draftKey ? (draft, self.action) : drafts[key] else { return nil }
        let preview = [text, action].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? nil : preview
    }

    func transferDrafts(for character: String, to recipient: Pocket) {
        let prefix = character + "/"
        for key in drafts.keys.filter({ $0.hasPrefix(prefix) }) {
            recipient.drafts[key] = drafts.removeValue(forKey: key)
        }
        if draftKey.hasPrefix(prefix) { recipient.drafts[draftKey] = (draft, action) }
    }

    private var core: PocketCore?
    private(set) var foreground = true
    private var previousMessageID = ""
    private var connected = true
    private let root = URL.applicationSupportDirectory.appendingPathComponent("Pocket")
    var packageLibrary: PackageLibrary { PackageLibrary(root: root.appendingPathComponent("Packages")) }
    var characters: [ResourcePack] { packages.filter { !$0.isCollection } }
    var page: Page { path.last ?? tab }
    var bubble: String { streaming.isEmpty ? view.string("status") : streaming }
    var activePalette: ConversationPalette? {
        guard let current, let group = collectionPack(for: current) else { return nil }
        return ConversationPalette.from(collection: group)
    }

    func recordIssue(_ method: String, error: Error) {
        let raw = error.localizedDescription
        let status: String
        if let range = raw.range(of: "HTTP [1-5][0-9]{2}", options: .regularExpression) {
            status = String(raw[range])
        } else {
            status = String(describing: type(of: error))
        }
        let text = raw.lowercased()
        let cancelled = text.contains("取消") || (error as NSError).code == NSURLErrorCancelled
        let timeout = text.contains("超时") || (error as NSError).code == NSURLErrorTimedOut
        DiagnosticLogger.shared.error(
            module: "pocket.runtime",
            code: method,
            error: error,
            status: cancelled ? .cancelled : .failed,
            details: ["status": status, "outcome": cancelled ? "cancelled" : (timeout ? "timeout" : "failed")]
        )
        let stamp = Date().formatted(date: .omitted, time: .standard)
        let sanitized = "\(stamp) | \(method) | \(status)"
        recentIssues.append(sanitized)
        if recentIssues.count > 50 { recentIssues.removeFirst(recentIssues.count - 50) }
        let rawLine = "\(stamp) | \(method) | \(status) | \(raw.prefix(240))"
        rawRecentIssues.append(rawLine)
        if rawRecentIssues.count > 50 { rawRecentIssues.removeFirst(rawRecentIssues.count - 50) }
    }

    private(set) var rawRecentIssues: [String] = []

    func clearRecentIssues() {
        DiagnosticLogger.shared.clear()
        recentIssues.removeAll()
        rawRecentIssues.removeAll()
    }

    func recordSyncSuccess() {
        sync.reloadFromStore()
    }

    private struct LoadedStartup: @unchecked Sendable {
        let packages: [ResourcePack]
        let active: ResourcePack?
    }

    private struct ImportedChats: @unchecked Sendable {
        let reply: PocketCore.Reply
    }

    private struct PreparedStart: @unchecked Sendable {
        let core: PocketCore
        let reply: PocketCore.Reply
        let textures: Textures
        let player: Player
    }

    func load() {
        Task { await loadAsync() }
    }

    func loadAsync() async {
        defer { initializing = false }
        let library = packageLibrary
        let activeID = UserDefaults.standard.string(forKey: "activePack")
        async let syncRefresh: Void = sync.reloadFromStoreAsync()
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let installed = try library.installed()
                let active = activeID.flatMap { id in installed.first { !$0.isCollection && $0.id == id } }
                return LoadedStartup(packages: installed, active: active)
            }.value
            packages = loaded.packages
            refreshPackageTrust()
            if let pack = loaded.active {
                await startAsync(pack, show: false)
            }
        } catch {
            failure = error.localizedDescription
            recordIssue("app.load", error: error)
        }
        await syncRefresh
        #if os(iOS)
            if current == nil {
                external.restore()
                updateWidget()
            }
        #endif
        sync.startMonitoring(app: self)
        if !textOnly {
            receiver.restart(app: self)
            NotificationCoordinator.shared.onOpenChat = { [weak self] in
                guard let self else { return }
                if self.current != nil { self.open(.stage, chat: true) } else { self.open(.home) }
            }
            NotificationCoordinator.shared.onQuickReply = { [weak self] text in
                self?.sendQuickReply(text)
            }
        }
    }

    func reloadPackagesFromDisk() {
        do {
            packages = try packageLibrary.installed()
            refreshPackageTrust()
            reloadCollection()
        } catch {
            failure = error.localizedDescription
        }
    }

    func open(_ page: Page, chat: Bool = false) {
        if page == .wardrobe {
            if !showingWardrobe && command("wardrobe.open") { showingWardrobe = true }
            return
        }
        if [.home, .stage, .chats, .characters, .manage].contains(page) {
            clearInspection()
            if page == .stage && tab != .stage { previousTab = tab }
            paths[page] = []
            tab = page
            showingConversation = page == .stage && chat
        } else {
            path.append(page)
        }
    }

    func leaveStage() {
        showingConversation = false
        clearAssistSuggestions()
        let target = previousTab == .stage ? .home : previousTab
        tab = target
    }

    func inspect(_ pack: ResourcePack, open target: Page) {
        guard !busy else { return }
        if current?.id == pack.id {
            clearInspection()
            open(target)
            return
        }
        do {
            guard let resources = Bundle.main.resourceURL else { throw PocketError("未找到 Core 资源") }
            let tempCore = try PocketCore(resources: resources)
            var documents = try pack.documents()
            documents["collection"] = try collection(for: pack)
            let params: JSON = [
                "instanceId": "inspect-" + UUID().uuidString,
                "assetRevision": pack.id,
                "pack": documents,
                "modelSettings": service.settings,
                "textOnly": true,
            ]
            let reply = try tempCore.start(params, file: profile(pack), owner: pack.identity)
            inspectedPack = pack
            inspectedView = reply.view
            open(target)
        } catch {
            failure = error.localizedDescription
            recordIssue("character.inspect", error: error)
        }
    }

    @discardableResult func updateCharacterSettings(_ method: String, _ values: JSON) -> Bool {
        guard !busy else { return false }
        guard let pack = inspectedPack else { return command(method, values) }
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            guard let resources = Bundle.main.resourceURL else { throw PocketError("未找到 Core 资源") }
            let tempCore = try PocketCore(resources: resources)
            var documents = try pack.documents()
            documents["collection"] = try collection(for: pack)
            let params: JSON = [
                "instanceId": "pref-" + UUID().uuidString,
                "assetRevision": pack.id,
                "pack": documents,
                "modelSettings": service.settings,
                "textOnly": true,
            ]
            _ = try tempCore.start(params, file: profile(pack), owner: pack.identity)
            let reply = try tempCore.call(method, values)
            inspectedView = reply.view
            if method == "character.preferences" {
                if receiver.active { receiver.changed() }
                sync.scheduleMutationSync(immediate: true, app: self)
            }
            DiagnosticLogger.shared.info(
                module: "core.command", code: "core.command.succeeded", category: .business,
                details: ["method": method, "durationMs": Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)])
            return true
        } catch {
            DiagnosticLogger.shared.error(module: "core.command", code: "core.command.failed", error: error, details: ["method": method, "outcome": "failed"])
            failure = error.localizedDescription
            recordIssue("inspect.preferences", error: error)
            return false
        }
    }

    func clearInspection() {
        inspectedPack = nil
        inspectedView = [:]
    }

    func importPackage(_ url: URL) {
        guard !busy else { return }
        failure = nil
        busy = true
        let library = packageLibrary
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
            } catch {
                failure = error.localizedDescription
                recordIssue("package.preview", error: error)
            }
        }
    }

    func refreshPackageTrust() {
        trustRefreshVersion += 1
        let version = trustRefreshVersion
        let library = packageLibrary
        let snapshot = packages
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    (try library.trustedPublishers(), try library.pendingKeys(),
                     Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, library.signatureStatus($0)) }))
                }.value
                guard version == trustRefreshVersion else { return }
                (publishers, pendingPackages, signatures) = result
            } catch {
                guard version == trustRefreshVersion else { return }
                failure = error.localizedDescription
            }
        }
    }

    func importPending(_ id: String) {
        do { importPackage(try packageLibrary.pendingFile(id)) }
        catch { failure = error.localizedDescription }
    }

    func ignorePending(_ id: String) {
        do { try packageLibrary.ignorePending(id); refreshPackageTrust() }
        catch { failure = error.localizedDescription }
    }

    func importPublisher(_ url: URL, previewToken: String? = nil) {
        guard !busy else { return }
        failure = nil
        busy = true
        let library = packageLibrary
        let item = preview
        Task {
            defer { busy = false; syncActivity() }
            do {
                let result = try await Task.detached(priority: .userInitiated) { () throws -> (PublisherKey, PackageLibrary.Preview?) in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let bytes = try handle.read(upToCount: 16_385) ?? Data()
                    guard bytes.count < 16_385 else { throw packageError("公钥文件过大") }
                    let key = try PublisherKey(bytes)
                    if let previewToken {
                        guard let item, item.token == previewToken else { throw packageError("请重新预览资源包") }
                        return (key, try library.supplyKey(item, key: key))
                    }
                    return (key, nil)
                }.value
                let (key, updated) = result
                if let previewToken {
                    guard preview?.token == previewToken else { return }
                    preview = updated
                } else { publisherPreview = key }
            } catch { failure = error.localizedDescription }
        }
    }

    func trustPublisher(_ key: PublisherKey) {
        do {
            guard publisherPreview == key else { throw packageError("请重新核对公钥") }
            try packageLibrary.trustPublisher(key)
            publisherPreview = nil
            refreshPackageTrust()
        } catch { failure = error.localizedDescription }
    }

    func revokePublisher(_ key: PublisherKey) {
        guard !busy else { return }
        if current != nil && !stop() { return }
        do {
            try packageLibrary.revokePublisher(key.keyID)
            clearInspection()
            refreshPackageTrust()
            reloadCollection()
        } catch { failure = error.localizedDescription }
    }

    func install(_ item: PackageLibrary.Preview, confirmed: Bool = false) {
        guard !busy, preview?.token == item.token else { return }
        failure = nil
        busy = true
        let library = packageLibrary
        Task {
            defer { busy = false; syncActivity() }
            do {
                let pack = try await Task.detached(priority: .userInitiated) {
                    try library.install(item, approval: confirmed ? item.token : nil)
                }.value
                guard preview?.token == item.token else { return }
                preview = nil
                packages = try library.installed()
                refreshPackageTrust()
                if receiver.active { receiver.changed() }
                sync.scheduleMutationSync(immediate: true, app: self)
                if pack.isCollection {
                    reloadCollection()
                    open(.manage)
                    open(.resources)
                } else {
                    open(.characters)
                }
            } catch {
                failure = error.localizedDescription
                recordIssue("package.install", error: error)
            }
        }
    }

    func uninstall(_ item: ResourcePack) {
        guard !busy else { return }
        if inspectedPack?.id == item.id { clearInspection() }
        if current?.id == item.id && !stop() { return }
        do {
            try packageLibrary.uninstall(item)
            packages.removeAll { $0.id == item.id }
            if item.isCollection { reloadCollection() }
        } catch {
            failure = error.localizedDescription
            recordIssue("package.uninstall", error: error)
        }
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

    private func switchDraft(from old: JSON, to next: JSON) {
        let a = old.object("character").string("id") + "/" + old.object("session").string("id")
        let b = next.object("character").string("id") + "/" + next.object("session").string("id")
        guard a != b else { return }
        if a != "/" { drafts[a] = (draft, action) }
        (draft, action) = drafts.removeValue(forKey: b) ?? ("", "")
        clearAssistSuggestions()
    }

    func start(_ pack: ResourcePack, show: Bool = true, textOnly: Bool = false) {
        Task { await startAsync(pack, show: show, textOnly: textOnly) }
    }

    func startAsync(_ pack: ResourcePack, show: Bool = true, textOnly: Bool = false) async {
        guard !busy else { return }
        if current?.id == pack.id {
            if show { open(.stage) }
            return
        }
        if current != nil && !command("runtime.save") { return }
        guard let resources = Bundle.main.resourceURL else {
            failure = "未找到 Core 资源"
            return
        }
        let groupPack = collectionPack(for: pack)
        let groupEnabled = groupPack.map { !UserDefaults.standard.bool(forKey: "disabled." + $0.identity) } ?? false
        let groupSpoilers = groupPack.map { UserDefaults.standard.bool(forKey: "spoilers." + $0.identity) } ?? false
        let profileURL = profile(pack)
        let modelSettings = service.settings
        let instanceID = UUID().uuidString

        busy = true
        defer { busy = false }
        do {
            let prepared = try await Task.detached(priority: .userInitiated) {
                let candidate = try PocketCore(resources: resources)
                var documents = try pack.documents()
                if let groupPack {
                    documents["collection"] = try groupPack.collection(enabled: groupEnabled, spoilers: groupSpoilers)
                } else {
                    documents["collection"] = nil
                }
                let params: JSON = [
                    "instanceId": instanceID, "assetRevision": pack.id, "pack": documents,
                    "modelSettings": modelSettings, "textOnly": textOnly,
                ]
                let reply = try candidate.start(params, file: profileURL, owner: pack.identity)
                var next = Player()
                let images = Textures(pack, documents)
                try next.apply(reply.events) { images.image($0) != nil }
                guard textOnly || !next.frame.isEmpty else { throw PocketError("角色没有首帧") }
                return PreparedStart(core: candidate, reply: reply, textures: images, player: next)
            }.value

            self.textOnly = textOnly
            clearInspection()
            switchDraft(from: view, to: prepared.reply.view)
            paths.removeAll()
            showingConversation = false
            current = pack
            textures = prepared.textures
            player = prepared.player
            view = prepared.reply.view
            core = prepared.core
            if textOnly { return }
            #if os(iOS)
                external.restore()
                updateWidget()
            #endif
            effects.prepare(pack)
            refreshReminders()
            care.schedule(app: self)
            connected = true
            UserDefaults.standard.set(pack.id, forKey: "activePack")
            if receiver.active { receiver.changed() }
            sync.scheduleMutationSync(immediate: true, app: self)
            if show { open(.stage) }
        } catch {
            failure = error.localizedDescription
            recordIssue("runtime.start", error: error)
        }
    }

    @discardableResult func stop() -> Bool {
        guard !busy, command("runtime.save") else { return false }
        core = nil
        care.stop()
        clearAssistSuggestions()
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
            updateWidget()
        #endif
        open(.home)
        return true
    }

    func syncNewMessage() {
        if receiver.active { receiver.changed(kind: "messages") }
        sync.scheduleMutationSync(immediate: true, kind: "messages", app: self)
    }

    private func scheduleMessage() {
        messageTask?.cancel()
        let next = view.object("nextMessage")
        let id = next.string("id")
        guard !id.isEmpty, let core else { return }
        messageTask = Task { [weak self, weak core] in
            let delay = max(0.001, next.number("due") / 1000 - Date().timeIntervalSince1970)
            do {
                try await Task.sleep(for: .seconds(delay))
                while self?.busy == true { try await Task.sleep(for: .milliseconds(100)) }
            } catch { return }
            guard !Task.isCancelled, let self, let core, self.core === core,
                  self.view.object("nextMessage").string("id") == id else { return }
            let visible = self.foreground && (self.showingConversation || self.page == .direct)
            if let result = self.callCore("chat.advance", ["id": id, "visible": visible]),
               result.rows("messages").last?.string("id") == id {
                self.syncNewMessage()
            }
        }
    }

    private func publish(_ reply: PocketCore.Reply) throws {
        guard current != nil, let textures else { return }
        let previousStoryKey = view.object("session").string("storyKey")
        var next = player
        do { try next.apply(reply.events) { textures.image($0) != nil } } catch {
            guard let core else { throw error }
            try next.apply(core.call("presentation.resync").events) { textures.image($0) != nil }
        }
        let spoke = reply.view.string("replyId") != view.string("replyId")
        switchDraft(from: view, to: reply.view)
        player = next
        view = reply.view
        let nextStoryKey = view.object("session").string("storyKey")
        if previousStoryKey != nextStoryKey {
            clearAssistSuggestions()
            if nextStoryKey.isEmpty { refreshAutoSuggestionsIfNeeded() }
        }
        scheduleMessage()
        if !textOnly {
            refreshReminders()
            care.schedule(app: self)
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

    private static let syncTriggeringCommands: Set<String> = [
        "memory.add", "memory.update", "memory.delete", "memory.extract", "memory.remember",
        "session.update", "event.save", "event.delete", "wardrobe.confirm", "role.action",
        "model.settings", "character.preferences", "book.save", "book.delete", "book.settings",
        "chat.send",
    ]

    @ObservationIgnored private var chatLiveTimer: Task<Void, Never>?
    @ObservationIgnored private var chatLivePack: ResourcePack?
    @ObservationIgnored private var chatLivePosted = false

    // Keep the instance busy until the entire file has been validated and committed.
    func importChats(_ file: String, owner: String) async -> Bool {
        guard !busy, let core, current?.identity == owner else { return false }
        busy = true
        defer { busy = false; syncActivity() }
        let method = "session.import"
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                ImportedChats(reply: try core.call(method, ["file": file]))
            }.value
            guard self.core === core else { return false }
            try publish(result.reply)
            DiagnosticLogger.shared.info(
                module: "core.command", code: "core.command.succeeded", category: .business,
                details: ["method": method, "durationMs": Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)])
            return true
        } catch {
            DiagnosticLogger.shared.error(module: "core.command", code: "core.command.failed", error: error, details: ["method": method, "outcome": "failed"])
            failure = error.localizedDescription
            return false
        }
    }

    func roleBackup(owner: String) async -> String? {
        guard !busy, let core, current?.identity == owner else { return nil }
        busy = true
        defer { busy = false; syncActivity() }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try core.call("backup.export").view.string("file") }.value
            return result
        } catch { failure = error.localizedDescription; return nil }
    }

    func restoreRoleBackup(_ file: String, owner: String) async -> Bool {
        guard !busy, let core, current?.identity == owner else { return false }
        busy = true
        defer { busy = false; syncActivity() }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try core.call("backup.restore", ["file": file]) }.value
            guard self.core === core else { return false }
            try publish(result)
            return true
        } catch { failure = error.localizedDescription; return false }
    }

    @discardableResult func command(_ name: String, _ params: JSON = [:]) -> Bool {
        guard !busy, let core else { return false }
        if name == "chat.send" {
            DiagnosticLogger.shared.info(module: "chat", code: "chat.send.started", category: .business, status: .started)
        }
        if name == "role.action", sync.automaticReady, sync.careActions, sync.memberOnline(sync.selection), sync.scopes.contains("care"), let current,
           let local = syncRead(scope: SyncScopeRef(kind: .care, characterID: current.identity, version: current.version).json) {
            busy = true
            Task {
                defer { busy = false }
                do {
                    let result = try await sync.settleCare(pack: current, action: params.string("action"), local: local)
                    guard self.core === core else { return }
                    try publish(core.call(name, params.merging(result) { _, new in new }))
                    if receiver.active { receiver.changed(kind: "care") }
                    if result.string("settledRevision").isEmpty {
                        sync.scheduleMutationSync(immediate: true, kind: "care", app: self)
                    } else {
                        sync.rememberCare(pack: current, result: result)
                        if sync.devices.count > 1 {
                            sync.scheduleMutationSync(immediate: true, kind: "care", app: self)
                        }
                    }
                } catch { failure = error.localizedDescription }
            }
            return true
        }
        do {
            DiagnosticLogger.shared.info(module: "core.command", code: "core.command.started", category: .business, status: .started, details: ["method": name])
            let turnStart = ProcessInfo.processInfo.systemUptime
            var input = params
            if name == "chat.send" { input["visible"] = foreground && (showingConversation || page == .direct) }
            let reply = try core.call(name, input)
            if reply.transport != nil || reply.deliveryMs != nil {
                let preparedMs = Int((ProcessInfo.processInfo.systemUptime - turnStart) * 1000)
                busy = true
                let charID = current?.identity ?? ""
                let isChatSend = name == "chat.send"
                let livePack = isChatSend ? current : nil
                let accentHex = activePalette?.accent?.hexString ?? themeAccentPair.darkHex
                #if os(iOS)
                    let bgTask = external.beginBackgroundWork("desket.\(name)")
                    let avatarFile = isChatSend ? external.prepareAvatarFile(for: livePack) : nil
                    if let livePack {
                        chatLivePack = livePack
                        chatLivePosted = false
                        chatLiveTimer?.cancel()
                        chatLiveTimer = Task { [weak self] in
                            guard let self else { return }
                            if self.foreground {
                                try? await Task.sleep(for: .milliseconds(1200))
                            }
                            guard !Task.isCancelled, self.chatLivePack?.id == livePack.id, !self.chatLivePosted else { return }
                            self.chatLivePosted = true
                            self.external.startOrUpdateProgress(
                                kind: .chat,
                                accentHex: accentHex,
                                state: .init(
                                    title: String(livePack.name.prefix(40)),
                                    subtitle: "",
                                    detail: ExternalCompanion.snippet(self.streaming),
                                    avatarFile: avatarFile,
                                    step: nil,
                                    totalSteps: nil,
                                    progress: nil,
                                    completed: false))
                        }
                    }
                #endif
                let ticket = sendRevision
                let transport = Task {
                    defer {
                        if !isChatSend || ticket == sendRevision {
                            busy = false
                            streaming = ""
                            sending = ""
                            if isChatSend { transportTask = nil }
                        }
                        #if os(iOS)
                            external.endBackgroundWork(bgTask)
                        #endif
                        syncActivity()
                    }
                    var reservation: JSON?
                    let previous = view.rows("messages").last?.string("id")
                    let target = service
                    @MainActor func checkTarget() throws {
                        guard (!isChatSend || ticket == sendRevision), self.core === core, self.service.enabled, self.service.base == target.base,
                              self.service.activeProviderID == target.activeProviderID,
                              self.service.model == target.model, self.service.wireProtocol == target.wireProtocol,
                              self.service.sampling == target.sampling
                        else { throw PocketError("模型设置已更新") }
                    }
                    let deadline = turnStart + 30
                    do {
                        var final = reply
                        var requests = 0
                        while let body = final.transport {
                            requests += 1
                            guard requests <= 2 else { throw PocketError("本轮查询次数已达上限") }
                            let result: JSON
                            do {
                                if requests == 1, let livePack {
                                    reservation = try await sync.reserve(pack: livePack, session: view.object("session").string("id"))
                                }
                                try Task.checkCancellation()
                                try checkTarget()
                                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                                guard remaining > 0 else { throw PocketError("等待回复超时") }
                                let response = try await target.requestWithDraft(body, character: charID, feature: name,
                                    timeout: remaining, contextChars: final.contextChars, turnStart: turnStart, preparedMs: preparedMs) { text in
                                    try checkTarget()
                                    let partial = try core.delta(text)
                                    if input.string("replySpeed") == "slow" { return !partial.isEmpty }
                                    self.streaming = partial
                                    #if os(iOS)
                                        if let livePack, self.chatLivePosted || !self.foreground {
                                            self.chatLivePosted = true
                                            self.external.startOrUpdateProgress(
                                                kind: .chat,
                                                accentHex: accentHex,
                                                state: .init(
                                                    title: String(livePack.name.prefix(40)),
                                                    subtitle: "",
                                                    detail: ExternalCompanion.snippet(partial),
                                                    avatarFile: avatarFile,
                                                    step: nil,
                                                    totalSteps: nil,
                                                    progress: nil,
                                                    completed: false),
                                                throttle: 0.9)
                                        }
                                    #endif
                                    return !partial.isEmpty
                                }
                                try Task.checkCancellation()
                                try checkTarget()
                                result = ["body": response]
                            } catch {
                                if isChatSend && ticket != sendRevision {
                                    result = ["superseded": true]
                                } else {
                                    recordIssue(name, error: error)
                                    result = ["error": error.localizedDescription, "httpStatus": (error as? ChatHTTPError)?.status ?? 0]
                                }
                            }
                            final = try core.finish(result)
                        }
                        if let delay = final.deliveryMs {
                            try? await Task.sleep(for: .milliseconds(delay))
                            let interrupted = Task.isCancelled || ticket != sendRevision || self.core !== core
                            final = try core.finish(interrupted ? ["superseded": true] : [:])
                        }
                        guard self.core === core else { throw PocketError("会话已切换") }
                        if isChatSend && ticket != sendRevision {
                            if let reservation { await sync.finishTurn(reservation, committed: false, app: self) }
                            return
                        }
                        try publish(final)
                        var synchronized = false
                        if let reservation {
                            synchronized = await sync.finishTurn(reservation, committed: previous != view.rows("messages").last?.string("id"), app: self)
                        }
                        if isChatSend && ticket != sendRevision { return }
                        if isChatSend {
                            postChatHooks()
                        }
                        #if os(iOS)
                            if let livePack {
                                chatLiveTimer?.cancel()
                                chatLiveTimer = nil
                                let shouldFinish = chatLivePosted || !foreground
                                chatLivePack = nil
                                chatLivePosted = false
                                let last = final.view.rows("messages").last
                                let replied = last?.string("role") == "assistant" && last?.string("id") != previousMessageID
                                if replied && shouldFinish {
                                    external.completeProgress(
                                        kind: .chat,
                                        accentHex: accentHex,
                                        state: .init(
                                            title: String(livePack.name.prefix(40)),
                                            subtitle: "",
                                            detail: ExternalCompanion.snippet(last?.string("text") ?? ""),
                                            avatarFile: avatarFile,
                                            step: nil,
                                            totalSteps: nil,
                                            progress: nil,
                                            completed: true),
                                        dismissAfter: 14)
                                } else if shouldFinish {
                                    external.endProgress(kind: .chat)
                                }
                            }
                        #endif
                        if Self.syncTriggeringCommands.contains(name) && (!textOnly || name == "chat.send") {
                            let kind = isChatSend ? "messages" : nil
                            if receiver.active { receiver.changed(kind: kind) }
                            if !synchronized || sync.devices.count > 1 {
                                sync.scheduleMutationSync(immediate: isChatSend || name == "role.action", kind: kind, app: self)
                            }
                        }
                    } catch {
                        if let reservation { await sync.finishTurn(reservation, committed: false, app: self) }
                        if isChatSend && ticket != sendRevision { return }
                        #if os(iOS)
                            if livePack != nil {
                                chatLiveTimer?.cancel()
                                chatLiveTimer = nil
                                chatLivePack = nil
                                if chatLivePosted { external.endProgress(kind: .chat) }
                                chatLivePosted = false
                            }
                        #endif
                        failure = error.localizedDescription
                        recordIssue(name + ".finish", error: error)
                    }
                }
                if isChatSend { transportTask = transport }
            } else {
                try publish(reply)
                if name == "chat.send" {
                    postChatHooks()
                }
                if Self.syncTriggeringCommands.contains(name) && (!textOnly || name == "chat.send") {
                    let hintKind: String? = switch name {
                    case "role.action": "care"
                    case "wardrobe.confirm": "wardrobe"
                    case "chat.send": "messages"
                    case "model.settings": "model"
                    case "character.preferences": "preferences"
                    case "book.save", "book.delete", "book.settings": "worldbook"
                    default: nil
                    }
                    if receiver.active { receiver.changed(kind: hintKind) }
                    sync.scheduleMutationSync(immediate: name == "chat.send" || name == "role.action" || name == "wardrobe.confirm", kind: hintKind, app: self)
                }
            }
            DiagnosticLogger.shared.info(module: "core.command", code: "core.command.succeeded", category: .business, details: ["method": name, "durationMs": Int((ProcessInfo.processInfo.systemUptime - turnStart) * 1000)])
            if name == "chat.send" {
                DiagnosticLogger.shared.info(module: "chat", code: "chat.send.succeeded", category: .business)
            }
            return true
        } catch {
            DiagnosticLogger.shared.error(module: "core.command", code: "core.command.failed", error: error, details: ["method": name, "outcome": "failed"])
            failure = error.localizedDescription
            recordIssue(name, error: error)
            return false
        }
    }

    // MARK: - Core Helpers for Sync & Proactive Care

    func callCoreReadOnly(_ method: String, _ params: JSON = [:]) -> JSON? {
        guard !busy, let core else { return nil }
        return try? core.call(method, params).view
    }

    func callCore(_ method: String, _ params: JSON = [:]) -> JSON? {
        guard !busy, let core else { return nil }
        do {
            let reply = try core.call(method, params)
            if reply.view["messages"] != nil {
                try publish(reply)
            }
            return reply.view
        } catch {
            recordIssue(method, error: error)
            return nil
        }
    }

    func receivePeer(_ params: JSON) throws -> JSON {
        guard foreground, !busy, let core else { throw PocketError("请先打开目标角色并等待当前操作结束") }
        let reply = try core.call("sync.peer", params)
        if reply.view["session"] != nil {
            try publish(reply)
        }
        return reply.view.object("peerResponse")
    }

    func syncRead(scope: JSON, afterCommit: Bool = false) -> JSON? {
        guard (!busy || afterCommit), let core else { return nil }
        return try? core.call("sync.read", ["scope": scope]).view.object("value")
    }

    func syncApply(scope: JSON, value: JSON) throws {
        guard !busy, let core else { throw PocketError("角色正忙，稍后再试") }
        let reply = try core.call("sync.apply", ["scope": scope, "value": value])
        try publish(reply)
        receivedSyncChange(kind: scope.string("kind"))
    }

    func receivedSyncChange(kind: String?) {
        if receiver.active { receiver.changed(kind: kind) }
        if sync.devices.count > 1 { sync.scheduleMutationSync(kind: kind, app: self) }
    }

    // MARK: - Chat Assistance (Manual + Automatic Triggers)

    func clearAssistSuggestions() {
        suggestTask?.cancel()
        suggestTask = nil
        completeTask?.cancel()
        completeTask = nil
        suggestedReplies = []
        draftCompletion = ""
    }

    func assist(_ kind: Assistance, sessionID: String? = nil, forceEnable: Bool = false) async throws -> [String] {
        guard !busy, foreground, let core, service.enabled else { throw PocketError("当前无法使用对话辅助") }
        let sid = sessionID ?? view.object("session").string("id")
        let charID = current?.identity ?? ""
        let prefix = kind == .complete ? draft : ""
        let prompts = AssistSettings.promptsPayload(for: kind, characterID: charID)
        var params: JSON = [
            "kind": kind.rawValue,
            "sessionId": sid,
            "prefix": prefix,
            "settings": assistSettings.hostPayload(for: kind, forceEnable: forceEnable),
        ]
        if !prompts.isEmpty { params["prompts"] = prompts }
        let prepared = try core.call("assist.prepare", params).view
        let expectedBase = service.base
        let response = try await service.requestAssist(
            prepared.object("body"), expectedBase: expectedBase, character: charID, kind: kind.rawValue)
        try Task.checkCancellation()
        guard foreground, !busy, self.core === core else { throw PocketError("会话已切换") }
        params["revision"] = prepared.string("revision")
        params["response"] = response
        let answer = try core.call("assist.finish", params)
        switch kind {
        case .title:
            try publish(answer)
            return []
        case .suggest:
            return answer.view["suggestions"] as? [String] ?? []
        case .complete:
            let suffix = answer.view.string("suffix")
            guard !suffix.isEmpty else { throw PocketError("当前草稿没有可补充的内容") }
            return [suffix]
        }
    }

    private func postChatHooks() {
        // 1. Auto-title on first turn of auto-titled sessions
        if service.enabled && assistSettings.title.enabled {
            let sess = view.object("session")
            if autoTitleSession == sess.string("id"), view.rows("messages").last?.string("role") == "assistant" {
                autoTitleSession = nil
                let sid = sess.string("id")
                Task { [weak self] in
                    _ = try? await self?.assist(.title, sessionID: sid)
                }
            }
        }
        // 2. Auto memory extraction when pending queue reaches batch threshold
        if !textOnly && !service.memory.isEmpty && view.object("memorySettings").flag("due") {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !self.busy, self.view.object("memorySettings").flag("due") else { return }
                self.command("memory.extract")
            }
        }
        // 3. Auto reply suggestions if chat is open
        refreshAutoSuggestionsIfNeeded()
    }

    func refreshAutoSuggestionsIfNeeded() {
        suggestTask?.cancel()
        guard service.enabled, assistSettings.suggest.enabled,
            foreground, !busy, draft.isEmpty, action.isEmpty,
            showingConversation || page == .direct
        else {
            suggestedReplies = []
            return
        }
        guard view.object("session").string("storyKey").isEmpty else {
            suggestedReplies = []
            return
        }
        let rows = view.rows("messages")
        if let last = rows.last,
            last.string("role") != "assistant" || last.flag("incomplete") || last.string("channel") == "qq" {
            suggestedReplies = []
            return
        }
        let sid = view.object("session").string("id")
        let lastID = rows.last?.string("id") ?? "empty"
        let key = "\(current?.id ?? ""):\(sid):\(lastID)"
        suggestTask = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await self.suggestionCache.get(key: key) {
                    try await self.assist(.suggest)
                }
                guard !Task.isCancelled, self.draft.isEmpty, self.view.object("session").string("id") == sid else {
                    return
                }
                withAnimation(.snappy) { self.suggestedReplies = items }
            } catch {
                // Keep quiet on background auto-suggestion errors
            }
        }
    }

    func scheduleDraftCompletion() {
        completeTask?.cancel()
        draftCompletion = ""
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard service.enabled, assistSettings.complete.enabled,
            foreground, !busy, !trimmed.isEmpty, draft.utf16.count < 2000,
            view.object("session").string("storyKey").isEmpty
        else { return }
        let snapshot = draft
        let sid = view.object("session").string("id")
        completeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard let self, !Task.isCancelled, self.draft == snapshot,
                self.view.object("session").string("id") == sid, !self.busy
            else { return }
            do {
                let answers = try await self.assist(.complete)
                guard !Task.isCancelled, self.draft == snapshot, let suffix = answers.first, !suffix.isEmpty else {
                    return
                }
                withAnimation(.snappy) { self.draftCompletion = suffix }
            } catch {
                // Silent fail for predictive completion
            }
        }
    }

    func acceptCompletion() {
        guard !draftCompletion.isEmpty else { return }
        let combined = draft + draftCompletion
        draft = String(combined.prefix(2000))
        draftCompletion = ""
    }

    struct Outgoing: Identifiable {
        let id = UUID()
        let text: String
        let action: String
    }
    private(set) var outgoing: [Outgoing] = []

    func send() {
        guard canSendMessage, core != nil else { return }
        let message = Outgoing(text: draft, action: action)
        guard !message.text.isEmpty || !message.action.isEmpty else { return }
        draft = ""
        action = ""
        enqueue(message)
    }

    func sendQuickReply(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSendMessage, core != nil, !trimmed.isEmpty else { return }
        enqueue(Outgoing(text: trimmed, action: ""))
    }

    func retryMessage() {
        guard !busy, let row = view.rows("messages").last, row.string("role") == "user" else { return }
        enqueue(nil, retryID: row.string("id"))
    }

    private func enqueue(_ message: Outgoing?, retryID: String = "") {
        guard let core, let pack = current else { return }
        let session = view.object("session")
        let speed = ReplySpeed.direct
        let target = service
        clearAssistSuggestions()
        if !busy { autoTitleSession = nil }
        if session["automaticTitle"] != nil && !(session["automaticTitle"] is NSNull) { autoTitleSession = session.string("id") }
        if let message { outgoing.append(message) }
        sendRevision += 1
        let ticket = sendRevision
        collectionTask?.cancel()
        let previous = transportTask
        previous?.cancel()
        chatLiveTimer?.cancel()
        #if os(iOS)
            if chatLivePosted { external.endProgress(kind: .chat) }
        #endif
        chatLivePack = nil
        chatLivePosted = false
        busy = true
        streaming = ""
        sending = message.map { $0.text.isEmpty ? $0.action : $0.text } ?? retryID
        collectionTask = Task {
            await previous?.value
            guard ticket == sendRevision else { return }
            transportTask = nil
            defer {
                if ticket == sendRevision && transportTask == nil { busy = false; sending = "" }
            }
            guard self.core === core, current?.id == pack.id, view.object("session").string("id") == session.string("id") else {
                outgoing.removeAll()
                return
            }
            var accepted = retryID
            do {
                while let next = outgoing.first {
                    let receipt = try core.call("chat.accept", ["sessionId": session.string("id"), "text": next.text, "action": next.action, "replySpeed": speed])
                    try publish(receipt)
                    accepted = receipt.view.flag("localReply") ? "" : receipt.view.string("acceptedId")
                    outgoing.removeFirst()
                    if receipt.view.flag("localReply") {
                        sync.scheduleMutationSync(app: self)
                    } else { syncNewMessage() }
                }
                guard !accepted.isEmpty else { return }
                previousMessageID = accepted
                try await Task.sleep(for: .milliseconds(view.number("collectMs")))
                var input: JSON = ["acceptedId": accepted, "textOnly": textOnly || page == .direct, "replySpeed": speed]
                if service.enabled && session.string("storyKey").isEmpty && reality.options(pack.identity).contains(.time) {
                    input["reality"] = await reality.snapshot(role: pack.identity, session: session.string("id"),
                                                             foreground: foreground, care: false)
                }
                guard !Task.isCancelled, ticket == sendRevision, self.core === core, current?.id == pack.id,
                      view.object("session").string("id") == session.string("id"), service.enabled == target.enabled,
                      service.base == target.base, service.activeProviderID == target.activeProviderID,
                      service.model == target.model else { return }
                busy = false
                command("chat.send", input)
            } catch is CancellationError {
                return
            } catch {
                if !outgoing.isEmpty {
                    draft = (outgoing.map(\.text) + [draft]).filter { !$0.isEmpty }.joined(separator: "\n")
                    action = (outgoing.map(\.action) + [action]).filter { !$0.isEmpty }.joined(separator: "\n")
                    outgoing.removeAll()
                }
                failure = error.localizedDescription
            }
        }
    }

    func touch(_ point: CGPoint) { command("role.touch", ["x": point.x, "y": point.y]) }
    func refreshReminders(force: Bool = false) {
        effects.schedule(view, force: force) { [weak self] in self?.failure = $0 }
    }

    func activity(_ active: Bool) {
        DiagnosticLogger.shared.info(
            module: "app.lifecycle",
            code: active ? "app.foreground" : "app.background",
            category: .system,
            details: ["active": active]
        )
        #if os(iOS)
            if active && !textOnly { external.restore() }
            if active && chatLivePack == nil {
                external.endProgress(kind: .chat)
            } else if !active, let livePack = chatLivePack {
                chatLivePosted = true
                let avatarFile = external.prepareAvatarFile(for: livePack)
                external.startOrUpdateProgress(
                    kind: .chat,
                    accentHex: activePalette?.accent?.hexString ?? themeAccentPair.darkHex,
                    state: .init(
                        title: String(livePack.name.prefix(40)),
                        subtitle: "",
                        detail: ExternalCompanion.snippet(streaming),
                        avatarFile: avatarFile,
                        step: nil,
                        totalSteps: nil,
                        progress: nil,
                        completed: false))
            }
        #endif
        foreground = active
        if !active {
            receiver.stop()
            effects.stopVoice()
            care.stop()
            sync.stopSchedulers()
            #if os(iOS)
                sync.scheduleBackgroundRefresh()
            #endif
        } else if !textOnly {
            care.schedule(app: self)
            receiver.restart(app: self)
            sync.restartSchedulers(app: self)
            if sync.automaticReady {
                Task { await sync.syncNow(manual: false, app: self) }
            }
        }
        syncActivity()
    }

    private func syncActivity() {
        guard !busy, core != nil, foreground != connected else { return }
        if command("runtime.activity", ["active": foreground]) { connected = foreground }
    }
}
