import Foundation

/// 明细页「按日分组」的纯函数。
///
/// 抽出来的理由：
/// 1. 视图里同一份数据会被 body 引到多处（分组、本期支出、昨日支出、月环比），
///    放在这里可以「算一次、传下去」，避免同一份 1 万笔数据在每次 body 被过滤七八遍；
/// 2. 分组本身有口径（跨月边界、退款冲减当日净支出、已删除流水不参与），需要单测锁住。
enum TxnGrouping {
    struct DayGroup: Identifiable {
        let id: Date
        let day: Date
        let items: [Txn]
        let expenseMinor: Int64
    }

    /// 把区间内的流水按自然日分组，日期倒序。
    /// - 已删除流水直接丢弃（与列表口径一致）
    /// - 当日 `expenseMinor` 是该日「支出 − 退款」的净额，报销到账（source == .reimbursement）不计支出
    static func groups(
        txns: [Txn],
        interval: DateInterval,
        calendar: Calendar = AppCalendar.gregorian
    ) -> [DayGroup] {
        var buckets: [Date: [Txn]] = [:]
        buckets.reserveCapacity(64)
        for txn in txns where txn.deletedAt == nil && interval.contains(txn.occurredAt) {
            buckets[calendar.startOfDay(for: txn.occurredAt), default: []].append(txn)
        }

        return buckets.keys.sorted(by: >).map { key in
            // 同一天内同一时刻可能有多笔（如导入流水与手动转账）：用统一确定性排序，
            // 避免 SwiftData fetch 顺序变化导致明细列表行序在两次渲染/打开之间抖动。
            let items = TxnOrdering.newestFirst(buckets[key] ?? [])
            var gross: Int64 = 0
            var refund: Int64 = 0
            for txn in items {
                if txn.type == .expense && txn.source != .reimbursement {
                    gross += txn.amountMinor
                }
                if RefundService.isRefund(txn) {
                    refund += txn.amountMinor
                }
            }
            return DayGroup(
                id: key,
                day: key,
                items: items,
                expenseMinor: RefundService.netExpense(expenseMinor: gross, refundMinor: refund)
            )
        }
    }

    /// 按账户筛选：转出账户与转入账户都算「这张卡的流水」。
    /// 抽在这里是为了单测——视图里的过滤很容易把转账的另一条腿漏掉。
    static func filter(_ txns: [Txn], accountId: UUID?) -> [Txn] {
        guard let accountId else { return txns }
        return txns.filter { $0.accountId == accountId || $0.counterAccountId == accountId }
    }

    /// 区间净支出 / 收入 / 退款，与 `groups` 同源，供概要卡片使用。
    struct PeriodTotals {
        let expenseMinor: Int64
        let incomeMinor: Int64
        let refundMinor: Int64
    }

    static func totals(
        txns: [Txn],
        interval: DateInterval,
        calendar: Calendar = AppCalendar.gregorian
    ) -> PeriodTotals {
        var gross: Int64 = 0
        var income: Int64 = 0
        var refund: Int64 = 0
        for txn in txns where txn.deletedAt == nil && interval.contains(txn.occurredAt) {
            if txn.type == .expense && txn.source != .reimbursement {
                gross += txn.amountMinor
            }
            if txn.type == .income && !RefundService.isRefund(txn) {
                income += txn.amountMinor
            }
            if RefundService.isRefund(txn) {
                refund += txn.amountMinor
            }
        }
        return PeriodTotals(
            expenseMinor: RefundService.netExpense(expenseMinor: gross, refundMinor: refund),
            incomeMinor: income,
            refundMinor: refund
        )
    }
}
