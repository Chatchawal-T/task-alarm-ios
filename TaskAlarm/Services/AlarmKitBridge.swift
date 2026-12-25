import Foundation
import SwiftUI

#if canImport(AlarmKit)
import AlarmKit
import ActivityKit

@available(iOS 26.0, *)
struct TaskAlarmMetadata: AlarmMetadata {}

@available(iOS 26.0, *)
enum AlarmKitBridge {
    static var isSupportedBySDK: Bool { true }

    static func isAuthorized() -> Bool {
        AlarmManager.shared.authorizationState == .authorized
    }

    static func requestAuthorization() async -> Bool {
        let manager = AlarmManager.shared
        switch manager.authorizationState {
        case .authorized:
            return true
        case .notDetermined:
            do {
                let state = try await manager.requestAuthorization()
                return state == .authorized
            } catch {
                return false
            }
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    static func scheduleFixedAlarm(
        id: UUID,
        title: String,
        fireDate: Date,
        useCustomSiren: Bool
    ) async throws {
        let schedule: Alarm.Schedule = .fixed(fireDate)
        let stopBtn = AlarmButton(
            text: LocalizedStringResource(stringLiteral: "หยุดปลุก"),
            textColor: .white,
            systemImageName: "bell.slash.fill"
        )
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? "งานที่ต้องทำ" : cleanTitle

        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: "⏰ \(displayTitle)"),
            stopButton: stopBtn
        )
        let presentation = AlarmPresentation(alert: alert)
        let attributes = AlarmAttributes(
            presentation: presentation,
            metadata: TaskAlarmMetadata(),
            tintColor: .orange
        )
        let sound: AlertConfiguration.AlertSound = useCustomSiren
            ? .named("loud_alarm.wav")
            : .default

        let configuration = AlarmManager.AlarmConfiguration.alarm(
            schedule: schedule,
            attributes: attributes,
            stopIntent: nil,
            secondaryIntent: nil,
            sound: sound
        )
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
    }

    static func cancelAlarm(id: UUID) {
        try? AlarmManager.shared.cancel(id: id)
    }

    static func cancelAllAlarms() {
        if let list = try? AlarmManager.shared.alarms {
            for item in list {
                try? AlarmManager.shared.cancel(id: item.id)
            }
        }
    }
}
#else
@available(iOS 26.0, *)
enum AlarmKitBridge {
    static var isSupportedBySDK: Bool { false }
    static func isAuthorized() -> Bool { false }
    static func requestAuthorization() async -> Bool { false }
    static func scheduleFixedAlarm(id: UUID, title: String, fireDate: Date, useCustomSiren: Bool) async throws {}
    static func cancelAlarm(id: UUID) {}
    static func cancelAllAlarms() {}
}
#endif
