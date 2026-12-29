import Foundation
import Network
import SwiftUI

#if os(iOS)
    import BackgroundTasks
    import UIKit
#endif

@Observable final class SyncManager {
    let coordinator: SyncCoordinator
    private var members: [String: SyncManager] = [:]
    var running = false

    private let discovery = PocketDiscovery()
    private var pathMonitor: NWPathMonitor?
    private var watchTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    private var meshTask: Task<Void, Never>?
    private var networkDebounce: Task<Void, Never>?
    private var activeCursor = ""
    private var lastNotifiedCursor = ""
    @ObservationIgnored private weak var eventRegistry: DeviceEvents?
    private var pendingKinds: Set<String>? = []
    private var lastFullCheck: TimeInterval = 0
    private var supportsWs = false
    private var watchedEndpoint = ""
    private var liveSocket: PocketPeerClient.LiveSocket? {
        willSet {
            if let liveSocket { eventRegistry?.detach(liveSocket) }
            lastNotifiedCursor = ""
        }
    }
    var wsConnected = false
    private var turnsEnabled = false
    private(set) var careActions = false
    private var watchFailures = 0
    private var meshConnecting = false
    private var foundAt: [String: Date] = [:]
    private var forced = Set<String>()
    private var watchVersion = 0
    private(set) var exchangingID = ""
    @ObservationIgnored private var syncLiveShown = false

    var devices: [String] = []
    var selection = ""
    var paired = false
    var address = ""
    var needsReview = false
    var automatic = false
    var scopes: Set<String> = SyncScopeKind.defaults
    var lastNetwork = ""

    var lastSync = ""
    var message = ""
    var conflicts: Set<SyncScopeKind> = []
    var preview: SyncPreview?
    var pendingID: String?
    var pendingScope: SyncScopeRef?
    var pendingSentHash: String?
    var syncAttempts = 0
    var syncFailures = 0

    var automaticReady: Bool { paired && automatic && !needsReview && !scopes.isEmpty }

    func conflicts(for id: String) -> Set<SyncScopeKind> {
        id == selection ? conflicts : members[id]?.conflicts ?? []
    }

    func memberDetail(_ id: String) -> String {
        guard let member = id == selection ? self : members[id] else { return "" }
        if member.wsConnected { return "已连接" }
        if !member.supportsWs && !member.activeCursor.isEmpty { return "在线" }
        if member.coordinator.store.failures > 0 && automatic { return "等待重试" }
        return member.lastSync.isEmpty ? "" : "上次同步：" + member.lastSync
    }

    func memberOnline(_ id: String) -> Bool {
        guard let member = id == selection ? self : members[id] else { return false }
        return member.wsConnected || (!member.supportsWs && !member.activeCursor.isEmpty)
    }

    func memberRealtime(_ id: String) -> Bool {
        guard let member = id == selection ? self : members[id] else { return false }
        return member.wsConnected
    }

    func memberPlatform(_ id: String) -> String {
        return coordinator.store.forMember(id).platform
    }

    var onlineCount: Int { devices.filter { memberOnline($0) }.count }
    var realtimeCount: Int { devices.filter { memberRealtime($0) }.count }

    init(coordinator: SyncCoordinator = SyncCoordinator()) {
        self.coordinator = coordinator
        let store = coordinator.store
        devices = store.devices
        selection = store.selection
        address = store.address
        needsReview = store.needsReview
        automatic = store.automatic
        scopes = store.scopes
        lastNetwork = store.lastNetwork
        lastSync = store.lastSyncSummary
    }

    func reloadFromStore() {
        let store = coordinator.store
        if !store.devices.contains(store.selection), let next = store.devices.first { store.select(next) }
        paired = store.isPaired
        devices = store.devices
        selection = store.selection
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
        devices = store.devices
        selection = store.selection
        address = store.address
        needsReview = store.needsReview
        automatic = store.automatic
        scopes = store.scopes
        lastNetwork = store.lastNetwork
        lastSync = store.lastSyncSummary
    }

