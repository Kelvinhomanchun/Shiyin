import SwiftUI

/// 閱讀用的欄位：靠左、寬度上限約 680 pt
struct ReadingColumn<Content: View>: View {
    @Environment(\.snapshotMode) private var snapshotMode
    @Environment(\.textScale) private var scale
    @ViewBuilder var content: Content

    var body: some View {
        if snapshotMode {
            column
        } else {
            ScrollView { column }
        }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 26) {
            content
        }
        .contentFont()   // 文字大小（design §38.5）：欄寬跟著放大，一行的字數不變
        .frame(maxWidth: 680 * scale, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NotesSection<Content: View, Accessory: View>: View {
    let title: String
    /// 「拷貝這一段」的文字（upstream R155）：給了的話滑過段落時標題旁出現拷貝圖示，標題右鍵也有
    var copyText: String?
    /// 標題右邊的按鈕（「待辦」的「加到提醒事項」，design §52.2）
    var accessory: Accessory
    var content: Content
    @State private var hovering = false

    init(title: String, copyText: String? = nil, @ViewBuilder content: () -> Content) where Accessory == EmptyView {
        self.title = title
        self.copyText = copyText
        self.accessory = EmptyView()
        self.content = content()
    }

    init(title: String, copyText: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.copyText = copyText
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let copyText {
                // 標題的右鍵：整行都收得到
                titleRow
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .floatingContextMenu { [.action(String(localized: "拷貝這一段"), icon: "doc.on.doc") { Self.copy(copyText) }] }
            } else {
                titleRow
            }
            content
        }
        .onHover { hovering = $0 }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).contentTitleFont(18)
            if let copyText {
                // 滑過整個段落才出現，不搶標題；看不到時也留著位置，標題列的高度不跳
                QuietIconButton(systemImage: "doc.on.doc", label: String(localized: "拷貝這一段"), size: 13) { Self.copy(copyText) }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .opacity(hovering ? 1 : 0)
            }
            if Accessory.self != EmptyView.self {
                Spacer()
                accessory
            }
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// 一條紀錄：內容加上時間點（R6.4：點時間點就跳到錄音那裡）。
/// `ref` 給每一條在會議紀錄裡的位置（R41.1）：有對到待確認的題目時，時間點後面顯示標記，點了在下面展開題目就地回答
struct ItemList: View {
    @Environment(AppModel.self) private var model
    let items: [MeetingNotes.Item]
    var detail: MeetingDetail? = nil
    var ref: (Int) -> NoteItemRef? = { _ in nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let ref = ref(index)
                VStack(alignment: .leading, spacing: 8) {
                    if let ref, detail != nil, model.editingNoteItem == ref {
                        // 就地改這一條（R100、design §74）
                        NoteItemEditor(ref: ref)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(.secondary)
                            Text(NotesSearch.highlight(item.text, model.notesQuery)).meetingText()
                                .selectableUnlessEditable(ref != nil && detail != nil)
                                .fixedSize(horizontal: false, vertical: true)
                            if !item.time.isEmpty { TimeButton(time: item.time, quiet: true) }
                            if let ref, let detail { ReviewMarker(ref: ref, count: detail.reviewCount(ref)) }
                        }
                        .noteItemActions(ref: detail == nil ? nil : ref, text: item.text, time: item.time)
                    }
                    if let ref, let detail, model.reviewDraft?.expanded == ref {
                        InlineReviewCard(detail: detail, indexes: detail.reviewLinks[ref] ?? [])
                    }
                }
            }
        }
        .lineSpacing(3)
    }
}

/// 待確認的標記（R41.1，design §31.2）：這一條紀錄有幾題整理時不確定的地方，琥珀色跟側欄的「待確認 N 題」一樣。
/// 點了在那一條下面展開題目（R41.2）；同時只展開一條，再點一次收合
struct ReviewMarker: View {
    @Environment(AppModel.self) private var model
    let ref: NoteItemRef
    let count: Int

