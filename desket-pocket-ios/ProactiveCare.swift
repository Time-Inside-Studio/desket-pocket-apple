import SwiftUI
import UserNotifications

#if os(iOS)
    import BackgroundTasks
#endif

@Observable final class ProactiveCareScheduler {
    private var timerTask: Task<Void, Never>?
    private(set) var checking = false

    #if os(iOS)
        nonisolated static let bgCareIdentifier = PocketIdentity.bundleID + ".care"
    #endif

    func schedule(app: Pocket) {
        timerTask?.cancel()
        timerTask = nil
        guard let pack = app.current, app.service.enabled else {
            #if os(iOS)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgCareIdentifier)
            #endif
            return
        }
        let proactive = app.view.object("proactive")
        guard proactive.number("next") > 0 else {
            UserDefaults.standard.removeObject(forKey: "pocket.careNext")
            #if os(iOS)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgCareIdentifier)
            #endif
            return
        }
        let nextMs = proactive.number("next")
        if nextMs > 0 {
            UserDefaults.standard.set(nextMs, forKey: "pocket.careNext")
        }
        #if os(iOS)
            if UserDefaults.standard.bool(forKey: "careNotifications") {
                let req = BGAppRefreshTaskRequest(identifier: Self.bgCareIdentifier)
                let dueDate = nextMs > 0 ? Date(timeIntervalSince1970: nextMs / 1000) : Date(timeIntervalSinceNow: 15 * 60)
                req.earliestBeginDate = max(Date(timeIntervalSinceNow: 15 * 60), dueDate)
                BGTaskScheduler.shared.submitTaskRequest(req) { _ in }
            }
        #endif

        let packID = pack.id
        timerTask = Task { [weak self, weak app] in
            while !Task.isCancelled {
                guard let self, let app, app.current?.id == packID else { return }
                let nextVal = app.view.object("proactive").number("next")
                let nowMs = Date().timeIntervalSince1970 * 1000
                let waitSec = nextVal > nowMs ? max(1.0, (nextVal - nowMs) / 1000.0) : 60.0
                do { try await Task.sleep(for: .seconds(min(waitSec, 300))) } catch { return }
                guard !Task.isCancelled, app.current?.id == packID else { return }
                await self.checkNow(app: app, background: false)
            }
        }
    }

    func stop() {
        timerTask?.cancel()
        timerTask = nil
    }

    func checkNow(app: Pocket, background: Bool) async {
        guard !checking, !app.busy, app.service.enabled, let pack = app.current else { return }
        let reply = !app.view.object("proactive").string("replyKind").isEmpty
        let chatting = app.showingConversation || app.page == .direct
        if !background && (!app.draft.isEmpty || (chatting && !reply) || app.showingWardrobe) { return }
        if background && !UserDefaults.standard.bool(forKey: "careNotifications") { return }

        checking = true
        defer { checking = false }

        guard let dueView = app.callCoreReadOnly("proactive.due"), dueView.flag("due") else { return }
        var desktopHandles = false
        if !reply {
            desktopHandles = await app.sync.coordinator.desktopHandlesCare(
                characterID: pack.identity, version: pack.version)
        }
        guard !Task.isCancelled, app.current?.id == pack.id else { return }

        let target = app.service
        let realityRevision = app.reality.revision
        var input: JSON = ["desktop": desktopHandles, "key": pack.id, "visible": !background && chatting]
        if !desktopHandles {
            let session = app.view.object("proactive").string("dailySessionId")
            input["reality"] = await app.reality.snapshot(role: pack.identity, session: session,
                                                         foreground: !background && app.foreground, care: true)
        }
        guard !Task.isCancelled, !app.busy, app.current?.id == pack.id, app.service.enabled,
              app.service.base == target.base, app.service.activeProviderID == target.activeProviderID,
              app.service.model == target.model, app.draft.isEmpty, !app.showingWardrobe,
              !background || UserDefaults.standard.bool(forKey: "careNotifications") else { return }
        guard let prepared = app.callCore("proactive.prepare", input) else {
            return
        }
        let reqID = prepared.string("id")
        let body = prepared.object("body")
        guard !reqID.isEmpty, !body.isEmpty else {
            schedule(app: app)
            return
        }

        let base = app.service.base
        let result: JSON
        do {
            let response = try await app.service.requestAssist(
                body, expectedBase: base, character: pack.identity, kind: "care")
            result = ["id": reqID, "response": response, "background": background]
        } catch {
            result = ["id": reqID, "failed": true, "background": background]
            app.recordIssue("proactive.care", error: error)
        }

        guard app.current?.id == pack.id else { return }
        let realityChanged = input["reality"] != nil && app.reality.revision != realityRevision
        let cancelled = realityChanged || !app.draft.isEmpty || app.showingWardrobe || app.service.base != base || !app.service.enabled
        if let finished = app.callCore("proactive.finish", cancelled ? ["id": reqID, "cancel": true] : result) {
            if finished.flag("followupSent") { app.syncNewMessage() }
            let careMessage = finished.string("careMessage")
            if !careMessage.isEmpty && background {
                app.effects.postCareNotification(
                    characterName: pack.name, characterID: pack.identity, text: careMessage)
            }
        }
        schedule(app: app)
    }
}

struct ProactiveCarePage: View {
    @Environment(Pocket.self) private var app
    @AppStorage("careNotifications") private var careNotifications = false
    @State private var messagingEnabled = false
    @State private var followupEnabled = true
    @State private var checkInEnabled = false
    @State private var careEnabled = false
    @State private var minHours = 2.0
    @State private var maxHours = 6.0
    @State private var quietStart = 23
    @State private var quietEnd = 8
    @State private var maxUnanswered = 2
    @State private var loaded = false

