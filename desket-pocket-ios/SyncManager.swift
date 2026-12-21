import Foundation
import Network
import SwiftUI

#if os(iOS)
    import BackgroundTasks
    import UIKit
#endif

@Observable final class SyncManager {
    let coordinator = SyncCoordinator()
    private let discovery = PocketDiscovery()
    private var pathMonitor: NWPathMonitor?
    private var watchTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    private var networkDebounce: Task<Void, Never>?
    private var activeCursor = ""
    private var watchFailures = 0
    @ObservationIgnored private var syncLiveShown = false

    var paired = false
    var address = ""
    var needsReview = false
    var automatic = false
    var scopes: Set<String> = SyncScopeKind.defaults
    var lastNetwork = ""
    var lastSync = ""
    var message = ""
    var running = false
    var conflicts: Set<SyncScopeKind> = []
    var preview: SyncPreview?
    var pendingID: String?
    var pendingScope: SyncScopeRef?
    var pendingSentHash: String?
    var discoveredPeers: [DiscoveredPeer] = []
    var syncAttempts = 0
    var syncFailures = 0

    var automaticReady: Bool { paired && automatic && !needsReview }

    init() {
        let store = coordinator.store
        address = store.address
        needsReview = store.needsReview
        automatic = store.automatic
        scopes = store.scopes
        lastNetwork = store.lastNetwork
        lastSync = store.lastSyncSummary
    }

    func reloadFromStore() {
        let store = coordinator.store
        paired = store.isPaired
        address = store.address
        needsReview = store.needsReview
        automatic = store.automatic
        scopes = store.scopes
        lastNetwork = store.lastNetwork
        lastSync = store.lastSyncSummary
    }

    func reloadFromStoreAsync() async {
        let store = coordinator.store
        let isPaired = await Task.detached(priority: .userInitiated) {
            store.isPaired
        }.value
        paired = isPaired
        address = store.address
        needsReview = store.needsReview
        automatic = store.automatic
        scopes = store.scopes
        lastNetwork = store.lastNetwork
        lastSync = store.lastSyncSummary
    }

    func startDiscovery() {
        discovery.start { [weak self] peers in
            Task { @MainActor in
                self?.discoveredPeers = peers
            }
        }
    }

    func stopDiscovery() {
        discovery.stop()
        discoveredPeers = []
    }

