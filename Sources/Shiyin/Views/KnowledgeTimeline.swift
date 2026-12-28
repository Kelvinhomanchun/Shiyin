import SwiftUI

/// 人物頁的「時間線」分頁（知識層 step 3）：直接看累積的事實，不經過 AI 的摘要。
/// 每一條寫從什麼時候開始、在幾場會議出現過；改變過的寫舊的 → 新的和日期；出處點了打開那場會議、從那裡播放
struct KnowledgeTimeline: View {
    @Environment(AppModel.self) private var model
    let knowledge: PersonKnowledge

    enum Filter: String, CaseIterable, Identifiable {
        case current, changes, all
        var id: String { rawValue }
        var label: String {
            switch self {
            case .current: return String(localized: "現在")
            case .changes: return String(localized: "改變")
            case .all: return String(localized: "全部")
            }
        }
    }
    @State private var filter: Filter

    init(knowledge: PersonKnowledge, initialFilter: Filter = .current) {
        self.knowledge = knowledge
        _filter = State(initialValue: initialFilter)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            switch filter {
            case .current: currentFacts(knowledge.current)
            case .changes: changes
            case .all:
                currentFacts(knowledge.current)
                if !knowledge.history.isEmpty {
                    Text("以前成立、後來改變的").contentTitleFont(17).padding(.top, 6)
                    ForEach(knowledge.history, id: \.fact.id) { line in FactRow(line: line, ended: true) }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(summaryLine).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                FilterBar(selection: $filter)
            }
            Text("從每場會議記下的事實，有日期和他的原話；不用整理工具，跟上面的分析分開。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summaryLine: String {
        let changed = knowledge.history.count
        return String(localized: "\(knowledge.current.count) 條現在成立 · \(changed) 條改變過 · \(knowledge.meetingIds.count) 場會議")
    }

    // MARK: 現在成立的

    @ViewBuilder
    private func currentFacts(_ lines: [PersonKnowledge.Line]) -> some View {
        if lines.isEmpty {
            Text("還沒有記下的事實。有他的會議整理完之後會自動加上。").foregroundStyle(.secondary)
        } else {
            ForEach(Self.order, id: \.self) { kind in
                let group = lines.filter { $0.fact.kind == kind }
                if !group.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(Self.label(kind), systemImage: Self.symbol(kind)).font(.headline)
                        ForEach(group, id: \.fact.id) { line in FactRow(line: line, ended: false) }
                    }
                }
            }
        }
    }

    // MARK: 改變

    @ViewBuilder
    private var changes: some View {
        let pairs = changePairs
        if pairs.isEmpty {
            Text(knowledge.meetingIds.count > 1 ? "到目前為止沒有改變過的事實。" : "只有一場會議，還看不出改變。")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                    ChangeRow(old: pair.old, new: pair.new, last: index == pairs.count - 1)
                }
            }
        }
    }

    /// 舊的 → 取代它的，照改變的日期（新的在上面）
    private var changePairs: [(old: PersonKnowledge.Line, new: PersonKnowledge.Line?)] {
        let all = Dictionary((knowledge.current + knowledge.history).compactMap { l in l.fact.id.map { ($0, l) } }, uniquingKeysWith: { a, _ in a })
        return knowledge.history
            .map { old in (old: old, new: old.replacedBy.flatMap { all[$0] }) }
            .sorted { ($0.old.fact.validUntil ?? "", $0.old.fact.id ?? 0) > ($1.old.fact.validUntil ?? "", $1.old.fact.id ?? 0) }
    }

    // MARK: 種類

    static let order = ["role", "goal", "stance", "concern", "commitment", "decision", "relationship", "preference", "trait", "reading"]

    static func label(_ kind: String) -> String {
        switch kind {
        case "role": return String(localized: "角色和負責的事")
        case "goal": return String(localized: "目標")
        case "stance": return String(localized: "立場")
        case "concern": return String(localized: "擔心的事")
        case "commitment": return String(localized: "承諾")
        case "decision": return String(localized: "決定")
        case "relationship": return String(localized: "跟別人的關係")
        case "preference": return String(localized: "做事的偏好")
        case "trait": return String(localized: "個性")
        case "reading": return String(localized: "話中的意思")
        default: return kind
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "role": return "briefcase"
        case "goal": return "flag"
        case "stance": return "hand.raised"
        case "concern": return "exclamationmark.triangle"
        case "commitment": return "checkmark.seal"
        case "decision": return "signpost.right"
        case "relationship": return "person.2"
        case "preference": return "slider.horizontal.3"
        case "trait": return "person.crop.circle"
        case "reading": return "text.magnifyingglass"
        default: return "circle"
        }
    }

    /// 「since 4 Dec · seen in 6 meetings」
    static func span(_ fact: KGFact) -> String {
        let from = DateText.short(fact.validFrom)
        let seen = fact.seenCount == 1 ? String(localized: "1 場會議") : String(localized: "\(fact.seenCount) 場會議")
        if let until = fact.validUntil {
            return String(localized: "\(from) 到 \(DateText.short(until)) · \(seen)")
        }
        return String(localized: "從 \(from) · \(seen)")
    }

    /// 立場、承諾的值（support、them open…）換成看得懂的字
    static func valueLabel(_ fact: KGFact) -> String? {
        let v = fact.value.trimmingCharacters(in: .whitespaces).lowercased()
        guard !v.isEmpty else { return nil }
        switch fact.kind {
        case "stance":
            switch v {
            case "support": return String(localized: "支持")
            case "oppose": return String(localized: "反對")
            case "concerned": return String(localized: "有顧慮")
            case "neutral": return String(localized: "中立")
            case "undecided": return String(localized: "未決定")
            default: return fact.value
            }
        case "commitment":
            let side = v.hasPrefix("us") ? String(localized: "我們答應的") : String(localized: "他答應的")
            let state = v.hasSuffix("done") ? String(localized: "已完成") : v.hasSuffix("open") ? String(localized: "未完成") : ""
            return state.isEmpty ? side : "\(side) · \(state)"
        case "relationship":
            return fact.value
        default:
            // 擔心的事、目標等的值是整理工具自己寫的短語，句子裡已經講了，不另外標
            return nil
        }
    }
}

