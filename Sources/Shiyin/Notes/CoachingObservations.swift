import Foundation
import GRDB

// 我的表現從累積的觀察寫（fork，2026-12-28）
//
// 原本：每場會議整理完，把「上一版評估＋新的會議＋最近四場」交給整理工具改寫，標成「有用」的點照原標題留著。
// 結果：使用者把六點都標成有用之後，十一月底的六個標題一直沒變過（評估越改越像上一版，新的模式進不來）。
// 現在：每場會議抽一次使用者自己的行為觀察（做得好的、要改的，有出處），存在 coaching_observations，永遠不改；
// 整體評估每次從「全部會議的觀察＋數字」重寫，上一版只拿來寫「改了什麼」。「有用」改成：照證據還在就留，
// 證據顯示已經改善了就寫成已解決，不再擋住新的點。

struct CoachingObservation: Codable, Hashable {
    /// strength：做得好的；habit：要改的
    var kind: String
    /// 短的行為，例如「開會先自己講很久」
    var behaviour: String
    var detail: String
    var evidence: [StakeholderProfile.Evidence]
}

struct CoachingObservationSet: Codable {
    var observations: [CoachingObservation]

    static let jsonSchema: String = {
        let evidence = #"{"type":"array","items":{"type":"object","additionalProperties":false,"required":["meetingId","time","quote"],"properties":{"meetingId":{"type":"integer"},"time":{"type":"string"},"quote":{"type":"string"}}}}"#
        let obs = #"{"type":"object","additionalProperties":false,"required":["kind","behaviour","detail","evidence"],"properties":{"kind":{"type":"string","enum":["strength","habit"]},"behaviour":{"type":"string"},"detail":{"type":"string"},"evidence":"# + evidence + "}}"
        return #"{"type":"object","additionalProperties":false,"required":["observations"],"properties":{"observations":{"type":"array","items":"# + obs + "}}}"
    }()

    static let format = LLMClient.OutputFormat(schema: jsonSchema, toolName: "save_coaching_observations",
                                               toolDescription: "Save what the user did well and what to work on in this meeting")
}

enum CoachingObservationPrompt {
    static func system(_ language: MeetingLanguage) -> String {
        let name = language.profile.outputName ?? language.profile.uiName.en
        return """
        You are an executive coach observing ONE meeting of the user (a senior IT consultant), whose lines are marked ★. \
        Record observable meeting behaviours of the user in this meeting only, for a long-term record that will later be compared across many meetings.

        Rules:
        1. 2 to 6 observations, each kind "strength" (something they did well) or "habit" (something that cost them, worth working on). Include both kinds when there is a basis.
        2. behaviour: a short, reusable name for the behaviour (e.g. "Long opening monologue in standups", "Closes items with a dated next step", "Stacked fillers when improvising"), so the same behaviour gets the same name across meetings. Reuse a name from "Behaviours already seen" when it is the same behaviour.
        3. detail: one or two sentences on what they did in THIS meeting, its effect on the others, and the measured number if relevant.
        4. evidence: 1 to 3 quotes of the user's own words (at most 25 words, original language) with meetingId and time exactly as in the excerpt (mm:ss or h:mm:ss).
        5. Use the measured numbers given; do not contradict them.
        6. Behaviour only: never judge character, and do not speculate about health, family or other sensitive attributes.
        7. Write behaviour and detail in \(name). Keep quotes in the original language.
        """
    }

    static func prompt(me: String, meeting: CoachingPrompt.MeetingMaterial, known: [String]) -> String {
        var out: [String] = []
        out.append("The user: \(me)")
        if !known.isEmpty {
            out.append("")
            out.append("Behaviours already seen in earlier meetings (reuse the name if it is the same behaviour): " + known.joined(separator: "; "))
        }
        let s = meeting.stats
        out.append("")
        out.append("[Meeting id=\(s.id)] \(s.date) · \(s.title) · kind: \(s.kind.rawValue) · talk share \(Int(s.talk))%, longest stretch \(TimeFormat.string(s.longest)) at \(TimeFormat.string(s.longestAt)), switches/5min \(String(format: "%.1f", s.switches)), questions/30min \(Int(s.questions)), fillers/min \(String(format: "%.1f", s.fillers)), others' longest story \(TimeFormat.string(s.room))")
        out.append("Excerpts (the user's lines are marked ★; unmarked lines are what others said just before):")
        out += meeting.lines
        return out.joined(separator: "\n")
    }
}

