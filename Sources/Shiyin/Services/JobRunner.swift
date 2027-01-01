import AVFoundation
import Foundation
import GRDB
import Observation
import os

let log = Logger(subsystem: "com.weiwei.shiyin", category: "app")

/// 設定（UserDefaults）。介面用 @AppStorage 讀寫同樣的 key。
enum AppSettings {
    static let providerKey = "llmProvider"
    static let autoSummarizeKey = "autoSummarize"
    static let compressAudioKey = "compressAudio"
    static let diarizeKey = "diarize"
    static let splitChannelsKey = "splitChannels"
    static let echoCancellationKey = "echoCancellation"
    static let correctTranscriptKey = "correctTranscript"
    static let liveTranscriptionKey = "liveTranscription"
    static let liveTranslationKey = "liveTranslation"   // 逐字稿翻譯成介面語言（錄音中、會議頁、匯出，design §106.2、R132.1），預設關
    static let liveTranslationAskedKey = "liveTranslationAsked"   // 第一次錄外語會議時問過了沒（R132.6）
    static let translationDisplayKey = "translationDisplay"   // 翻譯在上／原文在上／只看翻譯（R132.3）
    static let subtitleWindowKey = "subtitleWindow"   // 字幕視窗開著（R132.7）
    static let subtitleFontSizeKey = "subtitleFontSize"
    static let autoDetectLanguageKey = "autoDetectLanguage"
    static let recordSourceKey = "recordSource"          // mic / system / both
    static let inputDeviceKey = "inputDeviceUID"
    static let defaultTemplateKey = "defaultTemplate"
    static let globalHotKeyKey = "globalHotKey"
    static let transcriptionEngineKey = "transcriptionEngine"   // breeze / qwen / system（沒有值 = breeze，design §32.6）
    static let defaultMeetingLanguageKey = "defaultMeetingLanguage"   // zh / en / ja
    static let defaultNotesLanguageKey = "defaultNotesLanguage"   // 會議紀錄的預設語言；空字串 = 跟著會議語言
    static let stakeholderAnalysisKey = "stakeholderAnalysis"   // 會議整理完自動更新每個人的利害關係人分析，預設開
    static let voiceprintsKey = "voiceprints"
    static let meetingDetectionKey = "meetingDetection"
    static let bookmarkHotKeyKey = "bookmarkHotKey"
    static let screenshotHotKeyKey = "screenshotHotKey"
    static let micHotKeyKey = "micHotKey"   // 錄音中 ⌃⌥⌘M 暫停或繼續錄麥克風（R116.6）
    static let micPausedAtStartKey = "micPausedAtStart"   // 錄「麥克風＋電腦聲音」時一開始先暫停麥克風（upstream R116.8）
    static let mediaImportConsentKey = "mediaImportConsent"   // 從網址匯入的使用說明同意的版本（upstream R156.3、design §131.2）
    static let mediaImportConsentAtKey = "mediaImportConsentAt"
    static let mediaToolCheckedAtKey = "mediaToolCheckedAt"   // 上次檢查 yt-dlp 新版的時間（upstream design §131.3）
    static let subtitleHotKeyKey = "subtitleHotKey"   // 錄音中 ⌃⌥⌘T 打開或收起字幕視窗（R132.7）
    static let compatibleSendsImagesKey = "compatibleSendsImages"
    static let idleStopKey = "idleStop"
    static let textSizeKey = "contentTextSize"   // 會議內容的文字大小，−1～5，0 是 100%（design §38.5）
    static let notesViewKey = "notesView"   // 紀錄分頁：list（條列）／mindMap（心智圖，design §42.4）
    static let mcpEnabledKey = "mcpEnabled"   // 讓 AI 工具讀取會議（本地 MCP，design §44.1），預設關
    static let mcpAccessKey = "mcpAccess"     // AI 工具可以做的事：read / edit / delete（沒有值 = read，upstream design §133.1）
    static let chineseScriptKey = "chineseScript"   // 中文的字：traditional／simplified（沒有值 = traditional，design §47.2）
    static let hideFromScreenSharingKey = "hideFromScreenSharing"   // 分享畫面時藏起拾音的視窗，預設關（design §53）
    static let hideOnlyWhileRecordingKey = "hideFromScreenSharingOnlyRecording"   // 只在錄音中藏起來（fork）：沒在錄音時可以截圖給別人，預設開
    static let remindersListKey = "remindersListId"   // 提醒事項裡「拾音」列表的 id（design §52.1）
    static let recordingIslandKey = "recordingIsland"   // 在螢幕上方顯示錄音島，預設開（design §57.2）
    static let autoStopOnMeetingEndKey = "autoStopOnMeetingEnd"   // 會議結束時倒數後自動停止錄音，預設開（design §69）
    static let transcriptViewKey = "transcriptView"   // 逐字稿：original（原文）／clean（精簡，design §70）
    static let emailShareItems = "emailShareItems"     // 「用 email 寄出」上次勾的附件：pdf、docx、shiyin…（R125.11）
    static let glossarySuggestionsExpandedKey = "glossarySuggestionsExpanded"   // 詞彙的「建議加入」展開全部（upstream R160.18）
    static let glossarySortKey = "glossarySort"       // 詞彙表的排序：added（加入順序）／recent（最近加入）／alpha（字母順序，design §100.3）
    static let meetingSortKey = "meetingSort"   // 會議列表的排序（design §71）
    static let meetingGroupingKey = "meetingGrouping"   // 會議列表的分組（design §71）
    static let sidebarCollapsedKey = "sidebarCollapsed"   // 側欄收起來的段落（design §75）
    static let sidebarExpandedKey = "sidebarExpanded"   // 側欄在原地展開的資料夾（design §75）
    static let sidebarOrderKey = "sidebarOrder"   // 側欄資料夾拖曳排好的順序（design §77）

    private static var d: UserDefaults { .standard }

    /// 開關類的設定。不能用 `object(forKey:) as? Bool`：啟動參數（`-autoSummarize NO`）讀進來是字串 "NO"，
    /// 轉不成 Bool 會落回預設值；`bool(forKey:)` 認得字串的 YES、NO
    private static func flag(_ key: String, default value: Bool) -> Bool {
        d.object(forKey: key) == nil ? value : d.bool(forKey: key)
    }

    #if DEBUG
    /// shiyinctl llmprovider：只在記憶體換整理工具，不改跟使用者共用的設定（design §19.5）
    nonisolated(unsafe) static var debugProvider: LLMProvider?
    nonisolated(unsafe) static var debugModel: String?
    #endif

    /// 使用者選過的整理工具；沒選過（或不是認得的值）是 nil（R35）
    static var chosenProvider: LLMProvider? { LLMProvider(rawValue: d.string(forKey: providerKey) ?? "") }

    /// 沒選過時自動用這台 Mac 上有的 CLI（先 claude 再 codex），都沒有就先不整理（R35.1、design §19.6）。
    /// 每次都重新找：之後裝了 CLI 就自動用上
    static var detectedProvider: LLMProvider {
        if Paths.findTool("claude") != nil { return .claude }
        if Paths.findTool("codex") != nil { return .codex }
        return .none
    }

    static var provider: LLMProvider {
        #if DEBUG
        if let debugProvider { return debugProvider }
        #endif
        return chosenProvider ?? detectedProvider
    }

    /// 還沒選過整理工具、也找不到 CLI：介面說「還沒設定整理工具」，不說「不整理」（R35.2）
    static var needsProviderSetup: Bool {
        #if DEBUG
        if debugProvider != nil { return false }
        #endif
        return chosenProvider == nil && provider == .none
    }
    static var model: String {
        #if DEBUG
        if let debugModel { return debugModel }
        #endif
        return d.string(forKey: provider.modelKey) ?? ""
    }
    /// 利害關係人分析用的模型（fork）：要讀很多場會議，可以用比整理會議紀錄更強的模型；留空就跟會議紀錄同一個
    static func stakeholderModelKey(_ provider: LLMProvider) -> String { "\(provider.rawValue)StakeholderModel" }
    static var stakeholderModel: String {
        let custom = (d.string(forKey: stakeholderModelKey(provider)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? model : custom
    }
    static var autoSummarize: Bool { flag(autoSummarizeKey, default: true) }
    static var stakeholderAnalysis: Bool { flag(stakeholderAnalysisKey, default: true) }
    /// 知識層 step 2：人物分析從累積的事實寫（關掉時照舊從會議逐場改寫）
    static var profileFromFacts: Bool { flag("profileFromFacts", default: true) }
    /// 我的表現從累積的觀察寫（關掉時照舊從上一版改寫）
    static var coachingFromObservations: Bool { flag("coachingFromObservations", default: true) }
    static var mcpEnabled: Bool { flag(mcpEnabledKey, default: false) }
    static var mcpAccess: MCPAccess { MCPAccess(setting: d.string(forKey: mcpAccessKey)) }
    static var compressAudio: Bool { flag(compressAudioKey, default: true) }
    static var diarize: Bool { flag(diarizeKey, default: true) }
    /// 線上會議的麥克風、電腦聲音分開轉錄（design §17.3）；還在評估，設定裡沒有開關，測試時用 defaults 打開
    static var splitChannels: Bool { flag(splitChannelsKey, default: false) }
    /// 錄「麥克風＋電腦聲音」的會議，轉錄前消除喇叭的回音（design §97、R123）
    static var echoCancellation: Bool { flag(echoCancellationKey, default: true) }
    /// 轉錄完先找出可能聽錯的字（design §17.4）；評估後預設開啟（§17.6）
    static var correctTranscript: Bool { flag(correctTranscriptKey, default: true) }
    static var liveTranscription: Bool { flag(liveTranscriptionKey, default: true) }
    static var liveTranslation: Bool { flag(liveTranslationKey, default: false) }
    static func setLiveTranslation(_ on: Bool) {
        d.set(on, forKey: liveTranslationKey)
        d.set(true, forKey: liveTranslationAskedKey)
    }
    static var liveTranslationAsked: Bool { flag(liveTranslationAskedKey, default: false) }
    static var translationDisplay: TranslationDisplay { d.string(forKey: translationDisplayKey).flatMap(TranslationDisplay.init) ?? .translationFirst }
    static var subtitleWindow: Bool { flag(subtitleWindowKey, default: false) }
    static var subtitleFontSize: Double { d.object(forKey: subtitleFontSizeKey) == nil ? 22 : min(40, max(16, d.double(forKey: subtitleFontSizeKey))) }
    /// 錄音開始後自動偵測主要語言（design §18.8、R16）
    static var autoDetectLanguage: Bool { flag(autoDetectLanguageKey, default: true) }
    static var recordSource: String { d.string(forKey: recordSourceKey) ?? "mic" }
    static var inputDeviceUID: String { d.string(forKey: inputDeviceKey) ?? "" }
    static var defaultTemplate: String { d.string(forKey: defaultTemplateKey) ?? "general" }
    static var globalHotKey: Bool { flag(globalHotKeyKey, default: true) }
    /// 記住說話者的聲音，之後的會議自動帶入名字（design §21.4、R19.3）
    static var voiceprints: Bool { flag(voiceprintsKey, default: true) }
    /// 在螢幕上方顯示錄音島（design §57、R81.8）
    static var recordingIsland: Bool { flag(recordingIslandKey, default: true) }
    static var autoStopOnMeetingEnd: Bool { flag(autoStopOnMeetingEndKey, default: true) }
    /// 會議結束後倒數幾秒自動停止（R95）；DEBUG 可以用 -meetingEndCountdownSeconds 改短
    static var meetingEndCountdown: Int {
        #if DEBUG
        let seconds = UserDefaults.standard.integer(forKey: "meetingEndCountdownSeconds")
        if seconds > 0 { return seconds }
        #endif
        return 60
    }
    /// 分享畫面時藏起拾音的視窗（design §53、R77）
    static var hideFromScreenSharing: Bool { flag(hideFromScreenSharingKey, default: false) }
    static var hideOnlyWhileRecording: Bool { flag(hideOnlyWhileRecordingKey, default: true) }
    /// 錄音中按 ⌃⌥⌘B 標記重點（design §21.10、R19.5）
    static var bookmarkHotKey: Bool { flag(bookmarkHotKeyKey, default: true) }
    /// 錄音中按 ⌃⌥⌘S 截圖（R109.1、design §83.2）
    static var screenshotHotKey: Bool { flag(screenshotHotKeyKey, default: true) }
    static var micHotKey: Bool { flag(micHotKeyKey, default: true) }
    static var micPausedAtStart: Bool { flag(micPausedAtStartKey, default: false) }
    /// 從網址匯入：同意了現在這一版的使用說明才能用（upstream R156.3）
    static var mediaImportConsented: Bool { d.integer(forKey: mediaImportConsentKey) >= MediaImport.consentVersion }
    static var mediaImportConsentDate: Date? { d.object(forKey: mediaImportConsentAtKey) as? Date }
    static func setMediaImportConsent(_ agreed: Bool) {
        if agreed {
            d.set(MediaImport.consentVersion, forKey: mediaImportConsentKey)
            d.set(Date(), forKey: mediaImportConsentAtKey)
        } else {
            d.removeObject(forKey: mediaImportConsentKey)
            d.removeObject(forKey: mediaImportConsentAtKey)
        }
    }
    static var subtitleHotKey: Bool { flag(subtitleHotKeyKey, default: true) }
    /// OpenAI 相容 API 整理時附上會議中的畫面（design §83.5），預設關
    static var compatibleSendsImages: Bool { flag(compatibleSendsImagesKey, default: false) }
    /// 很久沒人說話時提醒，30 分鐘後自動停止（design §35、R48.5）
    static var idleStop: Bool { flag(idleStopKey, default: true) }
    /// 正式轉錄用 macOS 內建辨識（design §6.2.1）
    static var useSystemTranscriber: Bool { d.string(forKey: transcriptionEngineKey) == "system" }
    /// 正式轉錄引擎（design §32.6）：breeze（預設，聯發科）、qwen（阿里巴巴，可選）、system；不認得的值當 breeze
    static var transcriptionEngine: String {
        let value = d.string(forKey: transcriptionEngineKey) ?? ""
        return ["breeze", "qwen", "system", "server"].contains(value) ? value : "breeze"
    }
    /// 正式轉錄用企業伺服器（design §36.3、R50.1）：選了而且登入過（登入失效也算，工作停著等重新登入）
    @MainActor static var usesEnterpriseTranscription: Bool {
        transcriptionEngine == "server" && EnterpriseServer.shared.hasAccount
    }
    /// 中文會議用簡體（R71、design §47.2）：設定是簡體、會議語言是中文時。轉錄、整理、匯出各自在做的時候看
    static func simplifiedChinese(for language: MeetingLanguage) -> Bool {
        language == .zh && chineseScript == "simplified"
    }
    /// 「中文的字」：沒有選過時簡體介面是 simplified、其他 traditional（R72.5、D157）
    static var chineseScript: String { d.string(forKey: chineseScriptKey) ?? defaultChineseScript }
    static var defaultChineseScript: String { MeetingLanguage.simplifiedInterface ? "simplified" : "traditional" }  // l10n-skip
    /// 中文會議用簡體時轉成簡體，其他原樣
    static func script(_ text: String, for language: MeetingLanguage) -> String {
        simplifiedChinese(for: language) ? ChineseScript.toSimplified(text) : text
    }
    /// 新會議的會議語言（design §16.3）；沒設定時跟著介面語言
    static var defaultMeetingLanguage: MeetingLanguage {
        MeetingLanguage(rawValue: d.string(forKey: defaultMeetingLanguageKey) ?? "") ?? .systemDefault
    }
    /// 會議紀錄的預設語言；nil 是跟著每場會議的會議語言（原本的做法）
    static var defaultNotesLanguage: MeetingLanguage? {
        MeetingLanguage(rawValue: d.string(forKey: defaultNotesLanguageKey) ?? "")
    }
}

struct RevisePayload: Codable {
    var answers: [ReviewAnswer]
    /// fork：使用者打的修改指示（「用提示修正」）；有這個時 answers 是空的
    var instruction: String? = nil
    /// 指示針對的那一條（右鍵「修正這一條…」）：條目的文字和時間點
    var focus: String? = nil

    init(answers: [ReviewAnswer], instruction: String? = nil, focus: String? = nil) {
        (self.answers, self.instruction, self.focus) = (answers, instruction, focus)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answers = (try? c.decode([ReviewAnswer].self, forKey: .answers)) ?? []
        instruction = try? c.decode(String.self, forKey: .instruction)
        focus = try? c.decode(String.self, forKey: .focus)
    }
}

/// 整理工作的 payload：draft 是用即時逐字稿整理草稿（design §21.3）；people 是只補上每個人的重點，其他段落不動（design §66）；
/// review 是再找不確定的地方，只加待確認（design §88）
struct SummarizePayload: Codable {
    var draft = false
    var people = false
    var review = false

    init(draft: Bool = false, people: Bool = false, review: Bool = false) { (self.draft, self.people, self.review) = (draft, people, review) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        draft = (try? c.decode(Bool.self, forKey: .draft)) ?? false
        people = (try? c.decode(Bool.self, forKey: .people)) ?? false
        review = (try? c.decode(Bool.self, forKey: .review)) ?? false
    }

    /// Payload for "Retry": a failed draft is retried as a proper summary. Once the draft counts in the status the final
    /// transcript is already there, and queueing another draft would be skipped and end "done" with no notes (upstream §21.3).
    static func retrying(_ payload: String?) -> String? {
        let old = try? JSONDecoder().decode(SummarizePayload.self, from: Data((payload ?? "{}").utf8))
        return old?.draft == true ? nil : payload
    }

    /// people、review 是 false 時不寫：草稿的 payload 跟以前一字不差
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(draft, forKey: .draft)
        if people { try c.encode(true, forKey: .people) }
        if review { try c.encode(true, forKey: .review) }
    }

    private enum CodingKeys: String, CodingKey { case draft, people, review }
}

/// 轉錄工作的 payload（design §35.3）：until 是只轉錄到第幾秒（沒人說話太久而自動停止的錄音）；
/// remoteId 是企業伺服器上還沒拿到結果的工作（design §36.3），app 重開時接著傳、接著等
struct TranscribePayload: Codable {
    var until: Double?
    var remoteId: String?
}

/// 工作佇列：轉錄線、整理線各跑一個迴圈，互不等待（沿用 v2 §4）
@MainActor
@Observable
final class JobRunner {
    struct Running {
        var job: Job
        var startedAt = Date()
        var stage = ""                 // 目前階段，顯示用
        var progress: Double?
        /// 轉錄交給企業伺服器時的狀態：有值就顯示「改在這台電腦轉錄」（R50.3、R50.5）
        var server: ServerNote?
        var provider: LLMProvider?
        @ObservationIgnored var cancelAction: (() -> Void)?
        /// 按了取消、還沒停下來（載入模型時停不了）：畫面不再寫「轉錄中」（upstream 01a2bb27）
        var cancelled = false

