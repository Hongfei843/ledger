import Foundation

/// 退款计算：把「退款」看成原支出的冲减，而不是收入。
/// 退款流水本身是一条 income，但通过 refundOfTxnId 挂在原支出上。
enum RefundService {
    static func isRefund(_ txn: Txn) -> Bool {
        txn.type == .income && txn.refundOfTxnId != nil
    }

    /// 某笔支出已退款合计（只算未删除的退款流水）
    static func refundedMinor(of txn: Txn, all: [Txn]) -> Int64 {
        all
            .filter { $0.deletedAt == nil && isRefund($0) && $0.refundOfTxnId == txn.id }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
    }

    /// 某笔支出的退款流水明细，按时间倒序
    static func refunds(of txn: Txn, all: [Txn]) -> [Txn] {
        all
            .filter { $0.deletedAt == nil && isRefund($0) && $0.refundOfTxnId == txn.id }
            .sorted { $0.occurredAt > $1.occurredAt }
    }

    /// 还能退多少（不超过原金额）
    static func remainingRefundableMinor(of txn: Txn, all: [Txn]) -> Int64 {
        guard txn.type == .expense else { return 0 }
        return max(0, txn.amountMinor - refundedMinor(of: txn, all: all))
    }

    /// 为一条退款收入寻找原支出：同账本、未删除、金额相同、日期 ±90 天内；
    /// 有商家时优先商家归一后相等/互相包含，候选多个取日期最近的一条。
    static func matchOriginal(
        amountMinor: Int64,
        payee: String?,
        date: Date,
        bookId: UUID,
        all: [Txn],
        calendar: Calendar = AppCalendar.gregorian
    ) -> Txn? {
        let key = MerchantRuleKey.normalize(payee ?? "")
        let window = calendar.date(byAdding: .day, value: 90, to: date) ?? date
        let earliest = calendar.date(byAdding: .day, value: -90, to: date) ?? date
        let candidates = all.filter { txn in
            txn.deletedAt == nil && txn.bookId == bookId && txn.type == .expense
                && txn.amountMinor == amountMinor && txn.occurredAt <= window && txn.occurredAt >= earliest
        }
        guard !candidates.isEmpty else { return nil }
        let payeeMatched = candidates.filter { txn in
            guard !key.isEmpty, key.count >= 2 else { return false }
            let other = MerchantRuleKey.normalize(txn.payee ?? "")
            return !other.isEmpty && (other == key || other.contains(key) || key.contains(other))
        }
        let pool = payeeMatched.isEmpty ? (key.isEmpty ? candidates : []) : payeeMatched
        guard !pool.isEmpty else { return nil }
        return pool.min { lhs, rhs in
            abs(lhs.occurredAt.timeIntervalSince(date)) < abs(rhs.occurredAt.timeIntervalSince(date))
        }
    }

    /// 净支出 = 支出 - 退款，最低 0（防止跨月退款把当月支出冲成负数）
    static func netExpense(expenseMinor: Int64, refundMinor: Int64) -> Int64 {
        max(0, expenseMinor - max(0, refundMinor))
    }
}