    var body: some View {
        if count > 0 {
            Button {
                if let draft = model.reviewDraft {
                    draft.expanded = draft.expanded == ref ? nil : ref
                } else {
                    model.tab = .summary
                    model.reviewExpanded = true
                }
            } label: {
                Text(count > 1 ? "\(MeetingLanguage.ui(zh: "？", en: "?"))\(count)" : MeetingLanguage.ui(zh: "？", en: "?"))
                    .contentFont(.caption2, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(Color.signal)
                    .padding(.horizontal, count > 1 ? 5 : 0)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(Color.signal.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(count > 1 ? String(localized: "整理時有 \(count) 題不確定的地方，點了就能回答") : String(localized: "整理時有一題不確定的地方，點了就能回答"))
            .accessibilityLabel(String(localized: "待確認 \(count) 題"))
        }
    }
}

/// 就地回答（R41.2，design §31.2）：展開在那一條紀錄下面，列出對應的題目；回答跟待確認分頁是同一份草稿，
/// 「送出」的規則也一樣（送目前所有已回答和略過的題目）
struct InlineReviewCard: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let indexes: [Int]

    var body: some View {
        if let draft = model.reviewDraft, draft.meetingId == detail.meeting.id, let items = detail.notes?.reviewItems {
            let shown = Set(indexes.filter { items.indices.contains($0) })
            VStack(alignment: .leading, spacing: 12) {
                ForEach(shown.sorted(), id: \.self) { index in
                    ReviewQuestionRow(index: index, number: detail.reviewNumber(index), item: items[index], language: detail.meeting.notesOutputLanguage, draft: draft)
                }
                HStack(spacing: 12) {
                    // 回答「是」不送整理工具（R41.4、upstream GitHub #52）
                    Text(shown.contains { items[$0].yesNo }
                         ? "只送這一條的題目；打字的回答、「不是」加答案交給整理工具修正，回答「是」和略過的直接移除。"
                         : "只送這一條的題目；有回答的交給整理工具依答案修正，略過的直接移除。")
                        .contentFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("收合") { draft.expanded = nil }
                        .buttonStyle(SheetPillButtonStyle(.secondary, compact: true))
                    // 只送這一條對到的題目（R41.2），題數也只算這幾題
                    Button(draft.submitTitle(only: shown)) { model.submitReviewDraft(only: shown) }
                        .buttonStyle(SheetPillButtonStyle(.primary, compact: true))
                        .disabled(!draft.hasSomethingToSubmit(only: shown) || model.detailStatus?.isActive == true)
                        .help(model.detailStatus?.isActive == true ? String(localized: "正在處理這場會議，完成後才能送出")
                              : draft.hasSomethingToSubmit(only: shown) ? "" : String(localized: "先回答至少一題"))
                }
            }
            .padding(14)
            .background(Color.signal.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .padding(.leading, 14)
        }
    }
}

/// 沒有會議紀錄時的說明與動作
struct NotesPlaceholder: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let detail: MeetingDetail

    var body: some View {
        let status = model.detailStatus
        VStack(alignment: .leading, spacing: 12) {
            if status == .recording {
                Text("錄音結束、轉錄完成後，會議紀錄會出現在這裡。").foregroundStyle(.secondary)
            } else if status?.isActive == true {
                Text("轉錄和整理完成後，會議紀錄會出現在這裡。").foregroundStyle(.secondary)
            } else if detail.segments.isEmpty && detail.meeting.userNotes.isEmpty {
                Text("還沒有逐字稿。").foregroundStyle(.secondary)
            } else if AppSettings.needsProviderSetup {
                // 沒選過整理工具、也沒有 claude、codex（R35.2）：說還沒設定，給打開設定的按鈕（整理工具是第一個分頁）
                Text("還沒設定整理工具。選好之後，就能把逐字稿整理成摘要、決議和待辦；之後的會議轉錄完會自動整理。")
                    .foregroundStyle(.secondary)
                Button("設定整理工具") { openWindow.settings(.provider) }
            } else if AppSettings.provider != .none, let problem = model.summarizerProblem {
                // 選了整理工具但還沒準備好（沒登入、沒有 key…，R45.4）：說原因，給修的按鈕
                // 不加 fixedSize：這裡不在 ScrollView 裡，量最小高度時整個視窗的內容會被往上推
                Text("整理工具還沒設定好：\(problem.message)")
                    .foregroundStyle(.secondary)
                Button(problem.actionTitle) {
                    switch problem.action {
                    case .openSettings: openWindow.settings(problem.settingsPage)
                    case .login(let provider): CLILogin.openLogin(provider)
                    }
                }
            } else {
                Text(AppSettings.provider == .none
                     ? "整理工具目前設定為「不整理」。要產生會議紀錄，請到設定選擇 Claude、Codex 或 API。"
                     : "這場會議還沒整理成會議紀錄。")
                    .foregroundStyle(.secondary)
                Button("整理成會議紀錄") { model.resummarize() }
                    .disabled(AppSettings.provider == .none)
            }
        }
        .padding(32)
    }
}

/// 紀錄分頁（R44.1，design §33.1）：待確認的條、摘要、決議、待辦、未決問題、議題、自訂段落，一頁捲到底（順序同匯出）。
/// 可以切換成編輯模式（R6.6），一份編輯器編全部；也可以切換成心智圖（R67，design §42.4）
struct NotesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    @Environment(\.snapshotMode) private var snapshotMode
    @AppStorage(AppSettings.notesViewKey) private var notesView = "list"
    let detail: MeetingDetail
    @State private var editing: MeetingNotes?
    @State private var base: MeetingNotes?
    /// 心智圖的縮放（design §65）：換會議時這個 view 跟著換，回到預設；切回條列時清掉
    @State private var mindMapZoom: Double?
    /// 條列分批畫到第幾塊（upstream design §21.12）：換會議時這個 view 跟著換；從編輯、心智圖、人物切回條列時歸零，一樣分批畫
    @State private var shownBlocks = 0
    /// 畫完一次了：之後紀錄變了（多一段、看別的版本）一律整頁畫，不然前面多出一段時後面的段落會暫時不見、正在就地改的字也跟著不見
    @State private var drawnAll = false

    var body: some View {
        if let current = editing {
            NotesEditor(notes: Binding(draft: $editing, fallback: current)) { save in
                // 改過之後按「取消」、Esc：先確認，不然整份改的字一下就不見（upstream b1a4ebd6、R160.4）
                if save || editing == base { finish(save) } else { confirmDiscard() }
            }
                .onDisappear { finish(true, automatically: true) }   // 切到別的分頁、別場會議：自動存，不丟掉打的字
        } else if let notes = detail.notes, !notes.isEmpty, notesView == "mindMap" {
            mindMapPage(notes)
        } else if let notes = detail.notes, !notes.isEmpty, notesView == "people" {
            // 人物（R92、design §66）：條列、心智圖不變，依人整理的另外一頁
            ReadingColumn {
                header(notes)
                PeopleNotes(detail: detail, notes: notes)
            }
        } else if let notes = detail.notes, !notes.isEmpty {
            // 分批畫（upstream 9c0db2e5）：長會議的紀錄一次排版要 0.2 秒以上，先畫頁首和填滿畫面的前幾段，其他的一塊一塊補上，
            // 中間讓出主執行緒。圖、工作坊（fork）跟摘要一起在第一次畫
            let blocks = NotesBlocks(notes)
            let visible = snapshotMode || drawnAll ? .max : max(shownBlocks, blocks.initial)
            ReadingColumn {
                header(notes)
                if blocks.shows(.summary, within: visible) {
                    NotesSection(title: String(localized: "摘要"), copyText: MeetingNotes.copyText(notes.summary)) { ItemList(items: notes.summary, detail: detail) { .summary($0) } }
                }
                // 會議紀錄的圖（fork）：摘要後面；使用者按了才建議、才畫
                DiagramsSection(detail: detail)
                // 工作坊（fork）：範本是工作坊的會議
                if detail.isWorkshop { WorkshopSection(detail: detail) }
                if blocks.shows(.decisions, within: visible) {
                    NotesSection(title: String(localized: "決議"), copyText: MeetingNotes.copyText(notes.decisions)) { ItemList(items: notes.decisions, detail: detail) { .decisions($0) } }
                }
                if blocks.shows(.actionItems, within: visible) {
                    NotesSection(title: String(localized: "待辦"), copyText: MeetingNotes.copyText(notes.actionItems)) {
                        // 加到提醒事項（design §52.2、R76.1）：垃圾桶裡的會議不顯示
                        if detail.meeting.deletedAt == nil {
                            Button("加到提醒事項", systemImage: "checklist") { model.addActionItemsToReminders() }
                                .buttonStyle(.borderless)
                                .font(.callout)
                                .disabled(model.addingReminders)
                                .help("把這場會議的待辦加到「提醒事項」app 的「\(Reminders.listTitle)」列表，加過的不會重複加")
                        }
                    } content: {
                        ActionItemsTable(items: notes.actionItems, detail: detail) { .actionItems($0) }
                    }
                }
                if blocks.shows(.openQuestions, within: visible) {
                    NotesSection(title: String(localized: "未決問題"), copyText: MeetingNotes.copyText(notes.openQuestions)) { ItemList(items: notes.openQuestions, detail: detail) { .openQuestions($0) } }
                }
                if blocks.shows(.topics(0), within: visible) {
                    NotesSection(title: String(localized: "議題"), copyText: MeetingNotes.copyText(notes.topics)) {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(Array(notes.topics.enumerated()), id: \.offset) { t, topic in
                                if blocks.shows(NotesBlocks.topic(t), within: visible) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            TimeButton(time: topic.start)
                                            Text(NotesSearch.highlight(topic.title, model.notesQuery)).contentTitleFont(16)
                                        }
                                        ItemList(items: topic.points, detail: detail) { .topicPoint(t, $0) }
                                    }
                                }
                            }
                        }
                    }
                }
                ForEach(Array(notes.custom.enumerated()), id: \.offset) { c, section in
                    if blocks.shows(.custom(c), within: visible) {
                        NotesSection(title: section.title, copyText: MeetingNotes.copyText(section.items)) { ItemList(items: section.items, detail: detail) { .custom(c, $0) } }
                    }
                }
                if let by = detail.meeting.notesBy, visible >= blocks.count {
                    Text("由 \(LLMProvider(rawValue: by)?.shortLabel ?? by) 整理．\(templateName)")
                        .contentFont(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            // 每塊之間睡一下：讓主執行緒畫出這一塊、處理滑鼠鍵盤，再補下一塊；換會議、換分頁時 view 不見了就停。
            // 還沒畫完時紀錄換了（看別的版本）照新的段落重新補到底
            .task(id: blocks) {
                while !drawnAll {
                    if max(shownBlocks, blocks.initial) >= blocks.count {
                        drawnAll = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(1))
                    if Task.isCancelled { return }
                    shownBlocks = max(shownBlocks, blocks.initial) + 1
                }
            }
            .onDisappear {   // 切到編輯、心智圖、人物：回來時再分批畫
                shownBlocks = 0
                drawnAll = false
            }
        } else if detail.isWorkshop {
            // 工作坊（fork）：還沒錄音、還沒整理時，頁面就是「事前準備」
            ReadingColumn {
                WorkshopSection(detail: detail)
                if !model.isPlannedWorkshop(detail.meeting) { NotesPlaceholder(detail: detail).padding(-32) }
            }
        } else {
            NotesPlaceholder(detail: detail)
        }
    }

