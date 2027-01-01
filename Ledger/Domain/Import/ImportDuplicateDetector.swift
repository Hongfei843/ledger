import Foundation

/// 导入前的重复检测：让用户在落账之前就看到「哪几条已经有了」。
///
/// 判定顺序：
/// 1. 有订单号 / 流水号的行 → 看 `Txn.externalId` 是否已存在（跨批次 + 本批次内）；
/// 2. 没有订单号的行 → 用「同一天 + 同方向 + 同金额 + 同商户」指纹兜底
///    （部分银行表格没有稳定流水号，重复导入时靠它拦住）。
enum ImportDuplicateDetector {
    struct Fingerprint: Hashable {
        let day: Int
        let direction: Int
        let amountMinor: Int64
        let payeeKey: String
    }

    struct RowMark: Equatable {
        let index: Int
        /// 非 nil 即有提示文案（硬重复「订单号已导入」或软提示「同日同额疑似重复」），可直接展示给用户。
        let reason: String?
        /// 同 `externalId` 已在库内非软删或批内重复 → 硬重复，默认跳过。
        let isHardDuplicate: Bool
        /// 无 `externalId` 同日同额或跨源同日同额 → 软提示，默认**不**自动跳过（防两杯同价咖啡被误杀）。
        let isSoftSuggestion: Bool

        /// 兼容旧语义：硬重复为 true（软提示不算硬重复）。
        var isDuplicate: Bool { isHardDuplicate }

        init(index: Int, reason: String?, isHardDuplicate: Bool = false, isSoftSuggestion: Bool = false) {
            self.index = index
            self.reason = reason
            self.isHardDuplicate = isHardDuplicate
            self.isSoftSuggestion = isSoftSuggestion
        }
    }

    static func normalizedPayee(_ payee: String?) -> String {
        guard let payee else { return "" }
        return payee
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    static func fingerprint(
        occurredAt: Date,
        amountMinor: Int64,
        payee: String?,
        isIncome: Bool,
        calendar: Calendar = AppCalendar.gregorian
    ) -> Fingerprint? {
        let key = normalizedPayee(payee)
        guard !key.isEmpty, amountMinor != 0 else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: occurredAt)
        let day = (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
        return Fingerprint(
            day: day,
            direction: isIncome ? 1 : 0,
            amountMinor: abs(amountMinor),
            payeeKey: key
        )
    }

    static func fingerprint(for txn: Txn, calendar: Calendar = AppCalendar.gregorian) -> Fingerprint? {
        guard txn.type == .expense || txn.type == .income else { return nil }
        return fingerprint(
            occurredAt: txn.occurredAt,
            amountMinor: txn.amountMinor,
            payee: txn.payee,
            isIncome: txn.type == .income,
            calendar: calendar
        )
    }

    /// 同日同额（同方向）软提示键。
    private struct DayAmountKey: Hashable {
        let day: Int
        let direction: Int
        let amountMinor: Int64
    }

    private static func dayAmountKey(
        occurredAt: Date,
        amountMinor: Int64,
        isIncome: Bool,
        calendar: Calendar
    ) -> DayAmountKey? {
        let amount = Money.absMinor(amountMinor)
        guard amount != 0 else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: occurredAt)
        let day = (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
        return DayAmountKey(day: day, direction: isIncome ? 1 : 0, amountMinor: amount)
    }

    /// 逐行给出重复标记：
    /// - `externalId` 已在库内非软删或本批重复 → 硬重复（`isHardDuplicate`，默认跳过）；
    /// - 同日同额（含跨源不同 externalId、无 externalId）→ 软提示（`isSoftSuggestion`，默认不跳过）；
    /// - 非互转的中性行（`kind == nil` 且非 `isTransferLike`）不参与检测。
    static func analyze(
        rows: [ImportService.ExternalBillRow],
        existingTxns: [Txn],
        calendar: Calendar = AppCalendar.gregorian
    ) -> [RowMark] {
        let live = existingTxns.filter { $0.deletedAt == nil }
        var knownIds = Set(live.compactMap { id -> String? in
            guard let ext = id.externalId, !ext.isEmpty else { return nil }
            return ext
        })
        var knownDayAmounts = Set<DayAmountKey>()
        for txn in live where txn.type == .expense || txn.type == .income {
            if let key = dayAmountKey(
                occurredAt: txn.occurredAt,
                amountMinor: txn.amountMinor,
                isIncome: txn.type == .income,
                calendar: calendar
            ) {
                knownDayAmounts.insert(key)
            }
        }

        var marks: [RowMark] = []
        marks.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            // 1. externalId 硬去重对消费/收入/互转都生效（防止互转二次导入重复搬钱）
            if let externalId = row.externalId, !externalId.isEmpty {
                if knownIds.contains(externalId) {
                    marks.append(RowMark(index: index, reason: "订单号已导入", isHardDuplicate: true, isSoftSuggestion: false))
                    continue
                }
                knownIds.insert(externalId)
            }

            guard let kind = row.kind else {
                marks.append(RowMark(index: index, reason: nil, isHardDuplicate: false, isSoftSuggestion: false))
                continue
            }

            let key = dayAmountKey(
                occurredAt: row.occurredAt,
                amountMinor: row.amountMinor,
                isIncome: kind == .income,
                calendar: calendar
            )
            if let key, knownDayAmounts.contains(key) {
                marks.append(RowMark(index: index, reason: "同日同额疑似重复", isHardDuplicate: false, isSoftSuggestion: true))
            } else {
                marks.append(RowMark(index: index, reason: nil, isHardDuplicate: false, isSoftSuggestion: false))
            }
            if let key { knownDayAmounts.insert(key) }
        }
        return marks
    }