extension CoachingPrompt {
    /// 從全部會議的觀察寫整體評估（接在 system 後面的規則）
    static let observationRules = """

        You are given OBSERVATIONS recorded from every one of the user's meetings (oldest first), not raw transcripts, plus the measured numbers. Additional rules:
        A. Decide the strengths and weaknesses from the WHOLE record: a behaviour seen across many meetings outranks one seen once. Count how often and when each behaviour appears.
        B. trend: compare the behaviour in the earlier half of the record with the recent half (improving, same, worse) or "new" if it only appears recently. \\
        A habit that has stopped appearing recently, or whose measured number has clearly improved, is improving; if it has disappeared from the recent meetings, it may no longer be a top weakness.
        C. Evidence: cite only meetingId / time / quote given in the observations. Prefer recent evidence, but include an early one when it shows the change.
        D. changes: 0 to 4 items on how the user has changed over the whole period, naming meetings by date (e.g. "Standup openings got shorter: 5:41 on 2026-12-28 vs …").
        """

    /// 從觀察寫的提示詞：數字、全部會議的觀察、使用者標的點、上一版（只用來寫 changes）
    static func observationPrompt(me: String, role: String, org: String, summaries: [Coaching.SkillSummary], stats: [Coaching.MeetingStats],
                                  observations: [Int64: [CoachingObservation]], previous: CoachingProfile?,
                                  rejected: [String], useful: [String]) -> String {
        var out: [String] = []
        out.append("The user: \(me)" + ([role, org].contains { !$0.isEmpty } ? " (\([role, org].filter { !$0.isEmpty }.joined(separator: ", ")))" : ""))
        out.append("")
        out.append("Measured skills, 1 to 5 (recent meetings vs earlier meetings, against the user's targets):")
        for s in summaries {
            let now = s.now.map { String(format: "%.1f", $0) } ?? "-"
            let before = s.before.map { String(format: "%.1f", $0) } ?? "-"
            out.append("- \(s.skill.rawValue) (\(s.skill.metricName)): recent \(now), earlier \(before), trend \(s.trend.rawValue)")
        }
        if !rejected.isEmpty {
            out.append("")
            out.append("Points the user marked as wrong (do not repeat): " + rejected.joined(separator: "; "))
        }
        if !useful.isEmpty {
            out.append("")
            out.append("Points the user marked as useful. Keep a point with the same title while the recent observations still show it; " +
                       "if the recent meetings show the user has moved past it, keep the title but mark it improving and say so in changes, " +
                       "and do not let it crowd out a stronger new pattern: " + useful.joined(separator: "; "))
        }
        // 「這個行為在哪幾場出現」：整理工具比較好算次數和趨勢
        var seen: [String: [String]] = [:]
        for s in stats { for o in observations[s.id] ?? [] { seen["\(o.kind): \(o.behaviour)", default: []].append(s.date) } }
        if !seen.isEmpty {
            out.append("")
            out.append("How often each behaviour was observed (dates):")
            for (k, dates) in seen.sorted(by: { $0.value.count > $1.value.count }) { out.append("- \(k) — \(dates.count)× (\(dates.joined(separator: ", ")))") }
        }
        out.append("")
        out.append("Observations per meeting (oldest first):")
        for s in stats {
            guard let list = observations[s.id], !list.isEmpty else { continue }
            out.append("")
            out.append("[Meeting id=\(s.id)] \(s.date) · \(s.title) · kind: \(s.kind.rawValue) · talk share \(Int(s.talk))%, longest stretch \(TimeFormat.string(s.longest)), switches/5min \(String(format: "%.1f", s.switches)), questions/30min \(Int(s.questions)), fillers/min \(String(format: "%.1f", s.fillers))")
            for o in list {
                out.append("- \(o.kind) · \(o.behaviour): \(o.detail)")
                for e in o.evidence.prefix(2) { out.append("    evidence: meetingId \(e.meetingId), time \(e.time): \"\(e.quote)\"") }
            }
        }
        if let previous {
            out.append("")
            out.append("Previous assessment (JSON), for the changes field only. Build the assessment from the observations above; do not copy it:")
            out.append(previous.jsonString())
        }
        return out.joined(separator: "\n")
    }
}

extension AppDatabase {
    func coachingObservations(_ personId: Int64) throws -> [Int64: [CoachingObservation]] {
        try pool.read { db in
            var out: [Int64: [CoachingObservation]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT meeting_id, observations FROM coaching_observations WHERE person_id = ?", arguments: [personId]) {
                let json: String = row["observations"]
                out[row["meeting_id"]] = (try? JSONDecoder().decode([CoachingObservation].self, from: Data(json.utf8))) ?? []
            }
            return out
        }
    }

    func saveCoachingObservations(_ meetingId: Int64, personId: Int64, _ list: [CoachingObservation], model: String) throws {
        let json = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
        try pool.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO coaching_observations (meeting_id, person_id, observations, model, extracted_at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [meetingId, personId, json, model, Clock.now()])
        }
    }
}