    /// 提示條和編輯列：條列、心智圖共用
    @ViewBuilder private func header(_ notes: MeetingNotes) -> some View {
        // 加入、移除文件之後還沒重新整理（R61.8）：提示列不跟著文字大小（R59.2）
        if let id = detail.meeting.id, model.documentsChanged.contains(id) || model.screensChanged.contains(id) {
            DocumentsBanner().environment(\.textScale, 1)
        }
        // 這場很像某個資料夾裡的會議（R98.3）
        if let id = detail.meeting.id, let suggestion = model.folderSuggestion(for: detail.meeting) {
            FolderSuggestionBanner(meetingId: id, suggestion: suggestion).environment(\.textScale, 1)
        }
        if let viewing = model.viewingNotes {
            NotesVersionBanner(entry: viewing).environment(\.textScale, 1)
        } else if detail.reviewCount > 0 {
            ReviewBanner(detail: detail)
        } else if let id = detail.meeting.id, model.reviewFinished.contains(id), model.detailStatus?.isActive != true {
            ReviewDoneBanner(meetingId: id).environment(\.textScale, 1)
        }
        AttendeeLens(detail: detail)
        // 看以前的版本時不能編輯、復原、修正（R115.2）；版本紀錄一直可以換
        EditBar(viewMode: $notesView, disabled: model.detailStatus?.isActive == true || model.viewingNotes != nil,
                onUndo: detail.canUndoNotes && model.viewingNotes == nil ? { model.undoNotes() } : nil,
                onRefine: detail.meeting.deletedAt == nil && model.viewingNotes == nil ? { model.requestRefine() } : nil,
                versions: detail.canUndoNotes ? { model.notesVersionMenu() } : nil) {
            base = notes; editing = notes
        }
    }

