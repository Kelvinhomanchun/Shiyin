import Foundation
import GRDB

// 知識層（fork，2026-12-23 設計文件「Stakeholder analysis review and knowledge layer design」）
//
// Layer 0：會議、逐字稿（本來就有，不動）
// Layer 1：語意層 kg_entities + kg_aliases：人、組織、案子、主題、系統，一個正式名稱和別名（「JC」「賽馬會」→ HKJC）
// Layer 2：知識層 kg_facts + kg_evidence：一條一條的事實（誰對什麼的立場、承諾、顧慮、角色、關係…），有日期、原話出處、
//          什麼時候開始成立、什麼時候被新的取代；永遠不刪、不整份重寫（避免一直改寫摘要越改越失真）
//
// 每場會議抽一次（JobKind.knowledge，一場一次 AI，所有與會者一起），照會議日期的順序；抽出來的事實跟已有的比對後
// 才寫進去：新的、加強（多一個出處）、更新／矛盾（舊的那條寫上 valid_until，不刪）。

// MARK: 資料

struct KGEntity: SnakeCaseRecord, Identifiable, Hashable {
    static let databaseTableName = "kg_entities"
    var id: Int64?
    var kind: String
    var name: String
    var definition: String = ""
    var personId: Int64?
    var folder: String = ""
    var createdAt: String = Clock.now()

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    static let kinds = ["person", "organization", "project", "topic", "system"]
}

struct KGFact: SnakeCaseRecord, Identifiable, Hashable {
    static let databaseTableName = "kg_facts"
    var id: Int64?
    var subjectId: Int64
    var kind: String
    var objectId: Int64?
    var statement: String
    var value: String = ""
    var certainty: String = "observed"
    var folder: String = ""
    var meetingId: Int64?
    var validFrom: String
    var validUntil: String?
    var supersededBy: Int64?
    var seenCount: Int = 1
    var lastSeen: String
    var createdAt: String = Clock.now()

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    static let kinds = ["role", "goal", "stance", "concern", "commitment", "decision", "relationship", "preference", "trait", "reading"]
}

/// 一場會議抽出來的（AI 回的 JSON）
struct KnowledgeExtraction: Codable {
    struct Entity: Codable { var kind: String; var name: String; var aliases: [String]; var definition: String }
    struct Evidence: Codable { var time: String; var quote: String }
    struct Fact: Codable {
        var subject: String
        var kind: String
        var about: String
        var statement: String
        var value: String
        var certainty: String
        var evidence: [Evidence]
        /// 跟已有的哪一條有關（提示裡的 F 編號）；new / same / updates / contradicts
        var relation: String
        var existing: Int64?
    }
    var entities: [Entity]
    var facts: [Fact]

    static let jsonSchema: String = {
        let evidence = #"{"type":"array","items":{"type":"object","additionalProperties":false,"required":["time","quote"],"properties":{"time":{"type":"string"},"quote":{"type":"string"}}}}"#
        let entity = #"{"type":"object","additionalProperties":false,"required":["kind","name","aliases","definition"],"properties":{"kind":{"type":"string","enum":["person","organization","project","topic","system"]},"name":{"type":"string"},"aliases":{"type":"array","items":{"type":"string"}},"definition":{"type":"string"}}}"#
        let fact = #"{"type":"object","additionalProperties":false,"required":["subject","kind","about","statement","value","certainty","evidence","relation","existing"],"properties":{"subject":{"type":"string"},"kind":{"type":"string","enum":["role","goal","stance","concern","commitment","decision","relationship","preference","trait","reading"]},"about":{"type":"string"},"statement":{"type":"string"},"value":{"type":"string"},"certainty":{"type":"string","enum":["observed","inferred"]},"evidence":"# + evidence + #","relation":{"type":"string","enum":["new","same","updates","contradicts"]},"existing":{"type":["integer","null"]}}}"#
        return #"{"type":"object","additionalProperties":false,"required":["entities","facts"],"properties":{"entities":{"type":"array","items":"# + entity + #"},"facts":{"type":"array","items":"# + fact + "}}}"
    }()

    static let format = LLMClient.OutputFormat(schema: jsonSchema, toolName: "save_meeting_knowledge",
                                               toolDescription: "Save the entities and dated facts found in this meeting")
}

// MARK: 提示詞

enum KnowledgePrompt {
    static let characterLimit = 60_000

