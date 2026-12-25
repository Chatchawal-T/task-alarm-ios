import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var coordinator: SyncCoordinator
    @EnvironmentObject var auth: GoogleAuthManager
    @EnvironmentObject var alarmEngine: AlarmEngine
    @Environment(\.dismiss) private var dismiss

    @State private var mode: GoogleOAuthMode = .loopbackDesktop
    @State private var clientID: String = ""
    @State private var clientSecret: String = ""
    @State private var authError: String?
    @State private var isSigningIn: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("บัญชี Google Tasks") {
                    if auth.isSignedIn {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading) {
                                Text("เชื่อมต่อแล้ว")
                                    .font(.subheadline.weight(.semibold))
                                if let email = auth.connectedEmail {
                                    Text(email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("ออกจากระบบ", role: .destructive) {
                                auth.signOut()
                            }
                            .font(.caption)
                        }
                    } else {
                        Picker("โหมด OAuth", selection: $mode) {
                            ForEach(GoogleOAuthMode.allCases, id: \.self) { m in
                                Text(m.title).tag(m)
                            }
                        }

                        TextField("Google Client ID (xxx.apps.googleusercontent.com)", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)

                        if mode == .loopbackDesktop {
                            SecureField("Client Secret (ถ้า Google ให้มาสำหรับ Desktop App)", text: $clientSecret)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption)
                        }

                        Button {
                            performGoogleSignIn()
                        } label: {
                            HStack {
                                if isSigningIn { ProgressView().padding(.trailing, 4) }
                                Label("บันทึกและล็อกอินบัญชี Google", systemImage: "person.badge.key.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSigningIn)

                        if let authError {
                            Text(authError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                if auth.isSignedIn && !coordinator.taskLists.isEmpty {
                    Section("ลิสต์งานที่ต้องการซิงค์ปลุก") {
                        Picker("ลิสต์ Google Tasks", selection: $coordinator.selectedListId) {
                            Text("My Tasks (ลิสต์หลัก)").tag("@default")
                            ForEach(coordinator.taskLists) { list in
                                Text(list.title).tag(list.id)
                            }
                        }
                        .onChange(of: coordinator.selectedListId) { _, _ in
                            Task { await coordinator.syncNow() }
                        }
                    }
                }

                Section("รูปแบบเสียงปลุกและการตีความเวลา") {
                    Toggle("จับคู่เวลานัดจาก Google Calendar อัตโนมัติ (เช่น นัดที่ Timey ลงไว้)", isOn: $coordinator.matchCalendarEvents)
                    Toggle("ปลุก 09:00 น. สำหรับงานที่ระบุแค่วันแต่ไม่ระบุเวลา", isOn: $coordinator.useDefaultMorningForDateOnly)
                    Toggle("ใช้เสียงไซเรนดังพิเศษ (แทนเสียงนาฬิกาปลุกมาตรฐาน)", isOn: $coordinator.useCustomSirenSound)
                    Toggle("ยิงแจ้งเตือนเสียงไซเรนสำรองซ้อนกันพลาด", isOn: $coordinator.enableBackupCascade)
                }

                Section("เคล็ดลับซิงค์อัตโนมัติทันใจบน iPhone") {
                    Text("แอปคำสั่งลัด (Shortcuts) บน iPhone จะเห็นคำสั่ง \"ซิงค์งานและตั้งปลุก Google Tasks\" อัตโนมัติ แนะนำให้ตั้ง Personal Automation: \"เมื่อปิดแอป Google Tasks → รัน ซิงค์งานและตั้งปลุก Google Tasks ทันที\" เพื่อให้ปลุกอัปเดตทันทีใน 1 วินาทีครับ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("จัดการปลุกทั้งหมด") {
                    Button("ล้างเสียงปลุกที่ตั้งไว้ทั้งหมดในเครื่อง", role: .destructive) {
                        Task { await alarmEngine.cancelEverything() }
                    }
                }
            }
            .navigationTitle("ตั้งค่า")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("เสร็จสิ้น") {
                        Task {
                            if auth.isSignedIn { await coordinator.syncNow() }
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                mode = auth.oauthConfig.mode
                clientID = auth.oauthConfig.clientID
                clientSecret = auth.oauthConfig.clientSecret
            }
        }
    }

    private func performGoogleSignIn() {
        authError = nil
        auth.saveConfig(GoogleOAuthConfig(mode: mode, clientID: clientID, clientSecret: clientSecret))
        isSigningIn = true
        Task {
            do {
                try await auth.signIn()
                await coordinator.syncNow()
            } catch {
                authError = error.localizedDescription
            }
            isSigningIn = false
        }
    }
}