    /// 心智圖模式（design §42.4）：上面照舊是提示條、編輯列，下面是心智圖；段落名稱跟著介面語言（同條列）。
    /// 整頁一起上下捲（同條列）：待確認展開時很高，放在捲動外面會把整個視窗的內容往上推（2026-11-05 使用者看到整個視窗空白）
    private func mindMapPage(_ notes: MeetingNotes) -> some View {
        // 段落名稱用介面語言（同條列）；簡體介面轉成簡體（design §48.2）
        let labels = MindMap.Labels(.interface, script: { MeetingLanguage.simplifiedInterface ? ChineseScript.toSimplifiedUI($0) : $0 })
        let layout = MindMap.layout(MindMap.tree(notes: notes, title: detail.meeting.displayTitle, labels: labels))
        func page(width: Double) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 26) { header(notes) }
                    .contentFont()
                    .frame(maxWidth: 680 * scale, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, 24)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
                MindMapView(layout: layout, language: detail.meeting.notesOutputLanguage, availableWidth: width,
                            onSeek: model.player.isLoaded ? { model.player.seek(to: $0) } : nil, zoom: $mindMapZoom)
            }
        }
        return Group {
            if snapshotMode {
                page(width: 900)
            } else {
                GeometryReader { geo in
                    ScrollView(.vertical) { page(width: geo.size.width) }
                }
            }
        }
        .onDisappear { mindMapZoom = nil }   // 切回條列、編輯、換分頁時回到預設（R91.3）
    }

    private func confirmDiscard() {
        AppDialog.present(ConfirmRequest(id: "discardNotesEdit", title: String(localized: "放棄這些改動？"),
                                         message: String(localized: "會議紀錄會回到編輯前的樣子。"),
                                         confirmTitle: String(localized: "放棄")) { finish(false) })
    }

    private func finish(_ save: Bool, automatically: Bool = false) {
        guard let draft = editing, let id = detail.meeting.id else { return }
        editing = nil
        if save { model.finishNotesEdit(draft, base: base, meetingId: id, automatically: automatically) }
    }

    private var templateName: String {
        String(localized: "範本：") + (model.templates.first { $0.id == detail.meeting.templateId }?.displayName ?? String(localized: "一般會議"))
    }
}

