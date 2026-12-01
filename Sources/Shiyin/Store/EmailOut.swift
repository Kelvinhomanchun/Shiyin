import AppKit
import Foundation

// MARK: 用 email 寄出（from upstream R125.11、design §99.4、D215；KelNote 放在匯出對話框，沒有公司伺服器的分享）

/// 附件的種類：會議紀錄 PDF、Word，工作坊會前資料、摘要（PDF），整場會議 .shiyin
enum EmailAttachment: String, CaseIterable, Identifiable {
    case pdf, docx, workshopPreRead, workshopSummary, shiyin
    var id: String { rawValue }

    /// 匯出的項目和格式（檔名同匯出）
    var export: (item: ExportItem, format: String) {
        switch self {
        case .pdf: (.notes, "pdf")
        case .docx: (.notes, "docx")
        case .workshopPreRead: (.workshopPreRead, "pdf")
        case .workshopSummary: (.workshopSummary, "pdf")
        case .shiyin: (.package, "shiyin")
        }
    }

    /// 上次勾的（AppSettings.emailShareItems），沒存過是只有 PDF
    static var saved: Set<EmailAttachment> {
        get {
            guard let raw = UserDefaults.standard.stringArray(forKey: AppSettings.emailShareItems) else { return [.pdf] }
            return Set(raw.compactMap(EmailAttachment.init(rawValue:)))
        }
        set { UserDefaults.standard.set(allCases.filter(newValue.contains).map(\.rawValue), forKey: AppSettings.emailShareItems) }
    }
}

/// 郵件的主旨、內文：照 ShareMailText（介面語言），每種附件一段
enum EmailDraft {
    static func subject(_ meeting: Meeting) -> String { ShareMailText.subject(meeting: meeting) }

    static func body(_ meeting: Meeting, items: Set<EmailAttachment>) -> String {
        var seen: [ExportItem] = []
        for item in EmailAttachment.allCases where items.contains(item) && !seen.contains(item.export.item) { seen.append(item.export.item) }
        return seen.map { ShareMailText.body(item: $0, meeting: meeting) }.joined(separator: "\n\n")
    }

    /// 附件太大的提醒（很多信箱收不了超過 20 MB 的信）
    static let warnBytes: Int64 = 20 * 1_000_000
}

extension AppModel {
    /// 做附件：tmp/email-<uuid>/ 裡用匯出的檔名。notesTimes 同匯出對話框的「包含錄音的時間點」（預設不放，給客戶）
    func emailAttachments(_ meetingId: Int64, items: Set<EmailAttachment>, notesTimes: Bool = false,
                          progress: (@Sendable (Double) -> Void)? = nil) async throws -> [URL] {
        guard let meeting = try db.meeting(meetingId) else { throw ExportError.meetingGone }
        let dir = Paths.tmpDir.appendingPathComponent("email-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ordered = EmailAttachment.allCases.filter(items.contains)
        var files: [URL] = []
        for (index, attachment) in ordered.enumerated() {
            let (item, format) = attachment.export
            let url = dir.appendingPathComponent(suggestedFilename(item, format: format, meeting: meeting))
            let base = Double(index) / Double(ordered.count), span = 1 / Double(ordered.count)
            try await export(item, format: format, times: item == .notes ? notesTimes : true, speakers: true, meetingId: meetingId, to: url) { value in
                progress?(base + span * value)
            }
            files.append(url)
        }
        progress?(1)
        return files
    }

    static func totalBytes(_ files: [URL]) -> Int64 {
        files.reduce(Int64(0)) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? NSNumber)?.int64Value ?? 0) }
    }

    /// 打開郵件 app 的新郵件（主旨、內文、附件填好，收件人自己填）；太大先問。回傳有沒有打開
    @discardableResult
    func composeEmail(_ meeting: Meeting, files: [URL], items: Set<EmailAttachment>) -> Bool {
        let bytes = Self.totalBytes(files)
        if bytes > EmailDraft.warnBytes {
            let alert = NSAlert()
            alert.messageText = String(localized: "附件有 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))，很多信箱收不了超過 20 MB 的信")
            alert.informativeText = String(localized: "可以不附 .shiyin（錄音在裡面）。")
            alert.addButton(withTitle: String(localized: "照樣寫 email"))
            alert.addButton(withTitle: String(localized: "取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        let payload: [Any] = [EmailDraft.body(meeting, items: items)] + files
        if let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: payload) {
            service.subject = EmailDraft.subject(meeting)
            service.perform(withItems: payload)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(files)
            noticeMessage = String(localized: "找不到郵件 app，附件在這個資料夾，可以拖進郵件裡")
        }
        return true
    }
}
