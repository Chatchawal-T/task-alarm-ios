import Foundation
import AppIntents

struct SyncGoogleTasksAlarmIntent: AppIntent {
    static var title: LocalizedStringResource = "ซิงค์งานและตั้งปลุก Google Tasks"
    static var description = IntentDescription("ดึงรายการงานล่าสุดจาก Google Tasks แล้วตั้งนาฬิกาปลุกเสียงดังบน iPhone อัตโนมัติ")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = await SyncCoordinator.shared.syncNow(silent: true)
        return .result(dialog: "ซิงค์ Google Tasks สำเร็จ ตั้งปลุกรอไว้ \(count) งานครับ")
    }
}

struct TaskAlarmShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SyncGoogleTasksAlarmIntent(),
            phrases: [
                "ซิงค์งานปลุกใน \(.applicationName)",
                "อัปเดตนาฬิกาปลุก \(.applicationName)"
            ],
            shortTitle: "ซิงค์ปลุก Google Tasks",
            systemImageName: "alarm.waves.left.and.right.fill"
        )
    }
}