/// 紀錄頂部「還有 N 題待確認」（R44.2，design §33.1）：點了在原地展開待確認的內容（同一份 ReviewTab），回答跟就地回答共用草稿；
/// 展開狀態只記這次選取期間（AppModel.reviewExpanded，換會議收起）
struct ReviewBanner: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { model.reviewExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(Color.signal)
                    Text("還有 \(detail.reviewCount) 題待確認").contentFont(.callout, weight: .medium)
                    Spacer()
                    Text(model.reviewExpanded ? "收起" : "展開").contentFont(.callout).foregroundStyle(.secondary)
                    Image(systemName: model.reviewExpanded ? "chevron.up" : "chevron.down").contentFont(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "待確認 \(detail.reviewCount) 題"))
            if model.reviewExpanded {
                Divider()
                ReviewTab(detail: detail, embedded: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
        }
        .background(Color.signal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// 正在看以前的版本（R115.2、design §89）：哪一版、什麼時候；「回到目前的版本」「改用這一版」
struct NotesVersionBanner: View {
    @Environment(AppModel.self) private var model
    let entry: NotesHistoryEntry

    /// 哪一版，後面接灰字的時間
    private var title: AttributedString {
        var text = AttributedString(String(localized: "正在看以前的版本：\(model.notesVersionLabel(entry))"))
        if let time = model.notesVersionTime(entry) {
            var suffix = AttributedString("　" + time)   // l10n-skip：全形空白加時間
            suffix.foregroundColor = .secondary
            text += suffix
        }
        return text
    }

    var body: some View {
        HStack(spacing: 10) {
            Label { Text(title) } icon: { Image(systemName: "clock.arrow.circlepath") }
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("回到目前的版本") { model.viewingNotes = nil }
            Button("改用這一版") { model.useViewedNotesVersion() }
                .primaryActionStyle()
                .disabled(model.detailStatus?.isActive == true)
                // 停用時寫原因（upstream R160.7）
                .help(model.detailStatus?.isActive == true ? String(localized: "正在處理這場會議，完成後才能改用這一版")
                      : String(localized: "這一版變成目前的會議紀錄，原本的留在版本紀錄裡，可以再換回來"))
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.celadon.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 待確認都處理完了（R114.5、design §88）：可以接著再找不確定的地方；✕ 收起
struct ReviewDoneBanner: View {
    @Environment(AppModel.self) private var model
    let meetingId: Int64

    var body: some View {
        HStack(spacing: 10) {
            Label("待確認都處理完了", systemImage: "checkmark.circle")
            Spacer(minLength: 8)
            Button("再找不確定的地方") { model.findMoreReview() }
            Button { model.reviewFinished.remove(meetingId) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("不用了")
                .accessibilityLabel("不用了")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.celadon.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 右上角的「編輯」按鈕；有上一版時旁邊多一顆「復原上一版」（R44.4，原本在「更多」）；左邊是「條列｜心智圖」（R67）
/// 人物（R92、design §66）：每個人一張：頭像、名字、說了多久，重點（時間點、待確認的標記）、負責的待辦。
/// 這場的紀錄還沒有每個人的重點時說明原因；有兩位以上說話者時可以只補上這一段（其他段落不動）
struct PeopleNotes: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let notes: MeetingNotes

    var body: some View {
        if notes.people.contains(where: { !$0.points.isEmpty }) {
            let spoken = spokenSeconds
            let total = spoken.values.reduce(0, +)
            VStack(alignment: .leading, spacing: 30) {
                ForEach(Array(notes.people.enumerated()), id: \.offset) { p, person in
                    if !person.points.isEmpty { card(p, person, spoken: spoken, total: total) }
                }
            }
            .padding(.top, 10)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if detail.speakers.count < 2 {
                    Text("這場會議只有一位說話者（或沒有辨識說話者），沒有依人物整理的重點。").foregroundStyle(.secondary)
                } else {
                    Text("這場的會議紀錄還沒有每個人的重點。").foregroundStyle(.secondary)
                    Button("產生每個人的重點", systemImage: "person.2") { model.generatePeopleNotes() }
                        .disabled(model.detailStatus?.isActive == true)
                        .help(model.detailStatus?.isActive == true ? String(localized: "正在處理這場會議，完成後才能產生")
                              : String(localized: "用整理工具依說話者整理每個人的重點；摘要、決議、待辦這些段落不會變"))
                }
            }
            .contentFont()
            .padding(.top, 10)
        }
    }

    private func card(_ p: Int, _ person: MeetingNotes.Person, spoken: [Int: Double], total: Double) -> some View {
        let idx = speakerIdx(person.name)
        let owned = notes.actionItems.enumerated().filter { owns($0.element.owner, person.name) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PersonAvatar(name: person.name, color: idx.map(Color.speaker) ?? Color.person(person.name),
                             size: 30, isMe: idx != nil && idx == detail.selfIdx)
                VStack(alignment: .leading, spacing: 2) {
                    // 名字可以點、滑過看小卡（UX 檢查 A3）
                    PersonLink(personId: detail.personId(named: person.name, people: model.peopleOverview)) {
                        Text(person.name).contentTitleFont(18).foregroundStyle(Color.primary)
                    }
                    if let idx, let seconds = spoken[idx], total > 0 {
                        Text("說了 \(TimeFormat.duration(Int(seconds.rounded())))（\(Int((seconds / total * 100).rounded()))%）")
                            .contentFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ItemList(items: person.points, detail: detail) { .person(p, $0) }
            if !owned.isEmpty {
                Text("負責的待辦").contentFont(.callout).foregroundStyle(.secondary).padding(.top, 4)
                ItemList(items: owned.map { MeetingNotes.Item(text: dueText($0.element), time: $0.element.time) }, detail: detail) {
                    .actionItems(owned[$0].offset)
                }
            }
        }
    }

    /// 每位說話者在正式逐字稿裡說了幾秒
    private var spokenSeconds: [Int: Double] {
        var seconds: [Int: Double] = [:]
        for s in detail.segments where s.kind == "final" {
            if let idx = s.speaker { seconds[idx, default: 0] += max(0, s.end - s.start) }
        }
        return seconds
    }

    /// 名字對到哪一位說話者（不分大小寫、去頭尾空白）；對不到是 nil，頭像照名字算顏色（同人物頁）
    private func speakerIdx(_ name: String) -> Int? {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.speakers.first { $0.value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(target) == .orderedSame }?.key
    }

    /// 負責人跟名字一樣或包含名字（不分大小寫，同人物頁的待辦，R85.3）
    private func owns(_ owner: String, _ name: String) -> Bool {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !target.isEmpty && owner.range(of: target, options: .caseInsensitive) != nil
    }

    private func dueText(_ item: MeetingNotes.ActionItem) -> String {
        item.due.isEmpty ? item.task : String(localized: "\(item.task)（期限 \(item.due)）")
    }
}

struct EditBar: View {
    /// list／mindMap／people；nil 不顯示切換
    var viewMode: Binding<String>? = nil
    /// 轉錄或整理中不能編輯：工作完成時會整份寫回，手動改的會被蓋掉
    var disabled = false
    /// nil：沒有上一版，不顯示
    var onUndo: (() -> Void)? = nil
    /// fork：用 AI 修正；nil 不顯示
    var onRefine: (() -> Void)? = nil
    /// 版本紀錄的選單（R115.1）；nil：沒有以前的版本，不顯示
    var versions: (() -> [MenuEntry])? = nil
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            if let viewMode {
                Picker("顯示方式", selection: viewMode) {
                    Text("條列").tag("list")
                    Text("心智圖").tag("mindMap")
                    Text("人物").tag("people")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("把會議紀錄切換成條列、心智圖或依人物整理")
                if viewMode.wrappedValue != "mindMap" { NotesSearchField() }
            }
            Spacer()
            // 窄的時候「復原上一版」只留圖示（加了搜尋框之後放不下，會被擠成直的一排字；UX 檢查 E4）
            ViewThatFits(in: .horizontal) {
                actions(compact: false)
                actions(compact: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.body)   // 按鈕不跟著文字大小（R59.2）
        .padding(.bottom, -18)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if let versions {
                FloatingMenuLabelButton(title: String(localized: "版本紀錄"), systemImage: "clock.arrow.circlepath",
                                        help: String(localized: "看以前的版本、改用某一版（換範本整理前的紀錄都在這裡）"), compact: compact, entries: versions)
            }
            if let onUndo {
                Button(action: onUndo) {
                    if compact { Image(systemName: "arrow.uturn.backward") }
                    else { Label("復原上一版", systemImage: "arrow.uturn.backward") }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(disabled ? Color.secondary : Color.celadon)
                .disabled(disabled)
                .help(disabled ? String(localized: "正在處理這場會議，完成後才能復原")
                      : String(localized: "換回上一版會議紀錄（再按一次換回更早的）"))
                .accessibilityLabel(Text("復原上一版"))
            }
            if let onRefine {
                Button(action: onRefine) {
                    if compact { Image(systemName: "sparkles") } else { Label("用 AI 修正", systemImage: "sparkles") }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(disabled ? Color.secondary : Color.celadon)
                .disabled(disabled)
                .help(disabled ? "正在處理這場會議，完成後才能修正" : "打字告訴整理工具哪裡要補細節或不正確，它會對照逐字稿修正")
                .accessibilityLabel(Text("用 AI 修正"))
            }
            Button("編輯", systemImage: "pencil", action: onEdit)
                .buttonStyle(.borderless)
                .foregroundStyle(disabled ? Color.secondary : Color.celadon)
                .disabled(disabled)
                .help(disabled ? "正在處理這場會議，完成後才能編輯" : "直接修改會議紀錄，存檔時會留一個版本")
        }
        .lineLimit(1)
        .fixedSize()
    }
}

struct ActionItemsTable: View {
    @Environment(AppModel.self) private var model
    @Environment(\.textScale) private var scale
    let items: [MeetingNotes.ActionItem]
    var detail: MeetingDetail? = nil
    var ref: (Int) -> NoteItemRef? = { _ in nil }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 9) {
            GridRow {
                Text("負責人")
                Text("事項")
                Text("期限")
            }
            .contentFont(.caption)
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let ref = ref(index)
                let done = model.isActionDone(detail?.meeting.id, item.task)
                if let ref, let detail, model.editingNoteItem == ref {
                    // 改待辦（fork）：負責人、事項、期限一起改，佔整列
                    GridRow {
                        ActionItemEditor(index: index, detail: detail)
                            .gridCellColumns(3)
                            .padding(.vertical, 4)
                    }
                } else {
                GridRow {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // 完成了打勾（UX 檢查 B1）：存在會議紀錄外面，重新整理後照樣記得
                        if detail != nil {
                            Button { model.toggleActionDone(detail?.meeting.id, item.task) } label: {
                                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(done ? Color.celadon : Color.secondary)
                                    .contentFont(.body)
                            }
                            .buttonStyle(.plain)
                            .help(done ? "標成還沒完成" : "標成完成")
                            .accessibilityLabel(Text(done ? "已完成" : "未完成"))
                        }
                        // 負責人是這場的說話者時放他的頭像（design §58.2、R83.2）；對到認識的人時可以點（UX 檢查 A1）
                        PersonLink(personId: detail?.personId(named: item.owner, people: model.peopleOverview)) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let idx = detail?.speakerIdx(named: item.owner) {
                                    PersonAvatar(name: item.owner, color: Color.speaker(idx), isMe: idx == detail?.selfIdx)
                                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 * scale }
                                }
                                if item.owner.isEmpty {
                                    Text("未指定").meetingText().foregroundStyle(Color.signal)
                                } else {
                                    LinkName(name: item.owner).meetingText()
                                }
                            }
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(NotesSearch.highlight(item.task, model.notesQuery)).meetingText()
                            .strikethrough(done, color: .secondary)
                            .foregroundStyle(done ? Color.secondary : Color.primary)
                            .selectableUnlessEditable(ref != nil && detail != nil)
                            .fixedSize(horizontal: false, vertical: true)
                        if !item.time.isEmpty { TimeButton(time: item.time, quiet: true) }
                        if let ref, let detail { ReviewMarker(ref: ref, count: detail.reviewCount(ref)) }
                        // 已經加到提醒事項的（design §52.2、R76.4）：完成了打勾
                        if detail != nil, model.reminderStatus[Reminders.key(item.task)] != nil {
                            Image(systemName: "checklist")
                                .foregroundStyle(Color.secondary)
                                .contentFont(.caption)
                                .help("已加到提醒事項（在提醒事項打勾，這裡也會顯示完成）")
                        }
                    }
                    .noteItemActions(ref: detail == nil ? nil : ref, text: item.task, time: item.time)
                    .gridColumnAlignment(.leading)
                    Text(item.due.isEmpty ? "—" : item.due)
                        .monospacedDigit()
                        .foregroundStyle(item.due.isEmpty ? .secondary : .primary)
                        // 雙擊期限：直接改期限（fork）
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { if detail != nil, ref != nil { model.beginEditActionItem(index, field: .due) } }
                }
                }
                if let ref, let detail, model.reviewDraft?.expanded == ref {
                    GridRow {
                        InlineReviewCard(detail: detail, indexes: detail.reviewLinks[ref] ?? [])
                            .gridCellColumns(3)
                    }
                }
            }
        }
    }
}

extension Binding {
    /// 編輯中的草稿（可能是 nil）給編輯器用：草稿已經是 nil 時讀到 fallback，寫入不理會。
    /// 不能用 `Binding($editing)`：按「完成」「取消」把草稿設成 nil 時，同一次更新裡編輯器的欄位還會再讀一次，
    /// 它會強制解開 nil 而閃退（3.2.0 的錯誤，3.2.1 修正）
    init(draft base: Binding<Value?>, fallback: Value) {
        self.init(get: { base.wrappedValue ?? fallback },
                  set: { if base.wrappedValue != nil { base.wrappedValue = $0 } })
    }
}

/// 手動編輯會議紀錄（R6.6）：每一條都是可以改的欄位，可以新增、刪除、上下移動；按「完成」才存成新版本
struct NotesEditor: View {
    @Environment(\.textScale) private var scale
    @Binding var notes: MeetingNotes
    let onFinish: (Bool) -> Void
    /// 打開時有每個人的重點才顯示那一段（刪光了也留著，可以再新增）
    @State private var showsPeople: Bool

    init(notes: Binding<MeetingNotes>, onFinish: @escaping (Bool) -> Void) {
        _notes = notes
        self.onFinish = onFinish
        _showsPeople = State(initialValue: !notes.wrappedValue.people.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("編輯會議紀錄").font(.title3).fontWeight(.bold)
                Spacer()
                Button("取消") { onFinish(false) }
                    .buttonStyle(SheetPillButtonStyle(.secondary, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button("完成") { onFinish(true) }
                    .buttonStyle(SheetPillButtonStyle(.primary, compact: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    TextField("標題", text: $notes.title).contentTitleFont(18)
                    EditorSection(title: String(localized: "摘要")) { ItemsEditor(items: $notes.summary) }
                    EditorSection(title: String(localized: "決議")) { ItemsEditor(items: $notes.decisions) }
                    EditorSection(title: String(localized: "待辦")) { ActionItemsEditor(items: $notes.actionItems) }
                    EditorSection(title: String(localized: "未決問題")) { ItemsEditor(items: $notes.openQuestions) }
                    // 議題（原「詳細」分頁的編輯器，R44.1 合併成一份）
                    EditorSection(title: String(localized: "議題")) {
                        ForEach(notes.topics.indices, id: \.self) { i in
                            let topic = $notes.topics.safe(i, fallback: .init(title: "", start: "", points: []))
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    TextField("時間", text: topic.start).frame(width: 70 * scale).monospacedDigit()
                                    TextField("議題", text: topic.title).contentTitleFont(16)
                                    Button { if notes.topics.indices.contains(i) { notes.topics.remove(at: i) } } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless).help("刪除這個議題").accessibilityLabel("刪除這個議題")
                                }
                                ItemsEditor(items: topic.points)
                            }
                        }
                        Button("新增議題", systemImage: "plus") {
                            notes.topics.append(.init(title: "", start: "", points: []))
                        }
                        .buttonStyle(.borderless)
                        .contentFont(.callout)
                    }
                    ForEach(notes.custom.indices, id: \.self) { i in
                        let section = $notes.custom.safe(i, fallback: .init(title: "", items: []))
                        EditorSection(title: section.wrappedValue.title) { ItemsEditor(items: section.items) }
                    }
                    // 每個人的重點（R92，「人物」顯示的那一段）：有這一段時才出現，原本的編輯器不變；同議題，名字欄＋重點
                    if showsPeople {
                        EditorSection(title: String(localized: "每個人的重點")) {
                            ForEach(notes.people.indices, id: \.self) { i in
                                let person = $notes.people.safe(i, fallback: .init(name: "", points: []))
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        TextField("名字", text: person.name).contentTitleFont(16)
                                        Button { if notes.people.indices.contains(i) { notes.people.remove(at: i) } } label: { Image(systemName: "trash") }
                                            .buttonStyle(.borderless).help("刪除這個人的重點").accessibilityLabel("刪除這個人的重點")
                                    }
                                    ItemsEditor(items: person.points)
                                }
                            }
                            Button("新增一個人", systemImage: "plus") {
                                notes.people.append(.init(name: "", points: []))
                            }
                            .buttonStyle(.borderless)
                            .contentFont(.callout)
                        }
                    }
                    if !notes.reviewItems.isEmpty {
                        EditorSection(title: String(localized: "待確認")) {
                            ForEach(Array(notes.reviewItems.enumerated()), id: \.offset) { index, item in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.time).monospacedDigit().foregroundStyle(.secondary)
                                    Text(item.question).meetingText()
                                    Spacer()
                                    Button { if notes.reviewItems.indices.contains(index) { notes.reviewItems.remove(at: index) } } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless).help("刪除這一題").accessibilityLabel("刪除這一題")
                                }
                            }
                        }
                    }
                }
                .textFieldStyle(.sheetCompact)
                .contentFont()   // 文字大小（design §38.5）
                .frame(maxWidth: 720 * scale, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct EditorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).contentTitleFont(16)
            content
        }
    }
}

