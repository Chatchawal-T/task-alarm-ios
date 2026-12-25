import SwiftUI

enum TaskFilterTab: String, CaseIterable, Identifiable {
    case alarmsOnly = "ตั้งปลุก"
    case allActive = "งานค้างทั้งหมด"
    case completed = "เสร็จแล้ว"

    var id: String { rawValue }
}

struct ContentView: View {
    @EnvironmentObject var coordinator: SyncCoordinator
    @EnvironmentObject var auth: GoogleAuthManager
    @EnvironmentObject var alarmEngine: AlarmEngine

    @State private var selectedTab: TaskFilterTab = .alarmsOnly
    @State private var showingAddSheet = false
    @State private var editingTask: AlarmTask?
    @State private var showingSettings = false
    @State private var isQuickSigningIn = false
    @State private var testFeedbackMessage: String?

    private let foregroundSyncTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var filteredTasks: [AlarmTask] {
        switch selectedTab {
        case .alarmsOnly:
            return coordinator.tasks.filter { !$0.isCompleted && $0.alarmDate != nil }
        case .allActive:
            return coordinator.tasks.filter { !$0.isCompleted }
        case .completed:
            return coordinator.tasks.filter { $0.isCompleted }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusHeaderCard
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                Picker("หมวดงาน", selection: $selectedTab) {
                    ForEach(TaskFilterTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                if !auth.isSignedIn {
                    notConnectedView
                } else if filteredTasks.isEmpty {
                    emptyStateView
                } else {
                    taskListView
                }
            }
            .navigationTitle("ปลุกงาน Google Tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await coordinator.syncNow() }
                    } label: {
                        if coordinator.isSyncing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(coordinator.isSyncing || !auth.isSignedIn)

                    Button {
                        showingAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .disabled(!auth.isSignedIn)
                }
            }
            .sheet(isPresented: $showingAddSheet) {
                TaskEditorSheet(existingTask: nil)
            }
            .sheet(item: $editingTask) { task in
                TaskEditorSheet(existingTask: task)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .alert(
                "สถานะเสียงปลุก",
                isPresented: Binding(
                    get: { testFeedbackMessage != nil },
                    set: { if !$0 { testFeedbackMessage = nil } }
                )
            ) {
                Button("ตกลง", role: .cancel) { testFeedbackMessage = nil }
            } message: {
                Text(testFeedbackMessage ?? "")
            }
            .onReceive(foregroundSyncTimer) { _ in
                if auth.isSignedIn && !coordinator.isSyncing {
                    Task { await coordinator.syncNow(silent: true) }
                }
            }
        }
    }

    // MARK: - Top Status & Test Alarm Card

    private var statusHeaderCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: alarmEngine.isNativeAlarmKitActive ? "alarm.waves.left.and.right.fill" : "bell.badge.waveform.fill")
                    .foregroundStyle(.orange)
                    .font(.headline)

                Text(alarmEngine.engineStatusLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Spacer()

                Text("\(alarmEngine.activeRecords.count) ปลุกรอเตือน")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.18))
                    .foregroundStyle(.orange)
                    .clipShape(Capsule())
            }

            HStack {
                if auth.isSignedIn {
                    Label(auth.connectedEmail ?? "เชื่อมต่อ Google Tasks แล้ว", systemImage: "checkmark.seal.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .lineLimit(1)
                } else {
                    Label("ยังไม่เชื่อมบัญชี Google", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                }

                Spacer()

                if let syncDate = coordinator.lastSyncDate {
                    Text("ซิงค์ล่าสุด \(syncDate.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        let msg = await alarmEngine.triggerTestAlarm(
                            secondsFromNow: 10,
                            useCustomSiren: coordinator.useCustomSirenSound
                        )
                        testFeedbackMessage = msg
                    }
                } label: {
                    Label("ทดสอบเสียงปลุก (อีก 10 วิ)", systemImage: "speaker.wave.3.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)

                if !alarmEngine.isNativeAlarmKitActive && !alarmEngine.notificationsAuthorized {
                    Button("ขอสิทธิ์เสียงปลุก") {
                        Task { await alarmEngine.requestAllPermissions() }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }

            if let err = coordinator.errorMessage {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let info = coordinator.statusBannerMessage {
                Text(info)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Task List

    private var taskListView: some View {
        List {
            ForEach(filteredTasks) { task in
                TaskRowView(
                    task: task,
                    onToggleComplete: {
                        Task { await coordinator.toggleCompleted(task) }
                    },
                    onEdit: {
                        editingTask = task
                    }
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task { await coordinator.deleteTask(task) }
                    } label: {
                        Label("ลบ", systemImage: "trash")
                    }
                    Button {
                        editingTask = task
                    } label: {
                        Label("ตั้งเวลา", systemImage: "alarm")
                    }
                    .tint(.orange)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await coordinator.syncNow()
        }
    }

    private var notConnectedView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 54))
                .foregroundStyle(.orange)
            Text("เชื่อมต่อ Google Tasks เพื่อเริ่มตั้งปลุก")
                .font(.headline)
            Text("เมื่อเชื่อมบัญชีแล้ว เวลาสั่ง Timey ว่า \"จดหน่อย ... ตั้งเตือน\" งานจะซิงค์มาตั้งนาฬิกาปลุกเสียงดังบน iPhone อัตโนมัติครับ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if !auth.oauthConfig.clientID.isEmpty {
                Button {
                    isQuickSigningIn = true
                    Task {
                        do {
                            try await auth.signIn()
                            await coordinator.syncNow()
                        } catch {
                            testFeedbackMessage = error.localizedDescription
                        }
                        isQuickSigningIn = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isQuickSigningIn {
                            ProgressView().tint(.white)
                        }
                        Label("ล็อกอินบัญชี Google Tasks ทันที", systemImage: "person.badge.key.fill")
                            .font(.headline)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(isQuickSigningIn)

                Button("ตั้งค่าขั้นสูง / เปลี่ยนคีย์") {
                    showingSettings = true
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Button {
                    showingSettings = true
                } label: {
                    Label("เปิดหน้าตั้งค่าเชื่อมต่อ Google", systemImage: "link")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
            Spacer()
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: selectedTab == .alarmsOnly ? "alarm" : "checklist")
                .font(.system(size: 46))
                .foregroundStyle(.secondary)
            Text(selectedTab == .alarmsOnly ? "ยังไม่มีงานที่ตั้งเวลาปลุก" : "ไม่มีรายการในหมวดนี้")
                .font(.headline)
            Text("กดปุ่ม + มุมขวาบนเพื่อเพิ่มงานพร้อมเวลาปลุก หรือสั่ง Timey ว่า \"จดหน่อย ... ตั้งเตือน\" ได้เลยครับ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
    }
}

struct TaskRowView: View {
    let task: AlarmTask
    let onToggleComplete: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onToggleComplete) {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(task.isCompleted ? .green : .orange)
            }
            .buttonStyle(.plain)

            Button(action: onEdit) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title)
                        .font(.body.weight(.medium))
                        .strikethrough(task.isCompleted)
                        .foregroundStyle(task.isCompleted ? .secondary : .primary)

                    if !task.cleanNotes.isEmpty {
                        Text(task.cleanNotes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if let alarmDate = task.alarmDate {
                        HStack(spacing: 6) {
                            Image(systemName: task.isScheduledInSystem ? "alarm.fill" : "clock")
                            Text(Self.formatThaiDateTime(alarmDate))
                                .fontWeight(.semibold)
                            Text("· \(task.timeSource.rawValue)")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption2)
                        .foregroundStyle(task.isScheduledInSystem ? .orange : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private static func formatThaiDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "th_TH")
        formatter.dateFormat = "d MMM HH:mm น."
        return formatter.string(from: date)
    }
}
