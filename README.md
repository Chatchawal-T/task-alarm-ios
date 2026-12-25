# ปลุกงาน Tasks (TaskAlarm-iOS)

แอป To-Do List บน iPhone ที่เชื่อมกับ **Google Tasks (`My Tasks`)** โดยตรง และเปลี่ยนเวลานัดของงานให้เป็น **เสียงนาฬิกาปลุกดังเต็มจอ (Apple `AlarmKit`)** ที่ดังทะลุโหมดปิดเสียงเครื่อง (Silent Mode) และโหมดห้ามรบกวน (Focus / Do Not Disturb)

ออกแบบมาให้ทำงานคู่กับคำสั่ง **"จดหน่อย ... ตั้งเตือน"** ของ **Timey** โดยไม่ต้องมีเครื่อง Mac

---

## จุดเด่นของระบบ

1. **เสียงปลุกดังระดับนาฬิกาปลุกจริง (`AlarmKit` บน iOS 26+)**
   - ใช้ `AlarmManager.shared.schedule` ของ Apple โดยตรง เด้งเต็มจอ Lock Screen และดังแม้สับสวิตช์ปิดเสียงข้างเครื่อง
   - มีระบบสำรองอัตโนมัติ (เสียงไซเรนดังพิเศษ 28 วินาที ยิงซ้อน 5 รอบ) สำหรับเครื่องที่ยังไม่อัปเดต iOS 26 หรือใช้เป็นตัวปลุกซ้ำกันพลาด
2. **เชื่อมกับ Google Tasks โดยตรงแบบ 2 ทาง**
   - ดึงงานจาก `My Tasks` (หรือลิสต์อื่นที่เลือก)
   - เพิ่มงาน / แก้เวลาปลุก / ติ๊กงานเสร็จในแอป → อัปเดตกลับเข้า Google Tasks ทันที และยกเลิกปลุกเมื่อติ๊กงานเสร็จ
3. **แก้ข้อจำกัด Google Tasks API ที่ตัดชั่วโมง-นาทีทิ้ง**
   - อ่านเวลาปลุกจากแท็ก `⏰ YYYY-MM-DD HH:mm` ในช่องรายละเอียดงาน (ที่ Timey ใส่ให้อัตโนมัติเวลาสั่ง *"จดหน่อย ... ตั้งเตือน"*)
   - อ่านเวลาจากชื่องาน (เช่น `รับป้าย 14:30` หรือ `14.30 น.`)
   - จับคู่เวลากับนัดใน **Google Calendar** วันเดียวกันอัตโนมัติ (รวมถึงปฏิทิน `ID Creative Udonthani`)
4. **ไม่ต้องมีเครื่อง Mac และใช้ Apple ID ฟรีได้**
   - มีไฟล์ `.github/workflows/build-ipa.yml` คอมไพล์แอปบนคลาวด์ GitHub Actions (`macos-26` + Xcode 26) ได้ไฟล์ `TaskAlarm-Unsigned.ipa` พร้อมนำไปติดตั้งผ่าน **Sideloadly** หรือ **AltStore / SideStore** (เปิด AltServer ทิ้งไว้บนเครื่อง `Victus` ที่ออนไลน์ 24 ชม. เพื่อต่ออายุแอปอัตโนมัติทุก 7 วันผ่าน Wi-Fi)

---

## ขั้นตอนติดตั้งใช้งาน (ทำครั้งเดียว ~5 นาที)