    /// 硬重复条数（订单号重复，默认跳过）。
    static func duplicateCount(_ marks: [RowMark]) -> Int {
        marks.filter(\.isHardDuplicate).count
    }

    static func softDuplicateCount(_ marks: [RowMark]) -> Int {
        marks.filter(\.isSoftSuggestion).count
    }

    /// 默认真正会入账的行数：只排除中性行与硬重复；软提示行计入可导入（除非显式 `skipSoftSuggestions: true`）。
    static func importableCount(
        rows: [ImportService.ExternalBillRow],
        marks: [RowMark],
        skipSoftSuggestions: Bool = false
    ) -> Int {
        zip(rows, marks).filter { row, mark in
            let importableKind = row.kind != nil || row.isTransferLike || row.isBankTransfer
            guard importableKind, !mark.isHardDuplicate else { return false }
            if skipSoftSuggestions && mark.isSoftSuggestion { return false }
            return true
        }.count
    }
}

// MARK: - 字段映射预览

struct ImportFieldMapping: Identifiable, Equatable {
    let id: String
    let source: String
    let target: String
}

enum ImportFieldMappingCatalog {
    /// 按来源展示「账单字段 → 轻账字段」，让用户导入前就知道每一列去了哪里。
    static func mappings(for sourceName: String) -> [ImportFieldMapping] {
        let pairs: [(String, String)]
        if sourceName.contains("微信") {
            pairs = [
                ("交易时间", "日期"),
                ("交易类型", "收支方向"),
                ("交易对方", "商户"),
                ("商品", "备注"),
                ("收/支", "类型"),
                ("金额(元)", "金额"),
                ("支付方式", "账户"),
                ("交易单号", "去重键")
            ]
        } else if sourceName.contains("支付宝") {
            pairs = [
                ("交易时间", "日期"),
                ("交易分类", "分类"),
                ("交易对方", "商户"),
                ("商品说明", "备注"),
                ("收/支", "类型"),
                ("金额", "金额"),
                ("收/付款方式", "账户"),
                ("交易订单号", "去重键")
            ]
        } else if sourceName.contains("银行") {
            pairs = [
                ("交易时间", "日期"),
                ("摘要", "分类"),
                ("对方户名", "商户"),
                ("金额", "金额"),
                ("余额", "校验"),
                ("流水号", "去重键")
            ]
        } else {
            pairs = [
                ("时间", "日期"),
                ("分类", "分类"),
                ("金额", "金额"),
                ("备注", "备注"),
                ("卡包", "账户")
            ]
        }
        return pairs.enumerated().map { index, pair in
            ImportFieldMapping(id: "\(index)-\(pair.0)", source: pair.0, target: pair.1)
        }
    }
}