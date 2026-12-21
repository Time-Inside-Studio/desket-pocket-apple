import SwiftUI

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
            BackgroundResourceTransfer.shared.registerBackgroundCompletion(
                identifier: identifier,
                handler: { complete() }
            )
        }
    }
#endif

@main struct MyApp: App {
    #if os(iOS)
        @UIApplicationDelegateAdaptor(PocketAppDelegate.self) private var appDelegate
    #endif

    init() {
        NotificationCoordinator.shared.registerCategories()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(iOS)
            .backgroundTask(.appRefresh(SyncManager.bgSyncIdentifier)) {
                let coordinator = SyncCoordinator()
                guard coordinator.automaticReady else { return }
                let now = Date().timeIntervalSince1970
                let wait = SyncProtocol.syncWait(
                    lastCheckedAt: coordinator.store.checkedAt,
                    failures: coordinator.store.failures,
                    quietMinutes: 15,
                    now: now)
                guard wait <= 0 else { return }
                _ = try? await coordinator.connect()
                coordinator.store.checkedAt = now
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
