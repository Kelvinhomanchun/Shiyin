import Foundation

/// 用郵件分享匯出的檔案時預先填好的標題和內文（R134、design §108）：介面語言。
/// KelNote：信是寄給客戶的，不附拾音官網；.shiyin 寫「用 KelNote 打開」
enum ShareMailText {
    /// 「<會議名稱>（<日期>）」
    static func subject(meeting: Meeting) -> String {
        String(localized: "\(meeting.displayTitle)（\(meeting.meetingDate)）")
    }

    static func body(item: ExportItem, meeting: Meeting) -> String {
        let title = meeting.displayTitle, date = meeting.meetingDate
        switch item {
        case .package:
            let contents = meeting.hasAudio ? String(localized: "會議紀錄、逐字稿和錄音") : String(localized: "會議紀錄和逐字稿")
            return String(localized: "附件是「\(title)」（\(date)）的 KelNote 會議檔。用 KelNote 打開，\(contents)都會匯入。")
        case .notes:
            let intro = String(localized: "附件是「\(title)」（\(date)）的會議紀錄。")
            let summary = (meeting.decodedNotes?.summary ?? []).map(\.text).filter { !$0.isEmpty }
            guard !summary.isEmpty else { return intro }
            return intro + "\n\n" + String(localized: "摘要：") + "\n" + summary.map { "・" + $0 }.joined(separator: "\n")  // l10n-skip
        case .workshopPreRead:
            return String(localized: "附件是「\(title)」（\(date)）工作坊的會前資料，請在工作坊前先看。")
        case .workshopSummary:
            return String(localized: "附件是「\(title)」（\(date)）工作坊的摘要，請確認。")
        case .workshopWorkbook:
            return String(localized: "附件是「\(title)」（\(date)）工作坊的工作簿。")
        case .mindMap:
            return String(localized: "附件是「\(title)」（\(date)）的心智圖。")
        case .transcript:
            return String(localized: "附件是「\(title)」（\(date)）的逐字稿。")
        case .audio:
            return String(localized: "附件是「\(title)」（\(date)）的錄音。")
        }
    }
}
