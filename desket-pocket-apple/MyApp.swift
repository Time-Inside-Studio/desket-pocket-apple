import SwiftUI

// Set to false when the beta notice is no longer needed.
private let showBetaNoticeOnLaunch = true

#if os(iOS)
    import BackgroundTasks
    import UIKit

    final class PocketAppDelegate: NSObject, UIApplicationDelegate {
        func application(
            _ application: UIApplication,
            handleEventsForBackgroundURLSession identifier: String,
            completionHandler: @escaping () -> Void
        ) {
            nonisolated(unsafe) let complete = completionHandler
            BackgroundResourceTransfer.resume(
                identifier: identifier,
                handler: { complete() }
            )
        }
    }
#endif

@main struct MyApp: App {
    @State private var betaNoticePending: Bool
    #if os(iOS)
        @UIApplicationDelegateAdaptor(PocketAppDelegate.self) private var appDelegate
    #endif

    init() {
        NotificationCoordinator.shared.registerCategories()
        let version = AppVersionInfo.shortVersion
        _betaNoticePending = State(initialValue: showBetaNoticeOnLaunch && UserDefaults.standard.string(forKey: "betaNoticeVersion") != version)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(betaNoticePending: $betaNoticePending)
        }
        #if os(iOS)
            .backgroundTask(.appRefresh(SyncManager.bgSyncIdentifier)) {
                let coordinator = SyncCoordinator()
                guard coordinator.automaticReady else { return }
                let now = Date().timeIntervalSince1970
                for id in coordinator.store.devices {
                    guard !Task.isCancelled else { return }
                    let peer = coordinator.store.forMember(id)
                    guard SyncProtocol.syncWait(lastCheckedAt: peer.checkedAt, failures: peer.failures, quietMinutes: 15, now: now) <= 0 else { continue }
                    do { _ = try await SyncCoordinator(store: peer).connect(); peer.failures = 0 }
                    catch { if Task.isCancelled { return }; peer.failures += 1 }
                    peer.checkedAt = now
                }
            }
            .backgroundTask(.appRefresh(ProactiveCareScheduler.bgCareIdentifier)) {
                guard UserDefaults.standard.bool(forKey: "careNotifications") else { return }
                let nextMs = UserDefaults.standard.double(forKey: "pocket.careNext")
                let nowMs = Date().timeIntervalSince1970 * 1000
                guard nextMs > 0 && nowMs >= nextMs else { return }
                let req = BGAppRefreshTaskRequest(identifier: ProactiveCareScheduler.bgCareIdentifier)
                req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
                try? await BGTaskScheduler.shared.submitTaskRequest(req)
            }
        #endif
    }
}
