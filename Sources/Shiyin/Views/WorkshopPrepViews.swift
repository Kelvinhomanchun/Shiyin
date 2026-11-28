import SwiftUI

// MARK: - 工作坊（fork）：準備頁的「儲存」列和「什麼時候、跟誰」
// 顧問開會前常常分好幾次準備：今天先寫問題，明天再畫流程。所以準備要像一份文件：隨時看得到「存好了」，
// 想離開時有一個明確的「儲存」、準備好了有一個明確的「標為準備好了」。

/// 準備頁最上面：現在的狀態、儲存時間、「儲存」和「準備好了」
struct WorkshopSaveBar: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let planned: Bool
    let locked: Bool

    private var meetingId: Int64 { detail.meeting.id ?? 0 }
    private var plan: WorkshopPlan { detail.workshop?.plan ?? WorkshopPlan() }
    private var justSaved: Bool { model.workshopJustSaved == meetingId }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                state
                Spacer(minLength: 8)
                if planned && !locked {
                    Button("儲存") { model.saveWorkshopPrep(meetingId) }
                        .buttonStyle(SheetPillButtonStyle(.secondary, compact: true))
                        .keyboardShortcut("s", modifiers: .command)
                        .help("儲存準備的內容（⌘S）。你打的每個欄位其實都會自動存，這裡是讓你確定都存好了")
                    if plan.ready {
                        Button("改回準備中") { model.setWorkshopReady(meetingId, false) }
                            .buttonStyle(SheetPillButtonStyle(.secondary, compact: true))
                    } else {
                        Button { model.setWorkshopReady(meetingId, true) } label: {
                            Label("標為準備好了", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(SheetPillButtonStyle(.primary, compact: true))
                        .help("準備完了：側欄會顯示「已準備好」，開會時按錄音就是錄進這一場")
                    }
                }
            }
            if planned, !plan.ready, let missing = missingText {
                Text(missing).contentFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var state: some View {
        HStack(spacing: 10) {
            if planned {
                Image(systemName: plan.ready ? "checkmark.circle.fill" : "pencil.and.list.clipboard")
                    .foregroundStyle(plan.ready ? Color.celadon : .secondary)
                    .font(.system(size: 18))
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.ready ? "已準備好" : "準備中").contentFont(.body, weight: .semibold)
                    savedCaption
                }
            } else {
                Image(systemName: "pencil.and.list.clipboard").foregroundStyle(.secondary).font(.system(size: 18))
                VStack(alignment: .leading, spacing: 1) {
                    Text("事前準備").contentFont(.body, weight: .semibold)
                    savedCaption
                }
            }
        }
    }

    @ViewBuilder private var savedCaption: some View {
        if let at = Self.savedAt(detail.workshop?.updatedAt) {
            HStack(spacing: 4) {
                if justSaved { Image(systemName: "checkmark").foregroundStyle(Color.celadon) }
                Text(justSaved ? String(localized: "已儲存 \(at)") : String(localized: "上次儲存 \(at)"))
                    .foregroundStyle(justSaved ? Color.celadon : .secondary)
            }
            .contentFont(.caption)
            .animation(.easeOut(duration: 0.2), value: justSaved)
        } else {
            Text("改動會自動儲存").contentFont(.caption).foregroundStyle(.secondary)
        }
    }

    /// 還沒寫的東西：提醒、不擋；「準備好了」是使用者自己決定的
    private var missingText: String? {
        var missing: [String] = []
        if detail.meeting.participants.trimmingCharacters(in: .whitespaces).isEmpty { missing.append(String(localized: "與會者")) }
        if plan.startTime.isEmpty { missing.append(String(localized: "開始時間")) }
        if plan.questions.isEmpty && !plan.hasDraft { missing.append(String(localized: "問題或草稿流程")) }
        guard !missing.isEmpty else { return nil }
        let list = missing.joined(separator: String(localized: "、"))
        return String(localized: "還沒寫：\(list)。不寫也可以，準備好了再按「標為準備好了」。")
    }

    /// 「14:32」；不是今天的加日期「11/28 14:32」
    static func savedAt(_ iso: String?) -> String? {
        guard let iso, !iso.isEmpty, let date = try? Date(iso, strategy: .iso8601) else { return nil }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return time }
        return date.formatted(.dateTime.month(.defaultDigits).day()) + " " + time
    }
}

