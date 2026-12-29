#if os(iOS)
    import ActivityKit
    import SwiftUI
    import UIKit
    import WidgetKit

    @Observable final class ExternalCompanion {
        @ObservationIgnored private let widgetWriter = WidgetSnapshotWriter()
        @ObservationIgnored private var widgetTask: Task<Void, Never>?
        @ObservationIgnored private var progressActivities: [CompanionProgressKind: Activity<CompanionProgress>] = [:]
        @ObservationIgnored private var progressLastUpdate: [CompanionProgressKind: Date] = [:]
        @ObservationIgnored private var progressDismissTasks: [CompanionProgressKind: Task<Void, Never>] = [:]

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

        func publish(_ pack: ResourcePack?, view: JSON, showMeters: Bool, tapAction: WidgetTapAction,
                     avatarMode: WidgetAvatarMode, sampled: (frame: JSON, elapsedMs: Double)?, textures: Textures?,
                     onError: ((Error) -> Void)? = nil) {
            widgetTask?.cancel()
            guard let file = CompanionSnapshot.file else {
                onError?(PocketError("无法访问小组件共享空间，请检查 App Group 签名"))
                return
            }
            let writer = widgetWriter
            let packID = pack?.id
            let name = String((pack?.name ?? "").prefix(40))
            let settings = view.object("settings").isEmpty ? view.object("appearance") : view.object("settings")
            let hunger = Int(view.number("hunger")), energy = Int(view.number("energy")), clean = Int(view.number("cleanliness"))
            widgetTask = Task.detached(priority: .utility) {
                do {
                    guard packID != nil else {
                        try await writer.write(nil, packID: nil, to: file)
                        return
                    }
                    guard !Task.isCancelled else { return }
                    let artwork = sampled.flatMap { sample in
                        textures.flatMap { WidgetArtwork(frame: sample.frame, elapsedMs: sample.elapsedMs, textures: $0) }
                    }
                    let snapshot = CompanionSnapshot(
                        name: name, hunger: hunger, energy: energy, cleanliness: clean,
                        showMeters: showMeters, outfit: settings.string("outfit"), pose: settings.string("pose"),
                        expression: settings.string("expression"), tapAction: tapAction.rawValue, avatarMode: avatarMode.rawValue,
                        avatar: artwork?.full, faceAvatar: artwork?.face, updated: .now)
                    try await writer.write(snapshot, packID: packID, to: file)
                } catch {
                    await MainActor.run { if !Task.isCancelled { onError?(error) } }
                }
            }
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

        func restore() {
            for old in Activity<CompanionTimer>.activities {
                Task { await old.end(nil, dismissalPolicy: .immediate) }
            }
            for orphan in Activity<CompanionProgress>.activities {
                let kind = orphan.attributes.kind
                if progressActivities[kind]?.id != orphan.id {
                    Task { await orphan.end(nil, dismissalPolicy: .immediate) }
                }
            }
        }

    }

    struct ExternalSettings: View {
        @Environment(Pocket.self) private var app
        @AppStorage("widgetShowMeters") private var showMeters = true
        @AppStorage("widgetTapAction") private var tapActionRaw = WidgetTapAction.quickChat.rawValue
        @AppStorage("widgetAvatarMode") private var avatarModeRaw = WidgetAvatarMode.bust.rawValue
        private var tapAction: WidgetTapAction { WidgetTapAction(rawValue: tapActionRaw) ?? .quickChat }
        private var avatarMode: WidgetAvatarMode { WidgetAvatarMode(rawValue: avatarModeRaw) ?? .bust }
        var body: some View {
            Section {
                Toggle("显示养成状态", isOn: $showMeters).onChange(of: showMeters) { app.updateWidget() }
                Picker("点击小组件后", selection: $tapActionRaw) {
                    ForEach(WidgetTapAction.allCases, id: \.rawValue) { action in
                        Text(action.label).tag(action.rawValue)
                    }
                }.onChange(of: tapActionRaw) { app.updateWidget() }
                Picker("角色取景", selection: $avatarModeRaw) {
                    ForEach(WidgetAvatarMode.allCases, id: \.rawValue) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }.onChange(of: avatarModeRaw) { app.updateWidget() }
            } header: {
                Text("主屏幕小组件")
            } footer: {
                Text("长按主屏幕上的小组件，选择“编辑小组件”可单独调整显示和点击操作")
            }
        }
    }

#endif
