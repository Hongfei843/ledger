import Foundation

/// 规则重分类计划（docs39 §2.3）：只动自动识别且未被用户确认的 OCR 流水，
/// 手工录入 / 用户改过的 confirmed 流水永不覆盖。
enum MerchantRuleReclassifier {
    /// 用户手工确认过的流水：非 OCR 来源，或编辑时间明显晚于创建时间（>2 秒）。
    static func isUserConfirmed(_ txn: Txn) -> Bool {
        txn.source != .ocr || txn.updatedAt > txn.createdAt.addingTimeInterval(2)
    }

    static func plan(txns: [Txn], ruleKey: String, categoryID: UUID) -> [UUID] {
        txns.compactMap { txn in
            guard txn.deletedAt == nil, txn.type == .expense,
                  !isUserConfirmed(txn), txn.categoryId != categoryID,
                  MerchantRuleEngine.containsKeyword(ruleKey, in: txn.payee ?? "") else { return nil }
            return txn.id
        }
    }
}
