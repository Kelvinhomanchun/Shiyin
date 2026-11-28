import SwiftUI
import UniformTypeIdentifiers

/// 工作坊（fork）的彈窗：加問題、貼流程文字、對草稿提意見
enum WorkshopSheetRequest: Identifiable, Equatable {
    case questions(stepRef: String = "")
    case draftText
    case draftComment
    /// 整理結果裡加一項（你加的）
    case addItem(WorkshopAddKind)
    var id: String {
        switch self {
        case .questions(let ref): "questions-\(ref)"
        case .draftText: "draftText"
        case .draftComment: "draftComment"
        case .addItem(let kind): "add-\(kind.rawValue)"
        }
    }
}

/// 選一個檔案（Word、PDF、文字…讀得出文字的都可以）
@MainActor
func pickWorkshopFile(prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.message = prompt
    return panel.runModal() == .OK ? panel.url : nil
}

struct WorkshopSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: WorkshopSheetRequest
    @State private var text = ""
    @FocusState private var focused: Bool

    private var title: String {
        switch request {
        case .questions: String(localized: "加問題")
        case .draftText: String(localized: "從文字整理成流程")
        case .draftComment: String(localized: "對草稿提意見")
        case .addItem(let kind): String(localized: "加一項：\(kind.title)")
        }
    }
    private var subtitle: String {
        switch request {
        case .questions: String(localized: "一行一題，貼上整份清單也可以。編號（QST-）會自動接下去，之後整理時每一題都會有回答或「沒問到」。")
        case .draftText: String(localized: "貼上流程的描述（郵件、會議筆記、文件的一段）。整理工具會整理成一張草稿流程圖，你再拿去給客戶驗證。")
        case .draftComment: String(localized: "說哪裡要改。之前的意見也會一起考慮。")
        case .addItem: String(localized: "一行一項。加進來的標成「你加的」，沒有逐字稿的證據也可以；重新整理時會保留。")
        }
    }
    private var placeholder: String {
        switch request {
        case .questions: String(localized: "例如：\n誰負責核對月底的保費數字？\n如果檔案晚到，現在怎麼處理？")
        case .draftText: String(localized: "例如：每月五號 AMS 會寄出理賠檔案，Shing 下載後改檔名、放進 SharePoint，再更新 Power BI 報表…")
        case .draftComment: String(localized: "例如：核對和批准是兩步，不要合在一起；少畫例外")
        case .addItem(let kind): kind == .question ? String(localized: "例如：客戶會後回覆的問題") : String(localized: "例如：現場聽到、沒有錄到的一句話")
        }
    }
    private var count: Int { Workshop.parseQuestions(text).count }
    private var isAddItem: Bool { if case .addItem = request { return true } else { return false } }
    private var sendTitle: String {
        switch request {
        case .questions: count > 0 ? String(localized: "加 \(count) 個問題") : String(localized: "加問題")
        case .draftText: String(localized: "整理成流程")
        case .draftComment: String(localized: "重新畫")
        case .addItem: count > 0 ? String(localized: "加 \(count) 項") : String(localized: "加")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: title, subtitle: subtitle)
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.vertical, 9).allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(5)
                    .focused($focused)
                    .accessibilityLabel(Text(title))
            }
            .frame(minHeight: 140, maxHeight: 240)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.25)))
            HStack(spacing: 10) {
                if request != .draftComment, !isAddItem {
                    Button(String(localized: "從檔案讀入…"), systemImage: "doc.badge.plus") {
                        guard let url = pickWorkshopFile(prompt: String(localized: "選一個 Word、PDF 或文字檔")) else { return }
                        if case .questions = request { model.importQuestionsFile(url) } else { model.importDraftFile(url) }
                        dismiss()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.celadon)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(SheetPillButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(sendTitle) { send() }
                    .buttonStyle(SheetPillButtonStyle(.primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheetChrome(width: 520)
        .onAppear { focused = true }
    }

    private func send() {
        switch request {
        case .questions(let ref):
            model.addQuestions(Workshop.parseQuestions(text), stepRef: ref)
            dismiss()
        case .draftText:
            if model.draftFromText(text) { dismiss() }
        case .draftComment:
            let plan = model.detail?.workshop?.plan
            if model.draftFromText(plan?.draftText ?? "", source: nil, comment: text) { dismiss() }
        case .addItem(let kind):
            model.addWorkshopItems(kind, texts: Workshop.parseQuestions(text))
            dismiss()
        }
    }
}

/// 今天有排好的工作坊時按錄音：錄進哪一場
struct WorkshopRecordChoiceSheet: View {
    @Environment(AppModel.self) private var model
    let ids: [Int64]

    private var rows: [MeetingRow] { ids.compactMap { id in model.meetings.first { $0.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetHeader(title: String(localized: "要錄進今天的工作坊嗎？"),
                        subtitle: String(localized: "你今天排了工作坊，準備好的草稿和問題會留在那一場。"),
                        onClose: { model.workshopRecordChoice = [] })
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.meeting.displayTitle).contentFont(.body, weight: .semibold).lineLimit(2)
                            HStack(spacing: 6) {
                                if let t = row.planned?.startTime, !t.isEmpty { Text(t).monospacedDigit() }
                                Text((row.planned?.ready ?? false) ? String(localized: "已準備好") : String(localized: "準備中"))
                                    .foregroundStyle((row.planned?.ready ?? false) ? Color.celadon : .secondary)
                            }
                            .contentFont(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button { model.startWorkshopRecording(row.id) } label: { Label("錄進這一場", systemImage: "record.circle") }
                            .buttonStyle(SheetPillButtonStyle(.primary, compact: true))
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { model.workshopRecordChoice = [] }
                    .buttonStyle(SheetPillButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("錄一場新的") {
                    model.dismissedWorkshopOffers.formUnion(ids)
                    model.workshopRecordChoice = []
                    model.startRecording(skipWorkshopOffer: true)
                }
                .buttonStyle(SheetPillButtonStyle(.secondary))
                .help("這是另一場會議，不是工作坊。今天不會再問")
            }
        }
        .sheetChrome(width: 460)
    }
}
