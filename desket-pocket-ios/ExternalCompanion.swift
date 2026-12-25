#if os(iOS)
    import ActivityKit
    import SwiftUI
    import UIKit
    import WidgetKit

    @Observable final class ExternalCompanion {
        private(set) var deadline: Date?
        @ObservationIgnored private var observed: Activity<CompanionTimer>?
        @ObservationIgnored private var watcher: Task<Void, Never>?
        @ObservationIgnored private var expiry: Task<Void, Never>?
        @ObservationIgnored private var cached: CompanionSnapshot?
        @ObservationIgnored private var cachedID: String?
        @ObservationIgnored private var progressActivities: [CompanionProgressKind: Activity<CompanionProgress>] = [:]
        @ObservationIgnored private var progressLastUpdate: [CompanionProgressKind: Date] = [:]
        @ObservationIgnored private var progressDismissTasks: [CompanionProgressKind: Task<Void, Never>] = [:]

        @ObservationIgnored private var publishToken = 0

        static func snippet(_ raw: String, limit: Int = 56) -> String {
            let clean = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count > limit else { return clean }
            return String(clean.prefix(max(1, limit - 1))) + "…"
        }

        func prepareAvatarFile(for pack: ResourcePack?) -> String? {
            guard let pack, let avatarURL = pack.avatar,
                let dir = CompanionSnapshot.groupDirectory?.appendingPathComponent("live-avatars", isDirectory: true)
            else { return nil }
            let safeID = pack.id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            let name = String(String.UnicodeScalarView(safeID).prefix(48)) + ".png"
            let dest = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dest.path) { return name }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let cg = Textures.decode(avatarURL, maxSize: 192),
                    let png = UIImage(cgImage: cg).pngData()
                {
                    try png.write(to: dest, options: .atomic)
                    return name
                }
            } catch {
                return nil
            }
            return nil
        }

        func beginBackgroundWork(_ name: String) -> UIBackgroundTaskIdentifier {
            var id: UIBackgroundTaskIdentifier = .invalid
            id = UIApplication.shared.beginBackgroundTask(withName: name) {
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    id = .invalid
                }
            }
            return id
        }

        func endBackgroundWork(_ id: UIBackgroundTaskIdentifier) {
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
            }
        }

        func publish(_ pack: ResourcePack?, view: JSON, enabled: Bool, showMeters: Bool = true, tapAction: WidgetTapAction = .quickChat, onError: ((Error) -> Void)? = nil) {
            publishToken += 1
            let token = publishToken
            guard let file = CompanionSnapshot.file else {
                if enabled { onError?(PocketError("无法访问小组件共享空间，请检查 App Group 签名")) }
                return
            }
            guard enabled, let pack else {
                cached = nil
                cachedID = nil
                Task.detached(priority: .utility) {
                    if FileManager.default.fileExists(atPath: file.path) {
                        do {
                            try FileManager.default.removeItem(at: file)
                            WidgetCenter.shared.reloadTimelines(ofKind: CompanionSnapshot.kind)
                        } catch {
                            await MainActor.run { onError?(error) }
                        }
                    }
                }
                return
            }
            let hunger = Int(view.number("hunger"))
            let energy = Int(view.number("energy"))
            let clean = Int(view.number("cleanliness"))
            let samePack = cachedID == pack.id
            let settings = view.object("settings").isEmpty ? view.object("appearance") : view.object("settings")
            let outfit = settings.string("outfit")
            let pose = settings.string("pose")
            let expression = settings.string("expression")
            if samePack, let cached, cached.hunger == hunger, cached.energy == energy, cached.cleanliness == clean,
                cached.showMeters == showMeters, cached.outfit == outfit, cached.pose == pose, cached.expression == expression,
                cached.tapAction == tapAction.rawValue,
                Date.now.timeIntervalSince(cached.updated) < 900
            {
                return
            }
            let existingAvatar = samePack ? cached?.avatar : nil
            let packID = pack.id
            let packName = String(pack.name.prefix(40))
            let avatarURL = pack.avatar
            Task.detached(priority: .utility) { [weak self] in
                do {
                    let avatar =
                        existingAvatar
                        ?? avatarURL.flatMap { url in
                            Textures.decode(url, maxSize: 512).flatMap { UIImage(cgImage: $0).pngData() }
                        }
                    let snapshot = CompanionSnapshot(
                        name: packName, hunger: hunger, energy: energy, cleanliness: clean,
                        showMeters: showMeters, outfit: settings.string("outfit"), pose: settings.string("pose"),
                        expression: settings.string("expression"), tapAction: tapAction.rawValue, avatar: avatar, updated: .now)
                    try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
                    WidgetCenter.shared.reloadTimelines(ofKind: CompanionSnapshot.kind)
                    await MainActor.run { [weak self] in
                        guard let self, self.publishToken == token else { return }
                        self.cachedID = packID
                        self.cached = snapshot
                    }
                } catch {
                    await MainActor.run { onError?(error) }
                }
            }
        }

        func start(_ pack: ResourcePack, minutes: Int, accentHex: String? = nil) throws {
            guard deadline == nil else { return }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw PocketError("请在系统设置中允许实时活动") }
            let start = Date.now
            let end = start.addingTimeInterval(Double(minutes * 60))
            let avatarFile = prepareAvatarFile(for: pack)
            let info = CompanionTimer(
                name: String(pack.name.prefix(40)),
                packID: pack.id,
                started: start,
                avatarFile: avatarFile,
                accentHex: accentHex)
            let timer = try Activity.request(
                attributes: info, content: ActivityContent(state: .init(deadline: end), staleDate: end))
            track(timer)
        }

        func startOrUpdateProgress(
            kind: CompanionProgressKind,
            accentHex: String?,
            state: CompanionProgress.ContentState,
            throttle: TimeInterval = 0
        ) {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            progressDismissTasks[kind]?.cancel()
            progressDismissTasks[kind] = nil
            let now = Date.now
            if let existing = progressActivities[kind], existing.activityState == .active {
                if throttle > 0, !state.completed,
                    let prev = progressLastUpdate[kind], now.timeIntervalSince(prev) < throttle
                {
                    return
                }
                progressLastUpdate[kind] = now
                let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(600))
                Task { await existing.update(content) }
                return
            }
            progressLastUpdate[kind] = now
            let attributes = CompanionProgress(kind: kind, accentHex: accentHex)
            let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(600))
            if let activity = try? Activity.request(attributes: attributes, content: content) {
                progressActivities[kind] = activity
            }
        }

        func completeProgress(
            kind: CompanionProgressKind,
            accentHex: String?,
            state: CompanionProgress.ContentState,
            dismissAfter: TimeInterval
        ) {
            progressDismissTasks[kind]?.cancel()
            progressDismissTasks[kind] = nil
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let target: Activity<CompanionProgress>?
            if let existing = progressActivities[kind], existing.activityState == .active {
                target = existing
            } else {
                let attrs = CompanionProgress(kind: kind, accentHex: accentHex)
                let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(dismissAfter))
                target = try? Activity.request(attributes: attrs, content: content)
                if let target { progressActivities[kind] = target }
            }
            guard let activity = target else { return }
            let finalContent = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(dismissAfter))
            Task { await activity.update(finalContent) }
            progressDismissTasks[kind] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(dismissAfter))
                guard !Task.isCancelled else { return }
                await self?.endProgressNow(kind: kind)
            }
        }

        func endProgress(kind: CompanionProgressKind) {
            progressDismissTasks[kind]?.cancel()
            progressDismissTasks[kind] = nil
            Task { await endProgressNow(kind: kind) }
        }

        func isProgressActive(kind: CompanionProgressKind) -> Bool {
            progressActivities[kind]?.activityState == .active
        }

        private func endProgressNow(kind: CompanionProgressKind) async {
            let activity = progressActivities.removeValue(forKey: kind)
            progressLastUpdate.removeValue(forKey: kind)
            if let activity {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            for orphan in Activity<CompanionProgress>.activities where orphan.attributes.kind == kind && orphan.id != activity?.id {
                await orphan.end(nil, dismissalPolicy: .immediate)
            }
        }

        func restore(for pack: ResourcePack?) {
            let all = Activity<CompanionTimer>.activities
            let active = all.first {
                $0.attributes.packID == pack?.id && $0.content.state.deadline > .now && $0.activityState == .active
            }
            for old in all where old.id != active?.id { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            if active?.id != observed?.id { track(active) }
            for orphan in Activity<CompanionProgress>.activities {
                let kind = orphan.attributes.kind
                if progressActivities[kind]?.id != orphan.id {
                    Task { await orphan.end(nil, dismissalPolicy: .immediate) }
                }
            }
        }

        func end() {
            let old = observed
            track(nil)
            Task { await old?.end(nil, dismissalPolicy: .immediate) }
        }

        private func track(_ activity: Activity<CompanionTimer>?) {
            watcher?.cancel()
            expiry?.cancel()
            observed = activity
            deadline = activity?.content.state.deadline
            guard let activity, let deadline else { return }
            watcher = Task { [weak self] in
                for await state in activity.activityStateUpdates {
                    guard !Task.isCancelled, self?.observed?.id == activity.id else { return }
                    switch state {
                    case .dismissed, .ended:
                        self?.track(nil)
                        return
                    case .stale:
                        self?.end()
                        return
                    default: break
                    }
                }
            }
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
                if self?.observed?.id == activity.id { self?.end() }
            }
        }
    }

    struct ExternalSettings: View {
        @Environment(Pocket.self) private var app
        @AppStorage("widgetSharing") private var sharing = false
        @AppStorage("widgetShowMeters") private var showMeters = true
        @AppStorage("widgetTapAction") private var tapActionRaw = WidgetTapAction.quickChat.rawValue
        private var tapAction: WidgetTapAction { WidgetTapAction(rawValue: tapActionRaw) ?? .quickChat }
        var body: some View {
            Section {
                HStack {
                    Toggle("共享陪伴状态", isOn: $sharing).onChange(of: sharing) { app.updateWidget() }
                    InfoTip(
                        title: "主屏幕小组件",
                        detail: "开启后，应用会把角色名、头像和状态同步给系统小组件，刷新频率由系统决定"
                    )
                }
                Toggle("显示养成状态", isOn: $showMeters).onChange(of: showMeters) { app.updateWidget() }
                Picker("点击小组件后", selection: $tapActionRaw) {
                    ForEach(WidgetTapAction.allCases, id: \.rawValue) { action in
                        Text(action.label).tag(action.rawValue)
                    }
                }.onChange(of: tapActionRaw) { app.updateWidget() }
            } header: {
                Text("主屏幕小组件")
            } footer: {
                Text("长按主屏幕添加 Desket Pocket 即可查看")
            }
            TimerControls()
        }
    }

    struct TimerControls: View {
        @State private var choosing = false
        @Environment(Pocket.self) private var app
        var body: some View {
            Section {
                if let deadline = app.external.deadline {
                    LabeledContent("结束时间") { Text(deadline, style: .time) }
                    Button("结束计时", role: .destructive) { app.external.end() }
                } else if let pack = app.current {
                    HStack {
                        Button("开始限时陪伴", systemImage: "timer") { choosing = true }
                            .confirmationDialog("选择陪伴时长", isPresented: $choosing, titleVisibility: .visible) {
                                ForEach([30, 60], id: \.self) { minutes in
                                    Button("\(minutes) 分钟") {
                                        do {
                                            try app.external.start(
                                                pack, minutes: minutes, accentHex: app.activePalette?.accent?.hexString ?? app.themeAccentPair.darkHex)
                                        } catch {
                                            app.failure = error.localizedDescription
                                        }
                                    }
                                }
                            }
                        Spacer(minLength: 0)
                        InfoTip(
                            title: "限时陪伴",
                            detail: "开启 30 或 60 分钟专注倒计时，角色将在锁屏与灵动岛（实时活动）安静陪伴。计时结束后系统可能暂时保留卡片"
                        )
                    }
                } else {
                    Text("启动角色后可开始限时陪伴").foregroundStyle(.secondary)
                }
            } header: {
                Text("限时陪伴")
            } footer: {
                Text("在锁屏和灵动岛显示倒计时")
            }
        }
    }
#endif
