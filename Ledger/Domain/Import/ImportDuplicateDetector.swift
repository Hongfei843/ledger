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
        /// 非 nil 即重复；文案直接展示给用户
        let reason: String?
        var isDuplicate: Bool { reason != nil }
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

    /// 逐行给出重复标记；中性行（不计收支，不落账）不参与检测。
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
        var knownFingerprints = Set(live.compactMap { fingerprint(for: $0, calendar: calendar) })

        var marks: [RowMark] = []
        marks.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            guard let kind = row.kind else {
                marks.append(RowMark(index: index, reason: nil))
                continue
            }
            if let externalId = row.externalId, !externalId.isEmpty {
                if knownIds.contains(externalId) {
                    marks.append(RowMark(index: index, reason: "订单号已导入"))
                    continue
                }
                knownIds.insert(externalId)
                // 同一批次里后续没有订单号的行，仍要用这条已带订单号的行做指纹兜底。
                if let fp = fingerprint(
                    occurredAt: row.occurredAt,
                    amountMinor: row.amountMinor,
                    payee: row.payee,
                    isIncome: kind == .income,
                    calendar: calendar
                ) {
                    knownFingerprints.insert(fp)
                }
                marks.append(RowMark(index: index, reason: nil))
                continue
            }
            let fp = fingerprint(
                occurredAt: row.occurredAt,
                amountMinor: row.amountMinor,
                payee: row.payee,
                isIncome: kind == .income,
                calendar: calendar
            )
            if let fp, knownFingerprints.contains(fp) {
                marks.append(RowMark(index: index, reason: "同日同额同商户"))
                continue
            }
            if let fp { knownFingerprints.insert(fp) }
            marks.append(RowMark(index: index, reason: nil))
        }
        return marks
    }

    static func duplicateCount(_ marks: [RowMark]) -> Int {
        marks.filter(\.isDuplicate).count
    }

    /// 真正会入账的行数（排除中性行与重复行）
    static func importableCount(rows: [ImportService.ExternalBillRow], marks: [RowMark]) -> Int {
        zip(rows, marks).filter { $0.0.kind != nil && !$0.1.isDuplicate }.count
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