    func startMonitoring(app: Pocket) {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self, weak app] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, let app, self.automaticReady else { return }
                self.networkDebounce?.cancel()
                self.networkDebounce = Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    await self.syncNow(manual: false, app: app)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "desket.pocket.netmonitor"))
        pathMonitor = monitor
        restartSchedulers(app: app)
    }

    func stopSchedulers() {
        watchTask?.cancel()
        watchTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        periodicTask?.cancel()
        periodicTask = nil
    }

    func restartSchedulers(app: Pocket) {
        stopSchedulers()
        guard automaticReady else { return }
        periodicTask = Task { [weak self, weak app] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self, let app, self.automaticReady else { return }
                await self.syncNow(manual: false, app: app)
            }
        }
        startChangeWatcher(app: app)
    }

    func scheduleMutationSync(immediate: Bool = false, app: Pocket) {
        guard automaticReady, preview == nil, pendingID == nil else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self, weak app] in
            if !immediate {
                try? await Task.sleep(for: .seconds(3))
            }
            guard !Task.isCancelled, let self, let app else { return }
            await self.syncNow(manual: false, app: app)
        }
    }

    private func startChangeWatcher(app: Pocket) {
        watchTask?.cancel()
        guard automaticReady, !activeCursor.isEmpty else { return }
        let cursor = activeCursor
        watchTask = Task { [weak self, weak app] in
            while !Task.isCancelled {
                guard let self, let app, self.automaticReady else { return }
                let startedAt = ContinuousClock.now
                do {
                    let resp = try await self.coordinator.request(
                        route: "changes",
                        body: ["cursor": self.activeCursor.isEmpty ? cursor : self.activeCursor])
                    guard !Task.isCancelled else { return }
                    let next = resp.string("cursor")
                    if next.isEmpty {
                        // Guard against tight polling if desktop returns an empty/unexpected cursor
                        self.watchFailures = min(10, self.watchFailures + 1)
                        let delay = SyncProtocol.retryDelay(failures: self.watchFailures)
                        try? await Task.sleep(for: .seconds(max(5, delay)))
                        continue
                    }
                    self.watchFailures = 0
                    if next != self.activeCursor {
                        self.activeCursor = next
                        try? await Task.sleep(for: .milliseconds(1500))
                        guard !Task.isCancelled else { return }
                        await self.syncNow(manual: false, app: app)
                    } else if ContinuousClock.now - startedAt < .seconds(2) {
                        // Prevent hot spin if server returns unchanged cursor immediately
                        try? await Task.sleep(for: .seconds(5))
                    }
                } catch let err as PeerError where err.kind == .forbidden {
                    return
                } catch {
                    if Task.isCancelled { return }
                    self.watchFailures = min(10, self.watchFailures + 1)
                    let delay = SyncProtocol.retryDelay(failures: self.watchFailures)
                    try? await Task.sleep(for: .seconds(max(5, delay)))
                }
            }
        }
    }

    #if os(iOS)
        nonisolated static let bgSyncIdentifier = "com.desket.pocket.sync"

        func scheduleBackgroundRefresh() {
            guard automaticReady else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgSyncIdentifier)
                return
            }
            let req = BGAppRefreshTaskRequest(identifier: Self.bgSyncIdentifier)
            req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
            BGTaskScheduler.shared.submitTaskRequest(req) { _ in }
        }
    #endif

    // MARK: - Pairing & Configuration

    func pair(invite: String, app: Pocket) async {
        guard !running else { return }
        running = true
        message = "正在连接电脑…"
        defer { running = false }
        do {
            _ = try await coordinator.pair(invite: invite)
            reloadFromStore()
            stopDiscovery()
            message = "已连接电脑，请核对同步范围后点「完成配对」。"
            app.recordSyncSuccess()
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.pair", error: error)
        }
    }

    func pair(address: String, fingerprint: String, pin: String, app: Pocket) async {
        guard !running else { return }
        running = true
        message = "正在验证 8 位配对码…"
        defer { running = false }
        do {
            _ = try await coordinator.pair(address: address, fingerprint: fingerprint, pin: pin)
            reloadFromStore()
            stopDiscovery()
            message = "已连接电脑，请核对同步范围后点「完成配对」。"
            app.recordSyncSuccess()
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.pin", error: error)
        }
    }

    func saveOptions(scopes newScopes: Set<String>, automatic newAuto: Bool, app: Pocket) {
        coordinator.store.scopes = newScopes
        coordinator.store.automatic = newAuto
        coordinator.store.needsReview = false
        reloadFromStore()
        message = "同步设置已保存。"
        #if os(iOS)
            scheduleBackgroundRefresh()
        #endif
        restartSchedulers(app: app)
        if automaticReady {
            Task { await syncNow(manual: false, app: app) }
        }
    }

    func verifyEndpoint(_ endpoint: String, app: Pocket) async {
        guard !running else { return }
        running = true
        message = "正在验证电脑地址…"
        defer { running = false }
        do {
            let hello = try await coordinator.verifyAndSaveEndpoint(endpoint)
            activeCursor = hello.cursor
            reloadFromStore()
            message = "地址验证成功，已更新连接。"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.endpoint", error: error)
        }
    }

    func forget() {
        stopSchedulers()
        coordinator.store.clearAll()
        activeCursor = ""
        conflicts.removeAll()
        preview = nil
        pendingID = nil
        pendingScope = nil
        pendingSentHash = nil
        message = "已解除电脑配对。"
        #if os(iOS)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgSyncIdentifier)
        #endif
        reloadFromStore()
    }

    // MARK: - Full Bidirectional Sync

    func syncNow(manual: Bool, app: Pocket) async {
        guard paired, !running else { return }
        if !manual && (needsReview || !automatic || preview != nil || pendingID != nil || app.busy) {
            return
        }
        running = true
        syncAttempts += 1
        syncLiveShown = false
        let accentHex = app.activePalette?.accent?.hexString
        #if os(iOS)
            let bgTask = app.external.beginBackgroundWork("desket.sync")
            let prevIdleDisabled = UIApplication.shared.isIdleTimerDisabled
            if manual { UIApplication.shared.isIdleTimerDisabled = true }
            func publishSyncLive(subtitle: String, detail: String = "", progress: Double?, throttle: TimeInterval = 0) {
                self.syncLiveShown = true
                app.external.startOrUpdateProgress(
                    kind: .sync,
                    accentHex: accentHex,
                    state: .init(
                        title: "设备同步",
                        subtitle: subtitle,
                        detail: ExternalCompanion.snippet(detail),
                        avatarFile: nil,
                        step: nil,
                        totalSteps: nil,
                        progress: progress,
                        completed: false),
                    throttle: throttle)
            }
            if manual { publishSyncLive(subtitle: "正在连接电脑…", progress: nil) }
        #endif
        defer {
            running = false
            coordinator.store.checkedAt = Date().timeIntervalSince1970
            #if os(iOS)
                if manual { UIApplication.shared.isIdleTimerDisabled = prevIdleDisabled }
                app.external.endBackgroundWork(bgTask)
            #endif
        }

        do {
            var hello: SyncCoordinator.HelloResult
            do {
                hello = try await coordinator.connect(discovered: discoveredPeers)
            } catch let err as PeerError where err.kind == .network {
                // Retry once after brief LAN discovery scan
                discovery.start { _ in }
                try? await Task.sleep(for: .milliseconds(2500))
                let peers = discovery.currentPeers()
                discovery.stop()
                if peers.isEmpty { throw err }
                hello = try await coordinator.connect(discovered: peers)
            }

            reloadFromStore()
            activeCursor = hello.cursor

            if hello.desktopNeedsReview {
                message = "请在电脑端确认同步范围后完成配对。"
                #if os(iOS)
                    if syncLiveShown { app.external.endProgress(kind: .sync) }
                #endif
                return
            }

            let effective = scopes.intersection(hello.desktopScopes)
            if effective.isEmpty {
                message = "双方尚未开启共同的同步范围。"
                #if os(iOS)
                    if syncLiveShown { app.external.endProgress(kind: .sync) }
                #endif
                return
            }

            #if os(iOS)
                if manual { publishSyncLive(subtitle: "正在核对角色资料", progress: 0.15) }
            #endif

            var updatedCount = 0
            var newConflicts = conflicts

            // 1. 3-way scopes: model + active character data
            for kind in SyncScopeKind.threeWayScopes where effective.contains(kind.rawValue) {
                guard let ref = makeScopeRef(kind: kind, app: app) else { continue }
                guard let localVal = readLocalScope(ref, app: app) else { continue }
                let localHash = SyncProtocol.canonicalHash(localVal)
                let key = ref.baselineKey
                let baseline = coordinator.store.baseline(for: key)
                let knownRev = (!manual && baseline == localHash) ? coordinator.store.remoteRevision(for: key) : nil

                var readBody: JSON = ["scope": ref.json]
                if let knownRev { readBody["knownRevision"] = knownRev }
                let remoteResp = try await coordinator.request(route: "read", body: readBody)
                let remoteRev = remoteResp.string("revision")
                if remoteResp.flag("unchanged") {
                    newConflicts.remove(kind)
                    continue
                }
                let remoteVal = remoteResp.object("value")
                let dir = SyncProtocol.direction(kind: kind, localValue: localVal, remoteValue: remoteVal, baseline: baseline)
                switch dir {
                case .same:
                    coordinator.store.setBaseline(localHash, for: key)
                    if !remoteRev.isEmpty { coordinator.store.setRemoteRevision(remoteRev, for: key) }
                    newConflicts.remove(kind)
                case .pull:
                    guard let checkLocal = readLocalScope(ref, app: app),
                        SyncProtocol.canonicalHash(checkLocal) == localHash
                    else { continue }
                    try applyLocalScope(ref, value: remoteVal, app: app)
                    let appliedHash = SyncProtocol.canonicalHash(readLocalScope(ref, app: app) ?? remoteVal)
                    coordinator.store.setBaseline(appliedHash, for: key)
                    if !remoteRev.isEmpty { coordinator.store.setRemoteRevision(remoteRev, for: key) }
                    newConflicts.remove(kind)
                    updatedCount += 1
                case .push:
                    guard hello.desktopAutomatic else {
                        newConflicts.insert(kind)
                        continue
                    }
                    guard let checkLocal = readLocalScope(ref, app: app),
                        SyncProtocol.canonicalHash(checkLocal) == localHash
                    else { continue }
                    let applyResp = try await coordinator.request(route: "apply", body: [
                        "scope": ref.json, "revision": remoteRev, "value": localVal,
                    ])
                    if applyResp.string("state") == "applied" {
                        coordinator.store.setBaseline(localHash, for: key)
                        newConflicts.remove(kind)
                        updatedCount += 1
                    }
                case .conflict:
                    newConflicts.insert(kind)
                }
            }
            conflicts = newConflicts

            // 2. Single-character conversation messages merge
            if effective.contains("messages"), let pack = app.current {
                #if os(iOS)
                    if manual { publishSyncLive(subtitle: "同步对话记录", detail: pack.name, progress: 0.45) }
                #endif
                updatedCount += try await syncMessages(pack: pack, desktopAuto: hello.desktopAutomatic, app: app)
            }

            // 3. Multi-character finished group chats union
            if effective.contains("groups") {
                #if os(iOS)
                    if manual { publishSyncLive(subtitle: "同步多人文字记录", progress: 0.6) }
                #endif
                updatedCount += try await syncGroups(desktopAuto: hello.desktopAutomatic, app: app)
            }

            // 4. Chunked resource packages sync (characters / collections)
            let pkgCats = ["characters", "collections"].filter { effective.contains($0) }
            if !pkgCats.isEmpty {
                #if os(iOS)
                    if manual { publishSyncLive(subtitle: "检查资源包", progress: 0.72) }
                #endif
                let (dl, up) = try await coordinator.syncResources(
                    categories: pkgCats, library: app.packageLibrary, manual: manual
                ) { [weak self] detail, ratio in
                    #if os(iOS)
                        Task { @MainActor in
                            guard let self else { return }
                            self.syncLiveShown = true
                            app.external.startOrUpdateProgress(
                                kind: .sync,
                                accentHex: accentHex,
                                state: .init(
                                    title: "资源包同步",
                                    subtitle: detail,
                                    detail: "",
                                    avatarFile: nil,
                                    step: nil,
                                    totalSteps: nil,
                                    progress: ratio,
                                    completed: false),
                                throttle: 0.7)
                        }
                    #endif
                }
                if dl > 0 {
                    app.reloadPackagesFromDisk()
                    updatedCount += dl
                }
                if up > 0 { updatedCount += up }
            }

            coordinator.store.failures = 0
            let timeStr = Date().formatted(date: .omitted, time: .shortened)
            let statusText: String
            if !conflicts.isEmpty {
                statusText = "\(timeStr) · 发现 \(conflicts.count) 项冲突待选择"
            } else if updatedCount > 0 {
                statusText = "\(timeStr) · 已同步 \(updatedCount) 项变更"
            } else {
                statusText = "\(timeStr) · 已是最新"
            }
            coordinator.store.lastSyncSummary = statusText
            lastSync = statusText
            if manual { message = statusText }
            #if os(iOS)
                if syncLiveShown {
                    app.external.completeProgress(
                        kind: .sync,
                        accentHex: accentHex,
                        state: .init(
                            title: "设备同步",
                            subtitle: updatedCount > 0 ? "已同步 \(updatedCount) 项变更" : "已是最新",
                            detail: conflicts.isEmpty ? "" : "发现 \(conflicts.count) 项冲突待选择",
                            avatarFile: nil,
                            step: nil,
                            totalSteps: nil,
                            progress: 1,
                            completed: true),
                        dismissAfter: 8)
                }
            #endif
            startChangeWatcher(app: app)
        } catch let err as PeerError where err.kind == .forbidden {
            #if os(iOS)
                if syncLiveShown { app.external.endProgress(kind: .sync) }
            #endif
            syncFailures += 1
            message = "电脑已取消配对或授权失效，请重新配对。"
            app.recordIssue("sync.forbidden", error: err)
        } catch {
            #if os(iOS)
                if syncLiveShown { app.external.endProgress(kind: .sync) }
            #endif
            syncFailures += 1
            coordinator.store.failures += 1
            if manual { message = error.localizedDescription }
            app.recordIssue("sync.run", error: error)
        }
    }

    // MARK: - Manual Pull Preview / Apply / Push / Credentials

    func pullPreview(kind: SyncScopeKind, app: Pocket) async {
        guard paired, !running else { return }
        guard let ref = makeScopeRef(kind: kind, app: app) else {
            message = "请先启动角色后再同步角色数据。"
            return
        }
        guard let localVal = readLocalScope(ref, app: app) else { return }
        running = true
        defer { running = false }
        do {
            _ = try await coordinator.connect(discovered: discoveredPeers)
            let resp = try await coordinator.request(route: "read", body: ["scope": ref.json])
            let remoteVal = resp.object("value")
            let remoteRev = resp.string("revision")
            let data = try JSONSerialization.data(withJSONObject: remoteVal)
            preview = SyncPreview(
                scope: ref,
                localRevision: SyncProtocol.canonicalHash(localVal),
                remoteRevision: remoteRev,
                summary: SyncProtocol.summary(kind: kind, value: remoteVal),
                valueJSON: data)
            message = ""
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.pull", error: error)
        }
    }

    func applyPreview(app: Pocket) async {
        guard let preview, !running else { return }
        running = true
        defer { running = false }
        do {
            guard let localVal = readLocalScope(preview.scope, app: app),
                SyncProtocol.canonicalHash(localVal) == preview.localRevision
            else {
                self.preview = nil
                throw PocketError("手机端内容已发生变化，请重新获取预览。")
            }
            let revResp = try await coordinator.request(route: "revision", body: ["scope": preview.scope.json])
            guard revResp.string("revision") == preview.remoteRevision else {
                self.preview = nil
                throw PocketError("电脑端内容已发生变化，请重新获取预览。")
            }
            let remoteVal = try preview.value()
            try applyLocalScope(preview.scope, value: remoteVal, app: app)
            let appliedHash = SyncProtocol.canonicalHash(readLocalScope(preview.scope, app: app) ?? remoteVal)
            let key = preview.scope.baselineKey
            coordinator.store.setBaseline(appliedHash, for: key)
            if !preview.remoteRevision.isEmpty {
                coordinator.store.setRemoteRevision(preview.remoteRevision, for: key)
            }
            conflicts.remove(preview.scope.kind)
            self.preview = nil
            message = "已用电脑上的「\(preview.scope.kind.label)」替换本机内容。"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.apply", error: error)
        }
    }

    func pushManual(kind: SyncScopeKind, app: Pocket) async {
        guard paired, !running else { return }
        guard let ref = makeScopeRef(kind: kind, app: app) else {
            message = "请先启动角色后再发送到电脑。"
            return
        }
        guard let localVal = readLocalScope(ref, app: app) else { return }
        running = true
        defer { running = false }
        do {
            _ = try await coordinator.connect(discovered: discoveredPeers)
            let revResp = try await coordinator.request(route: "revision", body: ["scope": ref.json])
            let remoteRev = revResp.string("revision")
            let pushResp = try await coordinator.request(route: "push", body: [
                "scope": ref.json, "revision": remoteRev, "value": localVal,
            ])
            let id = pushResp.string("id")
            guard !id.isEmpty else { throw PocketError("电脑未受理写入请求") }
            pendingID = id
            pendingScope = ref
            pendingSentHash = SyncProtocol.canonicalHash(localVal)
            message = "已发送到电脑，请在电脑端确认替换。"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.push", error: error)
        }
    }

    func shareCredentials(apiKey: String, app: Pocket) async {
        guard paired, !running else { return }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4000, !trimmed.contains(where: { $0.isNewline }) else {
            message = "请输入有效的模型 API Key。"
            return
        }
        guard app.service.base.hasPrefix("https://") else {
            message = "请先在「链接与模型」保存 HTTPS 接口地址。"
            return
        }
        running = true
        defer { running = false }
        do {
            let saved = try app.service.saving(key: trimmed, clear: false)
            app.service = saved
            if app.current != nil { app.command("model.settings", saved.settings) }
            _ = try await coordinator.connect(discovered: discoveredPeers)
            let resp = try await coordinator.request(route: "credentials", body: [
                "baseUrl": saved.base, "apiKey": trimmed,
            ])
            let id = resp.string("id")
            guard !id.isEmpty else { throw PocketError("电脑未受理密钥共享请求") }
            pendingID = id
            pendingScope = SyncScopeRef(kind: .credentials)
            pendingSentHash = nil
            message = "新密钥已保存到本机，请在电脑端确认保存。"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.credentials", error: error)
        }
    }

    func pollPending(app: Pocket) async {
        guard let id = pendingID, !running else { return }
        running = true
        defer { running = false }
        do {
            let resp = try await coordinator.request(route: "status", body: ["id": id])
            switch resp.string("state") {
            case "applied":
                if let scope = pendingScope, let hash = pendingSentHash, scope.kind != .credentials {
                    coordinator.store.setBaseline(hash, for: scope.baselineKey)
                    conflicts.remove(scope.kind)
                }
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "电脑已确认并应用变更。"
            case "rejected":
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "电脑已拒绝本次替换请求。"
            case "pending":
                message = "电脑仍在等待确认…"
            default:
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "该确认请求已过期。"
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func cancelPending() async {
        if let id = pendingID {
            _ = try? await coordinator.request(route: "cancel", body: ["id": id])
        }
        pendingID = nil
        pendingScope = nil
        pendingSentHash = nil
        preview = nil
        message = "已取消操作。"
    }

    // MARK: - Local Scope Bridges

    private func makeScopeRef(kind: SyncScopeKind, app: Pocket) -> SyncScopeRef? {
        if kind == .model { return SyncScopeRef(kind: .model) }
        guard let pack = app.current else { return nil }
        return SyncScopeRef(kind: kind, characterID: pack.identity, version: pack.version)
    }

    private func readLocalScope(_ ref: SyncScopeRef, app: Pocket) -> JSON? {
        if ref.kind == .model { return app.service.syncPayload }
        return app.syncRead(scope: ref.json)
    }

    private func applyLocalScope(_ ref: SyncScopeRef, value: JSON, app: Pocket) throws {
        if ref.kind == .model {
            var next = app.service
            let newBase = value.string("baseUrl").trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if next.hasKey && newBase != next.base {
                let oldO = try? ModelService.origin(of: next.base)
                let newO = try? ModelService.origin(of: newBase)
                guard let oldO, let newO, oldO.host == newO.host, oldO.port == newO.port else {
                    throw PocketError("手机已保存其他域名的密钥，已阻止覆盖接口地址。")
                }
            }
            next.base = newBase
            next.model = value.string("model")
            next.memory = value.string("memoryModel")
            next.enabled = value.flag("enabled")
            app.service = try next.saving(key: "", clear: false)
            if app.current != nil { app.command("model.settings", app.service.settings) }
            return
        }
        try app.syncApply(scope: ref.json, value: value)
    }

    // MARK: - Conversation Message Pagination Merge

    private func syncMessages(pack: ResourcePack, desktopAuto: Bool, app: Pocket) async throws -> Int {
        let baseScope: JSON = ["kind": "messages", "characterId": pack.identity, "version": pack.version]
        guard let localIndex = app.syncRead(scope: baseScope) else { return 0 }
        let localSessions = Dictionary(
            uniqueKeysWithValues: localIndex.rows("sessions").map { ($0.string("id"), $0.string("revision")) })

        let remoteIndex = try await coordinator.request(route: "messages", body: ["op": "index", "scope": baseScope])
        let remoteSessions = Dictionary(
            uniqueKeysWithValues: remoteIndex.rows("sessions").map { ($0.string("id"), $0.string("revision")) })

        let allIDs = Set(localSessions.keys).union(remoteSessions.keys)
        var changes = 0

        for sessionID in allIDs {
            let baseKey = "messages.\(pack.identity).\(sessionID)"
            let savedBase: JSON? = coordinator.store.baseline(for: baseKey).flatMap { try? Data($0.utf8).object() }
            let localRev = localSessions[sessionID]
            let remoteRev = remoteSessions[sessionID]

            // Deletion stays local
            if savedBase != nil && (localRev == nil || remoteRev == nil) { continue }
            if let savedBase,
                savedBase.string("local") == (localRev ?? ""),
                savedBase.string("remote") == (remoteRev ?? "")
            {
                continue
            }

            let baseIDs = Set(savedBase?["ids"] as? [String] ?? [])
            var sessionScope = baseScope
            sessionScope["sessionId"] = sessionID

            let localData = app.syncRead(scope: sessionScope) ?? [:]
            let localRows = localData.rows("rows")
            var localIDs = localRows.map { $0.string("id") }
            var currentLocalRev = localData.string("revision")
            var currentRemoteRev = remoteRev ?? ""

            // Push new local Q&A pairs in batches of 20
            let additions = localRows.filter { !baseIDs.contains($0.string("id")) }
            if desktopAuto && !additions.isEmpty && additions.count % 2 == 0 {
                let info = localData.object("info")
                var cursor = 0
                while cursor < additions.count {
                    let end = min(additions.count, cursor + SyncProtocol.uploadMessageBatch)
                    let batch = Array(additions[cursor..<end])
                    let appendResp = try await coordinator.request(route: "messages", body: [
                        "op": "append", "scope": baseScope, "id": sessionID,
                        "revision": currentRemoteRev, "info": info, "rows": batch,
                    ])
                    currentRemoteRev = appendResp.string("revision")
                    if Int(appendResp.number("added")) > 0 { changes += 1 }
                    cursor = end
                }
            }

            // Pull missing remote messages paginated
            if !currentRemoteRev.isEmpty {
                var offset = 0
                var allRemoteOrder: [String] = []
                var pulledRows: [JSON] = []
                var remoteInfo: JSON = [:]
                while true {
                    let page = try await coordinator.request(route: "messages", body: [
                        "op": "read", "scope": baseScope, "id": sessionID,
                        "revision": currentRemoteRev, "known": localIDs, "offset": offset,
                    ])
                    if page.string("revision") != currentRemoteRev { break }
                    if allRemoteOrder.isEmpty {
                        allRemoteOrder = page["ids"] as? [String] ?? []
                        remoteInfo = page.object("info")
                    }
                    pulledRows.append(contentsOf: page.rows("rows"))
                    guard let next = page["next"] as? Int, next > offset, next < SyncProtocol.transcriptWindow else {
                        break
                    }
                    offset = next
                }

                if !allRemoteOrder.isEmpty {
                    let retained = SyncProtocol.mergedMessageOrder(localIDs: localIDs, remoteOrderedIDs: allRemoteOrder)
                    if retained != localIDs || !pulledRows.isEmpty {
                        try app.syncApply(scope: sessionScope, value: [
                            "expected": currentLocalRev, "info": remoteInfo, "ids": allRemoteOrder, "rows": pulledRows,
                        ])
                        localIDs = retained
                        let updatedRead = app.syncRead(scope: sessionScope) ?? [:]
                        currentLocalRev = updatedRead.string("revision")
                        changes += 1
                    }
                }
            }

            let nextBase: JSON = ["local": currentLocalRev, "remote": currentRemoteRev, "ids": localIDs]
            if let data = try? JSONSerialization.data(withJSONObject: nextBase),
                let str = String(data: data, encoding: .utf8)
            {
                coordinator.store.setBaseline(str, for: baseKey)
            }
        }
        return changes
    }

    // MARK: - Multi-Character Group Chat Sync

    private func syncGroups(desktopAuto: Bool, app: Pocket) async throws -> Int {
        try app.groups.load()
        let hidden = coordinator.store.hiddenGroups
        let localRecords = app.groups.records.filter(SyncProtocol.isSyncableGroupRecord)
        let localIDs = Set(localRecords.map { $0.string("id") })

        let indexResp = try await coordinator.request(route: "groups", body: ["op": "index"])
        let remoteIDs = Set((indexResp["ids"] as? [String] ?? []).prefix(100))

        var changes = 0
        for id in remoteIDs where !localIDs.contains(id) && !hidden.contains(id) {
            let readResp = try await coordinator.request(route: "groups", body: ["op": "read", "id": id])
            let record = readResp.object("record")
            if SyncProtocol.isSyncableGroupRecord(record) {
                try app.groups.importSynced(record)
                changes += 1
            }
        }
        if desktopAuto {
            for record in localRecords where !remoteIDs.contains(record.string("id")) {
                let resp = try await coordinator.request(route: "groups", body: [
                    "op": "append", "record": SyncProtocol.sanitizedGroupForUpload(record),
                ])
                if resp.flag("added") { changes += 1 }
            }
        }
        return changes
    }
}
