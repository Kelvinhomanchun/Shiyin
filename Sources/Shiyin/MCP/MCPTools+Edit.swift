import Foundation

/// 本地 MCP 的修改、刪除工具（upstream design §133.2、R158）：使用者在設定允許後才叫得到（MCPAccess，檢查在 MCPTools.run）。
/// 寫入都經過 AppDatabase 原本的函式（版本、搜尋索引照舊）；沒改到東西時回 No changes、不寫入。
/// KelNote：資料夾照名字（「客戶/案子」，FolderPath），沒有共用資料夾；改了待辦的文字時「完成了」跟著搬
extension MCPTools {
    // MARK: tools/list

    static func editDefinitions(meetingId: [String: Any],
                                tool: (String, String, String, [String: Any], [String]) -> [String: Any]) -> [[String: Any]] {
        let permission = "Needs the user's permission in KelNote's settings."
        return [
            tool("update_meeting_notes", "Change meeting notes",
                 "Change sections of a meeting's AI notes. First read them with get_meeting_notes(format: \"json\"), then send only the sections to change, in the same JSON shape; sections you leave out stay as they are, and [] empties a section. To resolve open review questions (reviewItems), fix the notes and leave those questions out of reviewItems. The previous version stays in KelNote's version history. \(permission)",
                 ["meeting_id": meetingId,
                  "notes": ["type": "object",
                            "description": "Only the sections to change: title, summary, decisions, actionItems, openQuestions, topics, custom, reviewItems, people (same shape as get_meeting_notes format json)."] as [String: Any]],
                 ["meeting_id", "notes"]),
            tool("update_meeting_info", "Change meeting details",
                 "Change a meeting's title, date, participants or folder; leave out what stays the same. \(permission)",
                 ["meeting_id": meetingId,
                  "title": ["type": "string", "description": "New title."] as [String: Any],
                  "date": ["type": "string", "description": "Meeting date, like 2026-11-05."] as [String: Any],
                  "participants": ["type": "array", "items": ["type": "string"], "description": "Participant names; an empty list clears them."] as [String: Any],
                  "folder": ["type": ["string", "null"], "description": "Folder name as in list_meetings: an account like HKJC, or account/project like HKJC/WPP QE Prep (a project name alone works if only one account has it). null takes the meeting out of its folder."] as [String: Any]],
                 ["meeting_id"]),
            tool("rename_speaker", "Rename a speaker",
                 "Rename a speaker in a meeting, the same as renaming in KelNote: the transcript and the notes use the new name, and KelNote learns the voice if voice recognition is on. For someone who is in other meetings, use exactly the name shown there (list_meetings speakers); a new spelling makes KelNote treat them as a new person. \(permission)",
                 ["meeting_id": meetingId,
                  "speaker": ["type": ["integer", "string"], "description": "Speaker number, or the name shown now (as in list_meetings or get_transcript)."] as [String: Any],
                  "name": ["type": "string", "description": "The speaker's new name."] as [String: Any]],
                 ["meeting_id", "speaker", "name"]),
            tool("replace_text", "Replace text",
                 "Replace text everywhere in a meeting's transcript and notes, the same as KelNote's Replace, to fix misheard words or names. Matching is exact and case-sensitive. \(permission)",
                 ["meeting_id": meetingId,
                  "find": ["type": "string", "description": "The exact text to replace."] as [String: Any],
                  "replace": ["type": "string", "description": "The new text (can be empty)."] as [String: Any]],
                 ["meeting_id", "find", "replace"]),
            tool("delete_meeting", "Delete a meeting",
                 "Move a meeting to KelNote's trash; the user can restore it within 30 days. Only works if the user allowed deleting in KelNote's settings. Always confirm with the user first.",
                 ["meeting_id": meetingId], ["meeting_id"]),
        ]
    }

    // MARK: 共用

    /// 要改的會議：找得到（同讀的工具），而且沒有排隊、進行中會整份換掉紀錄或逐字稿的工作（轉錄、整理、依回答修正）。
    /// KelNote 整理完會排的分析、圖、教練這些不改紀錄的背景工作不擋（AppModel.jobsThatKeepNotes 去掉 revise）
    static let jobsThatAllowEdits: Set<JobKind> = [.compress, .correct, .nameSpeakers, .clean, .stakeholders, .coaching, .diagrams]

    private static func editable(_ args: [String: Any], _ db: AppDatabase) throws -> Meeting {
        let m = try meeting(args, db)
        if try db.hasActiveJobs(m.id ?? 0, except: jobsThatAllowEdits) {
            throw ArgumentError("Meeting \(m.id ?? 0) is still being transcribed or summarized in KelNote. Try again after it finishes.")
        }
        return m
    }