        /// 預估剩餘秒數：已經過時間 ÷ 目前進度
        var remaining: TimeInterval? {
            guard let progress, progress > 0.03 else { return nil }
            let elapsed = Date().timeIntervalSince(startedAt)
            return elapsed / progress - elapsed
        }
    }

    private(set) var running: [JobLane: Running] = [:]
    @ObservationIgnored private let db: AppDatabase
    @ObservationIgnored private var sleepers: [JobLane: Task<Void, Never>] = [:]
    /// 正在結束 app：不再領工作（terminateAll 剛放回排隊的不能被下一圈又領走）
    @ObservationIgnored private var terminating = false
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onFinished: ((Job, Error?) -> Void)?
    /// 自動放進資料夾了（design §72）：會議 id、資料夾
    @ObservationIgnored var onOrganized: ((Int64, String?) -> Void)?
    @ObservationIgnored var onAudioReplaced: ((Int64) -> Void)?
    /// 某個人的利害關係人分析更新了（人物頁重讀）
    @ObservationIgnored var onStakeholderUpdated: ((Int64) -> Void)?
    /// 分析的工作結束（成功或失敗）：人物頁的「分析中」要停
    @ObservationIgnored var onStakeholdersFinished: ((Job, Error?) -> Void)?
    /// 我的表現（fork）：教練建議更新好了、或失敗了
    @ObservationIgnored var onCoachingFinished: ((Job, Error?) -> Void)?
    /// 會議紀錄的圖畫完（fork）：畫面上的「圖」那一段更新
    @ObservationIgnored var onDiagramsFinished: ((Job, Error?) -> Void)?
    @ObservationIgnored var onWorkshopFinished: ((Job, Error?) -> Void)?
    /// 正式版取代了使用者改過的草稿（design §21.3）
    @ObservationIgnored var onEditedDraftReplaced: ((Int64) -> Void)?
    /// 重新辨識說話者做完（分出幾位）或失敗（design §23.3）
    @ObservationIgnored var onRediarized: ((Int64, Result<Int, Error>) -> Void)?
    /// 檢查可能聽錯的字做完（找到幾處）或失敗（upstream GitHub #60）；manual：使用者自己從「更多」按的
    @ObservationIgnored var onCorrected: ((Int64, Bool, Result<Int, Error>) -> Void)?
    /// 再找不確定的地方做完：會議 id、多找到幾題（design §88）
    @ObservationIgnored var onMoreReview: ((Int64, Int) -> Void)?

    /// 使用者按了「改在這台電腦轉錄」的工作（R50.5）：只在記憶體，app 重開後照設定
    @ObservationIgnored private var localJobs: Set<Int64> = []

    init(db: AppDatabase) {
        self.db = db
    }

    /// 這場會議正在等企業伺服器的轉錄改在這台 Mac 轉（R50.5）
    func transcribeLocally(meetingId: Int64) {
        guard let job = running[.transcribe]?.job, job.meetingId == meetingId, let id = job.id else { return }
        localJobs.insert(id)
        log.info("job \(id) switched to local transcription")
    }

    func start() {
        do { try db.requeueRunning() } catch { log.error("requeue failed: \(error.localizedDescription)") }
        for lane in JobLane.allCases {
            Task { await loop(lane) }
        }
    }

    func wake() {
        sleepers.values.forEach { $0.cancel() }
    }

    var isBusy: Bool { !running.isEmpty }

    /// 畫面上顯示的執行中工作：轉錄優先，其次是整理（使用者在等的）；背景的輔助工作（壓縮、校正、猜說話者）不算
    func runningJob(for meetingId: Int64) -> Running? {
        JobLane.allCases.lazy.compactMap { self.running[$0] }
            .first { $0.job.meetingId == meetingId && !$0.job.kind.isAuxiliary && !$0.cancelled }
    }

    func cancel(meetingId: Int64) {
        do {
            let ids = try db.cancelJobs(meetingId)
            for (lane, state) in running where ids.contains(state.job.id ?? -1) {
                running[lane]?.cancelled = true
                state.cancelAction?()
            }
        } catch {
            log.error("cancel failed: \(error.localizedDescription)")
        }
        onChange?()
    }

    /// 結束 app 時：執行中的工作先改回排隊（不算意外結束，design §20.5），再停止，下次開啟會從頭重跑
    func terminateAll() {
        terminating = true
        do { try db.releaseRunning() } catch { log.error("release running jobs failed: \(error.localizedDescription)") }
        running.values.forEach { $0.cancelAction?() }
    }

    private func loop(_ lane: JobLane) async {
        while !Task.isCancelled && !terminating {
            let job: Job?
            // 模型還沒下載好的語言先用 macOS 內建辨識轉錄（design §21.17），模型在背景下載；
            // 日文模型在日文會議第一次要轉錄時才下載（design §18.2）
            if lane == .transcribe && !AppSettings.useSystemTranscriber && !AppSettings.usesEnterpriseTranscription {
                for language in MeetingLanguage.allCases where !ModelStore.hasTranscriptionModel(for: language)
                    && (try? db.hasQueuedTranscribe(language: language)) == true {
                    AppModel.shared.models.autoStartTranscription(for: language)
                }
            }
            do { job = try db.claimNext(lane: lane) } catch {
                log.error("claim failed: \(error.localizedDescription)")
                job = nil
            }
            if let job {
                await execute(job, lane: lane)
                continue
            }
            let sleeper = Task<Void, Never> { try? await Task.sleep(for: .seconds(2)) }
            sleepers[lane] = sleeper
            await sleeper.value
            sleepers[lane] = nil
        }
    }

    private func execute(_ job: Job, lane: JobLane) async {
        running[lane] = Running(job: job)
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated], reason: String(localized: "拾音正在轉錄或整理會議紀錄"))
        onChange?()
        log.info("job \(job.id ?? 0) \(job.kind.rawValue) started")
        var failure: Error?
        var notify = true
        do {
            switch job.kind {
            case .transcribe: try await transcribe(job, lane: lane)
            case .summarize:
                let payload = (try? JSONDecoder().decode(SummarizePayload.self, from: Data((job.payload ?? "{}").utf8))) ?? SummarizePayload()
                notify = try await summarize(job, lane: lane, answers: nil, draft: payload.draft, peopleOnly: payload.people, review: payload.review)
            case .revise:
                let payload = try JSONDecoder().decode(RevisePayload.self, from: Data((job.payload ?? "{}").utf8))
                notify = try await summarize(job, lane: lane, answers: payload.answers, refine: payload.instruction.map { ($0, payload.focus) })
            case .compress: try await compress(job, lane: lane)
            case .correct: await correct(job, lane: lane)
            case .clean: try await clean(job, lane: lane)
            case .stakeholders: try await stakeholders(job, lane: lane)
            case .coaching: try await coaching(job, lane: lane)
            case .diagrams: try await diagrams(job, lane: lane)
            case .knowledge: try await knowledge(job, lane: lane)
            case .workshop: try await workshop(job, lane: lane)
            case .nameSpeakers: await nameSpeakers(job, lane: lane)
            case .rediarize: try await rediarize(job, lane: lane)
            case .download: try await download(job, lane: lane)
            }
        } catch {
            failure = error
        }
        ProcessInfo.processInfo.endActivity(activity)
        // 這個工作用的整理工具：跑的這段時間使用者可能已經換了一家，暫停和統計要記在當時用的那家
        let provider = running[lane]?.provider ?? AppSettings.provider
        running[lane] = nil