    static func system(_ language: MeetingLanguage) -> String {
        let name = language.profile.outputName ?? language.profile.uiName.en
        return """
        You build a long-term knowledge base from a consultant's meetings (the user). From ONE meeting you extract small, dated, evidenced facts \
        about the people in it, so that over many meetings the user can see what each person owns, wants, believes, worries about and promised, \
        and how that changes over time. You never summarise the meeting; you only record facts.

        Rules:
        1. Facts are about named people (subject = a person's name exactly as listed under "People"). Do not make facts about the user unless another person states something about their relationship with the user.
        2. kind:
           - role: their job, title, what they own or are accountable for, or what they are the expert on ("expert on race day control in WCR"). \
        Explaining how a system or process works is NOT a role fact by itself: record at most one role fact that they are the go-to person for that area, never the explanation itself.
           - goal: what they are trying to achieve, a priority, how their success is measured.
           - stance: their position on a topic (value: support / oppose / concerned / neutral / undecided).
           - concern: a risk, pressure or worry they raise.
           - commitment: something they promised, or the user's side promised them (value: "them" or "us" + " open" / " done", e.g. "them open").
           - decision: something they decided or approved.
           - relationship: how they relate to another named person (about = that person; value: reports to / manages / defers to / aligned with / tension with / works with).
           - preference: how they like to work, communicate or receive information.
           - trait: an enduring characteristic shown by behaviour (only with clear evidence; certainty inferred).
           - reading: the meaning behind something they said that goes beyond the literal words (hedging, polite refusal, hidden concern); statement = what it most likely signals.
        3. about: the topic, project, system, organisation or person the fact concerns, as a short canonical name. Reuse names from "Known entities" whenever they mean the same thing (match aliases, abbreviations, Cantonese/English forms); only invent a new name when nothing matches. Use "" when there is no object.
        4. statement: one sentence in \(name), specific (name the deliverable, system, deadline or person), written so it stays meaningful months later without the transcript. No meeting dates in the text.
        5. evidence: 1 to 3 quotes of the subject's own words (at most 25 words each, original language) with the time exactly as in the transcript (mm:ss or h:mm:ss, without brackets). Every observed fact needs evidence; a fact with no quote must be certainty inferred.
        6. Compare with "Existing facts" (each has an F number). relation:
           - same: the meeting confirms an existing fact (existing = its F number). Give the new evidence; keep the statement close to the existing one.
           - updates: it refines or extends an existing fact that still holds in substance (existing = F number).
           - contradicts: it replaces an existing fact that is no longer true, e.g. a changed stance, a commitment now done, a new owner (existing = F number). For a commitment that is now delivered, use contradicts with value "... done".
           - new: nothing existing covers it (existing = null).
        7. Projects are only the user's project folders given in "Known entities" as [project]. Documents, plans, spreadsheets and apps are [topic] or [system], never [project].
        8. entities: every topic, project, system or organisation you used in about, with kind, the canonical name, any aliases seen in this meeting (other spellings, abbreviations, Chinese forms) and a one-line neutral definition in \(name) of what it means in this account. Also list a person here only if they are discussed but not a speaker.
        9. Quality over quantity: typically 3 to 12 facts per person who spoke substantially, fewer for people who said little. Skip small talk, logistics and anything not useful a month from now. Never record health, family, religion, politics or other sensitive personal attributes.
        10. Facts must be about the PERSON (what they own, want, believe, worry about, promised, decided, prefer, how they relate to others), useful when preparing to work with them. How the client's systems work belongs in the meeting notes, not here.
        11. Base everything only on this meeting's transcript and notes. Do not use outside knowledge about real people.
        """
    }

