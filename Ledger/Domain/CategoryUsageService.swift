import Foundation

/// 一个分类在指定期间（通常是自然月）的使用概况。
struct CategoryMonthUsage: Equatable {
    /// 净支出（分）：支出合计 − 已挂回原分类的退款，最低 0。
    let spentMinor: Int64
    /// 期间内该分类的支出笔数（不含退款流水；全额退款的原支出仍算 1 笔）。
    let count: Int
}

/// 分类管理页右列「本月金额 / N 笔」的唯一口径出口。
///
/// 与 `BudgetService.spent` 一致：
/// - 只统计未删除流水；
/// - 支出按 `categoryId` 归集；没有分类的支出不计入任何分类；
/// - 退款（`income` 且 `refundOfTxnId != nil`）冲减原支出的分类（原支出缺失/无分类时退回退款行自身分类）；
/// - 每个分类净额下限 0，防止跨月退款把本月冲成负数；
/// - 笔数只数支出流水，不把退款流水算成新的一笔消费。
enum CategoryUsageService {
    static func monthlyUsage(
        txns: [Txn],
        period: DateInterval,
        bookId: UUID? = nil
    ) -> [UUID: CategoryMonthUsage] {
        var spentByCategory: [UUID: Int64] = [:]
        var countByCategory: [UUID: Int] = [:]
        let txnsById = Dictionary(txns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for txn in txns where txn.deletedAt == nil {
            if let bookId, txn.bookId != bookId { continue }
            guard period.contains(txn.occurredAt) else { continue }

            switch txn.type {
            case .expense:
                guard let categoryId = txn.categoryId else { continue }
                spentByCategory[categoryId, default: 0] += txn.amountMinor
                countByCategory[categoryId, default: 0] += 1
            case .income:
                guard let originalId = txn.refundOfTxnId else { continue }
                // 退款行本身可能没带 categoryId（历史导入 / 早期数据），以原支出的分类为准。
                guard let categoryId = txnsById[originalId]?.categoryId ?? txn.categoryId else { continue }
                spentByCategory[categoryId, default: 0] -= txn.amountMinor
            default:
                continue
            }
        }

        let ids = Set(spentByCategory.keys).union(countByCategory.keys)
        return Dictionary(uniqueKeysWithValues: ids.map { id in
            (
                id,
                CategoryMonthUsage(
                    spentMinor: max(0, spentByCategory[id] ?? 0),
                    count: countByCategory[id] ?? 0
                )
            )
        })
    }
}