### ขั้นที่ 1: สร้าง Google OAuth Client ID (ฟรี)
1. เปิด [Google Cloud Console](https://console.cloud.google.com/) ด้วยบัญชี Google ที่ใช้ Google Tasks
2. เปิดใช้งาน API 2 ตัวในเมนู **APIs & Services > Library**:
   - **Google Tasks API**
   - **Google Calendar API**
3. ไปที่ **APIs & Services > OAuth consent screen**:
   - เลือก **External** → กรอกชื่อแอป `TaskAlarm` → ในหัวข้อ **Test users** กดเพิ่มอีเมล Google ของคุณบอล (เช่น `idcreative.ud@gmail.com`)
4. ไปที่ **APIs & Services > Credentials > Create Credentials > OAuth client ID**:
   - **วิธีที่ง่ายที่สุด (ไม่ต้อง Build ใหม่เวลาแก้คีย์)**: เลือก Application type เป็น **Desktop app** → กด Create → คัดลอก `Client ID` และ `Client Secret` ไว้ไปวางในหน้า **ตั้งค่า** ของแอปได้เลย
   - *(ทางเลือก)* เลือก Application type เป็น **iOS** → ใส่ Bundle ID เป็น `com.idcreative.taskalarm` → นำ `Client ID` ไปใส่ในช่อง `google_ios_client_id` ตอนกด Run workflow บน GitHub

### ขั้นที่ 2: สั่ง Build ไฟล์ `.ipa` บน GitHub (ไม่ต้องใช้ Mac)
1. สร้าง Repository ใหม่บน GitHub (ตั้งเป็น Private หรือ Public ก็ได้ — แนะนำ Public หากต้องการใช้โควตา macOS runner ฟรีไม่จำกัดของ GitHub)
2. อัปโหลดไฟล์ทั้งหมดในโฟลเดอร์นี้ขึ้น GitHub (หรือรันสคริปต์ `push-to-github.ps1`)
3. เปิดแท็บ **Actions** บน GitHub → เลือก **Build TaskAlarm iOS IPA** → รอประมาณ 2-3 นาที → ดาวน์โหลดไฟล์ **`TaskAlarm-Unsigned-IPA`** (ข้างในจะมี `TaskAlarm-Unsigned.ipa`)

### ขั้นที่ 3: ลงแอปเข้า iPhone จากเครื่อง Windows (`3900X` หรือ `Victus`)
- **แนะนำสำหรับเครื่อง Victus ที่เปิด 24 ชม.**: ติดตั้ง **AltServer** (หรือ **SideStore**) บนเครื่อง Victus ต่อสายเสียบ iPhone ครั้งแรกแล้วเปิด *Wi-Fi Sync* ใน iTunes/Apple Devices จากนั้นเปิดไฟล์ `TaskAlarm-Unsigned.ipa` ผ่าน AltStore บน iPhone ตัวแอปจะต่ออายุอัตโนมัติทุกสัปดาห์โดยไม่หมดอายุ
- **หรือติดตั้งด่วนด้วย Sideloadly**: เปิดโปรแกรม [Sideloadly](https://sideloadly.io/) บน Windows → เสียบสาย iPhone → ลากไฟล์ `TaskAlarm-Unsigned.ipa` ใส่ → กรอก Apple ID ฟรี → กด **Start** (หลังจากลงเสร็จ ไปที่ iPhone เมนู *การตั้งค่า > ทั่วไป > การจัดการ VPN และอุปกรณ์* เพื่อกด **เชื่อถือ (Trust)** และเปิด *โหมดนักพัฒนา / Developer Mode* หากติดตั้งครั้งแรก)

### ขั้นที่ 4: ทดสอบเสียงปลุกและตั้งซิงค์อัตโนมัติ
1. เปิดแอป **ปลุกงาน Tasks** บน iPhone → กดอนุญาตสิทธิ์แจ้งเตือนและสิทธิ์ **นาฬิกาปลุก (Alarms)**
2. กดปุ่ม **"ทดสอบเสียงปลุก (อีก 10 วิ)"** → ล็อกหน้าจอ iPhone และเปิดโหมดปิดเสียงเพื่อทดสอบว่าเสียงปลุกดังเต็มจอ
3. กดไอคอนฟันเฟืองมุมซ้ายบน → วาง Google `Client ID` (และ `Client Secret` กรณีเลือก Desktop app) → กด **บันทึกและล็อกอินบัญชี Google**
4. *(แนะนำ)* เปิดแอป **คำสั่งลัด (Shortcuts)** บน iPhone → แท็บ **การทำงานอัตโนมัติ (Automation)** → กด `+` → เลือก **แอป (App)** → เลือกแอป **Tasks (Google Tasks)** ติ๊ก *"ปิดอยู่ (Is Closed)"* และเลือก *"รันทันที (Run Immediately)"* → เลือกคำสั่ง **"ซิงค์งานและตั้งปลุก Google Tasks"** (และตั้งเพิ่มอีกอันแบบ *เวลาของวัน* เช่น ทุกเช้า/ค่ำ) เพื่อให้ปลุกซิงค์ในพื้นหลังทันที
