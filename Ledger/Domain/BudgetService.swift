import Foundation

/// 某条预算在当月的最新进度。
struct BudgetProgress: Identifiable, Equatable {
    var budgetId: UUID
    var categoryId: UUID?
    var limitMinor: Int64
    var spentMinor: Int64

    var id: UUID { budgetId }
    var remainingMinor: Int64 { limitMinor - spentMinor }
    var isOverBudget: Bool { spentMinor > limitMinor }
    /// 0…1 之外也允许，UI 自己截断（超额时画满并标红）
    var usedRatio: Double {
        guard limitMinor > 0 else { return spentMinor > 0 ? 1 : 0 }
        return Double(spentMinor) / Double(limitMinor)
    }
}

/// 预算口径（纯函数，便于单测）：
/// - 期间按自然月，使用 `AppCalendar.gregorian`；
/// - 只算 `type == .expense` 且未删除的流水；
/// - 退款（`income` 且 `refundOfTxnId != nil`）从对应分类的支出里扣回去；
/// - 总预算（categoryId == nil）包含所有支出分类，但仍扣退款。
enum BudgetService {
    /// 某个时刻所在自然月
    static func monthRange(for date: Date, calendar: Calendar = AppCalendar.gregorian) -> DateInterval {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1))
            ?? calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// 单条预算在给定期间的已花金额（分）。
    static func spent(
        categoryId: UUID?,
        txns: [Txn],
        period: DateInterval,
        bookId: UUID? = nil
    ) -> Int64 {
        var total: Int64 = 0
        for txn in txns where txn.deletedAt == nil {
            if let bookId, txn.bookId != bookId { continue }
            guard period.contains(txn.occurredAt) else { continue }

            switch txn.type {
            case .expense:
                guard categoryId == nil || txn.categoryId == categoryId else { continue }
                total = MoneyArithmetic.saturatingAdd(total, txn.amountMinor)
            case .income:
                // 退款：挂回原支出，冲减对应分类的花费。
                // 退款流水本身可能没带 categoryId（历史 CSV 导入 / 早期数据），以原支出的分类为准（审查 P1）。
                guard let originalId = txn.refundOfTxnId else { continue }
                let refundCategory = txns.first { $0.id == originalId }?.categoryId ?? txn.categoryId
                guard categoryId == nil || refundCategory == categoryId else { continue }
                total = MoneyArithmetic.saturatingSub(total, txn.amountMinor)
            default:
                continue
            }
        }
        return max(0, total)
    }

    /// 剩余日均可用（分）：`daily = max(0, limit - spent) / 剩余天数`，天数至少 1。
    /// 无争议边界辅助，不改 `spent` 口径，也不涉及发薪日锚定/结转（见 docs43 §6.3 待拍板）。
    static func dailyAllowance(
        limitMinor: Int64,
        spentMinor: Int64,
        period: DateInterval,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> Int64 {
        let available = max(0, MoneyArithmetic.saturatingSub(limitMinor, spentMinor))
        let today = calendar.startOfDay(for: now)
        let endDay = calendar.startOfDay(for: period.end)
        let days = max(1, calendar.dateComponents([.day], from: today, to: endDay).day ?? 0)
        return available / Int64(days)
    }

    /// 批量算进度，按「已用比例从高到低」排序，总预算永远排第一。
    static func progress(
        budgets: [Budget],
        txns: [Txn],
        period: DateInterval,
        bookId: UUID? = nil
    ) -> [BudgetProgress] {
        let rows: [BudgetProgress] = budgets
            .filter { $0.deletedAt == nil }
            .filter { bookId == nil || $0.bookId == bookId }
            .map { budget in
                BudgetProgress(
                    budgetId: budget.id,
                    categoryId: budget.categoryId,
                    limitMinor: budget.limitMinor,
                    spentMinor: spent(categoryId: budget.categoryId, txns: txns, period: period, bookId: bookId)
                )
            }
        return rows.sorted { lhs, rhs in
            if (lhs.categoryId == nil) != (rhs.categoryId == nil) { return lhs.categoryId == nil }
            return lhs.usedRatio > rhs.usedRatio
        }
    }
    /// 当月已过去多少（0…1），用来判断「花超了没有」是节奏问题还是真的超支。
    static func paceRatio(period: DateInterval, now: Date = Date()) -> Double {
        let total = period.end.timeIntervalSince(period.start)
        guard total > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(period.start)
        return min(1, max(0, elapsed / total))
    }

    /// 按当前节奏线性外推的月底花费。已经过完的月份直接返回实际花费。
    static func projected(spent: Int64, period: DateInterval, now: Date = Date()) -> Int64 {
        let pace = paceRatio(period: period, now: now)
        guard pace > 0.02, pace < 1 else { return spent }
        let raw = Double(spent) / pace
        guard raw.isFinite else { return spent }
        if raw >= Double(Int64.max) { return Int64.max }
        if raw <= Double(Int64.min) { return Int64.min }
        return Int64(raw)
    }

}