        let jobId = job.id!
        if (try? db.jobStatus(jobId)) == .running {
            do {
                if let failure {
                    try db.finish(jobId, status: .failed, error: failure.localizedDescription, errorKind: failure.logSummary)
                    log.error("job \(jobId) failed: \(failure.logSummary, privacy: .public)")
                    // 設定問題（沒登入、key 錯誤…）：暫停自動整理，設定改了、登入了、測試成功才再排（R46.3、design §34.4）
                    if job.kind == .summarize || job.kind == .revise, (failure as? LLMError)?.isSetupProblem == true,
                       provider != .none {
                        SummarizerPause.pause(provider, message: failure.localizedDescription)
                        log.info("summarizer paused after setup problem")
                    }
                } else {
                    try db.finish(jobId, status: .done)
                    log.info("job \(jobId) done")
                    if job.kind == .summarize || job.kind == .revise { SummarizerPause.clear() }
                }
                countUsage(job, failure: failure, provider: provider)
            } catch {
                log.error("finish failed: \(error.localizedDescription)")
            }
            // 壓縮、逐字稿校正是背景的輔助工作，不發通知；有草稿時正式版不再發（design §21.3）
            if !job.kind.isAuxiliary && (notify || failure != nil) { onFinished?(job, failure) }
            if job.kind == .stakeholders { onStakeholdersFinished?(job, failure) }
            if job.kind == .coaching { onCoachingFinished?(job, failure) }
            if job.kind == .diagrams { onDiagramsFinished?(job, failure) }
            if job.kind == .workshop { onWorkshopFinished?(job, failure) }
        }
        onChange?()
    }

    private func isStillRunning(_ job: Job) -> Bool { (try? db.jobStatus(job.id!)) == .running }

    /// 進度：整數的百分比變了才設。running 每改一次，讀工作狀態的畫面（側欄每一列、逐字稿、會議頁、選單列）都跟著重算，
    /// 引擎的回呼比 1% 密得多（值真的變了才設，CLAUDE.md 的坑）
    private func setProgress(_ value: Double, lane: JobLane) {
        guard let current = running[lane] else { return }
        if let old = current.progress, Int(old * 100) == Int(value * 100) { return }
        running[lane]?.progress = value
    }

    /// 匿名使用統計（design §30.1）：只算真的跑完的工作（取消的不算）；轉錄成功在 transcribe 裡算（要用到長度）
    private func countUsage(_ job: Job, failure: Error?, provider: LLMProvider) {
        switch (job.kind, failure) {
        case (.transcribe, .some): UsageStats.shared.failed(.transcribe)
        case (.rediarize, .none): UsageStats.shared.rediarized()
        case (.rediarize, .some): UsageStats.shared.failed(.diarize)
        case (.summarize, .none), (.revise, .none): UsageStats.shared.summarized(with: provider)
        case (.summarize, .some(let error)), (.revise, .some(let error)):
            // 種類、整理工具、是不是草稿另外記（R47、design §34.5）
            let draft = job.kind == .summarize
                && ((try? JSONDecoder().decode(SummarizePayload.self, from: Data((job.payload ?? "{}").utf8)))?.draft ?? false)
            UsageStats.shared.summarizeFailed(error, provider: provider, draft: draft)
        default: break
        }
    }

    /// 呼叫整理工具，按「取消」時 CLI 結束子程序、API 取消請求（design §21.14、R20.5）
    private func callLLM<T>(_ lane: JobLane, _ work: @escaping @MainActor (_ onStart: @escaping (Subprocess) -> Void) async throws -> T) async throws -> T {
        var process: Subprocess?
        let task = Task { @MainActor in try await work { process = $0 } }
        running[lane]?.cancelAction = { process?.terminate(); task.cancel() }
        return try await task.value
    }

    /// 自己的詞＋公司的詞（R53.2）：轉錄、猜說話者、校正、整理共用
    private func glossaryTerms() throws -> [String] { CompanyGlossary.merged(try db.glossary().map(\.term)) }

    /// 轉錄用的詞彙表（R124、design §98.3）：跟這場有關的詞排前面，提示放不下的才是不相關的詞。
    /// 要讀之前十幾場的逐字稿、逐詞比對，在背景做；log 不寫詞
    private func transcriptionGlossary(_ meetingId: Int64) async throws -> [String] {
        let terms = try glossaryTerms()
        guard terms.count > 1 else { return terms }
        let db = self.db, started = Date()
        let ranked = try await Task.detached(priority: .userInitiated) {
            GlossaryOrder.rank(terms, try db.glossaryContext(meetingId), groups: try db.glossaryGroups(of: terms))
        }.value
        log.info("transcribe glossary: \(terms.count) terms, \(ranked.related) related, \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return ranked.terms
    }

    // MARK: 轉錄（design §6）

    private func transcribe(_ job: Job, lane: JobLane) async throws {
        guard let meeting = try db.meeting(job.meetingId) else { return }
        let startedAt = Date()
        let payload = (try? JSONDecoder().decode(TranscribePayload.self, from: Data((job.payload ?? "{}").utf8))) ?? TranscribePayload()
        fetchDiarizationModel(for: meeting.meetingLanguage)
        let glossary = try await transcriptionGlossary(job.meetingId)
        func makePipeline(local: Bool) throws -> TranscriptionPipeline {
            var pipeline = TranscriptionPipeline(options: .current(language: meeting.meetingLanguage,
                                                                    glossary: glossary,
                                                                    channels: meeting.channels, minSpeakers: meeting.minSpeakers, local: local))
            pipeline.stage = { [weak self] in self?.running[lane]?.stage = $0 }
            pipeline.progress = { [weak self] value in Task { @MainActor in self?.setProgress(value, lane: lane) } }
            pipeline.setCancel = { [weak self] in self?.running[lane]?.cancelAction = $0 }
            pipeline.shouldContinue = { [weak self] in self?.isStillRunning(job) ?? false }
            // 企業伺服器（design §36.3）：記下伺服器上的工作，app 重開時接著傳；等伺服器時畫面可以改在這台 Mac 轉
            pipeline.remoteId = payload.remoteId
            pipeline.onRemoteId = { [weak self] remoteId in
                var updated = payload
                updated.remoteId = remoteId
                if let id = job.id, let data = try? JSONEncoder().encode(updated) {
                    try? self?.db.setJobPayload(id, String(decoding: data, as: UTF8.self))
                }
            }
            pipeline.onServer = { [weak self] note in
                if self?.running[lane]?.server != note { self?.running[lane]?.server = note }
            }
            pipeline.switchToLocal = { [weak self] in job.id.map { self?.localJobs.contains($0) ?? false } ?? false }
            return pipeline
        }
        var pipeline = try makePipeline(local: false)
        if pipeline.options.engine == .system && !AppSettings.useSystemTranscriber {
            log.info("transcription model not ready, using the system recognizer")
        }
        // 沒人說話太久而自動停止的錄音：只轉錄到最後說話後 15 秒，錄音檔不動（design §35.3、R48.3）
        let until = payload.until
        let trimmed = try until.flatMap { try AudioTrim.prefix(of: meeting.audioURL, seconds: $0) }
        defer { if let trimmed { try? FileManager.default.removeItem(at: trimmed.deletingLastPathComponent()) } }
        if let until, trimmed != nil { log.info("transcribing only the first \(Int(until))s (idle auto-stop)") }
        let result: TranscriptionResult
        do {
            guard let value = try await pipeline.run(trimmed ?? meeting.audioURL) else { return }
            result = value
        } catch let switched as ServerTranscriber.SwitchToLocal {
            // 改在這台 Mac 轉（R50.5）：用本機的引擎，模型還沒下載好就先下載、先用 macOS 內建（同 D35）；
            // 連不上太久自動改的（R93）發通知
            running[lane]?.server = nil
            if switched.automatic { AppModel.shared.notifier.serverFallback(meeting: meeting) }
            pipeline = try makePipeline(local: true)
            if !AppSettings.useSystemTranscriber { AppModel.shared.models.autoStartTranscription(for: meeting.meetingLanguage) }
            guard let value = try await pipeline.run(trimmed ?? meeting.audioURL) else { return }
            result = value
        }
        if let id = job.id { localJobs.remove(id) }
        // 最後一段（說話者辨識、短句再確認）跑的時候被取消、會議被丟掉：不存逐字稿、不排後面的整理（每個引擎都經過這裡）
        guard isStillRunning(job) else { return }
        let transcribedWith = result.transcribedWith ?? pipeline.options.transcribedWith
        let (transcribed, speakers, duration) = (result.segments, result.speakers, result.duration)
        // 只轉錄前段時，會議長度維持整個錄音（播放、資訊列用）
        let savedDuration = trimmed != nil ? max(Double(meeting.durationSeconds ?? 0), duration) : duration
        // 中文會議用簡體時，存檔前才轉（design §47.2、D154）
        let simplified = AppSettings.simplifiedChinese(for: meeting.meetingLanguage)
        let segments = transcribed.enumerated().map { i, s in
            Segment(meetingId: job.meetingId, seq: i, start: s.start, end: s.end, text: simplified ? ChineseScript.toSimplified(s.text) : s.text,
                    lowConfidence: s.lowConfidence, speaker: speakers[i], kind: "final", channel: result.channels[i])
        }
        // 幾千段的逐字稿連搜尋索引一起寫要幾十到上百毫秒，在背景寫（design §118.3）
        let db = self.db
        try await Task.detached(priority: .userInitiated) {
            try db.saveTranscript(job.meetingId, segments: segments, duration: Int(savedDuration.rounded()),
                                  speakerCount: speakers.compactMap { $0 }.max() ?? 0, voices: result.voices,
                                  transcribedWith: transcribedWith)
        }.value
        // 匿名使用統計（design §30.1）：語音長度、實際花的時間、引擎；說話者辨識跟 pipeline 的條件一樣
        UsageStats.shared.transcribed(seconds: duration, wallSeconds: Date().timeIntervalSince(startedAt),
                                      engine: pipeline.options.engine == .server ? "server" : transcribedWith, language: meeting.meetingLanguage,
                                      imported: ["import", "url"].contains(meeting.source), diarized: pipeline.options.diarize && duration > 5)
        // 說話者辨識的碰撞率（design §24.3）：可能把人併在一起時，逐字稿分頁會提示
        try db.setSpeakerCheck(job.meetingId, result.diarizationQuality?.mergeRisk)
        // 聲紋比對（design §21.4）：在整理之前，會議紀錄裡就會是名字
        if AppSettings.voiceprints {
            let matched = try db.matchVoiceprints(job.meetingId)
            if matched > 0 { log.info("voiceprints matched \(matched) speakers") }
        }
        // 說話者對到人物之後：照資料夾的條件放（design §72）
        if let filed = try db.autoFile(job.meetingId) { onOrganized?(job.meetingId, filed) }
        if AppSettings.compressAudio && meeting.audioURL.pathExtension.lowercased() == "wav" {
            try db.enqueue(job.meetingId, kind: .compress)
        }
        // 校正在輔助線、整理在整理線，兩個同時開始（design §21.2、R20.1）。
        // 整理工具還沒準備好（沒登入、沒有 key…）就都不排，不會「整理失敗」（R45.4、§34.2）
        let summarizerReady = AppSettings.summarizerReady
        if !summarizerReady { log.info("summarizer not ready, skip auto jobs") }
        if AppSettings.correctTranscript && summarizerReady {
            try db.enqueue(job.meetingId, kind: .correct)
        }
        if AppSettings.autoSummarize && summarizerReady {
            try db.enqueue(job.meetingId, kind: .summarize)
            // 還有預設名稱的說話者就猜名字（design §21.5）：在輔助線、校正後面，不擋整理
            if try db.speakers(job.meetingId).contains(where: { $0.nameSource == "default" }) {
                try db.enqueue(job.meetingId, kind: .nameSpeakers)
            }
        }
        wake()
    }

    // MARK: 重新辨識說話者（design §23.3、R22）

    /// 要分說話者了：這個語言用的模型還沒下載就在背景下載（upstream R181.2），這一場不等它。
    /// 錄音中不下載：約 190 MB，會跟線上會議搶網路（下一場再試）；關掉說話者辨識時也不下載（KelNote 還留著這個開關）
    private func fetchDiarizationModel(for language: MeetingLanguage) {
        guard AppSettings.diarize, !AppModel.shared.recorder.isRecording else { return }
        AppModel.shared.models.fetchNemotronIfNeeded(for: language)
    }

    /// 只重跑說話者辨識，用這場記住的人數；逐字稿文字、校正、重點、會議紀錄都不動
    private func rediarize(_ job: Job, lane: JobLane) async throws {
        guard let meeting = try db.meeting(job.meetingId) else { return }
        do {
            running[lane]?.stage = String(localized: "重新辨識說話者")
            let samples = try await AudioDecoder.decode(meeting.audioURL)
            guard isStillRunning(job) else { return }
            let report: @Sendable (Double) -> Void = { [weak self] value in Task { @MainActor in self?.setProgress(value, lane: lane) } }
            let (language, minSpeakers) = (meeting.meetingLanguage, meeting.minSpeakers)
            fetchDiarizationModel(for: language)
            let task = Task { try await Diarizer.diarize(samples: samples, language: language, minSpeakers: minSpeakers, onProgress: report) }
            running[lane]?.cancelAction = { task.cancel() }
            let output = try await task.value
            guard isStillRunning(job) else { return }

            let segments = try db.segments(job.meetingId)
            let transcribed = segments.map { TranscribedSegment(start: $0.start, end: $0.end, text: $0.text, lowConfidence: $0.lowConfidence) }
            var (speakers, numbering) = Diarizer.assignNumbering(output.turns, to: transcribed)
            // 短句再跟每位說話者比一次（R34、design §6.3.2）；使用者改過的句子下面另外處理，不用查
            let locked = Set(segments.indices.filter { segments[$0].speakerManual })
            if let refined = try? await SpeakerRecheck.refine(transcribed, speakers: speakers, samples: samples, locked: locked) { speakers = refined }
            let source = meeting.channels == "both" ? "mix" : meeting.channels
            var voices: [Int: SpeakerVoice] = [:]
            for (raw, number) in numbering {
                if let embedding = output.voiceprints[raw] {
                    voices[number] = SpeakerVoice(embedding: embedding, seconds: output.speechSeconds[raw] ?? 0, source: source)
                }
            }
            let old = try db.speakers(job.meetingId)
            // 使用者改過說話者的句子（design §24.2）不照新的結果，跟著原本那位說話者對應到的新說話者
            var assigned = speakers
            var inherited = Self.inheritNames(old: old, segments: segments.filter { !$0.speakerManual },
                                              newSpeakers: zip(segments, speakers).filter { !$0.0.speakerManual }.map(\.1))
            let mapping = Self.oldToNew(segments: segments, newSpeakers: speakers)
            var extra: [Int: Int] = [:]
            var next = (speakers.compactMap { $0 }.max() ?? 0) + 1
            for (i, segment) in segments.enumerated() where segment.speakerManual {
                guard let o = segment.speaker else { continue }
                if let n = mapping[o] {
                    assigned[i] = n
                } else {
                    if extra[o] == nil {
                        extra[o] = next
                        // 預設名稱不沿用（編號變了，用新編號的預設名稱）
                        if let speaker = old.first(where: { $0.idx == o }), speaker.nameSource != "default" {
                            inherited[next] = (speaker.name, speaker.nameSource, speaker.personId)
                        }
                        next += 1
                    }
                    assigned[i] = extra[o]
                }
            }
            try db.reassignSpeakers(job.meetingId, segmentSpeakers: zip(segments, assigned).compactMap { s, n in s.id.map { ($0, n) } },
                                    voices: voices, inherited: inherited)
            try db.setSpeakerCheck(job.meetingId, output.quality?.mergeRisk)
            // 沿用使用者取的名字：用新的、比較乾淨的分群重新學聲紋（自動帶入的名字本來就不學）
            for (idx, item) in inherited where item.source != "voiceprint" {
                try db.learnVoiceprint(job.meetingId, idx: idx, name: item.name, source: item.source)
            }
            if AppSettings.voiceprints { try db.matchVoiceprints(job.meetingId) }
            if AppSettings.summarizerReady, try db.speakers(job.meetingId).contains(where: { $0.nameSource == "default" }) {
                try db.enqueue(job.meetingId, kind: .nameSpeakers)
            }
            let count = Set(assigned.compactMap { $0 }).count
            log.info("rediarized meeting \(job.meetingId): \(count) speakers, \(inherited.count) names kept")
            // 誰說了哪句換過了：與會者的分析重送這場會議
            if AppSettings.summarizerReady {
                try db.enqueueKnowledge(job.meetingId, force: true)   // 誰說了哪句換過了：事實重抽（與會者分析等它抽完）
                try db.enqueueStakeholderRefresh(job.meetingId); try db.enqueueCoachingRefresh(job.meetingId)
            }
            onRediarized?(job.meetingId, .success(count))
            wake()
        } catch {
            onRediarized?(job.meetingId, .failure(error))
            throw error
        }
    }

    /// 舊的說話者 → 新的說話者：舊的那位（沒被使用者改過的）段落分到最多的新說話者（design §24.2）
    nonisolated static func oldToNew(segments: [Segment], newSpeakers: [Int?]) -> [Int: Int] {
        var byOld: [Int: [Int: Double]] = [:]
        for (segment, new) in zip(segments, newSpeakers) where !segment.speakerManual {
            guard let new, let o = segment.speaker else { continue }
            byOld[o, default: [:]][new, default: 0] += max(0, segment.end - segment.start)
        }
        return byOld.compactMapValues { $0.max(by: { $0.value < $1.value })?.key }
    }

    /// 名字沿用（design §23.3）：新的說話者 n 的段落（依秒數）有 60% 以上原本是同一位取過名字的 o，
    /// 而且 o 原本的段落分到 n 最多，n 就沿用 o 的名字、名字來源、連到的人
    nonisolated static func inheritNames(old: [SpeakerName], segments: [Segment], newSpeakers: [Int?])
        -> [Int: (name: String, source: String, personId: Int64?)] {
        let named = Dictionary(old.filter { $0.nameSource != "default" }.map { ($0.idx, $0) }, uniquingKeysWith: { a, _ in a })
        var byNew: [Int: [Int: Double]] = [:]   // 新 → 舊 → 秒數
        var byOld: [Int: [Int: Double]] = [:]   // 舊 → 新 → 秒數
        for (segment, new) in zip(segments, newSpeakers) {
            guard let new, let oldSpeaker = segment.speaker else { continue }
            let seconds = max(0, segment.end - segment.start)
            byNew[new, default: [:]][oldSpeaker, default: 0] += seconds
            byOld[oldSpeaker, default: [:]][new, default: 0] += seconds
        }
        var result: [Int: (name: String, source: String, personId: Int64?)] = [:]
        for (new, shares) in byNew {
            let total = shares.values.reduce(0, +)
            guard total > 0, let top = shares.max(by: { $0.value < $1.value }), top.value / total >= 0.6,
                  let speaker = named[top.key],
                  byOld[top.key]?.max(by: { $0.value < $1.value })?.key == new else { continue }
            result[new] = (speaker.name, speaker.nameSource, speaker.personId)
        }
        return result
    }

    // MARK: 猜說話者（design §21.5、R19.2）

    /// 從對話內容猜還沒有名字的說話者，存成建議。輔助功能：失敗只記 log
    private func nameSpeakers(_ job: Job, lane: JobLane) async {
        do {
            guard let meeting = try db.meeting(job.meetingId) else { return }
            let provider = AppSettings.provider
            guard provider != .none else { return }
            let speakers = try db.speakers(job.meetingId)
            let unnamed = speakers.filter { $0.nameSource == "default" }.map(\.idx)
            let segments = try db.segments(job.meetingId)
            guard !unnamed.isEmpty, !segments.isEmpty else { return }
            running[lane]?.provider = provider
            running[lane]?.stage = String(localized: "猜說話者")
            let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
            let language = meeting.meetingLanguage
            let context = SpeakerNaming.Context(
                language: language, meetingDate: meeting.meetingDate, title: meeting.title, participants: meeting.participantList,
                knownPeople: try db.peopleNames(), glossary: try glossaryTerms(), unnamed: unnamed,
                speakerName: { names[$0] ?? language.defaultSpeaker($0) },
                segments: segments.map { ($0.start, $0.speaker, $0.text) })
            var suggestions = try await callLLM(lane) { onStart in
                try await SpeakerNaming.suggest(context, provider: provider, model: AppSettings.model, onStart: onStart)
            }
            guard isStillRunning(job) else { return }
            // 中文會議用簡體時，原因、名字轉成簡體（design §47.2）
            if AppSettings.simplifiedChinese(for: language) {
                suggestions = suggestions.map { s in
                    var s = s
                    s.name = ChineseScript.toSimplified(s.name)
                    s.reason = ChineseScript.toSimplified(s.reason)
                    return s
                }
            }
            try db.saveSpeakerSuggestions(job.meetingId, suggestions)
            log.info("speaker names suggested: \(suggestions.count)")
        } catch {
            log.error("speaker naming failed: \(error.logSummary, privacy: .public)")
        }
    }

    // MARK: 逐字稿校正（design §17.4）

    /// 找出可能聽錯的字，存成待確認的建議。這是輔助功能：失敗只記 log，不影響整理會議紀錄
    private func correct(_ job: Job, lane: JobLane) async {
        // 使用者從「更多」按的才跳錯誤彈窗；錄完自動跑的失敗照舊只寫 log
        let manual = job.payload == "manual"
        do {
            guard let meeting = try db.meeting(job.meetingId) else { return }
            let provider = AppSettings.provider
            guard provider != .none else { return }
            let segments = try db.segments(job.meetingId)
            guard !segments.isEmpty else { return }
            running[lane]?.provider = provider
            running[lane]?.stage = String(localized: "檢查可能聽錯的字")
            let language = meeting.meetingLanguage
            let names = Dictionary(uniqueKeysWithValues: try db.speakers(job.meetingId).map { ($0.idx, $0.name) })
            let speakerName = { (idx: Int?) -> String? in
                idx.map { names[$0] ?? language.defaultSpeaker($0) }
            }
            let context = TranscriptCorrection.Context(
                language: language, title: meeting.title, participants: meeting.participantList,
                speakerNames: Array(Set(names.values)).sorted(), glossary: try glossaryTerms(),
                segments: segments.map { ($0.text, speakerName($0.speaker)) })
            let suggestions = try await callLLM(lane) { onStart in
                try await TranscriptCorrection.suggest(
                    context, provider: provider, model: AppSettings.model, onStart: onStart,
                    onProgress: { [weak self] value in self?.setProgress(value, lane: lane) })
            }
            guard isStillRunning(job) else { return }
            // 中文會議用簡體時，建議和原因轉成簡體（原文照逐字稿，已經對過，design §47.2）
            let script = { (text: String) in AppSettings.script(text, for: language) }
            let corrections = suggestions.compactMap { s in
                segments[s.segment].id.map {
                    Correction(meetingId: job.meetingId, segmentId: $0, original: s.original, suggestion: script(s.suggestion), reason: script(s.reason))
                }
            }
            try db.saveCorrections(job.meetingId, corrections)
            onCorrected?(job.meetingId, manual, .success(corrections.count))
        } catch {
            log.error("transcript correction failed: \(error.logSummary, privacy: .public)")
            // 輔助工作不發通知，但正在看這場時要說（upstream GitHub #60：失敗了畫面上什麼都沒有，「沒有反應」）
            // 按了取消、結束 app 時（工作已經不是執行中）不說：CLI 被結束時丟的是一般的失敗，不是 CancellationError（upstream ca4614d3）
            if !(error is CancellationError), isStillRunning(job) { onCorrected?(job.meetingId, manual, .failure(error)) }
        }
    }

    // MARK: 精簡逐字稿（R96、design §70）

    /// 每一句都存：整理工具改過的用改過的，沒改的存原文（有沒有產生過看有沒有這份）；中文會議用簡體時轉成簡體
    private func clean(_ job: Job, lane: JobLane) async throws {
        guard let meeting = try db.meeting(job.meetingId) else { return }
        let provider = AppSettings.provider
        guard provider != .none else { throw LLMError.notConfigured(String(localized: "還沒設定整理工具，請到設定選擇 Claude、Codex 或 API")) }
        let segments = try db.segments(job.meetingId)
        guard !segments.isEmpty else { return }
        running[lane]?.provider = provider
        running[lane]?.stage = String(localized: "產生精簡版")
        let language = meeting.meetingLanguage
        // 不送說話者的名字（from upstream 91afcae，GitHub #42）：去贅字用不到是誰說的，送了模型會照抄進結果
        let context = TranscriptCleanup.Context(language: language, segments: segments.map(\.text))
        let changed = try await callLLM(lane) { onStart in
            try await TranscriptCleanup.clean(context, provider: provider, model: AppSettings.model, onStart: onStart,
                                              onProgress: { [weak self] value in self?.setProgress(value, lane: lane) })
        }
        guard isStillRunning(job) else { return }
        var lines: [Int64: String] = [:]
        for (index, segment) in segments.enumerated() {
            guard let id = segment.id else { continue }
            lines[id] = changed[index].map { AppSettings.script($0, for: language) } ?? segment.text
        }
        try db.saveCleanLines(job.meetingId, lines)
    }

    // MARK: 利害關係人分析（fork）

    struct KnowledgePayload: Codable { var force = false }

    /// 從累積的事實寫一個人的分析（Store/Knowledge.swift step 2）。材料：他全部的事實（現在的、以前的），
    /// 加上最近兩場他自己說的話（語氣、話中的意思、跟使用者的互動要看原話）
    private func updateStakeholderFromFacts(_ personId: Int64, name: String, lane: JobLane, provider: LLMProvider) async throws {
        let knowledge = try db.personKnowledge(personId)
        let stored = try db.stakeholderProfile(personId)
        let meIds = try db.myPersonIds()
        let meName = try db.peopleOverview().first { meIds.contains($0.id) }?.name
        let all = try db.personMeetings(personId).map(\.meeting)   // 新到舊
        var meetings: [Int64: (date: String, title: String, folder: String)] = [:]
        for m in all { if let id = m.id { meetings[id] = (m.meetingDate, m.displayTitle, m.folder) } }
        // 最近兩場的原話（每場最多約 6,000 字）
        var recent: [StakeholderPrompt.MeetingMaterial] = []
        for meeting in all.prefix(2) {
            guard let id = meeting.id else { continue }
            let speakers = try db.speakers(id)
            let mine = Set(speakers.filter { $0.personId == personId }.map(\.idx))
            let myIdx = Set(speakers.filter { $0.personId.map(meIds.contains) == true }.map(\.idx))
            let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
            let segments = try db.segments(id)
            var lines: [String] = [], size = 0, lastAdded = -1
            for (i, seg) in segments.enumerated() where seg.speaker.map(mine.contains) == true {
                if i > 0, i - 1 > lastAdded, segments[i - 1].speaker.map(mine.contains) != true {
                    let prev = segments[i - 1]
                    let who = prev.speaker.map { names[$0] ?? meeting.meetingLanguage.defaultSpeaker($0) } ?? "?"
                    lines.append((prev.speaker.map(myIdx.contains) == true ? "▲" : " ") + " [\(TimeFormat.string(prev.start))] \(who): \(prev.text)")
                }
                lines.append("★ [\(TimeFormat.string(seg.start))] \(name): \(seg.text)")
                lastAdded = i
                size += seg.text.count
                if size > 6_000 { break }
            }
            if !lines.isEmpty { recent.append(.init(id: id, title: meeting.displayTitle, date: meeting.meetingDate, context: [], lines: lines)) }
        }
        let language = AppSettings.defaultNotesLanguage ?? MeetingLanguage.interface
        let system = StakeholderPrompt.system(language) + StakeholderPrompt.factRules
        let prompt = StakeholderPrompt.factPrompt(person: name, knowledge: knowledge, meetings: meetings, previous: stored?.decoded,
                                                  userRole: stored?.userRole ?? "", userOrg: stored?.userOrg ?? "", userNotes: stored?.userNotes ?? "",
                                                  me: meName, recentLines: recent)
        let data = try await callLLM(lane) { onStart in
            try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: prompt,
                                             format: StakeholderProfile.format, onStart: onStart)
        }
        var decoded: StakeholderProfile
        do { decoded = try JSONDecoder().decode(StakeholderProfile.self, from: data) }
        catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if decoded.portrait.isEmpty, object?["mandate"] != nil || object?["agenda"] != nil,
           let flat = try? JSONDecoder().decode(StakeholderProfile.Portrait.self, from: data) {
            decoded.portrait = flat
        }
        // 同逐場改寫的做法：缺了幾個部分、側寫太空時再要一次，留比較完整的那一份
        let keys = object.map { Set($0.keys) } ?? []
        if !keys.contains("nextMeeting") || !keys.contains("workingWithMe") || !keys.contains("readings") || decoded.portrait.filledCount < 4 {
            log.info("stakeholder \(personId) (facts) answer missing sections, asking again")
            let retry = prompt + "\n\nIMPORTANT: Return the COMPLETE JSON object with EVERY field in the schema, including portrait, changes, nextMeeting, workingWithMe, readings, topics, relationships, commitments, projects and openQuestions. Do not stop after the first fields. portrait must be an object whose lists (mandate, measuredOn, agenda, pressures, decisionStyle, workingStyle, redLines) hold objects {text, evidence}; fill every one you have any basis for."  // l10n-skip
            if let again = try? await callLLM(lane, { onStart in
                try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: retry,
                                                 format: StakeholderProfile.format, onStart: onStart)
            }), let better = try? JSONDecoder().decode(StakeholderProfile.self, from: again),
               better.portrait.filledCount >= decoded.portrait.filledCount {
                decoded = better
            }
        }
        // 模型漏了某一項：沿用上一版那一項，不要讓已經有的內容消失
        if let previous = stored?.decoded?.portrait { decoded.portrait.fillGaps(from: previous) }
        // 出處只能指向這個人的會議
        let known = Set(meetings.keys)
        var labels: [Int64: String] = [:]
        for meeting in all { if let id = meeting.id { labels[id] = "\(meeting.meetingDate) “\(meeting.displayTitle)”" } }
        var profile = decoded.validated(meetingIds: known).namingMeetings(labels)
        if let folders = try? db.existingFolders(), !folders.isEmpty { profile.projects = profile.projects.filter { folders.contains($0.folder) } }
        try db.saveStakeholderProfile(StakeholderRecord(personId: personId, profile: profile.jsonString(),
                                                        meetingIds: Self.idsJSON(Set(all.compactMap(\.id))),
                                                        language: language.rawValue, provider: provider.rawValue,
                                                        model: AppSettings.stakeholderModel))
        onStakeholderUpdated?(personId)
        log.info("stakeholder \(personId) rebuilt from \(knowledge.current.count) current + \(knowledge.history.count) earlier facts")
    }

    /// 知識層（Store/Knowledge.swift）：一場會議一次 AI，抽出所有與會者有日期、出處的事實，跟已有的比對後累積。
    /// 比這場早的會議還在排的話先讓它們做（照時間順序，取代關係才對）
    private func knowledge(_ job: Job, lane: JobLane) async throws {
        let provider = AppSettings.provider
        guard provider != .none, AppSettings.stakeholderAnalysis, var meeting = try db.meeting(job.meetingId), meeting.deletedAt == nil else { return }
        if try db.knowledgeWaitsForEarlier(job.meetingId) {
            // 放回去排，前面的先做；排隊的順序是 priority、id，所以換一個新的 id 排在後面
            try db.enqueueKnowledgeRequeue(job)
            return
        }
        running[lane]?.provider = provider
        running[lane]?.stage = String(localized: "累積知識")
        let meIds = try db.myPersonIds()
        let overview = try db.peopleOverview()
        let meName = overview.first { meIds.contains($0.id) }?.name
        let speakers = try db.speakers(job.meetingId)
        let language = meeting.meetingLanguage
        var people: [String: Int64] = [:]
        for s in speakers { if let pid = s.personId, !meIds.contains(pid), let name = overview.first(where: { $0.id == pid })?.name { people[name] = pid } }
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
        let myIdx = Set(speakers.filter { $0.personId.map(meIds.contains) == true }.map(\.idx))
        var lines = try db.segments(job.meetingId).map { s -> String in
            let who = s.speaker.map { names[$0] ?? language.defaultSpeaker($0) } ?? "?"
            return (s.speaker.map(myIdx.contains) == true ? "▲ " : "") + "[\(TimeFormat.string(s.start))] \(who): \(s.text)"
        }
        // 太長的會議：平均地拿掉中間的句子不好，照順序截到上限（前 70%、後 30%，同工作坊的做法）
        let total = lines.reduce(0) { $0 + $1.count }
        if total > KnowledgePrompt.characterLimit {
            var head: [String] = [], tail: [String] = [], h = 0, t = 0
            for l in lines { if h + l.count > KnowledgePrompt.characterLimit * 7 / 10 { break }; head.append(l); h += l.count }
            for l in lines.reversed() { if t + l.count > KnowledgePrompt.characterLimit * 3 / 10 { break }; tail.insert(l, at: 0); t += l.count }
            lines = head + ["… (middle of the meeting omitted) …"] + tail   // l10n-skip
        }
        guard !people.isEmpty, !lines.isEmpty else {
            _ = try db.saveKnowledge(KnowledgeExtraction(entities: [], facts: []), meeting: meeting, people: [:], allowedExisting: [], model: AppSettings.stakeholderModel)
            return
        }
        let notes = meeting.decodedNotes
        let context = ((notes?.summary ?? []) + (notes?.decisions ?? [])).map(\.text)
        try db.seedProjectEntity(folder: meeting.folder)
        let (entities, aliases) = try db.knowledgeEntities()
        let personEntityIds = try db.personEntityIds(Array(people.values))
        let current = try db.currentFacts(subjects: Array(personEntityIds.values))
        let entityNames = Dictionary(uniqueKeysWithValues: entities.compactMap { e in e.id.map { ($0, e.name) } })
        let subjectNames = Dictionary(uniqueKeysWithValues: personEntityIds.compactMap { pid, eid in overview.first { $0.id == pid }.map { (eid, $0.name) } })
        let existing = current.compactMap { f -> (number: Int64, subject: String, fact: KGFact, about: String)? in
            guard let id = f.id, let subject = subjectNames[f.subjectId] else { return nil }
            return (id, subject, f, f.objectId.flatMap { entityNames[$0] } ?? "")
        }
        // 事實已經很多的人：送最常看到、最近的（其他的還在資料庫，只是這次不比對）
        let trimmed = existing.count > 400 ? Array(existing.sorted { ($0.fact.seenCount, $0.fact.lastSeen) > ($1.fact.seenCount, $1.fact.lastSeen) }.prefix(400)) : existing
        let outLanguage = AppSettings.defaultNotesLanguage ?? MeetingLanguage.interface
        let system = KnowledgePrompt.system(outLanguage)
        let prompt = KnowledgePrompt.prompt(meeting: meeting, folder: meeting.folder, people: people.keys.sorted(), me: meName,
                                            entities: entities.filter { $0.kind != "person" || people.keys.contains($0.name) == false }, aliases: aliases,
                                            existing: trimmed, context: context, lines: lines)
        let data = try await callLLM(lane) { onStart in
            try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: prompt,
                                             format: KnowledgeExtraction.format, onStart: onStart)
        }
        guard isStillRunning(job) else { return }
        let decoded: KnowledgeExtraction
        do { decoded = try JSONDecoder().decode(KnowledgeExtraction.self, from: data) }
        catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
        meeting = try db.meeting(job.meetingId) ?? meeting
        let result = try db.saveKnowledge(decoded, meeting: meeting, people: people, allowedExisting: Set(trimmed.map(\.number)),
                                          model: AppSettings.stakeholderModel)
        log.info("knowledge \(job.meetingId): +\(result.added) new, \(result.reinforced) reinforced, \(result.superseded) superseded, \(result.entities) new entities")
    }

    struct StakeholderPayload: Codable { var personId: Int64; var rebuild: Bool = true }

    /// 這場會議裡的每個人（我除外）：累積更新分析，只送還沒分析過的會議；payload 指定一個人時從他全部的會議重做。
    /// 一個人失敗只記 log、繼續下一個；全部都失敗才算工作失敗
    private func stakeholders(_ job: Job, lane: JobLane) async throws {
        let provider = AppSettings.provider
        guard provider != .none else { return }
        let payload = job.payload.flatMap { try? JSONDecoder().decode(StakeholderPayload.self, from: Data($0.utf8)) }
        let me = try db.myPersonIds()
        let inMeeting = try db.peopleInMeeting(job.meetingId).filter { !me.contains($0) }
        let people = payload.map { [$0.personId] } ?? inMeeting
        running[lane]?.provider = provider
        var failures = 0
        var lastError: Error?
        for (n, personId) in people.enumerated() {
            guard isStillRunning(job) else { return }
            running[lane]?.stage = String(localized: "分析與會者")
            running[lane]?.progress = Double(n) / Double(max(people.count, 1))
            do {
                try await updateStakeholder(personId, rebuild: payload?.rebuild ?? false, refresh: payload == nil ? job.meetingId : nil,
                                            lane: lane, provider: provider)
            } catch is CancellationError {
                return
            } catch {
                failures += 1
                lastError = error
                log.error("stakeholder \(personId) failed: \(error.logSummary, privacy: .public)")
            }
        }
        if failures > 0 && failures == people.count, let lastError { throw lastError }
    }

    /// refresh：這場會議就算分析過也再送一次（會議紀錄、說話者名字改過了）
    private func updateStakeholder(_ personId: Int64, rebuild: Bool, refresh: Int64? = nil, lane: JobLane, provider: LLMProvider) async throws {
        guard let name = try db.peopleOverview().first(where: { $0.id == personId })?.name else { return }
        // 知識層（step 2）：這個人有累積的事實時，從全部的事實重寫分析（不從上一版改寫，舊的會議不會越來越淡）
        if AppSettings.profileFromFacts, try !db.personKnowledge(personId).isEmpty {
            try await updateStakeholderFromFacts(personId, name: name, lane: lane, provider: provider)
            return
        }
        let stored = try db.stakeholderProfile(personId)
        // 只有使用者背景、還沒分析過（profile 是空的）也算重做
        let existing = rebuild || stored?.profile.isEmpty != false ? nil : stored
        let meIds = try db.myPersonIds()
        let meName = try db.peopleOverview().first { meIds.contains($0.id) }?.name
        let done = existing?.analyzedMeetings ?? []
        let all = try db.personMeetings(personId).map(\.meeting)   // 新到舊
        let fresh = all.filter { !done.contains($0.id ?? 0) || $0.id == refresh }
        guard !fresh.isEmpty else { return }
        // 材料：他說的每一句（加上前一句別人說的話），會議紀錄的摘要、決議
        var materials: [StakeholderPrompt.MeetingMaterial] = []
        var otherNames = Set<String>()
        for meeting in fresh {
            guard let id = meeting.id else { continue }
            let speakers = try db.speakers(id)
            let mine = Set(speakers.filter { $0.personId == personId }.map(\.idx))
            for s in speakers where mine.contains(s.idx) && s.name.caseInsensitiveCompare(name) != .orderedSame { otherNames.insert(s.name) }
            let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
            let language = meeting.meetingLanguage
            let segments = try db.segments(id)
            // 使用者（我）的說話者：標 ▲，分析才看得出他們兩個人之間怎麼互動
            let myIdx = Set(speakers.filter { $0.personId.map(meIds.contains) == true }.map(\.idx))
            var lines: [String] = []
            var lastAdded = -1
            for (i, s) in segments.enumerated() where s.speaker.map(mine.contains) == true {
                if i - 1 > lastAdded, i > 0, let prev = Optional(segments[i - 1]), prev.speaker.map(mine.contains) != true {
                    let who = prev.speaker.map { names[$0] ?? language.defaultSpeaker($0) } ?? "?"
                    let mark = prev.speaker.map(myIdx.contains) == true ? "▲" : " "
                    lines.append("\(mark) [\(TimeFormat.string(prev.start))] \(who): \(prev.text)")
                }
                lines.append("★ [\(TimeFormat.string(s.start))] \(name): \(s.text)")
                lastAdded = i
            }
            guard !lines.isEmpty else { continue }
            let notes = meeting.decodedNotes
            let context = ((notes?.summary ?? []) + (notes?.decisions ?? [])).map(\.text)
                + (notes?.people ?? []).filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.flatMap { $0.points.map(\.text) }
            materials.append(.init(id: id, title: meeting.displayTitle, date: meeting.meetingDate, context: context, folder: meeting.folder, lines: lines))
        }
        guard !materials.isEmpty else {
            // 沒有他說的話（只是被對到名字）：記下已經看過，下次不再送
            if let existing {
                var record = existing
                record.meetingIds = Self.idsJSON(done.union(fresh.compactMap(\.id)))
                try db.saveStakeholderProfile(record)
            }
            return
        }
        // 字數上限：從最舊的會議開始，先拿掉上下文、再截短發言
        func size() -> Int { materials.reduce(0) { $0 + ($1.context + $1.lines).reduce(0) { $0 + $1.count } } }
        var i = materials.count - 1
        let limit = StakeholderPrompt.characterLimit(customModel: AppSettings.stakeholderModel != AppSettings.model)
        while size() > limit && i >= 0 {
            if !materials[i].context.isEmpty { materials[i].context = [] }
            else {
                let over = size() - limit
                var keep = materials[i].lines
                var cut = 0
                while cut < over, !keep.isEmpty { cut += keep.removeLast().count }
                materials[i].lines = keep
                i -= 1
            }
        }
        materials.removeAll { $0.lines.isEmpty }
        let language = AppSettings.defaultNotesLanguage ?? MeetingLanguage.interface
        let system = StakeholderPrompt.system(language)
        let prompt = StakeholderPrompt.prompt(person: name, otherNames: otherNames.sorted(), previous: existing?.decoded, meetings: materials,
                                              userRole: stored?.userRole ?? "", userOrg: stored?.userOrg ?? "", userNotes: stored?.userNotes ?? "",
                                              me: meName, comparison: existing == nil ? stored?.decoded : nil)
        let data = try await callLLM(lane) { onStart in
            try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: prompt,
                                             format: StakeholderProfile.format, onStart: onStart)
        }
        var decoded: StakeholderProfile
        do { decoded = try JSONDecoder().decode(StakeholderProfile.self, from: data) }
        catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
        // 有些模型（經過閘道的 Claude）只回前面幾個欄位：下次見面、怎麼合作、話中的意思都缺時再要一次，
        // 明講每個欄位都要有（fork：使用者看到人物頁的分頁都是空的）
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // 模型把側寫的欄位放在最外層（沒有包在 portrait 裡）：照樣收下
        if decoded.portrait.isEmpty, object?["mandate"] != nil || object?["agenda"] != nil,
           let flat = try? JSONDecoder().decode(StakeholderProfile.Portrait.self, from: data) {
            decoded.portrait = flat
        }
        let keys = object.map { Set($0.keys) } ?? []
        // 側寫是空的也再要一次（使用者重新分析後「他是誰」還是空的：模型回了空的側寫，或格式不對）
        // 側寫只填了一兩項（Sandy：只有職責，其他八項都空）也算缺：七項清單少於四項有內容就再要一次（fork，2026-11-25）
        if !keys.contains("nextMeeting") || !keys.contains("workingWithMe") || !keys.contains("readings") || decoded.portrait.filledCount < 4 {
            let shape = object?["portrait"].map { String(describing: type(of: $0)) } ?? "missing"
            log.info("stakeholder \(personId) answer missing sections (portrait: \(shape, privacy: .public)), asking again")
            let retry = prompt + "\n\nIMPORTANT: Return the COMPLETE JSON object with EVERY field in the schema, including portrait, changes, nextMeeting, workingWithMe, readings, topics, relationships, commitments, projects and openQuestions. Do not stop after the first fields. portrait must be an object whose lists (mandate, measuredOn, agenda, pressures, decisionStyle, workingStyle, redLines) hold objects {text, evidence}; fill every one you have any basis for."  // l10n-skip
            if let again = try? await callLLM(lane, { onStart in
                try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: retry,
                                                 format: StakeholderProfile.format, onStart: onStart)
            }), let better = try? JSONDecoder().decode(StakeholderProfile.self, from: again),
               better.portrait.filledCount >= decoded.portrait.filledCount {
                decoded = better
            }
        }
        // 更新時模型漏了某一項：沿用上一版那一項，不要讓已經有的內容消失
        if let previous = existing?.decoded?.portrait { decoded.portrait.fillGaps(from: previous) }
        // 出處可以指向之前分析過的會議（累積更新時保留舊的依據）
        let known = done.union(materials.map(\.id))
        // 文字裡還是寫了「Meeting 22」：換成那場會議的日期和標題（使用者看不懂會議的編號）
        var labels: [Int64: String] = [:]
        for meeting in all { if let id = meeting.id { labels[id] = "\(meeting.meetingDate) “\(meeting.displayTitle)”" } }
        var profile = decoded.validated(meetingIds: known).namingMeetings(labels)
        // 案子要是還在的資料夾（模型可能抄了舊分析裡改過名的資料夾）
        if let folders = try? db.existingFolders(), !folders.isEmpty { profile.projects = profile.projects.filter { folders.contains($0.folder) } }
        try db.saveStakeholderProfile(StakeholderRecord(personId: personId, profile: profile.jsonString(),
                                                        meetingIds: Self.idsJSON(done.union(fresh.compactMap(\.id))),
                                                        language: language.rawValue, provider: provider.rawValue,
                                                        model: AppSettings.stakeholderModel))
        onStakeholderUpdated?(personId)
        log.info("stakeholder \(personId) updated from \(materials.count) meetings")
    }

    // MARK: 我的表現（fork）

    struct CoachingPayload: Codable { var rebuild: Bool = true }

    /// 一場會議給教練看的材料：我說的每一句，加上前一句別人說的話
    private func coachingMaterial(_ s: Coaching.MeetingStats, personId: Int64, me: String) throws -> CoachingPrompt.MeetingMaterial? {
        let speakers = try db.speakers(s.id)
        let mine = Set(speakers.filter { $0.personId == personId }.map(\.idx))
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
        let language = (try db.meeting(s.id))?.meetingLanguage ?? .en
        let segments = try db.segments(s.id)
        var lines: [String] = []
        var lastAdded = -1
        for (i, seg) in segments.enumerated() where seg.speaker.map(mine.contains) == true {
            if i > 0, i - 1 > lastAdded, segments[i - 1].speaker.map(mine.contains) != true {
                let prev = segments[i - 1]
                let who = prev.speaker.map { names[$0] ?? language.defaultSpeaker($0) } ?? "?"
                lines.append("  [\(TimeFormat.string(prev.start))] \(who): \(prev.text)")
            }
            lines.append("★ [\(TimeFormat.string(seg.start))] \(me): \(seg.text)")
            lastAdded = i
        }
        // 一場最多約 30,000 字（很長的會議只看前面，觀察還是夠）
        var size = 0
        lines = Array(lines.prefix { size += $0.count; return size <= 30_000 })
        return lines.isEmpty ? nil : .init(stats: s, lines: lines)
    }

    /// 我的表現（2026-12-28 起）：先替還沒觀察過的會議（和這次觸發的會議）抽我的行為觀察，存起來；
    /// 再從全部會議的觀察＋數字重寫整體評估。上一版只用來寫「改了什麼」
    private func coachingFromObservations(_ job: Job, lane: JobLane, provider: LLMProvider, personId: Int64, me: PersonOverview,
                                          stats: [Coaching.MeetingStats], stored: CoachingRecord?, rebuild: Bool) async throws {
        let language = AppSettings.defaultNotesLanguage ?? MeetingLanguage.interface
        var observations = try db.coachingObservations(personId)
        // 這場會議重抽（紀錄或說話者改了）；其他沒觀察過的也補上
        let todo = stats.filter { observations[$0.id] == nil || $0.id == job.meetingId }
        for (n, s) in todo.enumerated() {
            guard isStillRunning(job) else { return }
            running[lane]?.stage = String(localized: "整理我的表現")
            running[lane]?.progress = Double(n) / Double(todo.count + 1)
            guard let material = try coachingMaterial(s, personId: personId, me: me.name) else {
                try db.saveCoachingObservations(s.id, personId: personId, [], model: AppSettings.stakeholderModel)
                observations[s.id] = []
                continue
            }
            let known = Array(Set(observations.values.flatMap { $0.map(\.behaviour) })).sorted()
            let data = try await callLLM(lane) { onStart in
                try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel,
                                                 system: CoachingObservationPrompt.system(language),
                                                 prompt: CoachingObservationPrompt.prompt(me: me.name, meeting: material, known: known),
                                                 format: CoachingObservationSet.format, onStart: onStart)
            }
            guard isStillRunning(job) else { return }
            let decoded = (try? JSONDecoder().decode(CoachingObservationSet.self, from: data))?.observations ?? []
            // 出處要是這場會議、時間格式要對
            let clean = decoded.compactMap { o -> CoachingObservation? in
                var o = o
                o.evidence = o.evidence.compactMap { e in
                    var e = e
                    e.time = TimeFormat.clean(e.time)
                    return e.meetingId == s.id && TimeFormat.seconds(e.time) != nil ? e : nil
                }
                return o.behaviour.isEmpty || o.evidence.isEmpty ? nil : o
            }
            try db.saveCoachingObservations(s.id, personId: personId, clean, model: AppSettings.stakeholderModel)
            observations[s.id] = clean
        }
        running[lane]?.progress = Double(todo.count) / Double(todo.count + 1)
        let context = try db.stakeholderProfile(personId)
        let prompt = CoachingPrompt.observationPrompt(me: me.name, role: context?.userRole ?? "", org: context?.userOrg.nonEmpty ?? me.group ?? "",
                                                      summaries: Coaching.summaries(stats), stats: stats, observations: observations,
                                                      previous: stored?.decoded, rejected: stored?.rejectedTitles ?? [],
                                                      useful: stored?.usefulTitles ?? [])
        let system = CoachingPrompt.system(language) + CoachingPrompt.observationRules
        let data = try await callLLM(lane) { onStart in
            try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: prompt,
                                             format: CoachingProfile.format, onStart: onStart)
        }
        guard isStillRunning(job) else { return }
        var decoded: CoachingProfile
        do { decoded = try JSONDecoder().decode(CoachingProfile.self, from: data) }
        catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
        if decoded.strengths.isEmpty || decoded.weaknesses.isEmpty {
            log.info("coaching (observations) answer missing findings, asking again")
            let retry = prompt + "\n\nIMPORTANT: Return the COMPLETE JSON object with EVERY field: summary, strengths, weaknesses, trust, byKind, plan and changes. Each strength and weakness needs evidence objects {meetingId, time, quote}."  // l10n-skip
            if let again = try? await callLLM(lane, { onStart in
                try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: retry,
                                                 format: CoachingProfile.format, onStart: onStart)
            }), let better = try? JSONDecoder().decode(CoachingProfile.self, from: again), !better.strengths.isEmpty {
                decoded = better
            }
        }
        let rejected = Set(stored?.rejectedTitles ?? [])
        var profile = decoded.validated(meetingIds: Set(stats.map(\.id)))
        profile.strengths.removeAll { rejected.contains($0.title) }
        profile.weaknesses.removeAll { rejected.contains($0.title) }
        // 「有用」的點：提示詞已經請整理工具照最近的觀察留或寫成改善中；這裡不再一律補回（原本六點都標了就永遠不變）。
        // 只補一種：整理工具漏了、最近三分之一的會議裡又看到同一個行為（名稱一樣）的
        let useful = stored?.usefulTitles ?? []
        if let previous = stored?.decoded, !useful.isEmpty {
            let recent = Set(stats.suffix(max(4, stats.count / 3)).map(\.id))
            let recentBehaviours = Set(recent.flatMap { observations[$0] ?? [] }.map { $0.behaviour.lowercased() })
            func stillSeen(_ f: CoachingProfile.Finding) -> Bool {
                let t = f.title.lowercased()
                return recentBehaviours.contains { $0 == t || $0.contains(t) || t.contains($0) }
            }
            func keep(_ list: [CoachingProfile.Finding], _ old: [CoachingProfile.Finding]) -> [CoachingProfile.Finding] {
                let missing = old.filter { o in useful.contains(o.title) && !list.contains(where: { $0.title == o.title }) && stillSeen(o) }
                return missing.isEmpty ? list : Array((list + missing).prefix(3))
            }
            profile.strengths = keep(profile.strengths, previous.strengths)
            profile.weaknesses = keep(profile.weaknesses, previous.weaknesses)
        }
        try db.saveCoaching(CoachingRecord(personId: personId, profile: profile.jsonString(),
                                           meetingIds: Self.idsJSON(Set(stats.map(\.id))),
                                           language: language.rawValue, provider: provider.rawValue, model: AppSettings.stakeholderModel))
        log.info("coaching rebuilt from observations of \(observations.count) meetings")
    }

    /// 教練建議：自動的（會議整理完）只送還沒看過的會議、更新上一版；按「重新整理」從全部會議重寫
    private func coaching(_ job: Job, lane: JobLane) async throws {
        let provider = AppSettings.provider
        guard provider != .none else { return }
        let rebuild = job.payload.flatMap { try? JSONDecoder().decode(CoachingPayload.self, from: Data($0.utf8)) }?.rebuild ?? false
        guard let personId = try db.myPersonIds().sorted().first,
              let me = try db.peopleOverview().first(where: { $0.id == personId }) else { return }
        running[lane]?.provider = provider
        running[lane]?.stage = String(localized: "整理我的表現")
        let (stats, _) = try db.coachingStats(personId)
        guard stats.count >= 2 else { return }
        let stored = try db.coachingRecord(personId)
        // 從累積的觀察寫（CoachingObservations.swift）；關掉時照舊從上一版改寫
        if AppSettings.coachingFromObservations {
            try await coachingFromObservations(job, lane: lane, provider: provider, personId: personId, me: me, stats: stats, stored: stored, rebuild: rebuild)
            return
        }
        let existing = rebuild ? nil : stored?.decoded
        let done = existing == nil ? [] : (stored?.analyzedMeetings ?? [])
        // 新的會議全部送；更新時也帶最近幾場已經看過的會議，趨勢才比得出來
        let fresh = stats.filter { !done.contains($0.id) || $0.id == job.meetingId }
        guard !fresh.isEmpty else { return }
        let chosen = existing == nil ? stats : Array(Set(fresh.map(\.id) + stats.suffix(4).map(\.id))).compactMap { id in stats.first { $0.id == id } }
            .sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        // 材料：我說的每一句（加上前一句別人說的話）；太長時從最舊的會議開始截短
        var materials: [CoachingPrompt.MeetingMaterial] = []
        for s in chosen {
            let speakers = try db.speakers(s.id)
            let mine = Set(speakers.filter { $0.personId == personId }.map(\.idx))
            let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0.idx, $0.name) })
            let language = (try db.meeting(s.id))?.meetingLanguage ?? .en
            let segments = try db.segments(s.id)
            var lines: [String] = []
            var lastAdded = -1
            for (i, seg) in segments.enumerated() where seg.speaker.map(mine.contains) == true {
                if i > 0, i - 1 > lastAdded, let prev = Optional(segments[i - 1]), prev.speaker.map(mine.contains) != true {
                    let who = prev.speaker.map { names[$0] ?? language.defaultSpeaker($0) } ?? "?"
                    lines.append("  [\(TimeFormat.string(prev.start))] \(who): \(prev.text)")
                }
                lines.append("★ [\(TimeFormat.string(seg.start))] \(me.name): \(seg.text)")
                lastAdded = i
            }
            if !lines.isEmpty { materials.append(.init(stats: s, lines: lines)) }
        }
        func size() -> Int { materials.reduce(0) { $0 + $1.lines.reduce(0) { $0 + $1.count } } }
        let limit = AppSettings.stakeholderModel != AppSettings.model ? 150_000 : CoachingPrompt.characterLimit
        var i = 0
        while size() > limit && i < materials.count {
            // 每場最多留前 60 句；還是太長就從最舊的會議開始只留 20 句
            let keep = size() > limit * 2 ? 20 : 60
            if materials[i].lines.count > keep { materials[i].lines = Array(materials[i].lines.prefix(keep)) }
            i += 1
        }
        let language = AppSettings.defaultNotesLanguage ?? MeetingLanguage.interface
        let context = try db.stakeholderProfile(personId)
        let prompt = CoachingPrompt.prompt(me: me.name, role: context?.userRole ?? "", org: context?.userOrg.nonEmpty ?? me.group ?? "",
                                           summaries: Coaching.summaries(stats), meetings: materials,
                                           previous: stored?.decoded, rebuild: rebuild, rejected: stored?.rejectedTitles ?? [],
                                           useful: stored?.usefulTitles ?? [])
        let system = CoachingPrompt.system(language)
        let data = try await callLLM(lane) { onStart in
            try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: prompt,
                                             format: CoachingProfile.format, onStart: onStart)
        }
        guard isStillRunning(job) else { return }
        var decoded: CoachingProfile
        do { decoded = try JSONDecoder().decode(CoachingProfile.self, from: data) }
        catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
        // 少了強項、弱項（有些模型只回前面幾個欄位）：再要一次
        if decoded.strengths.isEmpty || decoded.weaknesses.isEmpty {
            log.info("coaching answer missing findings, asking again")
            let retry = prompt + "\n\nIMPORTANT: Return the COMPLETE JSON object with EVERY field: summary, strengths, weaknesses, trust, byKind, plan and changes. Each strength and weakness needs evidence objects {meetingId, time, quote}."  // l10n-skip
            if let again = try? await callLLM(lane, { onStart in
                try await LLMClient.generateJSON(provider: provider, model: AppSettings.stakeholderModel, system: system, prompt: retry,
                                                 format: CoachingProfile.format, onStart: onStart)
            }), let better = try? JSONDecoder().decode(CoachingProfile.self, from: again), !better.strengths.isEmpty {
                decoded = better
            }
        }
        let rejected = Set(stored?.rejectedTitles ?? [])
        var profile = decoded.validated(meetingIds: Set(stats.map(\.id)))
        profile.strengths.removeAll { rejected.contains($0.title) }
        profile.weaknesses.removeAll { rejected.contains($0.title) }
        // 「有用」的點：整理工具這次沒寫到就沿用上一版（一邊最多 3 點，有用的優先）
        let useful = stored?.usefulTitles ?? []
        if let previous = stored?.decoded, !useful.isEmpty {
            func keep(_ list: [CoachingProfile.Finding], _ old: [CoachingProfile.Finding]) -> [CoachingProfile.Finding] {
                let missing = old.filter { o in useful.contains(o.title) && !list.contains(where: { $0.title == o.title }) }
                guard !missing.isEmpty else { return list }
                let others = list.filter { !useful.contains($0.title) }
                let kept = list.filter { useful.contains($0.title) } + missing
                return Array((kept + others).prefix(3))
            }
            profile.strengths = keep(profile.strengths, previous.strengths)
            profile.weaknesses = keep(profile.weaknesses, previous.weaknesses)
        }
        try db.saveCoaching(CoachingRecord(personId: personId, profile: profile.jsonString(),
                                           meetingIds: Self.idsJSON(done.union(chosen.map(\.id))),
                                           language: language.rawValue, provider: provider.rawValue, model: AppSettings.stakeholderModel))
        log.info("coaching updated from \(materials.count) meetings")
    }

    /// 會議紀錄的圖（fork）：使用者按了才做，用人物分析的模型。
    /// suggest：建議可以畫哪些段落（不畫）；draw：照一個建議或使用者的描述畫一張；redraw：照使用者的意見改一張（之前的版本留著可以復原）
    private func diagrams(_ job: Job, lane: JobLane) async throws {
        let provider = AppSettings.provider
        guard provider != .none, let request = DiagramJob.decode(job.payload), let meeting = try db.meeting(job.meetingId),
              meeting.deletedAt == nil, let notes = meeting.decodedNotes, !notes.isEmpty else { return }
        running[lane]?.provider = provider
        running[lane]?.stage = request.mode == .suggest ? String(localized: "找可以畫成圖的地方") : String(localized: "畫圖")
        let language = meeting.notesOutputLanguage
        let material = Diagrams.material(meeting: meeting, notes: notes, segments: try db.segments(job.meetingId),
                                         speakers: Dictionary(uniqueKeysWithValues: try db.speakers(job.meetingId).map { ($0.idx, $0.name) }))
        let model = AppSettings.stakeholderModel
        let simplified = AppSettings.simplifiedChinese(for: language)
        let record = try db.diagramRecord(job.meetingId)
        switch request.mode {
        case .suggest:
            let prompt = Diagrams.suggestPrompt(material, existing: record?.diagrams.diagrams ?? [])
            let data = try await callLLM(lane) { onStart in
                try await LLMClient.generateJSON(provider: provider, model: model, system: Diagrams.suggestSystem(language), prompt: prompt,
                                                 format: Diagrams.suggestFormat, onStart: onStart)
            }
            guard isStillRunning(job) else { return }
            var list: [MeetingDiagrams.Suggestion]
            do { list = Diagrams.cleanSuggestions(try JSONDecoder().decode(MeetingDiagrams.Suggestions.self, from: data).suggestions) }
            catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
            if simplified { list = list.map { var s = $0; s.title = ChineseScript.toSimplified(s.title); s.why = ChineseScript.toSimplified(s.why); return s } }
            try db.updateDiagrams(job.meetingId) { r in
                // 使用者自己描述、還沒畫的留著；整理工具的建議換成新的
                r.suggestions = r.suggestions.filter { !$0.userRequest.isEmpty } + list
                r.suggested = true
                r.provider = provider.rawValue; r.model = model
            }
            log.info("diagram suggestions: \(list.count) for meeting \(job.meetingId)")
        case .draw, .redraw:
            let current = request.diagramId.flatMap { record?.diagram($0) }
            if request.mode == .redraw, current == nil { return }   // 圖已經被移除了
            let comments = (current?.comments ?? []) + [request.comment].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let ask = request.suggestion ?? current?.request
            let prompt = Diagrams.drawPrompt(material, request: ask, current: current, comments: comments)
            struct Answer: Decodable { var diagram: MeetingDiagrams.Diagram }
            func requestDiagram(_ prompt: String) async throws -> Answer? {
                let data = try await callLLM(lane) { onStart in
                    try await LLMClient.generateJSON(provider: provider, model: model, system: Diagrams.drawSystem(language), prompt: prompt,
                                                     format: Diagrams.drawFormat, onStart: onStart)
                }
                return try? JSONDecoder().decode(Answer.self, from: data)
            }
            // 格式不對時再問一次（用過的模型偶爾漏欄位、多包一層）
            var answer = try await requestDiagram(prompt)
            guard isStillRunning(job) else { return }
            if answer == nil {
                log.info("diagram answer did not decode, asking again for meeting \(job.meetingId)")
                answer = try await requestDiagram(prompt + "\n\nIMPORTANT: Return ONLY the JSON object {\"diagram\": {kind, title, caption, nodes, edges}} with every field of the schema on every node (id, ref, label, detail, shape, lane, focal, time) and edge (from, to, label, dashed). Use \"\" or false for anything empty.")  // l10n-skip
                guard isStillRunning(job) else { return }
            }
            guard let answer else { throw LLMError.badAnswer(String(localized: "整理工具回的圖格式不對，請再試一次") + provider.badOutputHint) }
            guard var drawn = Diagrams.cleanDiagram(answer.diagram) else {
                throw LLMError.badAnswer(String(localized: "整理工具給的圖少於兩個步驟，畫不出來"))
            }
            if simplified { drawn = MeetingDiagrams(diagrams: [drawn]).mappingText(ChineseScript.toSimplified).diagrams[0] }
            drawn.id = current?.id ?? Diagrams.newId()
            drawn.comments = comments
            drawn.request = ask
            drawn.notesKey = Diagrams.notesKey(notes)
            Diagrams.dropUnaskedFocal(&drawn)
            let drawnCopy = drawn
            try db.updateDiagrams(job.meetingId) { r in
                if let current, let k = r.diagrams.diagrams.firstIndex(where: { $0.id == current.id }) {
                    r.history[current.id, default: []].append(r.diagrams.diagrams[k])
                    r.history[current.id] = Array(r.history[current.id]!.suffix(10))
                    r.diagrams.diagrams[k] = drawnCopy
                } else {
                    r.diagrams.diagrams.append(drawnCopy)
                }
                if let used = request.suggestion { r.suggestions.removeAll { $0.id == used.id } }
                r.provider = provider.rawValue; r.model = model
            }
            log.info("diagram \(request.mode.rawValue): \(drawn.nodes.count) nodes for meeting \(job.meetingId)")
        }
    }

    /// 工作坊（fork）：使用者按了才做，用人物分析的模型。
    /// analyze：依準備的草稿、問題和逐字稿整理驗證結果、需求、RAID（使用者確認過的項目不動）；draftFromText：把貼上的文字整理成草稿流程
    private func workshop(_ job: Job, lane: JobLane) async throws {
        let provider = AppSettings.provider
        guard provider != .none, let request = WorkshopJob.decode(job.payload), let meeting = try db.meeting(job.meetingId),
              meeting.deletedAt == nil else { return }
        running[lane]?.provider = provider
        running[lane]?.stage = request.mode == .analyze ? String(localized: "整理工作坊")
            : request.mode == .draftFromDrawing ? String(localized: "讀你畫的流程圖") : String(localized: "把文字整理成流程")
        let language = meeting.notesOutputLanguage
        let model = AppSettings.stakeholderModel
        let simplified = AppSettings.simplifiedChinese(for: language)
        let record = try db.workshop(job.meetingId) ?? WorkshopRecord(plan: WorkshopPlan(), analysis: nil)
        switch request.mode {
        case .draftFromDrawing:
            // 讀不出結構的 PDF、圖片：整理工具看圖照抄（不改名稱、不補步驟）
            guard let file = request.file else { return }
            let images = DiagramImport.images(Paths.documentsDir.appendingPathComponent(file))
            guard !images.isEmpty else { throw LLMError.badAnswer(String(localized: "這個檔案看不到圖，請換成 PDF、PNG 或 JPEG")) }
            let text = request.text ?? ""
            let prompt = "The analyst's own process drawing" + (request.source.map { " (\($0))" } ?? "") + " is attached as an image."
                + (text.isEmpty ? "" : "\n\nText found in the file (use it for exact spelling):\n" + text)
                + "\n\nReturn the diagram exactly as drawn."
            struct Answer: Decodable { var diagram: MeetingDiagrams.Diagram }
            let data = try await callLLM(lane) { onStart in
                try await LLMClient.generateJSON(provider: provider, model: model, system: DiagramImport.drawingSystem(language), prompt: prompt,
                                                 format: Diagrams.drawFormat, images: images, onStart: onStart)
            }
            guard isStillRunning(job) else { return }
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
                throw LLMError.badAnswer(String(localized: "整理工具回的流程格式不對，請再試一次") + provider.badOutputHint)
            }
            let givenNodes = answer.diagram.nodes.count
            guard var drawn = Diagrams.cleanDiagram(answer.diagram, limits: DiagramImport.limits) else {
                throw LLMError.badAnswer(String(localized: "在圖裡找不到兩個以上的步驟。若是 draw.io 畫的，請直接讀進 .drawio 檔"))
            }
            drawn.id = "draft"
            drawn.nodes = drawn.nodes.map { var n = $0; n.time = ""; n.focal = false; return n }
            try db.updateWorkshop(job.meetingId) { r in
                var draft = WorkshopDraft(diagram: drawn)
                draft.source = String(localized: "你畫的圖，整理工具看圖照抄：") + (request.source ?? "")
                draft.text = Workshop.draftText(drawn)
                draft.dropped = max(0, givenNodes - drawn.nodes.count)
                draft.file = file
                Self.putDraft(&r.plan, draft, replacing: request.draftId)
                r.revised = []
                r.provider = provider.rawValue; r.model = model
            }
        case .draftFromText:
            let target = request.draftId.flatMap { d in record.plan.drafts.first { $0.id == d } }
            let text = request.text ?? target?.text ?? ""
            guard !text.isEmpty else { return }
            // 提意見重新畫：這一張以前的意見加上這次的；換成新的文字：從頭來
            let comments = (request.comment == nil ? [] : target?.comments ?? []) + [request.comment].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            var prompt = "Process description" + (request.source.map { " (\($0))" } ?? "") + ":\n\n" + text
            if let current = target?.diagram, current.nodes.count >= 2, !comments.isEmpty {
                var shown = current; shown.comments = []; shown.request = nil; shown.id = ""; shown.notesKey = ""
                prompt += "\n\nThe current draft (JSON):\n" + MeetingDiagrams(diagrams: [shown]).jsonString()
            }
            if !comments.isEmpty {
                prompt += "\n\nThe analyst's comments on the draft, oldest first; apply all of them:\n" + comments.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            }
            prompt += "\n\nReturn the draft diagram."
            struct Answer: Decodable { var diagram: MeetingDiagrams.Diagram }
            func ask(_ prompt: String) async throws -> Answer? {
                let data = try await callLLM(lane) { onStart in
                    try await LLMClient.generateJSON(provider: provider, model: model, system: Workshop.draftSystem(language), prompt: prompt,
                                                     format: Diagrams.drawFormat, onStart: onStart)
                }
                return try? JSONDecoder().decode(Answer.self, from: data)
            }
            var answer = try await ask(prompt)
            guard isStillRunning(job) else { return }
            if answer == nil {
                answer = try await ask(prompt + "\n\nIMPORTANT: Return ONLY the JSON object {\"diagram\": {kind, title, caption, direction, nodes, edges}} with every field of the schema on every node and edge.")  // l10n-skip
                guard isStillRunning(job) else { return }
            }
            guard let answer else { throw LLMError.badAnswer(String(localized: "整理工具回的流程格式不對，請再試一次") + provider.badOutputHint) }
            let givenNodes = answer.diagram.nodes.count
            guard var drawn = Diagrams.cleanDiagram(answer.diagram, limits: .workshop) else { throw LLMError.badAnswer(String(localized: "整理工具給的流程少於兩個步驟，畫不出來")) }
            let dropped = max(0, givenNodes - drawn.nodes.count)
            if simplified { drawn = MeetingDiagrams(diagrams: [drawn]).mappingText(ChineseScript.toSimplified).diagrams[0] }
            drawn.id = "draft"
            drawn.nodes = drawn.nodes.map { var n = $0; n.time = ""; n.focal = false; return n }
            try db.updateWorkshop(job.meetingId) { r in
                var draft = WorkshopDraft(diagram: drawn)
                draft.source = request.source ?? (target?.source.isEmpty == false && request.comment != nil ? target!.source : String(localized: "從文字整理"))
                draft.text = text
                draft.dropped = dropped
                draft.comments = comments
                // 提意見重新畫：原檔留著（已經不是原樣）；換成新的文字：原檔不再是這張草稿的來源
                if request.comment != nil { draft.file = target?.file ?? "" }
                Self.putDraft(&r.plan, draft, replacing: request.draftId)
                r.revised = []
                r.provider = provider.rawValue; r.model = model
            }
        case .analyze:
            let notes = meeting.decodedNotes
            let segments = try db.segments(job.meetingId)
            guard !segments.isEmpty || notes != nil else { return }
            let speakers = Dictionary(uniqueKeysWithValues: try db.speakers(job.meetingId).map { ($0.idx, $0.name) })
            let input = Workshop.analysisInput(meeting: meeting, plan: record.plan, notes: notes, segments: segments, speakers: speakers)
            let prompt = input.prompt
            let data = try await callLLM(lane) { onStart in
                try await LLMClient.generateJSON(provider: provider, model: model, system: Workshop.analysisSystem(language, purposes: record.plan.purposes),
                                                 prompt: prompt, format: Workshop.analysisFormat, onStart: onStart)
            }
            guard isStillRunning(job) else { return }
            let raw: Workshop.Raw
            do { raw = try JSONDecoder().decode(Workshop.Raw.self, from: data) }
            catch { throw LLMError.badAnswer(error.localizedDescription + provider.badOutputHint) }
            var counters = try db.workshopCounters(scope: Workshop.scopeFolder(meeting), excluding: job.meetingId)
            // 這場自己之前用過的編號也算進去（重新分析時新項目接在後面，不重複）
            for m in (record.analysis?.allMeta ?? []) {
                let parts = m.id.split(separator: "-")
                if parts.count == 2, let n = Int(parts[1]) { counters[String(parts[0]), default: 0] = max(counters[String(parts[0])] ?? 0, n) }
            }
            record.plan.questions.forEach { q in
                let parts = q.id.split(separator: "-")
                if parts.count == 2, let n = Int(parts[1]) { counters[String(parts[0]), default: 0] = max(counters[String(parts[0])] ?? 0, n) }
            }
            var analysis = Workshop.build(raw, plan: record.plan, previous: record.analysis, counters: &counters)
            analysis.basis = Workshop.basisKey(plan: record.plan, notes: notes)
            analysis.omitted = input.omitted
            // 原話在逐字稿裡找得到嗎：整理工具偶爾會把話記錯、合併幾句；找不到的標出來，不當成證據
            Workshop.verifyEvidence(&analysis, segments: segments, speakers: speakers, language: meeting.meetingLanguage)
            if simplified { analysis = WorkshopAnalysis.decode(ChineseScript.toSimplified(analysis.jsonString())) ?? analysis }
            try db.updateWorkshop(job.meetingId) { r in
                r.analysis = analysis
                r.provider = provider.rawValue; r.model = model
                // 版本 2：驗證結果變了就重算（使用者確認、改過的結果也算進去）
                r.revised = Workshop.reviseAll(r.plan, with: analysis.steps)
            }
            log.info("workshop analysed: \(analysis.allMeta.count) items for meeting \(job.meetingId)")
        }
    }

    /// 草稿放進準備：換掉 draftId 那一張（原檔換了就刪掉舊的），或加一張新的
    static func putDraft(_ plan: inout WorkshopPlan, _ draft: WorkshopDraft, replacing draftId: String?) {
        if let draftId, let old = plan.drafts.first(where: { $0.id == draftId }) {
            plan.replaceDraft(draftId) { $0 = WorkshopDraft(diagram: draft.diagram); $0.source = draft.source; $0.text = draft.text
                $0.comments = draft.comments; $0.dropped = draft.dropped; $0.file = draft.file; $0.exact = draft.exact }
            plan.deleteFileIfUnused(old.file)
        } else {
            _ = plan.addDraft(draft)
        }
    }

    private static func idsJSON(_ ids: Set<Int64>) -> String {
        (try? JSONEncoder().encode(ids.sorted())).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    // MARK: 壓縮（design §6.4）

    private func compress(_ job: Job, lane: JobLane) async throws {
        guard let meeting = try db.meeting(job.meetingId), meeting.hasAudio,
              meeting.audioURL.pathExtension.lowercased() == "wav" else { return }
        let output = Paths.audioDir.appendingPathComponent("\(job.meetingId).m4a")
        try? FileManager.default.removeItem(at: output)
        let source = AVURLAsset.precise(meeting.audioURL)
        guard let export = AVAssetExportSession(asset: source, presetName: AVAssetExportPresetAppleM4A)
        else { throw LLMError.failed(String(localized: "無法建立壓縮工作")) }
        running[lane]?.cancelAction = { export.cancelExport() }
        do { try await export.export(to: output, as: .m4a) } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        // 壓縮的時候工作被取消、會議被永久刪除了：不能留下沒有會議的 m4a（使用者以為錄音已經刪掉）
        guard isStillRunning(job) else {
            try? FileManager.default.removeItem(at: output)
            return
        }
        // 刪掉唯一的原始錄音之前，確認壓好的檔案長度對得上
        let (original, compressed) = (try await source.load(.duration).seconds, try await AVURLAsset.precise(output).load(.duration).seconds)
        guard compressed.isFinite, abs(compressed - original) <= max(1, original * 0.01) else {
            try? FileManager.default.removeItem(at: output)
            log.error("compress: length mismatch (\(Int(original))s → \(Int(compressed))s), keeping the original")
            throw LLMError.failed(String(localized: "無法建立壓縮工作"))
        }
        try db.setAudioFile(job.meetingId, output.lastPathComponent)
        do { try FileManager.default.removeItem(at: meeting.audioURL) } catch {
            log.error("compress: could not remove the original recording: \(error.logSummary, privacy: .public)")
        }
        onAudioReplaced?(job.meetingId)
    }

    // MARK: 整理（design §8）

    /// 回傳要不要發通知：草稿沒做（正式逐字稿已經好了）、正式版取代了草稿時不發
    private func summarize(_ job: Job, lane: JobLane, answers: [ReviewAnswer]?, draft: Bool = false, peopleOnly: Bool = false,
                           refine: (instruction: String, focus: String?)? = nil, review: Bool = false) async throws -> Bool {
        guard let meeting = try db.meeting(job.meetingId) else { return false }
        // 草稿（design §21.3）：正式逐字稿已經好了就不做（短的會議轉錄比較快）
        if try draft && !db.segments(job.meetingId).isEmpty { return false }
        let provider = AppSettings.provider
        guard provider != .none else {
            throw LLMError.notConfigured(AppSettings.needsProviderSetup
                ? String(localized: "還沒設定整理工具，請到設定選擇 Claude、Codex 或 API")
                : String(localized: "整理工具設定為「不整理」，請到設定改成 Claude、Codex 或 API"))
        }
        running[lane]?.provider = provider
        running[lane]?.stage = draft ? String(localized: "整理草稿") : review ? String(localized: "找不確定的地方")
            : answers == nil ? String(localized: "整理") : String(localized: "校稿")
        let segments = try db.segments(job.meetingId, kind: draft ? "live" : "final")
        guard !segments.isEmpty || !meeting.userNotes.isEmpty else { throw LLMError.failed(String(localized: "還沒有逐字稿，請先完成轉錄")) }
        let templates = try db.templates()
        let template = templates.first { $0.id == meeting.templateId } ?? templates.first { $0.id == "general" }
        let notesLanguage = meeting.notesOutputLanguage
        var definition = template?.definition(for: notesLanguage) ?? TemplateDefinition.decode("{}")
        // 只補上每個人的重點（design §66）：範本只要 people，整理完只換掉 people，其他段落不動
        if peopleOnly {
            guard meeting.decodedNotes != nil else { return false }
            definition = TemplateDefinition(description: definition.description, sections: ["people"], custom: [], instruction: definition.instruction)
        }
        // 再找不確定的地方（design §88）：範本不要任何段落，只剩待確認
        if review {
            guard meeting.decodedNotes != nil else { return false }
            definition = TemplateDefinition(description: definition.description, sections: [], custom: [], instruction: definition.instruction)
        }
        let asked = review ? try db.askedReviewQuestions(job.meetingId) : []
        let context = NotesContext(
            meeting: meeting, segments: segments,
            speakers: Dictionary(uniqueKeysWithValues: try db.speakers(job.meetingId).map { ($0.idx, $0.name) }),
            bookmarks: try db.bookmarks(job.meetingId), glossary: try glossaryTerms(),
            template: definition,
            documents: try db.documents(job.meetingId).map(DocumentText.init),
            screens: try db.screens(job.meetingId).map(ScreenText.init))
        let prompt: String
        if let refine {
            guard let notes = meeting.decodedNotes else { return false }
            prompt = NotesPrompt.refine(context, notes: notes, instruction: refine.instruction, focus: refine.focus)
        } else if let answers {
            guard let notes = meeting.decodedNotes else { return false }
            prompt = NotesPrompt.revise(context, notes: notes, answers: answers)
        } else if review, let notes = meeting.decodedNotes {
            prompt = NotesPrompt.moreReview(context, notes: notes, asked: asked)
        } else {
            prompt = NotesPrompt.summarize(context)
        }
        let system = NotesPrompt.system(notesLanguage, transcript: meeting.meetingLanguage, documents: !context.documents.isEmpty,
                                        screens: !context.screens.isEmpty)
        // 會議中的畫面的圖片本身（design §83.5、D188）：能看圖的整理工具才送，縮圖在背景做
        let screens = context.screens, language = meeting.meetingLanguage
        let images = provider.sendsScreenImages && !screens.isEmpty
            ? await Task.detached(priority: .userInitiated) { ScreenPrompt.images(screens, language: language) }.value : []
        var notes = try await callLLM(lane) { onStart in
            try await LLMClient.generate(provider: provider, model: AppSettings.model, system: system, prompt: prompt, images: images, onStart: onStart)
        }
        guard isStillRunning(job) else { return false }
        // 中文會議用簡體時，整理完才轉（提示詞照舊，design §47.2、D154）
        let simplified = AppSettings.simplifiedChinese(for: notesLanguage)
        if simplified { notes = notes.simplified() }
        /// 存紀錄：整理的期間改了說話者的名字時，整理工具寫的還是開始時的名字，先換成現在的（upstream design §21.6、D296）。
        /// 讀名字和存紀錄在同一個交易裡，中間不會又被改名。save 拿到交易和換好的紀錄
        let meetingId = job.meetingId
        func saving<T>(_ save: (Database, MeetingNotes) throws -> T) throws -> T {
            try db.pool.write { d in
                let names = Dictionary(uniqueKeysWithValues: try SpeakerName.filter(Column("meeting_id") == meetingId).fetchAll(d).map { ($0.idx, $0.name) })
                let now = try Segment.filter(Column("meeting_id") == meetingId && Column("kind") == (draft ? "live" : "final")).order(Column("seq")).fetchAll(d)
                let renamed = context.renamedSpeakers(now: names, segments: now, simplified: simplified)
                var written = notes
                // 修正期間被確認、略過的題目別又跑回來（前一批還在修正時又送出，upstream GitHub #41）：整理工具照開始時的紀錄回，換名字之前比
                if answers != nil, let start = meeting.decodedNotes, let current = try Meeting.fetchOne(d, key: meetingId)?.decodedNotes {
                    written.dropReviewItems(resolvedBetween: start, and: current, renamed: renamed, speakers: context.speakerNames(now: names),
                                            simplified: simplified, isDefaultName: AppDatabase.isDefaultSpeakerName)
                }
                return try save(d, written.replacingSpeakerNames(renamed, simplified: simplified, isDefaultName: AppDatabase.isDefaultSpeakerName))
            }
        }
        if peopleOnly {
            // 整理的期間紀錄可能被改過：用現在的紀錄，只換掉 people
            try saving { d, notes in
                guard var current = try Meeting.fetchOne(d, key: meetingId)?.decodedNotes else { return }
                current.people = notes.people
                try AppDatabase.saveNotes(d, meetingId, notes: current, by: nil, reason: String(localized: "補上每個人的重點"), source: .edit)
            }
            return false
        }
        if review {
            // 去掉空的、問過的（同一題只留一次），接在現在的紀錄後面；其他段落不動。問過的題目寫的是開始時的名字，換名字之前比；
            // 簡體時名字可能是繁體，轉過再比
            var seen = Set((simplified ? asked.map(ChineseScript.toSimplified) : asked).map(MeetingNotes.questionKey))
            let isNew = notes.reviewItems.map { item in
                let key = MeetingNotes.questionKey(item.question)
                return !key.isEmpty && seen.insert(key).inserted
            }
            try saving { d, notes in
                let found = zip(notes.reviewItems, isNew).filter(\.1).map(\.0)
                guard !found.isEmpty, var current = try Meeting.fetchOne(d, key: meetingId)?.decodedNotes else { return }
                current.reviewItems += found
                try AppDatabase.saveNotes(d, meetingId, notes: current, by: nil, reason: String(localized: "再找不確定的地方"), source: .edit)
            }
            onMoreReview?(job.meetingId, isNew.count { $0 })
            return false
        }
        if draft {
            return try saving { d, notes in
                // 整理草稿的期間正式逐字稿好了、或已經有會議紀錄：丟掉草稿
                guard try Segment.filter(Column("meeting_id") == meetingId && Column("kind") == "final").fetchCount(d) == 0,
                      try Meeting.fetchOne(d, key: meetingId)?.notes == nil else { return false }
                try AppDatabase.saveNotes(d, meetingId, notes: notes, by: provider.rawValue, reason: String(localized: "草稿"), source: .draft, template: template?.id)
                return true
            }
        }
        let hadDraft = try db.meeting(job.meetingId)?.notesDraft ?? 0
        let replacedEdited = try saving { d, notes in
            try AppDatabase.saveNotes(d, meetingId, notes: notes, by: provider.rawValue,
                             reason: refine != nil ? String(localized: "依提示修正") : answers == nil ? String(localized: "重新整理") : String(localized: "校稿"),
                             source: answers == nil ? .generated : .revised, template: template?.id)
        }
        if replacedEdited { onEditedDraftReplaced?(job.meetingId) }
        // 正式的會議紀錄好了（整理、重新整理、校稿都算）：更新這場會議裡每個人的利害關係人分析
        //（輔助線，不擋別的工作）。這場會議就算分析過也重送，用最新的紀錄和名字
        // 知識層：先排抽事實，與會者分析會等它抽完（claimNext）
        if AppSettings.summarizerReady, try db.enqueueKnowledge(job.meetingId) { wake() }
        if AppSettings.summarizerReady, try db.enqueueStakeholderRefresh(job.meetingId) { wake() }
        // 我的表現：我在這場會議，教練建議也更新（同樣等會議紀錄定下來）
        if AppSettings.summarizerReady, try db.enqueueCoachingRefresh(job.meetingId) { wake() }
        // 整理完有標題了，照資料夾的條件放（design §72）
        if let folder = try db.autoFile(job.meetingId) { onOrganized?(job.meetingId, folder) }
        return answers != nil || hadDraft == 0
    }
}