    func startMonitoring(app: Pocket) {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self, weak app] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, let app, app.foreground else { return }
                app.receiver.networkChanged(app: app)
                guard self.automaticReady else { return }
                self.networkDebounce?.cancel()
                self.networkDebounce = Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self.forced.formUnion(self.devices)
                    await self.syncNow(manual: false, app: app)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "desket.pocket.netmonitor"))
        pathMonitor = monitor
        restartSchedulers(app: app)
    }

    func stopSchedulers() {
        networkDebounce?.cancel()
        networkDebounce = nil
        for member in members.values { member.stopSchedulers() }
        members.removeAll()
        stopChangeWatcher()
        debounceTask?.cancel()
        debounceTask = nil
        periodicTask?.cancel()
        periodicTask = nil
        meshTask?.cancel()
        meshTask = nil
    }

    func restartSchedulers(app: Pocket) {
        stopSchedulers()
        if automatic && !needsReview && app.hasSyncGroup {
            meshTask = Task { [weak self, weak app] in
                while !Task.isCancelled {
                    guard let self, let app, app.foreground, self.automatic, !self.needsReview else { return }
                    await self.connectMeshIfNeeded(app: app)
                    try? await Task.sleep(for: .seconds(8))
                }
            }
        }
        guard automaticReady else { return }
        forced = Set(devices)
        armTimer(app: app)
    }

    // The timer wakes for the earliest member. Only members due for a check run.
    private func armTimer(app: Pocket) {
        periodicTask?.cancel()
        guard app.foreground, automaticReady else { return }
        let now = Date().timeIntervalSince1970
        let wait = devices.map { id in
            let peer = coordinator.store.forMember(id)
            guard !peer.address.isEmpty else { return 300.0 }
            return forced.contains(id) ? 0 : SyncProtocol.syncWait(lastCheckedAt: peer.checkedAt, failures: peer.failures, quietMinutes: 0, now: now)
        }.min() ?? 300
        periodicTask = Task { [weak self, weak app] in
            do { try await Task.sleep(for: .seconds(max(0.2, wait))) } catch { return }
            guard let self, let app, app.foreground, self.automaticReady else { return }
            while self.running || app.busy || self.pendingID != nil || self.preview != nil {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self.periodicTask = nil
            await self.syncNow(manual: false, app: app, periodic: true)
        }
    }

    private var protocolPaused = false

    func localModelKeys(_ body: JSON, app: Pocket, incoming: Bool = false) throws -> JSON {
        guard app.foreground, !app.savingModel, automatic, !needsReview,
              scopes.contains("model") else { throw PocketError("模型配置同步已关闭") }
        var service = app.service
        let result = try service.exchangeKey(body)
        if body.string("op") == "put" {
            app.service = service
            if app.current != nil { app.command("model.settings", service.settings) }
            if !incoming { app.receivedSyncChange(kind: "model") }
        }
        return result
    }

    private func syncModelKeys(app: Pocket) async throws -> Int {
        let peer = coordinator.store.serverFingerprint
        func verify() throws {
            try Task.checkCancellation()
            guard !peer.isEmpty, peer == coordinator.store.serverFingerprint, !PocketGroup.shared.removed(peer),
                  app.foreground, coordinator.store.automatic, !coordinator.store.needsReview,
                  coordinator.store.scopes.contains("model") else { throw PocketError("设备授权已变化") }
        }
        try verify()
        let local = try localModelKeys(["op": "index"], app: app).rows("providers")
        guard !local.isEmpty else { return 0 }
        let other = try await coordinator.request(route: "modelkeys", body: ["op": "index"]).rows("providers")
        var count = 0
        for item in local {
            try verify()
            let id = item.string("id"), base = item.string("baseUrl"), version = item.string("version")
            guard let match = other.first(where: { $0.string("id") == id && $0.string("baseUrl") == base }),
                  let remote = match["version"] as? String, remote != version else { continue }
            let send = version > remote
            var request: JSON = ["op": "get", "id": id, "baseUrl": base, "version": max(version, remote)]
            let payload: JSON
            if send { payload = try localModelKeys(request, app: app) }
            else { payload = try await coordinator.request(route: "modelkeys", body: request) }
            try verify()
            request["op"] = "put"
            request["expected"] = min(version, remote)
            if payload.flag("clear") { request["clear"] = true } else { request["apiKey"] = payload.string("apiKey") }
            let result: JSON
            if send { result = try await coordinator.request(route: "modelkeys", body: request) }
            else { result = try localModelKeys(request, app: app) }
            guard result.string("state") == "applied" else { throw PocketError("密钥同步未完成") }
            count += 1
        }
        return count
    }

    func memberFound(_ pin: String, app: Pocket) {
        guard app.foreground, automatic, !needsReview, Date() >= (foundAt[pin] ?? .distantPast) else { return }
        foundAt[pin] = Date().addingTimeInterval(2)
        if coordinator.store.contains(pin) {
            let id = devices.contains(pin) ? pin : "peer"
            guard !app.isOutboundDeviceRealtime(id) else { return }
            forced.insert(id)
            armTimer(app: app)
        } else {
            PocketGroup.shared.wakeNow(pin)
            Task { await connectMeshIfNeeded(app: app) }
        }
    }

    func connectMeshIfNeeded(app: Pocket) async {
        guard app.foreground, automatic, !needsReview, !app.busy, !meshConnecting, !running else { return }
        let live = Set(app.receiver.connectedDevices.map { PocketGroup.shared.link($0) })
        guard PocketGroup.shared.needsConnection(coordinator.store, live: live) else { return }
        meshConnecting = true
        defer { meshConnecting = false }
        let connected = await PocketGroup.shared.connect(coordinator, live: live) { [weak app] err in
            Task { @MainActor [weak app] in app?.recordIssue("mesh.connect", error: err) }
        }
        guard app.foreground, !Task.isCancelled else { return }
        if connected {
            reloadFromStore()
            restartSchedulers(app: app)
            scheduleMutationSync(immediate: true, app: app)
        }
    }

    func scheduleMutationSync(immediate: Bool = false, kind: String? = nil, app: Pocket) {
        scheduleMutationSync(immediate: immediate, kinds: kind.map { [$0] }, app: app)
    }

    private func scheduleMutationSync(immediate: Bool, kinds: [String]?, app: Pocket) {
        if let kinds, !kinds.isEmpty, kinds.count <= SyncScopeKind.allCases.count,
           kinds.allSatisfy({ SyncScopeKind(rawValue: $0) != nil }) {
            pendingKinds?.formUnion(kinds)
        } else {
            pendingKinds = nil
        }
        guard automaticReady, preview == nil, pendingID == nil else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self, weak app] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard let self, let app else { return }
            while !Task.isCancelled && (self.running || app.busy) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled else { return }
            self.debounceTask = nil
            await self.syncNow(manual: false, app: app)
        }
    }

    private func stopChangeWatcher() {
        watchVersion += 1
        activeCursor = ""
        liveSocket?.close()
        liveSocket = nil
        wsConnected = false
        watchedEndpoint = ""
        watchTask?.cancel()
        watchTask = nil
    }

    private func startChangeWatcher(app: Pocket) {
        let useWs = supportsWs
        let currentEndpoint = coordinator.store.address
        // Keep an already healthy live WebSocket open across syncs instead of tearing it down every exchange.
        if useWs && wsConnected && liveSocket != nil && watchTask != nil && !(watchTask?.isCancelled ?? true) && watchedEndpoint == currentEndpoint {
            return
        }
        watchVersion += 1
        let version = watchVersion
        watchTask?.cancel()
        liveSocket?.close()
        liveSocket = nil
        wsConnected = false
        watchedEndpoint = ""
        guard app.foreground, automaticReady, !activeCursor.isEmpty else { return }
        let cursor = activeCursor
        watchedEndpoint = currentEndpoint
        watchTask = Task { [weak self, weak app] in
            while !Task.isCancelled {
                guard let self, let app, app.foreground, self.automaticReady else { return }
                if useWs, let creds = self.coordinator.store.credentials(), !self.coordinator.store.address.isEmpty {
                    let endpoint = self.coordinator.store.address
                    self.watchedEndpoint = endpoint
                    do {
                        try await self.coordinator.client.watchSocket(
                            endpoint: endpoint,
                            fingerprint: creds.fingerprint,
                            bearer: creds.bearer,
                            onOpen: { [weak self, weak app] sock in
                                guard let self, let app, self.watchVersion == version else { sock.close(); return }
                                self.eventRegistry = app.deviceEvents
                                self.liveSocket = sock
                                self.wsConnected = true
                                self.watchFailures = 0
                                sock.send(DeviceEvents.ready)
                            },
                            onEvent: { [weak self, weak app] event in
                                guard let self, let app, self.watchVersion == version, let sock = self.liveSocket else { return }
                                switch event.string("type") {
                                case "removed":
                                    self.stopChangeWatcher()
                                    app.handleRemoteRemoval(pin: creds.fingerprint)
                                case "events.ready" where event.number("v") == 1:
                                    let pin = creds.fingerprint
                                    app.deviceEvents.attach(sock, peer: pin, active: { [weak self, weak sock] in
                                        guard let self, let sock else { return false }
                                        return self.liveSocket === sock && self.automaticReady && !PocketGroup.shared.removed(pin)
                                    }, write: { [weak sock] in sock?.send($0) })
                                case "event": app.deviceEvents.receive(sock, frame: event)
                                case "change":
                                    let next = event.string("cursor")
                                    guard next.isEmpty || self.lastNotifiedCursor != next else { return }
                                    self.lastNotifiedCursor = next
                                    if !next.isEmpty { self.activeCursor = next }
                                    let kinds = event["kinds"] as? [String] ?? [event.string("kind")]
                                    app.sync.scheduleMutationSync(immediate: true, kinds: kinds, app: app)
                                default: break
                                }
                            },
                            onClose: {})
                    } catch {
                        guard !Task.isCancelled, self.watchVersion == version else { return }
                        app.recordIssue("sync.socket." + String(self.selection.prefix(8)), error: error)
                    }
                    guard !Task.isCancelled, self.watchVersion == version else { return }
                    self.wsConnected = false
                    self.liveSocket = nil
                    self.activeCursor = ""
                    self.watchVersion += 1
                    self.coordinator.store.checkedAt = Date().timeIntervalSince1970
                    self.coordinator.store.failures += 1
                    app.sync.armTimer(app: app)
                    return
                }
                let startedAt = ContinuousClock.now
                do {
                    let resp = try await self.coordinator.request(
                        route: "changes",
                        body: ["cursor": self.activeCursor.isEmpty ? cursor : self.activeCursor, "scoped": true])
                    guard !Task.isCancelled else { return }
                    let next = resp.string("cursor")
                    if next.isEmpty {
                        self.watchFailures = min(10, self.watchFailures + 1)
                        let delay = SyncProtocol.retryDelay(failures: self.watchFailures)
                        try? await Task.sleep(for: .seconds(max(5, delay)))
                        continue
                    }
                    self.watchFailures = 0
                    if next != self.activeCursor {
                        self.activeCursor = next
                        try? await Task.sleep(for: .milliseconds(50))
                        guard !Task.isCancelled else { return }
                        app.sync.scheduleMutationSync(immediate: true, app: app)
                    } else if ContinuousClock.now - startedAt < .seconds(2) {
                        try? await Task.sleep(for: .seconds(5))
                    }
                } catch let err as PeerError where err.kind == .forbidden {
                    self.activeCursor = ""
                    return
                } catch {
                    if Task.isCancelled { return }
                    self.activeCursor = ""
                    self.coordinator.store.checkedAt = Date().timeIntervalSince1970
                    self.coordinator.store.failures += 1
                    app.sync.armTimer(app: app)
                    return
                }
            }
        }
    }

    #if os(iOS)
        nonisolated static let bgSyncIdentifier = PocketIdentity.bundleID + ".sync"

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

    func selectDevice(_ id: String, app: Pocket) {
        guard !running, !app.busy, pendingID == nil, preview == nil else { return }
        let unresolved = conflicts(for: id)
        stopSchedulers()
        coordinator.store.select(id)
        resetDevice()
        conflicts = unresolved
        reloadFromStore()
        restartSchedulers(app: app)
        if automaticReady { scheduleMutationSync(immediate: true, app: app) }
    }

    private func resetDevice() {
        liveSocket?.close()
        liveSocket = nil
        wsConnected = false
        watchedEndpoint = ""
        supportsWs = false
        activeCursor = ""
        pendingKinds = []
        lastFullCheck = 0
        turnsEnabled = false
        careActions = false
        conflicts.removeAll()
        watchFailures = 0
        message = ""
    }

    func pair(invite: String, app: Pocket) async {
        guard !running, !app.busy, pendingID == nil, preview == nil else { return }
        stopSchedulers()
        resetDevice()
        running = true
        message = "正在连接对方设备…"
        defer { running = false }
        do {
            _ = try await coordinator.pair(invite: invite)
            reloadFromStore()
            app.receiver.restart(app: app)
            message = "已加入设备组"
            restartSchedulers(app: app)
            scheduleMutationSync(immediate: true, app: app)
            app.recordSyncSuccess()
        } catch {
            message = error.localizedDescription
            restartSchedulers(app: app)
            app.recordIssue("sync.pair", error: error)
        }
    }

    func saveOptions(scopes newScopes: Set<String>, automatic newAuto: Bool, confirm: Bool = false, app: Pocket) {
        coordinator.store.scopes = newScopes
        coordinator.store.automatic = newAuto
        if confirm { coordinator.store.needsReview = false }
        reloadFromStore()
        conflicts = conflicts.filter { scopes.contains($0.rawValue) }
        if let preview, !scopes.contains(preview.scope.kind.rawValue) { self.preview = nil }
        app.receiver.restart(app: app)
        message = ""
        #if os(iOS)
            scheduleBackgroundRefresh()
        #endif
        restartSchedulers(app: app)
        if automaticReady {
            scheduleMutationSync(app: app)
        }
    }

    func verifyEndpoint(_ endpoint: String, app: Pocket) async {
        guard !running, !app.busy, pendingID == nil, preview == nil else { return }
        stopSchedulers()
        resetDevice()
        running = true
        message = "正在验证对方设备地址…"
        defer { running = false; restartSchedulers(app: app) }
        do {
            let hello = try await coordinator.verifyAndSaveEndpoint(endpoint)
            activeCursor = hello.cursor
            reloadFromStore()
            message = "地址验证成功，已更新连接"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.endpoint", error: error)
        }
    }

    func forget(id: String? = nil, app: Pocket) {
        guard !app.busy else { return }
        Task { await app.forgetDevice(outboundID: id ?? selection) }
    }

    @discardableResult
    func notifyAndForgetMember(_ idOrPin: String, notify: Bool) async -> String {
        let targetID = idOrPin.isEmpty ? selection : idOrPin
        let targetStore: PeerStore
        let memberSocket: PocketPeerClient.LiveSocket?
        if targetID == selection {
            targetStore = coordinator.store
            memberSocket = liveSocket
        } else if let m = members[targetID] {
            targetStore = m.coordinator.store
            memberSocket = m.liveSocket
        } else {
            targetStore = coordinator.store.forMember(targetID)
            memberSocket = nil
        }
        let fp = targetStore.serverFingerprint.isEmpty ? (targetID == "peer" ? "" : targetID) : targetStore.serverFingerprint
        let creds = targetStore.credentials()
        let endpoint = targetStore.address
        if notify {
            if let sock = memberSocket {
                sock.send(["type": "removed", "by": PocketGroup.shared.pin])
            }
            if let creds, !endpoint.isEmpty {
                _ = try? await coordinator.client.post(
                    endpoint: endpoint, fingerprint: creds.fingerprint, bearer: creds.bearer,
                    route: "leave", body: ["pin": PocketGroup.shared.pin])
            } else if memberSocket != nil {
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        if targetID == selection || (!fp.isEmpty && fp == coordinator.store.serverFingerprint) {
            resetDevice()
            stopSchedulers()
        }
        if let removed = members.removeValue(forKey: targetID) {
            removed.resetDevice()
            removed.stopSchedulers()
        }
        if !fp.isEmpty, let removedByPin = members.removeValue(forKey: fp) {
            removedByPin.resetDevice()
            removedByPin.stopSchedulers()
        }
        if !fp.isEmpty {
            coordinator.store.forgetMember(fp)
        } else if targetID == selection {
            coordinator.store.clearAll()
        }
        activeCursor = ""
        conflicts.removeAll()
        preview = nil
        pendingID = nil
        pendingScope = nil
        pendingSentHash = nil
        #if os(iOS)
            if coordinator.store.devices.isEmpty {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgSyncIdentifier)
            }
        #endif
        reloadFromStore()
        return fp
    }

    // MARK: - Full Bidirectional Sync

    func syncNow(manual: Bool, app: Pocket, periodic: Bool = false) async {
        guard !running, !needsReview, !scopes.isEmpty, pendingID == nil, preview == nil, !app.busy, manual || automatic else { return }
        if manual { protocolPaused = false }
        guard !protocolPaused || manual else { return }
        running = true
        DiagnosticLogger.shared.info(module: "sync", code: "sync.exchange.started", category: .business, status: .started, details: ["manual": manual, "periodic": periodic])
        defer {
            running = false
            exchangingID = ""
            armTimer(app: app)
            DiagnosticLogger.shared.info(module: "sync", code: "sync.exchange.finished", category: .business, details: ["failures": syncFailures])
        }
        reloadFromStore()
        // Sync currently online peers first so an offline peer (e.g. an exited PC) never delays live mobile sync.
        let targets = devices.sorted { a, b in
            let ao = memberOnline(a), bo = memberOnline(b)
            if ao != bo { return ao }
            return a == selection && b != selection
        }
        for id in Array(members.keys) where !targets.contains(id) { members.removeValue(forKey: id)?.stopSchedulers() }
        let now = Date().timeIntervalSince1970
        let scopedKinds = periodic || manual || pendingKinds?.isEmpty != false ? nil : pendingKinds
        if !periodic { pendingKinds = [] }
        for id in targets {
            guard app.foreground, !Task.isCancelled else { return }
            let targetMember: SyncManager
            if id == selection {
                targetMember = self
            } else {
                let member = members[id] ?? SyncManager(coordinator: SyncCoordinator(store: coordinator.store.forMember(id)))
                members[id] = member
                member.reloadFromStore()
                targetMember = member
            }
            let peer = targetMember.coordinator.store
            let force = forced.remove(id) != nil
            if !manual && !force && (periodic || peer.failures > 0) &&
                SyncProtocol.syncWait(lastCheckedAt: peer.checkedAt, failures: peer.failures, quietMinutes: 0, now: now) > 0 { continue }
            exchangingID = id
            let narrow = targetMember.wsConnected && !force && peer.failures == 0 &&
                SyncProtocol.syncWait(lastCheckedAt: targetMember.lastFullCheck, failures: 0, quietMinutes: 0, now: now) > 0
            await targetMember.exchange(manual: manual, scopedKinds: narrow ? scopedKinds : nil, app: app)
        }
        if PocketGroup.shared.removed(coordinator.store.serverFingerprint) {
            watchTask?.cancel()
            resetDevice()
            reloadFromStore()
        }
    }

    private func exchange(manual: Bool, scopedKinds: Set<String>?, app: Pocket) async {
        guard paired else {
            coordinator.store.checkedAt = Date().timeIntervalSince1970
            coordinator.store.failures += 1
            return
        }
        if !manual && (needsReview || !automatic || preview != nil || pendingID != nil || app.busy) {
            return
        }
        syncAttempts += 1
        syncLiveShown = false
        let accentHex = app.activePalette?.accent?.hexString ?? app.themeAccentPair.darkHex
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
            if manual { publishSyncLive(subtitle: "正在连接对方设备…", progress: nil) }
        #endif
        defer {
            coordinator.store.checkedAt = Date().timeIntervalSince1970
            #if os(iOS)
                if manual { UIApplication.shared.isIdleTimerDisabled = prevIdleDisabled }
                app.external.endBackgroundWork(bgTask)
            #endif
        }

        var connected = false
        do {
            DiagnosticLogger.shared.info(module: "sync", code: "sync.handshake.started", category: .business, status: .started)
            var hello: SyncCoordinator.HelloResult
            do {
                hello = try await coordinator.connect()
            } catch let err as PeerError where err.kind == .network {
                if !PocketGroup.shared.id.isEmpty { throw err }
                // Retry once after brief LAN discovery scan
                discovery.start { _ in }
                try? await Task.sleep(for: .milliseconds(2500))
                let peers = discovery.currentPeers()
                discovery.stop()
                if peers.isEmpty { throw err }
                hello = try await coordinator.connect(discovered: peers)
            }
            DiagnosticLogger.shared.info(module: "sync", code: "sync.handshake.succeeded", category: .business, details: ["websocket": hello.supportsWs])

            reloadFromStore()
            connected = true
            activeCursor = hello.cursor
            supportsWs = hello.supportsWs
            if !hello.desktopNeedsReview && hello.desktopAutomatic { startChangeWatcher(app: app) }
            else { stopChangeWatcher() }

            if hello.desktopNeedsReview {
                message = "请在对方设备确认同步范围后完成配对"
                #if os(iOS)
                    if syncLiveShown { app.external.endProgress(kind: .sync) }
                #endif
                return
            }

            let shared = scopes.intersection(hello.desktopScopes)
            careActions = shared.contains("care") && hello.careActions && hello.desktopAutomatic
            turnsEnabled = shared.contains("messages") && hello.turns && hello.desktopAutomatic
            var effective = shared
            // A mobile member can share its library even before opening a matching character.
            if hello.mobile && (app.current == nil || hello.characterID != app.current?.identity || hello.characterVersion != app.current?.version) {
                effective.subtract(SyncScopeKind.characterThreeWayScopes.map(\.rawValue))
                effective.remove("messages")
                turnsEnabled = false
                careActions = false
            }
            if let scopedKinds, wsConnected, !effective.isEmpty {
                effective.formIntersection(scopedKinds)
                if effective.isEmpty { return }
            }
            if effective.isEmpty {
                message = "双方尚未开启共同的同步范围"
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
                DiagnosticLogger.shared.info(module: "sync", code: "sync.merge.started", category: .business, status: .started, details: ["scope": kind.rawValue])
                do {
                    guard let ref = makeScopeRef(kind: kind, app: app) else { continue }
                    guard let localVal = readLocalScope(ref, app: app) else { continue }
                    let localHash = SyncProtocol.canonicalHash(localVal)
                    let key = ref.baselineKey
                    let baseline = coordinator.store.baseline(for: key)
                    let knownRev = (!manual && baseline == localHash) ? coordinator.store.remoteRevision(for: key) : nil

                    var readBody: JSON = ["scope": ref.json]
                    if let knownRev { readBody["knownRevision"] = knownRev }
                    let remoteResp = try await coordinator.request(route: "read", body: readBody)
                    guard app.foreground, !Task.isCancelled else { return }
                    let remoteRev = remoteResp.string("revision")
                    if remoteResp.flag("unchanged") {
                        newConflicts.remove(kind)
                        continue
                    }
                    let remoteVal = remoteResp.object("value")
                    let dir = SyncProtocol.direction(kind: kind, localValue: localVal, remoteValue: remoteVal, baseline: baseline)
                    switch dir {
                    case .same:
                        coordinator.store.setBaseline(localHash, for: key, snapshot: localVal)
                        if !remoteRev.isEmpty { coordinator.store.setRemoteRevision(remoteRev, for: key) }
                        newConflicts.remove(kind)
                    case .pull:
                        guard let checkLocal = readLocalScope(ref, app: app),
                            SyncProtocol.canonicalHash(checkLocal) == localHash
                        else { continue }
                        try applyLocalScope(ref, value: remoteVal, app: app)
                        if kind == .model { app.receivedSyncChange(kind: kind.rawValue) }
                        let appliedHash = SyncProtocol.canonicalHash(readLocalScope(ref, app: app) ?? remoteVal)
                        coordinator.store.setBaseline(appliedHash, for: key, snapshot: readLocalScope(ref, app: app))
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
                            coordinator.store.setBaseline(localHash, for: key, snapshot: localVal)
                            newConflicts.remove(kind)
                            updatedCount += 1
                        }
                    case .conflict:
                        guard hello.desktopAutomatic, let merged = SyncProtocol.merge(kind, localVal, remoteVal,
                            previous: coordinator.store.fields(for: key), initial: baseline == nil,
                            remoteTime: remoteResp.number("updatedAt")) else {
                            newConflicts.insert(kind)
                            continue
                        }
                        let hash = SyncProtocol.canonicalHash(merged)
                        let unchanged = hash == SyncProtocol.canonicalHash(remoteVal)
                        guard let latest = readLocalScope(ref, app: app), SyncProtocol.canonicalHash(latest) == localHash else { continue }
                        if !unchanged {
                            let receipt = try await coordinator.request(route: "apply", body: [
                                "scope": ref.json, "revision": remoteRev, "value": merged,
                            ])
                            guard receipt.string("state") == "applied" else { continue }
                        }
                        guard let current = readLocalScope(ref, app: app), SyncProtocol.canonicalHash(current) == localHash else { continue }
                        if hash != localHash {
                            try applyLocalScope(ref, value: merged, app: app)
                            if kind == .model { app.receivedSyncChange(kind: kind.rawValue) }
                        }
                        coordinator.store.setBaseline(hash, for: key, snapshot: merged)
                        if unchanged { coordinator.store.setRemoteRevision(remoteRev, for: key) }
                        newConflicts.remove(kind)
                        updatedCount += 1
                    }
                    DiagnosticLogger.shared.info(module: "sync", code: "sync.merge.succeeded", category: .business, details: ["scope": kind.rawValue])
                } catch where kind == .model {
                    if let peer = error as? PeerError, peer.kind != .protocolError { throw peer }
                    if error is CancellationError { throw error }
                    newConflicts.insert(.model)
                    app.recordIssue("sync.model", error: error)
                }
            }
            var retryModel = false
            if hello.supportsModelKeys, hello.desktopAutomatic, automatic, effective.contains("model"),
               !newConflicts.contains(.model) {
                do {
                    updatedCount += try await syncModelKeys(app: app)
                } catch {
                    if Task.isCancelled { return }
                    if let peer = error as? PeerError, peer.kind == .forbidden { throw peer }
                    retryModel = true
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
                    categories: pkgCats, library: app.packageLibrary, manual: manual, supportsObjects: hello.supportsObjects
                ) { [weak self] detail, ratio in
                    #if os(iOS)
                        Task { @MainActor [weak self] in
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
                    app.receivedSyncChange(kind: nil)
                }
                if up > 0 { updatedCount += up }
            }

            // Finish unrelated work before retrying through the normal per-device backoff.
            if retryModel { throw PocketError("模型配置尚未同步完成，稍后会自动重试") }
            if scopedKinds == nil { lastFullCheck = Date().timeIntervalSince1970 }
            if !supportsWs || !activeCursor.isEmpty { coordinator.store.failures = 0 }
            let timeStr = Date().formatted(date: .omitted, time: .shortened)
            let statusText: String
            if !conflicts.isEmpty {
                statusText = "\(timeStr) 发现 \(conflicts.count) 项冲突待选择"
            } else if updatedCount > 0 {
                statusText = "\(timeStr) 已同步 \(updatedCount) 项变更"
            } else {
                statusText = "\(timeStr) 已是最新"
            }
            coordinator.store.lastSyncSummary = statusText
            lastSync = statusText
            message = manual ? statusText : ""
            #if os(iOS)
                if syncLiveShown {
                    app.external.completeProgress(
                        kind: .sync,
                        accentHex: accentHex,
                        state: .init(
                            title: "设备同步",
                            subtitle: conflicts.isEmpty ? (updatedCount > 0 ? "已同步 \(updatedCount) 项变更" : "已是最新") : "部分内容待确认",
                            detail: conflicts.isEmpty ? "" : "发现 \(conflicts.count) 项冲突待选择",
                            avatarFile: nil,
                            step: nil,
                            totalSteps: nil,
                            progress: 1,
                            completed: true),
                        dismissAfter: 8)
                }
            #endif
        } catch let err as PeerError where err.kind == .forbidden {
            #if os(iOS)
                if syncLiveShown { app.external.endProgress(kind: .sync) }
            #endif
            stopChangeWatcher()
            if err.revoked {
                let fp = coordinator.store.serverFingerprint
                app.handleRemoteRemoval(pin: fp)
                return
            }
            coordinator.store.failures += 1
            syncFailures += 1
            message = "对方设备已取消配对或授权失效，请重新配对"
            app.recordIssue("sync.forbidden." + String(selection.prefix(8)), error: err)
        } catch let err as PeerError where err.kind == .protocolError {
            #if os(iOS)
                if syncLiveShown { app.external.endProgress(kind: .sync) }
            #endif
            guard !Task.isCancelled else { return }
            protocolPaused = true
            syncFailures += 1
            coordinator.store.failures = max(coordinator.store.failures + 1, 5)
            coordinator.store.checkedAt = Date().timeIntervalSince1970
            message = err.localizedDescription
            if syncFailures <= 3 {
                app.recordIssue("sync.protocol." + String(selection.prefix(8)), error: err)
            }
        } catch {
            #if os(iOS)
                if syncLiveShown { app.external.endProgress(kind: .sync) }
            #endif
            guard !Task.isCancelled else { return }
            if !connected && !wsConnected { activeCursor = "" }
            syncFailures += 1
            coordinator.store.failures += 1
            if manual { message = error.localizedDescription }
            if coordinator.store.failures <= 3 || coordinator.store.failures % 6 == 0 {
                let phase = connected ? "data" : "connect"
                app.recordIssue("sync." + phase + "." + String(selection.prefix(8)), error: error)
            }
            DiagnosticLogger.shared.error(module: "sync", code: "sync.exchange.failed", error: error, details: ["outcome": "failed", "connected": connected])
        }
    }

    // MARK: - Manual Pull Preview / Apply / Push

    func pullPreview(kind: SyncScopeKind, app: Pocket) async {
        guard paired, !running, scopes.contains(kind.rawValue) else { return }
        guard let ref = makeScopeRef(kind: kind, app: app) else {
            message = "请先启动角色后再同步角色数据"
            return
        }
        guard let localVal = readLocalScope(ref, app: app) else { return }
        running = true
        defer { running = false }
        do {
            _ = try await coordinator.connect()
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
                throw PocketError("手机端内容已发生变化，请重新获取预览")
            }
            let revResp = try await coordinator.request(route: "revision", body: ["scope": preview.scope.json])
            guard app.foreground, self.preview == preview, !needsReview, scopes.contains(preview.scope.kind.rawValue),
                  let current = readLocalScope(preview.scope, app: app),
                  SyncProtocol.canonicalHash(current) == preview.localRevision,
                  revResp.string("revision") == preview.remoteRevision else {
                self.preview = nil
                throw PocketError("两端内容已发生变化，请重新获取预览")
            }
            let remoteVal = try preview.value()
            try applyLocalScope(preview.scope, value: remoteVal, app: app)
            let appliedHash = SyncProtocol.canonicalHash(readLocalScope(preview.scope, app: app) ?? remoteVal)
            let key = preview.scope.baselineKey
            coordinator.store.setBaseline(appliedHash, for: key, snapshot: readLocalScope(preview.scope, app: app))
            if !preview.remoteRevision.isEmpty {
                coordinator.store.setRemoteRevision(preview.remoteRevision, for: key)
            }
            conflicts.remove(preview.scope.kind)
            self.preview = nil
            if preview.scope.kind == .model {
                app.receivedSyncChange(kind: "model")
                scheduleMutationSync(immediate: true, kind: "model", app: app)
            }
            message = "已用对方设备上的「\(preview.scope.kind.label)」替换本机内容"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.apply", error: error)
        }
    }

    func pushManual(kind: SyncScopeKind, app: Pocket) async {
        guard paired, !running, scopes.contains(kind.rawValue) else { return }
        guard let ref = makeScopeRef(kind: kind, app: app) else {
            message = "请先启动角色后再发送到对方设备"
            return
        }
        guard let localVal = readLocalScope(ref, app: app) else { return }
        running = true
        defer { running = false }
        do {
            _ = try await coordinator.connect()
            let revResp = try await coordinator.request(route: "revision", body: ["scope": ref.json])
            let remoteRev = revResp.string("revision")
            let pushResp = try await coordinator.request(route: "push", body: [
                "scope": ref.json, "revision": remoteRev, "value": localVal,
            ])
            let id = pushResp.string("id")
            guard !id.isEmpty else { throw PocketError("对方设备未受理写入请求") }
            pendingID = id
            pendingScope = ref
            pendingSentHash = SyncProtocol.canonicalHash(localVal)
            message = "已发送到对方设备，请在对方设备确认替换"
        } catch {
            message = error.localizedDescription
            app.recordIssue("sync.push", error: error)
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
                if let scope = pendingScope, let hash = pendingSentHash {
                    coordinator.store.setBaseline(hash, for: scope.baselineKey)
                    conflicts.remove(scope.kind)
                }
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "对方设备已确认并应用变更"
                scheduleMutationSync(immediate: true, app: app)
            case "rejected":
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "对方设备已拒绝本次替换请求"
            case "pending":
                message = "对方设备仍在等待确认…"
            default:
                pendingID = nil
                pendingScope = nil
                pendingSentHash = nil
                message = "该确认请求已过期"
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
        message = "已取消操作"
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

    func receiveModel(_ route: String, body: JSON, app: Pocket) throws -> JSON {
        let value = app.service.syncPayload
        let revision = SyncProtocol.canonicalHash(value)
        if route == "apply" {
            guard !app.busy, revision == body.string("revision") else { throw PocketError("请重新核对模型设置") }
            let incoming = body.object("value")
            guard incoming["baseUrl"] is String, incoming["model"] is String,
                  incoming["memoryModel"] is String, incoming["enabled"] is Bool else { throw PocketError("模型设置格式无效") }
            if let providers = incoming["providers"] as? [JSON], providers.isEmpty { throw PocketError("模型服务列表为空") }
            try applyLocalScope(SyncScopeRef(kind: .model), value: incoming, app: app)
            return ["state": "applied"]
        }
        guard route == "read" || route == "revision" else { throw PocketError("模型操作无效") }
        if body.string("knownRevision") == revision { return ["unchanged": true, "revision": revision] }
        return ["value": value, "revision": revision]
    }

    private func applyLocalScope(_ ref: SyncScopeRef, value: JSON, app: Pocket) throws {
        if ref.kind == .model {
            guard !app.savingModel else { throw PocketError("模型服务正在保存，请稍后同步") }
            if value.string("baseUrl").isEmpty && !app.service.base.isEmpty {
                throw PocketError("对方未配置模型服务，已保留本机设置")
            }
            if value["providers"] != nil {
                app.service = try app.service.importingPortable(value)
                if app.current != nil { app.command("model.settings", app.service.settings) }
                return
            }
            var next = app.service
            let newBase = value.string("baseUrl").trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if next.hasKey && newBase != next.base {
                let oldO = try? ModelService.origin(of: next.base)
                let newO = try? ModelService.origin(of: newBase)
                guard let oldO, let newO, oldO == newO else {
                    throw PocketError("服务地址已变更，请先核对本机访问密钥")
                }
            }
            next.base = newBase
            next.wireProtocol = "chat"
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

    func settleCare(pack: ResourcePack, action: String, local: JSON) async throws -> JSON {
        let ref = SyncScopeRef(kind: .care, characterID: pack.identity, version: pack.version)
        let key = ref.baselineKey
        let matched = coordinator.store.baseline(for: key) == SyncProtocol.canonicalHash(local)
        if !matched && local["at"] != nil { return [:] }
        let actionID = UUID().uuidString
        do {
            let revision: String
            if matched, let saved = coordinator.store.remoteRevision(for: key) { revision = saved }
            else {
                let remote = try await coordinator.request(route: "revision", body: ["scope": ref.json], fastConnect: true)
                revision = remote.string("revision")
            }
            let data = try await coordinator.request(route: "care", body: [
                "scope": ref.json, "action": action, "actionId": actionID, "revision": revision,
            ], fastConnect: true)
            return ["settled": data.object("value"), "actionId": actionID, "settledRevision": data.string("revision")]
        } catch let error as PeerError where error.kind == .network { return [:] }
    }

    func rememberCare(pack: ResourcePack, result: JSON) {
        let key = SyncScopeRef(kind: .care, characterID: pack.identity, version: pack.version).baselineKey
        coordinator.store.setBaseline(SyncProtocol.canonicalHash(result.object("settled")), for: key)
        coordinator.store.setRemoteRevision(result.string("settledRevision"), for: key)
    }

    private func messageBaselineKey(_ scope: JSON, _ session: String) -> String {
        let parts = [scope.string("characterId"), scope.string("version"), session]
        return "messages.v2." + parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private func rememberMessages(_ key: String, local: String, remote: String, ids: [String]) {
        let base: JSON = ["local": local, "remote": remote, "ids": ids]
        if let data = try? JSONSerialization.data(withJSONObject: base), let str = String(data: data, encoding: .utf8) {
            coordinator.store.setBaseline(str, for: key)
        }
    }

    func reserve(pack: ResourcePack, session: String) async throws -> JSON? {
        guard turnsEnabled, automaticReady, scopes.contains("messages"), !session.isEmpty else { return nil }
        let key = messageBaselineKey(SyncScopeRef(kind: .messages, characterID: pack.identity, version: pack.version).json, session)
        let saved = coordinator.store.baseline(for: key).flatMap { try? Data($0.utf8).object() }
        let turnID = UUID().uuidString
        let scope: JSON = ["kind": "messages", "characterId": pack.identity, "version": pack.version]
        let body: JSON = ["scope": scope, "op": "reserve", "id": session, "turnId": turnID,
                          "revision": saved?.string("remote") ?? ""]
        do {
            let result = try await coordinator.request(route: "messages", body: body, fastConnect: true)
            guard result.string("turnId") == turnID else { throw PocketError("发送权确认失败，请重新同步") }
            return body
        } catch let error as PeerError where error.kind == .network { return nil }
    }

    @discardableResult func finishTurn(_ reservation: JSON, committed: Bool, app: Pocket) async -> Bool {
        var body = reservation
        var target = body.object("scope")
        target["sessionId"] = body.string("id")
        if committed, let data = app.syncRead(scope: target, afterCommit: true) {
            let pair = Array(data.rows("rows").suffix(2))
            if pair.count == 2, pair[0].string("role") == "user", pair[1].string("role") == "assistant" {
                body["op"] = "append"
                body["info"] = data.object("info")
                body["rows"] = pair
                let device = selection
                if let receipt = try? await coordinator.request(route: "messages", body: body, fastConnect: true) {
                    let key = messageBaselineKey(target, body.string("id"))
                    let saved = coordinator.store.baseline(for: key).flatMap { try? Data($0.utf8).object() }
                    guard selection == device, (saved?.string("remote") ?? "") == body.string("revision") else { return false }
                    let ids = data.rows("rows").map { $0.string("id") }
                    let known = Set(saved?["ids"] as? [String] ?? []).union(ids.suffix(2))
                    let shared = ids.filter { known.contains($0) }
                    let local = shared.count == ids.count ? data.string("revision") : ""
                    rememberMessages(key, local: local, remote: receipt.string("revision"), ids: shared)
                    return !local.isEmpty
                }
            }
        }
        body = reservation
        body["op"] = "release"
        _ = try? await coordinator.request(route: "messages", body: body, fastConnect: true)
        return false
    }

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
            let baseKey = messageBaselineKey(baseScope, sessionID)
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

            // A later message can extend a previously synchronized turn.
            let additions = localRows.filter { !baseIDs.contains($0.string("id")) }
            if desktopAuto && !additions.isEmpty {
                let info = localData.object("info")
                var cursor = 0
                while cursor < additions.count {
                    var end = min(additions.count, cursor + SyncProtocol.uploadMessageBatch)
                    let last = additions[end - 1]
                    if end < additions.count && last.string("role") == "user" && last.string("turnId").isEmpty { end -= 1 }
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
                        "revision": currentRemoteRev, "known": localIDs, "offset": offset, "multiReply": true,
                    ])
                    guard page.string("revision") == currentRemoteRev else { throw PocketError("会话已更新，请重新同步") }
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

            if !currentRemoteRev.isEmpty && (desktopAuto || additions.isEmpty) {
                rememberMessages(baseKey, local: currentLocalRev, remote: currentRemoteRev, ids: localIDs)
            }
        }
        return changes
    }

    // MARK: - Multi-Character Group Chat Sync

    private func syncGroups(desktopAuto: Bool, app: Pocket) async throws -> Int {
        try app.groups.load()
        let hidden = coordinator.store.hiddenGroups
        let localRecords = app.groups.records.filter(SyncProtocol.isSyncableGroupRecord)
        let local = Dictionary(uniqueKeysWithValues: localRecords.map { ($0.string("id"), SyncProtocol.groupHead($0)) })

        let indexResp = try await coordinator.request(route: "groups", body: ["op": "index"])
        let remoteIDs = Set((indexResp["ids"] as? [String] ?? []).prefix(100))

        var changes = 0
        let heads = indexResp["heads"] as? [String: String]
        for id in remoteIDs where !hidden.contains(id) {
            if let known = local[id], heads == nil || heads?[id] == known { continue }
            let readResp = try await coordinator.request(route: "groups", body: ["op": "read", "id": id])
            let record = readResp.object("record")
            if record.string("id") == id, !coordinator.store.hiddenGroups.contains(id), SyncProtocol.isSyncableGroupRecord(record),
               try app.groups.importSynced(record) {
                app.receivedSyncChange(kind: "groups")
                changes += 1
            }
        }
        if desktopAuto {
            for record in app.groups.records.filter(SyncProtocol.isSyncableGroupRecord) {
                let id = record.string("id")
                if remoteIDs.contains(id), heads == nil || heads?[id] == SyncProtocol.groupHead(record) { continue }
                let resp = try await coordinator.request(route: "groups", body: [
                    "op": "append", "record": SyncProtocol.sanitizedGroupForUpload(record),
                ])
                if resp.flag("added") { changes += 1 }
            }
        }
        return changes
    }
}