/// 什麼時候、跟誰：名稱、日期、開始時間、多久、地點或連結、與會者、放在哪個資料夾
struct WorkshopDetailsCard: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let locked: Bool
    @State private var date = Date()

    private var meetingId: Int64 { detail.meeting.id ?? 0 }
    private var plan: WorkshopPlan { detail.workshop?.plan ?? WorkshopPlan() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("什麼時候、跟誰").contentFont(.callout, weight: .semibold).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                PlanField(label: String(localized: "工作坊名稱"), placeholder: String(localized: "例如：理賠受理流程工作坊 #1"),
                          value: detail.meeting.title, locked: locked, required: true) { v in model.updateInfo(id: meetingId, title: v) }
                field(String(localized: "日期")) {
                    SheetDateField(label: String(localized: "日期"), date: $date, compact: true)
                        .disabled(locked)
                }
                field(String(localized: "開始時間")) { timeField }
                field(String(localized: "預計多久")) { durationMenu }
                PlanField(label: String(localized: "地點或會議連結"), placeholder: String(localized: "會議室、Teams 連結"),
                          value: plan.location, locked: locked) { v in model.updateWorkshopPlan(id: meetingId) { $0.location = v } }
                PlanField(label: String(localized: "與會者"), placeholder: String(localized: "客戶那邊、我們這邊的人，用逗號分隔"),
                          value: detail.meeting.participants, locked: locked) { v in model.updateInfo(id: meetingId, participants: v) }
            }
            folderRow
        }
        .onAppear { date = DateText.date(detail.meeting.meetingDate) ?? Date() }
        .onChange(of: detail.meeting.meetingDate) { _, new in if let d = DateText.date(new), DateText.string(d) != DateText.string(date) { date = d } }
        .onChange(of: date) { _, new in
            let text = DateText.string(new)
            if text != detail.meeting.meetingDate, !locked { model.updateInfo(id: meetingId, date: text) }
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SheetFieldLabel(label)
            content()
        }
    }

    // 開始時間：沒設定時只有一個「加上時間」，設了以後是可以直接打字的時間欄
    @ViewBuilder private var timeField: some View {
        if let start = Self.time(plan.startTime) {
            HStack(spacing: 6) {
                DatePicker("開始時間", selection: Binding(get: { start }, set: { v in
                    model.updateWorkshopPlan(id: meetingId) { $0.startTime = Self.text(v) }
                }), displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
                .disabled(locked)
                Spacer(minLength: 0)
                Button { model.updateWorkshopPlan(id: meetingId) { $0.startTime = "" } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(locked)
                    .help("清掉開始時間")
                    .accessibilityLabel(Text("清掉開始時間"))
            }
            .sheetFieldBox(compact: true)
        } else {
            Button { model.updateWorkshopPlan(id: meetingId) { $0.startTime = Self.defaultStart() } } label: {
                HStack { Text("加上時間").foregroundStyle(.secondary); Spacer(minLength: 0); Image(systemName: "clock").foregroundStyle(.secondary) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)
            .sheetFieldBox(compact: true)
        }
    }

    private static let durations = [30, 45, 60, 90, 120, 180, 240]

    private var durationMenu: some View {
        Menu {
            Button("沒有設定") { model.updateWorkshopPlan(id: meetingId) { $0.minutes = 0 } }
            Divider()
            ForEach(Self.durations, id: \.self) { m in
                Button(Self.durationLabel(m)) { model.updateWorkshopPlan(id: meetingId) { $0.minutes = m } }
            }
        } label: {
            HStack {
                Text(plan.minutes > 0 ? Self.durationLabel(plan.minutes) : String(localized: "沒有設定"))
                    .foregroundStyle(plan.minutes > 0 ? Color.primary : .secondary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(locked)
        .sheetFieldBox(compact: true)
    }

    // 資料夾：客戶或專案放一起，編號（QST-）也接著同一個資料夾數。只是顯示現在在哪、要換的人自己選
    private var folderRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            if detail.meeting.folder.isEmpty {
                Text("還沒放進資料夾").foregroundStyle(.secondary)
            } else {
                Text(detail.meeting.folder)
            }
            FolderMenu(meetingIds: [meetingId], current: detail.meeting.folder)
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Color.celadon)
                .disabled(locked)
            Spacer(minLength: 0)
        }
        .contentFont(.callout)
        .padding(.top, 2)
    }

    // MARK: 時間的轉換

    static func time(_ text: String) -> Date? {
        let p = text.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]) else { return nil }
        return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())
    }

    static func text(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 加上時間時先給整點（下一個整點，最早 09:00、最晚 17:00）
    static func defaultStart() -> String {
        let hour = Calendar.current.component(.hour, from: Date()) + 1
        return String(format: "%02d:00", min(max(hour, 9), 17))
    }

    static func durationLabel(_ minutes: Int) -> String {
        switch minutes {
        case 60: return String(localized: "1 小時")
        case 90: return String(localized: "1.5 小時")
        case 120: return String(localized: "2 小時")
        case 180: return String(localized: "3 小時")
        case 240: return String(localized: "4 小時")
        default: return String(localized: "\(minutes) 分鐘")
        }
    }
}