    private static func changed(_ text: String) -> Result { Result(text: text + "\n", isError: false, changed: true) }
    private static func unchanged(_ text: String) -> Result { Result(text: text + "\n", isError: false) }

    // MARK: update_meeting_notes

    static let notesSections = ["title", "summary", "decisions", "actionItems", "openQuestions", "topics", "custom", "reviewItems", "people"]

    private static let itemShape = #"an object like {"text": "…", "time": "05:20"}"#
    private static let shapes: [String: String] = [
        "actionItems": #"an object like {"owner": "…", "task": "…", "due": "…", "time": "05:20"}"#,
        "topics": #"an object like {"title": "…", "start": "05:20", "points": [{"text": "…", "time": "05:20"}]}"#,
        "custom": #"an object like {"title": "…", "items": [{"text": "…", "time": "05:20"}]}"#,
        "reviewItems": #"an object like {"question": "…", "time": "05:20", "yesNo": false}"#,
        "people": #"an object like {"name": "…", "points": [{"text": "…", "time": "05:20"}]}"#,
    ]

    static func updateMeetingNotes(_ args: [String: Any], _ db: AppDatabase) throws -> Result {
        let m = try editable(args, db)
        let id = m.id ?? 0
        guard let given = args["notes"] as? [String: Any] else {
            throw ArgumentError(#"notes is required: an object with only the sections to change, like {"actionItems": [...]}. Read the current notes with get_meeting_notes(meeting_id: "# + "\(id), format: \"json\").")
        }
        for key in given.keys.sorted() where !notesSections.contains(key) {
            throw ArgumentError("Unknown notes section \"\(key)\". Sections: \(notesSections.joined(separator: ", ")).")
        }
        for section in notesSections { if let value = given[section] { try checkSection(section, value) } }
        let current = m.decodedNotes ?? MeetingNotes()
        var object = (try JSONSerialization.jsonObject(with: Data(current.jsonString().utf8)) as? [String: Any]) ?? [:]
        for (key, value) in given { object[key] = value }
        let updated = try JSONDecoder().decode(MeetingNotes.self, from: JSONSerialization.data(withJSONObject: object))
        let differs: [String: Bool] = [
            "title": current.title != updated.title, "summary": current.summary != updated.summary,
            "decisions": current.decisions != updated.decisions, "actionItems": current.actionItems != updated.actionItems,
            "openQuestions": current.openQuestions != updated.openQuestions, "topics": current.topics != updated.topics,
            "custom": current.custom != updated.custom, "reviewItems": current.reviewItems != updated.reviewItems,
            "people": current.people != updated.people,
        ]
        let sections = notesSections.filter { differs[$0] == true }
        guard !sections.isEmpty else { return unchanged("No changes: the notes of meeting \(id) already look like that.") }
        try db.saveNotes(id, notes: updated, by: nil, reason: String(localized: "AI 工具修改"))
        if differs["actionItems"] == true { try carryActionDone(id, from: current.actionItems, to: updated.actionItems, db) }
        return changed("Saved the notes of meeting \(id): \(sections.joined(separator: ", ")). The previous version is kept in KelNote's version history.")
    }

    /// KelNote 的「完成了」記在紀錄外面、照事項的文字（ActionDone）：AI 改了某一條的文字時，同一個位置、同一個負責人的
    /// 新文字也算完成（同 app 裡改待辦，ObjectEdits.editActionItem）。只動完成了、而且新的文字還沒有記錄的
    private static func carryActionDone(_ id: Int64, from old: [MeetingNotes.ActionItem], to new: [MeetingNotes.ActionItem],
                                        _ db: AppDatabase) throws {
        let done = try db.doneActionItems()
        let newTasks = Set(new.map(\.task))
        for (i, before) in old.enumerated() where new.indices.contains(i) && done.contains(ActionDone.key(id, before.task)) {
            let after = new[i]
            guard after.task != before.task, after.owner == before.owner, !newTasks.contains(before.task),
                  !done.contains(ActionDone.key(id, after.task)) else { continue }
            try db.setActionDone(id, task: before.task, done: false)
            try db.setActionDone(id, task: after.task, done: true)
        }
    }

    /// 一個段落的格式：型別不對、少了必填的欄位就丟出「路徑 must be 樣子」（第一個錯就停）
    private static func checkSection(_ section: String, _ value: Any) throws {
        if section == "title" {
            guard value is String else { throw ArgumentError("title must be a string.") }
            return
        }
        guard let list = value as? [Any] else { throw ArgumentError("\(section) must be a list.") }
        for (i, element) in list.enumerated() {
            let path = "\(section)[\(i)]"
            let o = element as? [String: Any]
            let shape = shapes[section] ?? itemShape
            switch section {
            case "actionItems":
                guard let o, filled(o["task"]), optional(o["owner"]), optional(o["due"]), optional(o["time"]) else { throw shapeError(path, shape) }
            case "reviewItems":
                guard let o, filled(o["question"]), optional(o["time"]), o["yesNo"] == nil || isBool(o["yesNo"]) else { throw shapeError(path, shape) }
            case "topics", "custom", "people":
                let (titleKey, listKey) = section == "topics" ? ("title", "points") : section == "custom" ? ("title", "items") : ("name", "points")
                guard let o, filled(o[titleKey]), section != "topics" || optional(o["start"]), let points = o[listKey] as? [Any] else {
                    throw shapeError(path, shape)
                }
                for (j, point) in points.enumerated() { try checkItem(point, "\(path).\(listKey)[\(j)]") }
            default:
                try checkItem(element, path)
            }
        }
    }

    private static func checkItem(_ value: Any, _ path: String) throws {
        guard let o = value as? [String: Any], filled(o["text"]), optional(o["time"]) else { throw shapeError(path, itemShape) }
    }

    private static func shapeError(_ path: String, _ shape: String) -> ArgumentError { ArgumentError("\(path) must be \(shape).") }
    /// 必填的字串：有值、不是空白
    private static func filled(_ value: Any?) -> Bool { (value as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false }
    /// 選填的字串：沒給，或是字串（null 也不行）
    private static func optional(_ value: Any?) -> Bool { value == nil || value is String }
    /// JSON 的 true、false（不是數字）
    private static func isBool(_ value: Any?) -> Bool { (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

    // MARK: update_meeting_info

    static func updateMeetingInfo(_ args: [String: Any], _ db: AppDatabase) throws -> Result {
        let m = try editable(args, db)
        let id = m.id ?? 0
        let given = { (key: String) in args[key] != nil && !(args[key] is NSNull) }
        guard given("title") || given("date") || given("participants") || args["folder"] != nil else {
            throw ArgumentError("Give at least one of title, date, participants or folder.")
        }
        // 標題：沒給或跟顯示的一樣就留原本的值（不鎖標題，同會議資訊的表單）
        var title = m.title
        if given("title") {
            guard let t = text(args["title"]) else { throw ArgumentError("title can't be empty.") }
            if t != m.displayTitle { title = t }
        }
        var date = m.meetingDate
        if given("date") {
            // 真的日期：解析再轉回來要一樣（DateFormatter 會把 2026-02-30 寬鬆地當成 3 月 2 日）
            guard let d = text(args["date"]), d.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil, DateText.date(d).map(DateText.string) == d else {
                throw ArgumentError("date must be a date like 2026-11-05.")
            }
            date = d
        }
        var participants = m.participants
        if given("participants") {
            var names: [String]
            if let list = args["participants"] as? [Any] {
                guard list.allSatisfy({ $0 is String }) else { throw ArgumentError("participants must be a list of names.") }
                names = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else if let single = args["participants"] as? String {
                var parsed = m
                parsed.participants = single
                names = parsed.participantList
            } else {
                throw ArgumentError("participants must be a list of names.")
            }
            // 分隔照介面語言（同「編輯會議資訊」預先填的，MeetingDetailView）：英文介面是「, 」
            if names != m.participantList { participants = names.joined(separator: String(localized: "、")) }
        }
        var folder = m.folder
        if args["folder"] != nil { folder = try folderName(text(args["folder"]), db) }
        var fields: [String] = []
        if title != m.title { fields.append("title") }
        if date != m.meetingDate { fields.append("date") }
        if participants != m.participants { fields.append("participants") }
        if folder != m.folder { fields.append("folder") }
        guard !fields.isEmpty else { return unchanged("No changes: meeting \(id) already has these details.") }
        if title != m.title || date != m.meetingDate || participants != m.participants {
            // 沒改的不寫：KelNote 同時在整理時，剛取好的標題不會被這裡讀到的舊的蓋掉（upstream）
            try db.updateInfo(id, title: title == m.title ? nil : title, date: date == m.meetingDate ? nil : date,
                              participants: participants == m.participants ? nil : participants)
        }
        if folder != m.folder { try db.setFolder([id], folder: folder) }
        return changed("Updated meeting \(id): \(fields.joined(separator: ", ")).")
    }

    /// 資料夾參數（KelNote：資料夾就是名字，子資料夾存成「客戶/案子」）。nil（null、空的）是不放資料夾。
    /// 先找完全一樣的，再找分隔前後有空白的「客戶 / 案子」，再找只有案子名稱的（只能一個）。
    /// 只認現有的資料夾：AI 不會因為打錯字就建出新的資料夾
    private static func folderName(_ text: String?, _ db: AppDatabase) throws -> String {
        guard let text else { return "" }
        let all = try existingFolders(db)
        if all.contains(text) { return text }
        let parts = text.split(separator: FolderPath.separator, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let joined = parts.joined(separator: String(FolderPath.separator))
        if all.contains(joined) { return joined }
        let named = all.filter { FolderPath.project($0) == text }
        if named.count == 1 { return named[0] }
        if named.isEmpty {
            throw ArgumentError("Folder \"\(text)\" not found. Folders: \(all.isEmpty ? "(none)" : folderList(all)). Ask the user to create a new folder in KelNote.")
        }
        throw ArgumentError("There are \(named.count) folders named \"\(text)\". Use the full name: \(folderList(named)).")
    }

    /// 現有的資料夾：資料夾表、會議用到的、自動加入條件的，加上子資料夾的上層（同側欄，AppModel.folders）
    private static func existingFolders(_ db: AppDatabase) throws -> [String] {
        var names = Set(try db.folderNames())
        names.formUnion(try db.pool.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT folder FROM meetings WHERE folder <> '' AND deleted_at IS NULL")
        })
        names.formUnion(try db.folderRules().map(\.folder))
        for name in names where FolderPath.isSub(name) { names.insert(FolderPath.account(name)) }
        return names.filter { !$0.isEmpty }.sorted()
    }

    /// 訊息裡列資料夾的順序：照 Unicode 碼位，不跟系統語言（upstream 6df2dd8d）
    private static func folderList(_ names: [String]) -> String {
        names.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }.joined(separator: ", ")
    }

    // MARK: rename_speaker

    static func renameSpeaker(_ args: [String: Any], _ db: AppDatabase) throws -> Result {
        let m = try editable(args, db)
        let id = m.id ?? 0
        let stored = try speakerTable(db, id)
        let numbers = Set(stored.keys).union(try db.segments(id).compactMap(\.speaker)).sorted()
        let shown = numbers.map { ($0, speakerName(stored[$0] ?? "", idx: $0, m)) }
        let raw = args["speaker"]
        let wanted = (raw as? NSNumber).map { "\($0.intValue)" } ?? text(raw) ?? ""
        guard let target = shown.first(where: { "\($0.0)" == wanted }) ?? shown.first(where: { $0.1 == wanted }) else {
            guard !shown.isEmpty else { throw ArgumentError("Meeting \(id) has no speakers yet.") }
            throw ArgumentError("Meeting \(id) has no speaker \"\(wanted)\". Speakers: \(shown.map { "\($0.1) (\($0.0))" }.joined(separator: ", ")).")
        }
        guard let name = text(args["name"]) else { throw ArgumentError("name is required: the speaker's new name.") }
        guard name != target.1 else { return unchanged("No changes: speaker \(target.0) is already \(name).") }
        try db.renameSpeakerEverywhere(id, idx: target.0, name: name, old: target.1)
        // 說話者對到人：這場會議的與會者分析要重做（同 app 的改名，AppModel.renameSpeaker）；KelNote 開著時工作佇列會拿去跑。
        // 沒有整理工具就不排（app 那邊是 summarizerReady；這裡不碰鑰匙圈，只看有沒有選整理工具）
        if AppSettings.provider != .none { _ = try db.enqueueStakeholderRefresh(id) }
        return changed("Renamed \(target.1) to \(name) in meeting \(id), in the transcript and the notes.")
    }

    // MARK: replace_text

    static func replaceText(_ args: [String: Any], _ db: AppDatabase) throws -> Result {
        let m = try editable(args, db)
        let id = m.id ?? 0
        guard let find = args["find"] as? String, !find.isEmpty else {
            throw ArgumentError("find is required: the exact text to replace (case-sensitive).")
        }
        guard let replacement = args["replace"] as? String else { throw ArgumentError("replace is required: the new text (can be empty).") }
        let result = try db.replace(id, find: find, with: replacement)
        var parts: [String] = []
        if result.segmentsChanged > 0 { parts.append(count(result.segmentsChanged, "transcript line", "transcript lines")) }
        if result.notesChanged { parts.append("the notes") }
        guard !parts.isEmpty else { return unchanged("\"\(find)\" isn't in meeting \(id)'s transcript or notes (matching is case-sensitive).") }
        return changed("Replaced \"\(find)\" with \"\(replacement)\" in meeting \(id): \(parts.joined(separator: " and ")).")
    }

    // MARK: delete_meeting

    static func deleteMeeting(_ args: [String: Any], _ db: AppDatabase) throws -> Result {
        let m = try editable(args, db)
        let id = m.id ?? 0
        // 同 app 的移到垃圾桶：這場還在排、在跑的背景工作（分析、圖…）一起取消
        _ = try db.cancelJobs(id)
        try db.setTrashed(id, true)
        return changed("Moved meeting \(id) (\(m.displayTitle)) to KelNote's trash. The user can restore it there within 30 days.")
    }
}
