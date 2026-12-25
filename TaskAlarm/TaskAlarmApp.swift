import SwiftUI
import BackgroundTasks

@main
struct TaskAlarmApp: App {
    @StateObject private var coordinator = SyncCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: SyncCoordinator.bgTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task { @MainActor in
                SyncCoordinator.shared.scheduleNextBackgroundRefresh()
                _ = await SyncCoordinator.shared.syncNow(silent: true)
                refreshTask.setTaskCompleted(success: !Task.isCancelled)
            }
            refreshTask.expirationHandler = {
                work.cancel()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.auth)
                .environmentObject(coordinator.alarmEngine)
                .task {
                    await coordinator.alarmEngine.requestAllPermissions()
                    if coordinator.auth.isSignedIn {
                        await coordinator.syncNow(silent: true)
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            await coordinator.alarmEngine.refreshPermissionStates()
                            if coordinator.auth.isSignedIn {
                                await coordinator.syncNow(silent: true)
                            }
                        }
                    } else if newPhase == .background {
                        coordinator.scheduleNextBackgroundRefresh()
                    }
                }
                .onOpenURL { url in
                    // Supports taskalarm://sync deep link
                    if url.scheme == "taskalarm" {
                        Task {
                            await coordinator.syncNow(silent: false)
                        }
                    }
                }
        }
    }
}