private struct ItemsEditor: View {
    @Environment(\.textScale) private var scale
    @Binding var items: [MeetingNotes.Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                let item = $items.safe(i, fallback: .init(text: ""))
                HStack(spacing: 6) {
                    TextField("內容", text: item.text, axis: .vertical).meetingText()
                    TextField("時間", text: item.time).frame(width: 64 * scale).monospacedDigit()
                    RowButtons(index: i, count: items.count, move: { $items.move(i, to: $0) }, delete: { $items.remove(i) })
                }
            }
            Button("新增一條", systemImage: "plus") { items.append(.init(text: "")) }
                .buttonStyle(.borderless)
                .contentFont(.callout)
        }
    }
}

private struct ActionItemsEditor: View {
    @Environment(\.textScale) private var scale
    @Binding var items: [MeetingNotes.ActionItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                let item = $items.safe(i, fallback: .init(owner: "", task: "", due: ""))
                HStack(spacing: 6) {
                    TextField("負責人", text: item.owner).frame(width: 90 * scale)
                    TextField("事項", text: item.task, axis: .vertical).meetingText()
                    TextField("yyyy-MM-dd", text: item.due).frame(width: 100 * scale).monospacedDigit()
                    TextField("時間", text: item.time).frame(width: 64 * scale).monospacedDigit()
                    RowButtons(index: i, count: items.count, move: { $items.move(i, to: $0) }, delete: { $items.remove(i) })
                }
            }
            Button("新增待辦", systemImage: "plus") { items.append(.init(owner: "", task: "", due: "")) }
                .buttonStyle(.borderless)
                .contentFont(.callout)
        }
    }
}

