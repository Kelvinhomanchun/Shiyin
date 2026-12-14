import SwiftUI

/// 從網址匯入（upstream R156、design §131）：影片、音檔的網址：第一次先同意使用說明，讀到資訊後選範本、語言再匯入
struct ImportLinkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var state: LinkImport

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetHeader(title: String(localized: "從網址匯入"),
                        subtitle: String(localized: "貼上影片、音檔的網址，KelNote 先顯示是什麼，再按「匯入」。"))
            VStack(alignment: .leading, spacing: 6) {
                SheetFieldLabel(String(localized: "網址"))
                SheetTextField(placeholder: "https://…", text: $state.text, focusOnAppear: true) { submit() }  // l10n-skip
            }
            statusView
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(SheetPillButtonStyle(.secondary))
                if case .needsConsent = state.status {
                    // 使用說明（R156.3）：勾了才能按
                    Button("同意並繼續") { state.acceptConsent() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(SheetPillButtonStyle(.primary))
                        .disabled(!state.consentChecked)
                } else {
                    Button("匯入") { importNow() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(SheetPillButtonStyle(.primary))
                        .disabled(state.media == nil)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .onDisappear { state.cancel() }
    }

    @ViewBuilder private var statusView: some View {
        switch state.status {
        case .empty, .waiting:
            Text("YouTube 等網站的影片、Podcast，或音檔、影片檔的直接連結都可以，整段訊息貼進來也行。")
                .font(.callout).foregroundStyle(.secondary)
        case .invalid:
            note("exclamationmark.circle", String(localized: "找不到網址：請貼上影片、音檔的網址。"))
        case .needsConsent(let link):
            consentView(link)
        case .installingTool(let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                Text("第一次使用，正在下載開源的下載工具 yt-dlp…").font(.callout).foregroundStyle(.secondary)
                if total > 0 {
                    ProgressView(value: Double(received), total: Double(total)).tint(.signal)
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        case .loadingMedia(let host):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在讀取 \(host) 上的內容…").font(.callout).foregroundStyle(.secondary)
            }
        case .media(let link, let info):
            mediaPreview(link, info)
        case .failed(let message):
            note("exclamationmark.triangle", message)
        }
    }

    private func note(_ icon: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    /// 使用說明（R156.3）：四句分行，勾「我了解並同意」才能按「同意並繼續」
    private func consentView(_ link: MediaLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("從網址下載影片、音檔之前").font(.system(size: 14, weight: .semibold))
            VStack(alignment: .leading, spacing: 5) {
                bullet(String(localized: "下載的影片、音檔可能受著作權保護，網站的服務條款也可能不允許下載。"))
                bullet(String(localized: "只用在你有權使用的內容：自己的、公司內部的、取得授權的，或法律允許的合理使用。"))
                bullet(String(localized: "KelNote 只在這台電腦下載和處理，不會上傳或分享。"))
                bullet(String(localized: "是否有權下載由你自己判斷、自行負責。"))
            }
            if !link.isDirect && !MediaTool.isInstalled {
                Text("第一次使用會下載開源的下載工具 yt-dlp（約 35 MB）。").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("我了解並同意", isOn: $state.consentChecked)
                .toggleStyle(.checkbox)
                .padding(.top, 2)
        }
        .font(.callout)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.secondary)  // l10n-skip
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 影片、音檔的預覽（R156.5）：標題、網站・上傳者・長度・日期，下面是範本、會議語言
    private func mediaPreview(_ link: MediaLink, _ info: MediaInfo) -> some View {
        let detail = [info.site, info.uploader ?? "", info.duration.map { TimeFormat.duration(Int($0)) } ?? "", info.uploadDate ?? ""]
            .filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(info.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text(detail.joined(separator: " · ")).foregroundStyle(.secondary)
                Text("只下載聲音，下載和轉錄都在這台電腦。").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.cardStroke))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    SheetFieldLabel(String(localized: "範本"))
                    SheetMenuField(options: model.templates.map { ($0.id, $0.displayName) }, selection: $state.templateId, name: String(localized: "範本"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    SheetFieldLabel(String(localized: "會議語言"))
                    SheetMenuField(options: MeetingLanguage.allCases.map { ($0, $0.name) }, selection: $state.language, name: String(localized: "會議語言"))
                        .help("決定轉錄和會議紀錄用的語言")
                }
            }
        }
        .onAppear {
            // 「課堂／演講」被藏起來、刪掉了：用設定的預設範本
            if !model.templates.contains(where: { $0.id == state.templateId }) { state.templateId = AppSettings.defaultTemplate }
        }
    }

    /// 網址欄按 Return：同主要按鈕（使用說明勾了就是「同意並繼續」，R156.3）
    private func submit() {
        if case .needsConsent = state.status { state.acceptConsent() } else { importNow() }
    }

    private func importNow() {
        if let media = state.media {
            dismiss()
            if let meetingId = state.retrying {
                model.retryDownload(meetingId, link: media.link, templateId: state.templateId, language: state.language)
            } else {
                model.importMedia(media.link, info: media.info, templateId: state.templateId, language: state.language)
            }
            return
        }
    }
}