/// 從網址匯入的下載工作（R156.7、design §131.5）：下載聲音、確認讀得了，接上這場會議再排轉錄
extension JobRunner {
    func download(_ job: Job, lane: JobLane) async throws {
        let payload = try JSONDecoder().decode(MediaImport.Payload.self, from: Data((job.payload ?? "{}").utf8))
        guard let url = URL(string: payload.url) else { throw MediaImport.Failure.message(String(localized: "網址不對，沒辦法下載")) }
        // 撤回同意後（R156.3）：排著的、重開 app 再排的都不下載
        guard AppSettings.mediaImportConsented else { throw MediaImport.Failure.message(MediaImport.withdrawnMessage) }
        let meetingId = job.meetingId
        log.info("download \(job.id ?? 0) from \(MediaLink.siteName(url), privacy: .public)")
        // 側欄、會議頁顯示「下載中 45%」（同轉錄的進度）；「下載」的英文是按鈕的 Download，這裡要 Downloading
        running[lane]?.stage = MeetingLanguage.ui(zh: "下載", en: "Downloading")
        running[lane]?.progress = 0   // 一開始就顯示「下載中 0%」（yt-dlp 讀網頁的幾秒還沒有進度）
        let work = try Paths.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: work) }

        // 整段（裝、檢查 yt-dlp，下載，更新後再試）放在一個 Task：按「取消」停在哪一步都有用（design §131.5）
        let fetch = Task { @MainActor in
            payload.direct ? try await self.downloadDirect(url, into: work, lane: lane)
                           : try await self.downloadFromSite(url, job: job, into: work, lane: lane)
        }
        running[lane]?.cancelAction = { fetch.cancel() }
        let file = try await fetch.value
        guard isStillRunning(job) else { return }
        guard await MediaImport.isReadable(file) else {
            throw MediaImport.Failure.message(String(localized: "這個網址沒有拾音讀得了的聲音格式"))
        }
        guard isStillRunning(job), let meeting = try db.meeting(meetingId) else { return }
        let ext = file.pathExtension.lowercased().isEmpty ? "m4a" : file.pathExtension.lowercased()
        let filename = "\(meetingId).\(ext)"
        try Paths.ensureDirectories()
        let target = Paths.audioDir.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        try db.setAudioFile(meetingId, filename)
        try db.enqueue(meetingId, kind: .transcribe)
        UsageStats.shared.imported()
        onAudioReplaced?(meeting.id!)
        wake()
    }

    /// 網站：先確定 yt-dlp 在、夠新，再下載；可能是 yt-dlp 太舊的錯誤強制檢查一次新版，有新版就換上再試（design §131.3）
    private func downloadFromSite(_ url: URL, job: Job, into work: URL, lane: JobLane) async throws -> URL {
        do {
            try await MediaTool.ensureReady()
        } catch {
            throw MediaImport.Failure.message(MediaTool.describe(error))
        }
        try Task.checkCancellation()
        do {
            return try await downloadWithTool(url, into: work, lane: lane)
        } catch let failure as MediaTool.ToolFailure where failure.retryable && isStillRunning(job) {
            guard (try? await MediaTool.ensureReady(force: true)) == true else { throw failure }
            try Task.checkCancellation()
            log.info("download \(job.id ?? 0): retry with updated yt-dlp")
            return try await downloadWithTool(url, into: work, lane: lane)
        }
    }

    /// 直接的音檔、影片連結：URLSession 下載（不用 yt-dlp）
    private func downloadDirect(_ url: URL, into work: URL, lane: JobLane) async throws -> URL {
        let ext = url.pathExtension.lowercased()
        let file = work.appendingPathComponent("media.\(ext.isEmpty ? "m4a" : ext)")
        let progress = progressReporter(lane)
        let response: FileDownloader.Response
        do {
            response = try await FileDownloader(destination: file) { received, total in
                if total > 0 { progress(Double(received) / Double(total)) }
            }.run(url)
        } catch {
            throw MediaImport.Failure.message(MediaTool.describe(error))
        }
        guard (200..<300).contains(response.status) else {
            throw MediaImport.Failure.message(response.status == 404 || response.status == 410
                                              ? String(localized: "找不到這個檔案（網址可能失效了）")
                                              : String(localized: "下載失敗（HTTP \(response.status)）"))
        }
        if let type = response.mimeType, type.hasPrefix("text/") {
            throw MediaImport.Failure.message(String(localized: "這個網址是網頁，不是音檔或影片"))
        }
        return file
    }

    /// yt-dlp 只下載聲音，標準輸出一行一行讀進度和檔案（design §131.5）。取消呼叫的 Task 就結束程序（Subprocess）
    private func downloadWithTool(_ url: URL, into work: URL, lane: JobLane) async throws -> URL {
        let path = OSAllocatedUnfairLock<String?>(initialState: nil)
        let progress = progressReporter(lane)
        let result = try await Subprocess(MediaTool.executable, MediaTool.downloadArguments(url, into: work))
            .run(timeout: 6 * 3600) { line in
                switch MediaTool.parseLine(line) {
                case .progress(let value)?: progress(value)
                case .file(let file)?: path.withLock { $0 = file }
                case nil: break
                }
            }
        guard result.succeeded else { throw MediaTool.failure(result.stderr) }
        // 沒印出路徑時（舊版 yt-dlp），找暫存資料夾裡的 media.*
        if let file = path.withLock({ $0 }), FileManager.default.fileExists(atPath: file) { return URL(fileURLWithPath: file) }
        if let file = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent.hasPrefix("media.") && $0.pathExtension != "part" }) { return file }
        throw MediaImport.Failure.message(String(localized: "下載失敗：找不到下載的檔案"))
    }

    /// 背景回呼的進度：整數百分比變了才回主執行緒（URLSession、yt-dlp 的回呼比 1% 密得多，design §131.5）
    private func progressReporter(_ lane: JobLane) -> @Sendable (Double) -> Void {
        let last = OSAllocatedUnfairLock(initialState: -1)
        return { [weak self] value in
            let percent = Int(value * 100)
            guard last.withLock({ old in
                guard old != percent else { return false }
                old = percent
                return true
            }) else { return }
            Task { @MainActor in self?.setProgress(value, lane: lane) }
        }
    }
}