private struct RowButtons: View {
    let index: Int
    let count: Int
    let move: (Int) -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            // VoiceOver 唸得出名字（upstream R160.14）
            Button { move(index - 1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0).help("往上移").accessibilityLabel("往上移")
            Button { move(index + 1) } label: { Image(systemName: "chevron.down") }.disabled(index >= count - 1).help("往下移").accessibilityLabel("往下移")
            Button(action: delete) { Image(systemName: "trash") }.help("刪除").accessibilityLabel("刪除")
        }
        .buttonStyle(.borderless)
    }
}

/// 編輯清單用的陣列元素綁定：刪掉一條之後 SwiftUI 可能還會用舊的位置讀寫一次，越界時讀到空值、不寫入，不會閃退
extension Binding where Value: MutableCollection & RangeReplaceableCollection, Value.Index == Int {
    func safe(_ index: Int, fallback: Value.Element) -> Binding<Value.Element> {
        Binding<Value.Element>(
            get: { wrappedValue.indices.contains(index) ? wrappedValue[index] : fallback },
            set: { if wrappedValue.indices.contains(index) { wrappedValue[index] = $0 } })
    }

    func remove(_ index: Int) {
        if wrappedValue.indices.contains(index) { wrappedValue.remove(at: index) }
    }

    func move(_ index: Int, to target: Int) {
        if wrappedValue.indices.contains(index) && wrappedValue.indices.contains(target) { wrappedValue.swapAt(index, target) }
    }
}

