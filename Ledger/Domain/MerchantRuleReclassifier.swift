import Foundation

/// 规则重分类计划（docs39 §2.3）：只动自动识别且未受保护的 OCR 流水，
/// 手工录入 / 用户改过或锁定分类 / 报销 / 挂报销单 / 关联退款的流水永不覆盖。
enum MerchantRuleReclassifier {
    /// 已确认或受保护流水：非 OCR 来源、编辑时间明显晚于创建时间（>2 秒），
    /// 或已锁定分类（`isCategoryLocked`）、报销中（`isReimbursable`）、挂了报销单（`claimId`）或关联原支出退款（`refundOfTxnId`）。
    static func isUserConfirmed(_ txn: Txn) -> Bool {
        txn.source != .ocr || txn.updatedAt > txn.createdAt.addingTimeInterval(2)
            || txn.isCategoryLocked || txn.isReimbursable || txn.claimId != nil || txn.refundOfTxnId != nil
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
