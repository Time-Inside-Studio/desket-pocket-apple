#if os(iOS)
    import ActivityKit
    import SwiftUI
    import WidgetKit

    @Observable final class ExternalCompanion {
        private(set) var deadline: Date?
        @ObservationIgnored private var observed: Activity<CompanionTimer>?
        @ObservationIgnored private var watcher: Task<Void, Never>?
        @ObservationIgnored private var expiry: Task<Void, Never>?
        @ObservationIgnored private var cached: CompanionSnapshot?
        @ObservationIgnored private var cachedID: String?

        func publish(_ pack: ResourcePack?, view: JSON, enabled: Bool) throws {
            guard let file = CompanionSnapshot.file else {
                if enabled { throw PocketError("无法访问小组件共享空间，请检查 App Group 签名。") }
                return
            }
            guard enabled, let pack else {
                cached = nil
                cachedID = nil
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                    WidgetCenter.shared.reloadTimelines(ofKind: CompanionSnapshot.kind)
                }
                return
            }
            let hunger = Int(view.number("hunger"))
            let energy = Int(view.number("energy"))
            let clean = Int(view.number("cleanliness"))
            let samePack = cachedID == pack.id
            if samePack, let cached, cached.hunger == hunger, cached.energy == energy, cached.cleanliness == clean,
                Date.now.timeIntervalSince(cached.updated) < 900
            {
                return
            }
            let avatar =
                samePack
                ? cached?.avatar
                : pack.avatar.flatMap { url in
                    Textures.decode(url, maxSize: 192).flatMap { UIImage(cgImage: $0).pngData() }
                }
            let snapshot = CompanionSnapshot(
                name: String(pack.name.prefix(40)), hunger: hunger, energy: energy,
                cleanliness: clean, avatar: avatar, updated: .now)
            try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
            cachedID = pack.id
            cached = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: CompanionSnapshot.kind)
        }

        func start(_ pack: ResourcePack, minutes: Int) throws {
            guard deadline == nil else { return }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw PocketError("请在系统设置中允许实时活动。") }
            let start = Date.now
            let end = start.addingTimeInterval(Double(minutes * 60))
            let info = CompanionTimer(name: String(pack.name.prefix(40)), packID: pack.id, started: start)
            let timer = try Activity.request(
                attributes: info, content: ActivityContent(state: .init(deadline: end), staleDate: end))
            track(timer)
        }

        func restore(for pack: ResourcePack?) {
            let all = Activity<CompanionTimer>.activities
            let active = all.first {
                $0.attributes.packID == pack?.id && $0.content.state.deadline > .now && $0.activityState == .active
            }
            for old in all where old.id != active?.id { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            if active?.id != observed?.id { track(active) }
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
        var body: some View {
            Section {
                Toggle("共享陪伴状态", isOn: $sharing).onChange(of: sharing) { app.updateWidget() }
            } header: {
                Text("主屏幕小组件")
            } footer: {
                Text("开启后，将当前角色的名称、头像、三项状态和更新时间共享给小组件。长按主屏幕添加 Desket Pocket。系统决定刷新时间。")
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
                    Button("开始限时陪伴", systemImage: "timer") { choosing = true }
                        .confirmationDialog("选择陪伴时长", isPresented: $choosing, titleVisibility: .visible) {
                            ForEach([30, 60], id: \.self) { minutes in
                                Button("\(minutes) 分钟") {
                                    do { try app.external.start(pack, minutes: minutes) } catch {
                                        app.failure = error.localizedDescription
                                    }
                                }
                            }
                        }
                } else {
                    Text("启动角色后可开始限时陪伴").foregroundStyle(.secondary)
                }
            } header: {
                Text("实时活动")
            } footer: {
                Text("在锁屏和支持的灵动岛上显示角色名和倒计时。计时结束后，系统可能暂时保留卡片。")
            }
        }
    }
#endif