    static func prompt(meeting: Meeting, folder: String, people: [String], me: String?, entities: [KGEntity], aliases: [Int64: [String]],
                       existing: [(number: Int64, subject: String, fact: KGFact, about: String)], context: [String], lines: [String]) -> String {
        var out: [String] = []
        out.append("Meeting: \(meeting.meetingDate) · \(meeting.displayTitle)" + (folder.isEmpty ? "" : " — project/folder: \(folder)"))
        out.append("The user: " + (me ?? "the person who recorded the meeting"))
        out.append("People (speakers in this meeting): " + people.joined(separator: ", "))
        if !entities.isEmpty {
            out.append("")
            out.append("Known entities (reuse these names):")
            for e in entities {
                let a = aliases[e.id ?? 0].map { $0.isEmpty ? "" : " (also: \($0.joined(separator: ", ")))" } ?? ""
                out.append("- [\(e.kind)] \(e.name)\(a)" + (e.definition.isEmpty ? "" : ": \(e.definition)"))
            }
        }
        if !existing.isEmpty {
            out.append("")
            out.append("Existing facts about these people (still valid):")
            for x in existing {
                let about = x.about.isEmpty ? "" : " · about \(x.about)"
                let value = x.fact.value.isEmpty ? "" : " [\(x.fact.value)]"
                out.append("F\(x.number) \(x.subject) · \(x.fact.kind)\(about)\(value): \(x.fact.statement) (since \(x.fact.validFrom), seen \(x.fact.seenCount)×)")
            }
        }
        if !context.isEmpty {
            out.append("")
            out.append("Meeting notes (context):")
            out += context.map { "- " + $0 }
        }
        out.append("")
        out.append("Transcript:")
        out += lines
        return out.joined(separator: "\n")
    }
}

// MARK: 從事實寫人物的分析（step 2）

/// 一個人累積的所有事實（現在成立的、被取代的），給人物分析用
struct PersonKnowledge {
    struct Line {
        var fact: KGFact
        var about: String
        var evidence: [(meetingId: Int64, time: String, quote: String)]
        var replacedBy: Int64?
    }
    var current: [Line]
    var history: [Line]
    var meetingIds: Set<Int64>
    var isEmpty: Bool { current.isEmpty && history.isEmpty }
}

extension StakeholderPrompt {
    /// 每一類事實最多送幾條（最常看到、最近的先）：事實多的人（好幾十場會議）提示詞也不會無限長
    static let factsPerKind = 40

    /// 從事實寫分析：材料是這個人全部的事實（不是上一版的分析），上一版只拿來寫「這次改了什麼」
    static func factPrompt(person: String, knowledge: PersonKnowledge, meetings: [Int64: (date: String, title: String, folder: String)],
                           previous: StakeholderProfile?, userRole: String, userOrg: String, userNotes: String, me: String?,
                           recentLines: [StakeholderPrompt.MeetingMaterial]) -> String {
        var out: [String] = []
        out.append("Target person: \(person)")
        out.append("The user (who will read this analysis): " + (me ?? "the person who recorded these meetings (not identified in the transcript)"))
        if !userRole.isEmpty || !userOrg.isEmpty || !userNotes.isEmpty {
            out.append("")
            out.append("Facts from the user (ground truth):")
            if !userRole.isEmpty { out.append("- Role / title: \(userRole)") }
            if !userOrg.isEmpty { out.append("- Organization: \(userOrg)") }
            if !userNotes.isEmpty { out.append("- What the user knows: \(userNotes)") }
        }
        out.append("")
        out.append("Meetings this person was in (oldest first):")
        for (id, m) in meetings.sorted(by: { ($0.value.date, $0.key) < ($1.value.date, $1.key) }) where knowledge.meetingIds.contains(id) {
            out.append("[Meeting id=\(id)] \(m.date) · \(m.title)" + (m.folder.isEmpty ? "" : " — project/folder: \(m.folder)"))
        }
        func render(_ line: PersonKnowledge.Line) -> [String] {
            let f = line.fact
            let about = line.about.isEmpty ? "" : " · about \(line.about)"
            let value = f.value.isEmpty ? "" : " [\(f.value)]"
            let span = f.validUntil.map { "\(f.validFrom) → \($0)" } ?? "since \(f.validFrom)"
            var rows = ["- \(f.kind)\(about)\(value) (\(span); seen in \(f.seenCount) meeting\(f.seenCount == 1 ? "" : "s"); \(f.certainty)" + (f.folder.isEmpty ? "" : "; \(f.folder)") + "): \(f.statement)"]
            for e in line.evidence.prefix(3) {
                rows.append("    evidence: meetingId \(e.meetingId), time \(e.time): \"\(e.quote)\"")
            }
            return rows
        }
        out.append("")
        out.append("CURRENT facts about \(person), accumulated over all their meetings (each with evidence you may cite):")
        for kind in KGFact.kinds {
            let lines = knowledge.current.filter { $0.fact.kind == kind }
            guard !lines.isEmpty else { continue }
            out.append("\(kind):")
            for l in lines.prefix(factsPerKind) { out += render(l) }
        }
        if !knowledge.history.isEmpty {
            out.append("")
            out.append("EARLIER facts that later changed (history: use them for changes, attitudeTrend and how the person has evolved; they are no longer true):")
            for l in knowledge.history.prefix(factsPerKind * 2) { out += render(l) }
        }
        // 時間線：每場會議第一次出現的事（看得出這個人怎麼變，不只看被取代的那幾條）
        let byMeeting = Dictionary(grouping: (knowledge.current + knowledge.history).filter { $0.fact.meetingId != nil }) { $0.fact.meetingId! }
        let timeline = byMeeting.compactMap { id, lines -> (String, String)? in
            guard let m = meetings[id] else { return nil }
            let kinds = lines.map { "\($0.fact.kind)" + ($0.about.isEmpty ? "" : " on \($0.about)") }
            return (m.date, "\(m.date) · \(m.title): " + Array(Set(kinds)).sorted().prefix(8).joined(separator: "; "))
        }.sorted { $0.0 < $1.0 }
        if timeline.count > 1 {
            out.append("")
            out.append("First raised (what appeared new in each meeting, oldest first):")
            out += timeline.map { "- " + $0.1 }
        }
        if !recentLines.isEmpty {
            out.append("")
            out.append("Their own words from the most recent meetings (for tone, readings and how they work with the user; the target's lines are marked ★, the user's ▲):")
            for m in recentLines {
                out.append("[Meeting id=\(m.id)] \(m.date) · \(m.title)")
                out += m.lines
            }
        }
        if let previous {
            out.append("")
            out.append("Previous profile (JSON), for the changes field only. Build the profile from the facts above; do not copy it:")
            out.append(previous.jsonString())
        }
        return out.joined(separator: "\n")
    }