    private var proactive: JSON { app.view.object("proactive") }

    var body: some View {
        Form {
            if app.current == nil {
                Section {
                    ContentUnavailableView("请先启动角色", systemImage: "heart.text.square", description: Text("主动关心按当前角色单独设置"))
                }
            } else {
                if let pack = app.current { RealitySettings(role: pack.identity).id(pack.identity) }
                Section {
                    if !app.service.enabled {
                        Label("请先在「设置 → 聊天与智能 → AI 聊天服务」开启在线聊天", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Toggle("主动消息发送", isOn: $messagingEnabled)
                    Toggle("对话后主动补充", isOn: $followupEnabled)
                        .disabled(!messagingEnabled)
                    Toggle("长时间未回复时主动跟进", isOn: $checkInEnabled)
                        .disabled(!messagingEnabled)
                    HStack {
                        Toggle("日常主动关心", isOn: $careEnabled)
                            .disabled(!messagingEnabled)
                        InfoTip(
                            title: "主动关心",
                            detail: "每次主动关心会调用聊天模型。发消息后冷却 30 分钟，电脑端负责时自动避让，可设免打扰时段与等待上限"
                        )
                    }
                    let active = proactive.object("activeSession")
                    let sessions = app.view.rows("sessions")
                    Picker("主动消息会话", selection: Binding(
                        get: { active.string("mode") == "manual" ? active.string("id") : "" },
                        set: { id in
                            app.command("session.active", ["mode": id.isEmpty ? "last-used" : "manual", "id": id])
                        }
                    )) {
                        Text("跟随最近使用的会话").tag("")
                        ForEach(sessions.indices, id: \.self) { index in
                            let row = sessions[index]
                            Text(row.string("title").isEmpty ? "新会话" : row.string("title")).tag(row.string("id"))
                        }
                    }
                    Toggle("后台关心通知", isOn: $careNotifications)
                        .onChange(of: careNotifications) { _, on in
                            guard on else { return }
                            Task {
                                let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                                if !granted {
                                    careNotifications = false
                                    app.failure = "请在系统设置中允许通知以接收主动关心"
                                }
                            }
                        }
                } header: {
                    Text(app.current?.name ?? "主动关心")
                } footer: {
                    Text("角色会根据话题在约半小时、一小时或三小时后考虑跟进，你回复后自动取消。三类主动消息每天合计最多尝试生成 3 次")
                }

                Section("日常关心间隔（小时）") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("最短间隔", value: String(format: "%.1f 小时", minHours))
                        Slider(value: $minHours, in: 0.5...24.0, step: 0.5)
                            .onChange(of: minHours) { _, val in
                                if maxHours < val { maxHours = val }
                            }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("最长间隔", value: String(format: "%.1f 小时", maxHours))
                        Slider(value: $maxHours, in: 0.5...24.0, step: 0.5)
                            .onChange(of: maxHours) { _, val in
                                if minHours > val { minHours = val }
                            }
                    }
                    Stepper("连续等待回复上限：\(maxUnanswered) 次", value: $maxUnanswered, in: 1...20)
                }

                Section {
                    Picker("免打扰开始（北京时间）", selection: $quietStart) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                    }
                    Picker("免打扰结束（北京时间）", selection: $quietEnd) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                    }
                } header: {
                    Text("免打扰时段")
                } footer: {
                    Text(quietStart == quietEnd ? "起止时间相同表示全天静默" : "免打扰与每日次数均按北京时间（UTC+8）计算")
                }

                Section("当前排期状态") {
                    let nextMs = proactive.number("next")
                    if nextMs > 0 {
                        LabeledContent("下次检查") {
                            Text(Date(timeIntervalSince1970: nextMs / 1000), style: .relative)
                        }
                    }
                    let reason = proactive.string("reason")
                    if !reason.isEmpty {
                        LabeledContent("当前状态", value: reason)
                    }
                    let lastResult = proactive.string("lastResult")
                    if !lastResult.isEmpty {
                        LabeledContent("上次结果", value: lastResult)
                    }
                }
            }
        }
        .disabled(app.busy)
        .onAppear { loadFromView() }
        .toolbar {
            if app.current != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(app.busy)
                }
            }
        }
    }

    private func loadFromView() {
        guard !loaded else { return }
        loaded = true
        let cfg = proactive.object("config")
        messagingEnabled = cfg["messagingEnabled"] as? Bool ?? cfg.flag("enabled")
        followupEnabled = cfg["followupEnabled"] as? Bool ?? true
        checkInEnabled = cfg.flag("checkInEnabled")
        careEnabled = cfg["careEnabled"] as? Bool ?? cfg.flag("enabled")
        minHours = max(0.5, min(24, cfg.number("minHours", 2.0)))
        maxHours = max(minHours, min(24, cfg.number("maxHours", 6.0)))
        quietStart = Int(cfg.number("quietStart", 23))
        quietEnd = Int(cfg.number("quietEnd", 8))
        maxUnanswered = max(1, min(100, Int(cfg.number("maxUnanswered", 2))))
    }

    private func save() {
        let params: JSON = [
            "messagingEnabled": messagingEnabled,
            "followupEnabled": followupEnabled,
            "checkInEnabled": checkInEnabled,
            "careEnabled": careEnabled,
            "minHours": minHours,
            "maxHours": max(minHours, maxHours),
            "quietStart": quietStart,
            "quietEnd": quietEnd,
            "maxUnanswered": maxUnanswered,
        ]
        if app.command("proactive.save", params) {
            app.care.schedule(app: app)
        }
    }
}