/// 一條事實
private struct FactRow: View {
    let line: PersonKnowledge.Line
    let ended: Bool
    @State private var open = false

    var body: some View {
        let fact = line.fact
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(ended ? Color.secondary.opacity(0.35) : Color.celadon.opacity(0.55)).frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let value = KnowledgeTimeline.valueLabel(fact) { Tag(text: value, color: tint(fact)) }
                    if !line.about.isEmpty { Text(line.about).font(.callout.weight(.semibold)) }
                    if fact.certainty == "inferred" { Text("推測").font(.caption).foregroundStyle(.secondary) }
                }
                Text(fact.statement)
                    .foregroundStyle(ended ? .secondary : .primary)
                    .strikethrough(ended, color: .secondary.opacity(0.6))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text(KnowledgeTimeline.span(fact)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    if !line.evidence.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { open.toggle() }
                        } label: {
                            Label(String(localized: "\(line.evidence.count) 個出處"), systemImage: open ? "chevron.down" : "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if open {
                    ForEach(Array(line.evidence.enumerated()), id: \.offset) { _, e in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            CitationLink(meetingId: e.meetingId, time: e.time)
                            Text("「\(e.quote)」").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func tint(_ fact: KGFact) -> Color {
        switch fact.value.lowercased() {
        case "oppose": return Color.caution
        case "support": return Color.celadon
        default: return fact.value.lowercased().hasSuffix("done") ? Color.celadon : .secondary
        }
    }
}

/// 一個改變：日期在左邊的時間軸上，舊的（淡、刪除線）→ 新的
private struct ChangeRow: View {
    let old: PersonKnowledge.Line
    let new: PersonKnowledge.Line?
    let last: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle().fill(Color.celadon).frame(width: 9, height: 9).padding(.top, 5)
                if !last { Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(DateText.short(old.fact.validUntil ?? old.fact.validFrom)).font(.callout.weight(.semibold)).monospacedDigit()
                    Label(KnowledgeTimeline.label(old.fact.kind), systemImage: KnowledgeTimeline.symbol(old.fact.kind))
                        .font(.caption).foregroundStyle(.secondary)
                    if !old.about.isEmpty { Text(old.about).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("之前（從 \(DateText.short(old.fact.validFrom))）").font(.caption).foregroundStyle(.secondary)
                    Text(old.fact.statement).foregroundStyle(.secondary).strikethrough(true, color: .secondary.opacity(0.5))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let new {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("之後").font(.caption).foregroundStyle(Color.celadon)
                        Text(new.fact.statement).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if let e = new.evidence.first {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                CitationLink(meetingId: e.meetingId, time: e.time)
                                Text("「\(e.quote)」").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, last ? 0 : 18)
        }
    }
}

/// 現在｜改變｜全部
private struct FilterBar: View {
    @Binding var selection: KnowledgeTimeline.Filter

    var body: some View {
        HStack(spacing: 2) {
            ForEach(KnowledgeTimeline.Filter.allCases) { f in
                let on = selection == f
                Button { selection = f } label: {
                    Text(f.label).font(.caption.weight(on ? .semibold : .regular))
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .foregroundStyle(on ? Color.celadon : .secondary)
                        .background(on ? Color.celadon.opacity(0.13) : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.secondary.opacity(0.07), in: Capsule())
    }
}