    /// 從事實寫的時候多加的規則（接在 system 後面）
    static let factRules = """

        You are given ACCUMULATED FACTS extracted from every meeting with the target, not raw transcripts. Additional rules:
        A. The facts are the material. Weigh them by how often they were seen and across how many meetings: a pattern seen in many meetings outranks something said once, \
        unless the newer fact explicitly changed it. Cover the whole period, not just the latest meetings.
        B. Evidence: cite only the meetingId / time / quote given with the facts (or the recent excerpts). Never invent quotes or times.
        C. Use EARLIER facts only for history: changes, attitudeTrend, and commitments that were later done. Do not present an earlier fact as current.
        C2. changes: 2 to 5 items describing how the person has evolved over the WHOLE period, in date order, using the EARLIER facts and the "First raised" timeline: \
        when new priorities, concerns, stances or roles first appeared, and what they replaced. Name the dates as in rule 2. Only leave it empty when they were in a single meeting.
        D. A commitment fact whose value ends in "done" is done; "open" is open.
        E. If the facts are thin for a section, keep that section short or empty rather than padding it.
        """
}

// MARK: 資料庫

extension AppDatabase {
    /// 會議紀錄定下來之後排抽取（同 enqueueStakeholderRefresh 的條件）；已經在排的不另外排
    @discardableResult
    func enqueueKnowledge(_ meetingId: Int64, force: Bool = false) throws -> Bool {
        guard AppSettings.stakeholderAnalysis else { return false }
        let ready = try pool.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT 1 FROM meetings WHERE id = ? AND deleted_at IS NULL AND notes IS NOT NULL AND notes <> '' AND notes_draft = 0
                  AND EXISTS (SELECT 1 FROM segments WHERE meeting_id = meetings.id AND kind = 'final')
                """, arguments: [meetingId]) ?? false
        }
        guard ready else { return false }
        return try pool.write { db -> Bool in
            if try Bool.fetchOne(db, sql: "SELECT 1 FROM jobs WHERE meeting_id = ? AND kind = 'knowledge' AND status IN ('queued', 'running')",
                                 arguments: [meetingId]) == true { return false }
            if !force, try Bool.fetchOne(db, sql: "SELECT 1 FROM kg_meetings WHERE meeting_id = ?", arguments: [meetingId]) == true { return false }
            var job = Job(meetingId: meetingId, kind: .knowledge, payload: force ? #"{"force":true}"# : nil)
            try job.insert(db)
            return true
        }
    }

    /// 還沒抽過的會議，照會議日期從舊到新排（事實要照時間順序累積，才知道誰取代誰）。回傳排了幾場
    func enqueueKnowledgeBackfill() throws -> Int {
        let ids = try pool.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT id FROM meetings m WHERE deleted_at IS NULL AND notes IS NOT NULL AND notes <> '' AND notes_draft = 0
                  AND EXISTS (SELECT 1 FROM segments WHERE meeting_id = m.id AND kind = 'final')
                  AND NOT EXISTS (SELECT 1 FROM kg_meetings k WHERE k.meeting_id = m.id)
                  AND NOT EXISTS (SELECT 1 FROM jobs j WHERE j.meeting_id = m.id AND j.kind = 'knowledge' AND j.status IN ('queued', 'running'))
                ORDER BY meeting_date, created_at, id
                """)
        }
        var count = 0
        for id in ids where try enqueueKnowledge(id) { count += 1 }
        return count
    }

    /// 比這場早、還沒抽完的會議（照日期順序：前面的先抽完，取代關係才對）
    func knowledgeWaitsForEarlier(_ meetingId: Int64) throws -> Bool {
        try pool.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT 1 FROM jobs j JOIN meetings m ON m.id = j.meeting_id, meetings me
                WHERE me.id = ? AND j.kind = 'knowledge' AND j.status = 'queued' AND j.meeting_id <> me.id
                  AND (m.meeting_date < me.meeting_date OR (m.meeting_date = me.meeting_date AND m.created_at < me.created_at))
                """, arguments: [meetingId]) ?? false
        }
    }

    /// 這場會議的資料夾是一個案子（照名字，同 KelNote 的資料夾）；「客戶/案子」的客戶是一個組織
    func seedProjectEntity(folder: String) throws {
        let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try pool.write { db in
            if try Self.findEntity(db, name, kind: "project") == nil {
                var e = KGEntity(kind: "project", name: name, definition: "", folder: name)
                try e.insert(db)
            }
            if FolderPath.isSub(name) {
                let account = FolderPath.account(name)
                if try Self.findEntity(db, account, kind: "organization") == nil {
                    var e = KGEntity(kind: "organization", name: account)
                    try e.insert(db)
                }
            }
        }
    }

    /// 前面還有更早的會議在排：這一個當作沒做、重新排到後面（同一場不留兩個）
    func enqueueKnowledgeRequeue(_ job: Job) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM jobs WHERE id = ?", arguments: [job.id!])
            var again = Job(meetingId: job.meetingId, kind: .knowledge, payload: job.payload)
            try again.insert(db)
        }
    }

    /// 人物 id → 他的實體 id（還沒有的就建）
    func personEntityIds(_ personIds: [Int64]) throws -> [Int64: Int64] {
        let names = Dictionary(uniqueKeysWithValues: try peopleOverview().map { ($0.id, $0.name) })
        return try pool.write { db in
            var out: [Int64: Int64] = [:]
            for pid in personIds { if let name = names[pid] { out[pid] = try Self.personEntity(db, personId: pid, name: name) } }
            return out
        }
    }

    func knowledgeEntities() throws -> ([KGEntity], [Int64: [String]]) {
        try pool.read { db in
            let entities = try KGEntity.order(Column("kind"), Column("name")).fetchAll(db)
            var aliases: [Int64: [String]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT entity_id, alias FROM kg_aliases ORDER BY alias") {
                aliases[row["entity_id"], default: []].append(row["alias"])
            }
            return (entities, aliases)
        }
    }

    /// 這些人現在還成立的事實（給抽取比對用）
    func currentFacts(subjects: [Int64]) throws -> [KGFact] {
        guard !subjects.isEmpty else { return [] }
        return try pool.read { db in
            try KGFact.filter(subjects.contains(Column("subject_id")) && Column("valid_until") == nil)
                .order(Column("subject_id"), Column("kind"), Column("id")).fetchAll(db)
        }
    }

    /// 人物的實體：沒有就建一個（名字跟 people 一樣）
    static func personEntity(_ db: Database, personId: Int64, name: String) throws -> Int64 {
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM kg_entities WHERE kind = 'person' AND person_id = ?", arguments: [personId]) {
            try db.execute(sql: "UPDATE kg_entities SET name = ? WHERE id = ? AND name <> ?", arguments: [name, id, name])
            return id
        }
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM kg_entities WHERE kind = 'person' AND name = ? COLLATE NOCASE", arguments: [name]) {
            try db.execute(sql: "UPDATE kg_entities SET person_id = ? WHERE id = ?", arguments: [personId, id])
            return id
        }
        var entity = KGEntity(kind: "person", name: name, personId: personId)
        try entity.insert(db)
        return entity.id!
    }

    /// 名字或別名對到的實體；kind 是 nil 時任何種類都可以
    static func findEntity(_ db: Database, _ name: String, kind: String? = nil) throws -> Int64? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let kindSQL = kind == nil ? "" : " AND kind = ?"
        let args: [DatabaseValueConvertible] = kind == nil ? [n] : [n, kind!]
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM kg_entities WHERE name = ? COLLATE NOCASE\(kindSQL) ORDER BY id LIMIT 1",
                                       arguments: StatementArguments(args)) { return id }
        return try Int64.fetchOne(db, sql: """
            SELECT e.id FROM kg_aliases a JOIN kg_entities e ON e.id = a.entity_id WHERE a.alias = ? COLLATE NOCASE\(kindSQL.replacingOccurrences(of: "kind", with: "e.kind")) ORDER BY e.id LIMIT 1
            """, arguments: StatementArguments(args))
    }

    struct KnowledgeSaveResult { var added = 0, reinforced = 0, superseded = 0, entities = 0 }

    /// 把一場會議抽出來的存進去（一個交易）。people：說話者名字 → 人物 id；existingIds：提示裡的 F 編號就是 kg_facts.id
    func saveKnowledge(_ x: KnowledgeExtraction, meeting: Meeting, people: [String: Int64], allowedExisting: Set<Int64>, model: String) throws -> KnowledgeSaveResult {
        guard let meetingId = meeting.id else { return KnowledgeSaveResult() }
        let date = meeting.meetingDate.isEmpty ? String(meeting.createdAt.prefix(10)) : String(meeting.meetingDate.prefix(10))
        return try pool.write { db in
            var result = KnowledgeSaveResult()
            // 重抽（force）：先拿掉這場會議之前寫的，再照新的寫
            try Self.removeKnowledge(db, meetingId: meetingId)
            // 提示裡的舊事實可能正是這場自己上次寫的、剛剛刪掉了：AI 說「同一條」時指向不存在的事實，
            // 寫出處會違反外鍵、整場存不進去（fork，2027-01-01）。只認還在的，其他當成新的事實
            let stillThere = allowedExisting.isEmpty ? [] : Set(try Int64.fetchAll(db, sql: "SELECT id FROM kg_facts WHERE id IN (\(allowedExisting.map(String.init).joined(separator: ",")))"))
            // 語意層
            for e in x.entities where KGEntity.kinds.contains(e.kind) {
                let name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var id = try Self.findEntity(db, name, kind: e.kind)
                if id == nil {
                    // 別名對到已有的（AI 取了新名字，但寫的別名是舊的）
                    for alias in e.aliases { if let found = try Self.findEntity(db, alias, kind: e.kind) { id = found; break } }
                }
                if id == nil {
                    var entity = KGEntity(kind: e.kind, name: name, definition: e.definition.trimmingCharacters(in: .whitespacesAndNewlines),
                                          folder: e.kind == "project" && name == meeting.folder ? meeting.folder : "")
                    try entity.insert(db)
                    id = entity.id
                    result.entities += 1
                } else if !e.definition.isEmpty {
                    try db.execute(sql: "UPDATE kg_entities SET definition = ? WHERE id = ? AND definition = ''", arguments: [e.definition, id!])
                }
                for alias in Set(e.aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } + (name == e.name ? [] : [e.name]))
                where !alias.isEmpty && alias.caseInsensitiveCompare(name) != .orderedSame {
                    try db.execute(sql: "INSERT OR IGNORE INTO kg_aliases (entity_id, alias) VALUES (?, ?)", arguments: [id!, alias])
                }
            }
            // 人物
            var subjects: [String: Int64] = [:]
            for (name, personId) in people { subjects[name.lowercased()] = try Self.personEntity(db, personId: personId, name: name) }
            // 事實
            for f in x.facts where KGFact.kinds.contains(f.kind) {
                let statement = f.statement.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !statement.isEmpty, let subject = subjects[f.subject.trimmingCharacters(in: .whitespaces).lowercased()] else { continue }
                let about = f.about.trimmingCharacters(in: .whitespacesAndNewlines)
                var objectId: Int64? = nil
                if !about.isEmpty {
                    objectId = try Self.findEntity(db, about)
                    if objectId == nil {
                        var entity = KGEntity(kind: f.kind == "relationship" ? "person" : "topic", name: about)
                        try entity.insert(db)
                        objectId = entity.id
                        result.entities += 1
                    }
                }
                let evidence = f.evidence.filter { !$0.quote.trimmingCharacters(in: .whitespaces).isEmpty }
                let certainty = evidence.isEmpty ? "inferred" : (f.certainty == "inferred" ? "inferred" : "observed")
                let target = f.existing.flatMap { stillThere.contains($0) ? $0 : nil }
                func addEvidence(_ factId: Int64) throws {
                    for e in evidence.prefix(3) {
                        try db.execute(sql: "INSERT OR IGNORE INTO kg_evidence (fact_id, meeting_id, time, quote) VALUES (?, ?, ?, ?)",
                                       arguments: [factId, meetingId, e.time.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")), e.quote])
                    }
                }
                switch (f.relation, target) {
                case ("same", let old?):
                    try db.execute(sql: "UPDATE kg_facts SET seen_count = seen_count + 1, last_seen = max(last_seen, ?), valid_from = min(valid_from, ?) WHERE id = ?", arguments: [date, date, old])
                    try addEvidence(old)
                    result.reinforced += 1
                case ("updates", let old?), ("contradicts", let old?):
                    var fact = KGFact(subjectId: subject, kind: f.kind, objectId: objectId, statement: statement, value: f.value,
                                      certainty: certainty, folder: meeting.folder, meetingId: meetingId, validFrom: date, lastSeen: date)
                    // updates：還是同一件事，次數接著算
                    if f.relation == "updates" { fact.seenCount = (try Int.fetchOne(db, sql: "SELECT seen_count FROM kg_facts WHERE id = ?", arguments: [old]) ?? 0) + 1 }
                    let oldFrom = try String.fetchOne(db, sql: "SELECT valid_from FROM kg_facts WHERE id = ?", arguments: [old]) ?? date
                    if oldFrom > date {
                        // 比較早的會議比較晚才抽（重抽、順序亂了）：已有的那條是比較新的，這一條是它之前的樣子，
                        // 寫成已經被它取代，不能反過來讓舊的會議蓋掉新的事實
                        fact.validUntil = oldFrom
                        fact.supersededBy = old
                        try fact.insert(db)
                    } else {
                        try fact.insert(db)
                        try db.execute(sql: "UPDATE kg_facts SET valid_until = ?, superseded_by = ? WHERE id = ? AND valid_until IS NULL",
                                       arguments: [date, fact.id!, old])
                    }
                    try addEvidence(fact.id!)
                    result.superseded += 1
                default:
                    var fact = KGFact(subjectId: subject, kind: f.kind, objectId: objectId, statement: statement, value: f.value,
                                      certainty: certainty, folder: meeting.folder, meetingId: meetingId, validFrom: date, lastSeen: date)
                    try fact.insert(db)
                    try addEvidence(fact.id!)
                    result.added += 1
                }
            }
            try db.execute(sql: "INSERT OR REPLACE INTO kg_meetings (meeting_id, extracted_at, facts, model) VALUES (?, ?, ?, ?)",
                           arguments: [meetingId, Clock.now(), result.added + result.reinforced + result.superseded, model])
            return result
        }
    }

    /// 拿掉一場會議寫進去的：這場第一次看到的事實刪掉（被它取代的那條恢復成還成立），別場的事實只拿掉這場的出處
    static func removeKnowledge(_ db: Database, meetingId: Int64) throws {
        let own = try Int64.fetchAll(db, sql: "SELECT id FROM kg_facts WHERE meeting_id = ?", arguments: [meetingId])
        for id in own {
            try db.execute(sql: "UPDATE kg_facts SET valid_until = NULL, superseded_by = NULL WHERE superseded_by = ?", arguments: [id])
        }
        try db.execute(sql: "DELETE FROM kg_facts WHERE meeting_id = ?", arguments: [meetingId])
        let touched = try Int64.fetchAll(db, sql: "SELECT DISTINCT fact_id FROM kg_evidence WHERE meeting_id = ?", arguments: [meetingId])
        try db.execute(sql: "DELETE FROM kg_evidence WHERE meeting_id = ?", arguments: [meetingId])
        for id in touched {
            try db.execute(sql: "UPDATE kg_facts SET seen_count = max(1, (SELECT count(DISTINCT meeting_id) FROM kg_evidence WHERE fact_id = ?)) WHERE id = ?",
                           arguments: [id, id])
        }
        try db.execute(sql: "DELETE FROM kg_meetings WHERE meeting_id = ?", arguments: [meetingId])
    }

    /// 一個人全部的事實（現在成立的照看到的次數、最近排；被取代的照時間排）
    func personKnowledge(_ personId: Int64) throws -> PersonKnowledge {
        try pool.read { db in
            guard let subject = try Int64.fetchOne(db, sql: "SELECT id FROM kg_entities WHERE kind = 'person' AND person_id = ?", arguments: [personId]) else {
                return PersonKnowledge(current: [], history: [], meetingIds: [])
            }
            let facts = try KGFact.filter(Column("subject_id") == subject).fetchAll(db)
            let names = Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, name FROM kg_entities").map { ($0["id"] as Int64, $0["name"] as String) })
            var evidence: [Int64: [(Int64, String, String)]] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT e.fact_id, e.meeting_id, e.time, e.quote FROM kg_evidence e JOIN kg_facts f ON f.id = e.fact_id JOIN meetings m ON m.id = e.meeting_id
                WHERE f.subject_id = ? AND m.deleted_at IS NULL ORDER BY m.meeting_date DESC
                """, arguments: [subject]) {
                evidence[row["fact_id"], default: []].append((row["meeting_id"], row["time"], row["quote"]))
            }
            let live = Set(try Int64.fetchAll(db, sql: "SELECT id FROM meetings WHERE deleted_at IS NULL"))
            func line(_ f: KGFact) -> PersonKnowledge.Line {
                PersonKnowledge.Line(fact: f, about: f.objectId.flatMap { names[$0] } ?? "", evidence: (evidence[f.id ?? 0] ?? []).map { ($0.0, $0.1, $0.2) },
                                     replacedBy: f.supersededBy)
            }
            // 垃圾桶裡的會議來的事實不算（第一次看到的會議被刪了、也沒有別的出處）
            let usable = facts.filter { f in f.meetingId.map(live.contains) ?? true || !(evidence[f.id ?? 0] ?? []).isEmpty }
            let current = usable.filter { $0.validUntil == nil }
                .sorted { ($0.seenCount, $0.lastSeen, $0.id ?? 0) > ($1.seenCount, $1.lastSeen, $1.id ?? 0) }.map(line)
            let history = usable.filter { $0.validUntil != nil }.sorted { ($0.validFrom, $0.id ?? 0) < ($1.validFrom, $1.id ?? 0) }.map(line)
            var meetings = Set(usable.compactMap(\.meetingId)).intersection(live)
            for list in evidence.values { for e in list where live.contains(e.0) { meetings.insert(e.0) } }
            return PersonKnowledge(current: current, history: history, meetingIds: meetings)
        }
    }

    /// 這個人參加、已經有正式紀錄、但還沒抽過事實的會議（抽完才從事實寫分析）
    func meetingsAwaitingKnowledge(_ personId: Int64) throws -> [Int64] {
        try pool.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT DISTINCT m.id FROM speakers s JOIN meetings m ON m.id = s.meeting_id
                WHERE s.person_id = ? AND m.deleted_at IS NULL AND m.notes IS NOT NULL AND m.notes <> '' AND m.notes_draft = 0
                  AND EXISTS (SELECT 1 FROM segments g WHERE g.meeting_id = m.id AND g.kind = 'final')
                  AND NOT EXISTS (SELECT 1 FROM kg_meetings k WHERE k.meeting_id = m.id)
                """, arguments: [personId])
        }
    }

    func knowledgeExtracted(_ meetingId: Int64) throws -> Bool {
        try pool.read { db in try Bool.fetchOne(db, sql: "SELECT 1 FROM kg_meetings WHERE meeting_id = ?", arguments: [meetingId]) ?? false }
    }

    /// 給畫面、測試用：每個人的事實數（現在成立的、被取代的）
    func knowledgeStats() throws -> (entities: Int, facts: Int, current: Int, superseded: Int, meetings: Int) {
        try pool.read { db in
            (try Int.fetchOne(db, sql: "SELECT count(*) FROM kg_entities") ?? 0,
             try Int.fetchOne(db, sql: "SELECT count(*) FROM kg_facts") ?? 0,
             try Int.fetchOne(db, sql: "SELECT count(*) FROM kg_facts WHERE valid_until IS NULL") ?? 0,
             try Int.fetchOne(db, sql: "SELECT count(*) FROM kg_facts WHERE valid_until IS NOT NULL") ?? 0,
             try Int.fetchOne(db, sql: "SELECT count(*) FROM kg_meetings") ?? 0)
        }
    }
}
