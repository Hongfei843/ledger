import Foundation

/// 商家规则冻结提案的本地存储（docs39 §2.3 / docs43 DEF-13）：
/// 只存 UserDefaults，不改 SwiftData 数据模型；提案经回放零误伤后才由 CaptureWriter 写库。
struct StoredRuleProposal: Codable, Equatable, Identifiable {
    enum Status: String, Codable {
        case pending
        case approved
        case rejected
    }

    let key: String
    let categoryID: UUID
    let bookID: UUID
    let hits: Int
    let precision: Double
    let thinking: [String]
    var status: Status

    var id: String { "\(key)|\(bookID.uuidString)" }
}

enum MerchantRuleProposalStore {
    static let storageKey = "capture.merchantRuleProposals"
    static let maxStored = 30

    static func load() -> [StoredRuleProposal] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([StoredRuleProposal].self, from: data) else { return [] }
        return decoded
    }

    static func save(_ proposals: [StoredRuleProposal]) {
        let trimmed = Array(proposals.suffix(maxStored))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    /// 只替换当前账本的 pending 提案；已批准/已拒绝的保留作历史，避免重复轰炸。
    @discardableResult
    static func replacePending(
        with candidates: [MerchantRuleSandbox.Candidate],
        bookID: UUID
    ) -> [StoredRuleProposal] {
        let decided = Set(load().filter { $0.bookID == bookID && $0.status != .pending }.map(\.id))
        let fresh = candidates
            .filter { !decided.contains("\($0.key)|\(bookID.uuidString)") }
            .map {
                StoredRuleProposal(
                    key: $0.key, categoryID: $0.categoryID, bookID: bookID,
                    hits: $0.hits, precision: $0.precision, thinking: $0.thinking, status: .pending
                )
            }
        let others = load().filter { $0.bookID != bookID || $0.status != .pending }
        let merged = others + fresh
        save(merged)
        return merged
    }

    @discardableResult
    static func decide(key: String, bookID: UUID, status: StoredRuleProposal.Status) -> [StoredRuleProposal] {
        var proposals = load()
        for index in proposals.indices where proposals[index].key == key && proposals[index].bookID == bookID {
            proposals[index].status = status
        }
        save(proposals)
        return proposals
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