// MARK: - 搜尋會議紀錄（使用者要的功能）

/// 會議紀錄（條列、人物）的搜尋：找到的字標底色，旁邊顯示幾條找到；⌘F 在會議紀錄分頁時聚焦這裡
enum NotesSearch {
    static func highlight(_ text: String, _ query: String) -> AttributedString {
        var attributed = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return attributed }
        var range = attributed.startIndex..<attributed.endIndex
        while let found = attributed[range].range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[found].backgroundColor = Color.highlight
            range = found.upperBound..<attributed.endIndex
        }
        return attributed
    }

    /// 這份紀錄有幾條含有這個字（摘要、每個人的重點、決議、待辦、未決問題、議題、自訂段落）
    static func count(_ notes: MeetingNotes, _ query: String) -> Int {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 0 }
        var texts: [String] = notes.summary.map(\.text)
        for person in notes.people { texts.append(person.name); texts += person.points.map(\.text) }
        texts += notes.decisions.map(\.text)
        for item in notes.actionItems { texts.append(item.task); texts.append(item.owner) }
        texts += notes.openQuestions.map(\.text)
        for topic in notes.topics { texts.append(topic.title); texts += topic.points.map(\.text) }
        for section in notes.custom { texts.append(section.title); texts += section.items.map(\.text) }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return texts.filter { $0.range(of: q, options: options) != nil }.count
    }
}

struct NotesSearchField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜尋會議紀錄", text: $model.notesQuery)
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(minWidth: 90, maxWidth: 200)
            if !model.notesQuery.isEmpty {
                let n = model.detail?.notes.map { NotesSearch.count($0, model.notesQuery) } ?? 0
                Text(n == 0 ? String(localized: "找不到") : String(localized: "\(n) 條"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                Button { model.notesQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("清除搜尋")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        // ⌘F：在會議紀錄分頁時聚焦這裡（逐字稿分頁有自己的 ⌘F）
        .background(Button("搜尋") { focused = true }.keyboardShortcut("f").hidden())
        .onChange(of: model.detail?.meeting.id) { _, _ in model.notesQuery = "" }
    }
}

/// 條列分批畫的塊（design §21.12）：依畫面上的順序，摘要、決議、待辦、未決問題各一塊，議題每 4 個一塊，自訂段落各一塊；
/// 空的段落不算（不畫，也不多等一輪）。頁首、提示條一開始就畫，頁尾「由…整理」跟最後一塊一起出現。
/// 條列加了段落要在這裡加一種，畫面用 `shows` 問
struct NotesBlocks: Equatable {
    enum Kind: Hashable {
        case summary, decisions, actionItems, openQuestions
        /// 第幾組議題（每組 topicsPerBlock 個）
        case topics(Int)
        /// 第幾個自訂段落
        case custom(Int)
    }

    static let topicsPerBlock = 4
    /// 第一次畫的條數：大約填滿一個畫面多一點（一條一到三行）
    static let initialItems = 24

    let kinds: [Kind]
    /// 第一次畫幾塊：累積到 initialItems 條為止，至少一塊
    let initial: Int
    /// 每一段在第幾塊（`shows` 每個議題都問一次）
    private let position: [Kind: Int]

    init(_ notes: MeetingNotes) {
        var blocks: [(kind: Kind, items: Int)] = []
        for (kind, count) in [(Kind.summary, notes.summary.count), (.decisions, notes.decisions.count),
                              (.actionItems, notes.actionItems.count), (.openQuestions, notes.openQuestions.count)] where count > 0 {
            blocks.append((kind, count))
        }
        for start in stride(from: 0, to: notes.topics.count, by: Self.topicsPerBlock) {
            let group = notes.topics[start..<min(start + Self.topicsPerBlock, notes.topics.count)]
            blocks.append((.topics(start / Self.topicsPerBlock), group.reduce(0) { $0 + 1 + $1.points.count }))   // 議題名稱算一條
        }
        for (c, section) in notes.custom.enumerated() where !section.items.isEmpty {
            blocks.append((.custom(c), section.items.count))
        }
        kinds = blocks.map(\.kind)
        position = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($1, $0) })
        var total = 0, shown = 0
        while shown < blocks.count, total < Self.initialItems {
            total += blocks[shown].items
            shown += 1
        }
        initial = max(shown, 1)
    }

    var count: Int { kinds.count }

    /// 第 t 個議題在哪一組
    static func topic(_ t: Int) -> Kind { .topics(t / topicsPerBlock) }

    /// 畫到 visible 塊時這一段畫不畫；空的段落不畫
    func shows(_ kind: Kind, within visible: Int) -> Bool {
        position[kind].map { $0 < visible } ?? false
    }
}
