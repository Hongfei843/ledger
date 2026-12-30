import Foundation

struct BillCompareResult {
    let totalRows: Int
    let matchedCount: Int
    /// 文件里有、App 里没有 → 漏记
    let missing: [BillRow]
    /// App 里有、文件里没有（限定在文件时间范围内）→ 可能多记
    let extra: [Txn]
}

/// 把账单行与本地流水做匹配：
/// 同方向 + 金额相同 + 日期相差不超过 N 天，一对一消耗。
enum BillMatcher {
    static func compare(
        rows: [BillRow],
        transactions: [Txn],
        windowDays: Int = 1,
        calendar: Calendar = AppCalendar.gregorian
    ) -> BillCompareResult {
        // 转账也算「已经记过」：账单里的还款、提现、零钱互转被导入成转账后，
        // 比对时如果把它们排除在外，就会一直提示「漏记 N 条」。
        let live = transactions.filter {
            $0.deletedAt == nil && ($0.type == .expense || $0.type == .income || $0.type == .transfer)
        }
        var byExternalId: [String: Txn] = [:]
        for txn in live {
            if let externalId = txn.externalId { byExternalId[externalId] = txn }
        }
        var used = Set<UUID>()
        var missing: [BillRow] = []
        var matched = 0

        let sortedRows = rows.sorted { $0.occurredAt < $1.occurredAt }

        for row in sortedRows {
            // 有订单号就先按订单号认：日期因为时区/跨零点对不上时，不该算漏记。
            if let externalId = row.externalId,
               let known = byExternalId[externalId],
               !used.contains(known.id) {
                used.insert(known.id)
                matched += 1
                continue
            }

            var best: (txn: Txn, gap: Int)?

            for txn in live where !used.contains(txn.id) {
                // 转账的符号取决于账户方向（转出为负、转入为正），账单里的还款/提现也一样，
                // 所以转账只比绝对金额，不要求符号一致。
                let sameAmount = txn.type == .transfer
                    ? abs(txn.amountMinor) == abs(row.amountMinor)
                    : txn.amountMinor == row.amountMinor
                guard sameAmount else { continue }
                if txn.type != .transfer {
                    let txnIsIncome = txn.type == .income
                    guard txnIsIncome == row.isIncome else { continue }
                }
                let gap = abs(calendar.dateComponents(
                    [.day],
                    from: calendar.startOfDay(for: txn.occurredAt),
                    to: calendar.startOfDay(for: row.occurredAt)
                ).day ?? 99)
                guard gap <= windowDays else { continue }
                if let current = best {
                    if gap < current.gap {
                        best = (txn, gap)
                    }
                } else {
                    best = (txn, gap)
                }
            }

            if let best {
                used.insert(best.txn.id)
                matched += 1
            } else {
                missing.append(row)
            }
        }

        // 只在文件覆盖的时间范围内判断「多记」，否则会把历史全算进来
        var extra: [Txn] = []
        if let first = sortedRows.first?.occurredAt, let last = sortedRows.last?.occurredAt {
            let lower = calendar.date(byAdding: .day, value: -windowDays, to: calendar.startOfDay(for: first)) ?? first
            let upper = calendar.date(byAdding: .day, value: windowDays + 1, to: calendar.startOfDay(for: last)) ?? last
            extra = live.filter { txn in
                !used.contains(txn.id) && txn.occurredAt >= lower && txn.occurredAt < upper
            }
        }

        return BillCompareResult(
            totalRows: rows.count,
            matchedCount: matched,
            missing: missing,
            extra: extra
        )
    }
}
