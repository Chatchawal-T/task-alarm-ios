import SwiftUI

struct TaskEditorSheet: View {
    @EnvironmentObject var coordinator: SyncCoordinator
    @Environment(\.dismiss) private var dismiss

    let existingTask: AlarmTask?

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var hasAlarm: Bool = true
    @State private var alarmDate: Date = Date().addingTimeInterval(3600)
    @State private var isSaving: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("รายละเอียดงาน (ซิงค์เข้า Google Tasks ทันที)") {
                    TextField("ชื่องาน เช่น ส่งงานพิมพ์ไท / รับป้าย", text: $title)
                    TextField("รายละเอียดเพิ่มเติม (ถ้ามี)", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section("ตั้งนาฬิกาปลุกเสียงดัง") {
                    Toggle("เปิดเสียงปลุกตามเวลา", isOn: $hasAlarm)
                        .tint(.orange)

                    if hasAlarm {
                        DatePicker(
                            "วันและเวลาปลุก",
                            selection: $alarmDate,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .environment(\.locale, Locale(identifier: "th_TH"))

                        HStack(spacing: 8) {
                            quickOffsetButton("+15 นาที", minutes: 15)
                            quickOffsetButton("+1 ชม.", minutes: 60)
                            quickMorningTomorrowButton()
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(existingTask == nil ? "เพิ่มงานพร้อมตั้งปลุก" : "แก้ไขงานและเวลาปลุก")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ยกเลิก") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "กำลังบันทึก..." : "บันทึก") {
                        save()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
            .onAppear {
                if let task = existingTask {
                    title = task.title
                    notes = task.cleanNotes
                    if let dt = task.alarmDate {
                        hasAlarm = true
                        alarmDate = dt
                    } else {
                        hasAlarm = false
                        alarmDate = Self.defaultTomorrowNineAM()
                    }
                } else {
                    alarmDate = Self.nextRoundedQuarterHour()
                }
            }
        }
    }

    private func quickOffsetButton(_ label: String, minutes: Int) -> some View {
        Button(label) {
            alarmDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
    }

    private func quickMorningTomorrowButton() -> some View {
        Button("พรุ่งนี้ 09:00") {
            alarmDate = Self.defaultTomorrowNineAM()
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
    }

    private func save() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        isSaving = true
        Task {
            if let existingTask {
                await coordinator.updateExistingTask(
                    task: existingTask,
                    title: cleanTitle,
                    notes: notes,
                    hasAlarm: hasAlarm,
                    alarmDate: alarmDate
                )
            } else {
                await coordinator.addNewTask(
                    title: cleanTitle,
                    notes: notes,
                    hasAlarm: hasAlarm,
                    alarmDate: alarmDate
                )
            }
            isSaving = false
            dismiss()
        }
    }

    private static func nextRoundedQuarterHour() -> Date {
        let cal = Calendar.current
        let next = Date().addingTimeInterval(30 * 60)
        var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: next)
        let min = comps.minute ?? 0
        comps.minute = (min / 15) * 15
        comps.second = 0
        return cal.date(from: comps) ?? next
    }

    private static func defaultTomorrowNineAM() -> Date {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        var comps = cal.dateComponents([.year, .month, .day], from: tomorrow)
        comps.hour = 9
        comps.minute = 0
        comps.second = 0
        return cal.date(from: comps) ?? tomorrow
    }
}
