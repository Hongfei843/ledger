import Foundation

/// 导入补录早于「余额校准」锚点的历史流水时，对校准锚点差额的调整记录。
/// 作为 Optional 字段挂进 `ImportBatch`（兼容旧 JSON 解码），整批撤销时按幸存流水精确恢复。
struct CalibrationAbsorptionRecord: Codable, Equatable {
    /// 被调整的校准锚点流水 id。
    var txnId: UUID
    /// 所属账户 id。
    var accountId: UUID
    /// 校准生效时刻（锚点流水的 `occurredAt`）：只吸收严格早于此时间的历史补录，之后的新消费照常扣减余额。
    var cutoffDate: Date
    /// 本次吸收前的校准锚点原始差额（分）。
    var originalAmountMinor: Int64
    /// 本次吸收后写入的校准锚点新差额（分）。
    var appliedAmountMinor: Int64
}

/// 校准时间线保护：先校准余额、后补导过去流水时，保持「校准时刻已对齐的当前余额」不被过去流水冲偏。
///
/// 原理（严格会计恒等式，不动期初、不计收支）：
/// 账户余额 = 期初 + Σ未删流水余额增量。校准锚点是一条 `type == .adjustment && note == "余额校准"` 的流水，
/// 校准后当前余额已被对齐为真实余额 `C`。此后补导一批发生在锚点时刻 `T0` 之前的流水，若它们对某账户的净余额增量为 `d`，
/// 则把锚点差额改为 `adj_new = adj_old - d`，新余额变为 `C + d - d = C`（严格不变）；
/// 而 `occurredAt >= T0`（校准之后才发生的新交易）照常累加进当前余额。
/// 撤销导入批次时，已撤流水不再计余额，对仍幸存未撤的早于 `T0` 流水重算净增量 `d_remain`，把锚点恢复为 `original - d_remain`。
enum CalibrationTimelineGuard {
    static let calibrationNote = "余额校准"

    /// 单条流水对指定账户的余额增量，规则与 `BalanceService` 逐字一致（转账 accountId 减、counterAccountId 加）。
    static func balanceDelta(for accountId: UUID, txn: Txn) -> Int64 {
        guard txn.deletedAt == nil else { return 0 }
        switch txn.type {
        case .transfer:
            var d: Int64 = 0
            if txn.accountId == accountId { d -= txn.amountMinor }
            if txn.counterAccountId == accountId { d += txn.amountMinor }
            return d
        case .expense:
            return txn.accountId == accountId ? -txn.amountMinor : 0
        case .income:
            return txn.accountId == accountId ? txn.amountMinor : 0
        case .adjustment:
            return txn.accountId == accountId ? txn.amountMinor : 0
        case .loanPayment:
            return 0
        }
    }

    /// 找账户最新一条未删的「余额校准」锚点流水（绝不拿普通对账调整或本批新插入流水当锚点）。
    static func latestCalibrationAnchor(
        accountId: UUID,
        in txns: [Txn],
        excludingIds: Set<UUID> = []
    ) -> Txn? {
        txns.filter {
            $0.deletedAt == nil
                && !excludingIds.contains($0.id)
                && $0.type == .adjustment
                && ($0.note == calibrationNote || $0.note == "对账校准")
                && $0.accountId == accountId
        }.sorted { lhs, rhs in
            if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }.first
    }

    /// 在导入写库刷新余额之前调用：把早于各账户最近校准时刻的本批历史净变动吸收进该账户最新校准锚点差额。
    /// - Returns: 本次实际发生差额改写的校准锚点记录（未校准账户、晚于校准的新交易或净增量为 0 时不产生记录）。
    static func absorbPreCalibrationHistory(
        insertedTxns: [Txn],
        allTxns: [Txn],
        now: Date = Date()
    ) -> [CalibrationAbsorptionRecord] {
        guard !insertedTxns.isEmpty else { return [] }
        let insertedIds = Set(insertedTxns.map(\.id))
        var candidateAccountIds = Set<UUID>()
        for txn in insertedTxns where txn.deletedAt == nil {
            candidateAccountIds.insert(txn.accountId)
            if let counter = txn.counterAccountId { candidateAccountIds.insert(counter) }
        }

        var records: [CalibrationAbsorptionRecord] = []
        for accountId in candidateAccountIds.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let anchor = latestCalibrationAnchor(accountId: accountId, in: allTxns, excludingIds: insertedIds) else {
                continue
            }
            let cutoff = anchor.occurredAt
            var netDelta: Int64 = 0
            var overflow = false
            for txn in insertedTxns where txn.occurredAt < cutoff && txn.deletedAt == nil {
                let d = balanceDelta(for: accountId, txn: txn)
                let (sum, ov) = netDelta.addingReportingOverflow(d)
                if ov { overflow = true; break }
                netDelta = sum
            }
            guard !overflow, netDelta != 0 else { continue }
            let oldAmount = anchor.amountMinor
            let (newAmount, subOverflow) = oldAmount.subtractingReportingOverflow(netDelta)
            guard !subOverflow else { continue }

            anchor.amountMinor = newAmount
            anchor.updatedAt = now
            records.append(CalibrationAbsorptionRecord(
                txnId: anchor.id,
                accountId: accountId,
                cutoffDate: cutoff,
                originalAmountMinor: oldAmount,
                appliedAmountMinor: newAmount
            ))
        }
        return records
    }

    /// 撤销导入批次时、在把待撤流水标记 `deletedAt` 之前调用：
    /// 对本次实际撤掉的、早于 cutoff 的流水余额增量 `d_removed` 直接加回校准锚点（`anchor += d_removed`）。
    /// 增量补偿与撤销先后顺序、同锚点其它批次叠加完全无关：当前已对齐余额严格保持守恒。
    @discardableResult
    static func restoreAbsorptions(
        _ records: [CalibrationAbsorptionRecord],
        removedBatchTxns: [Txn],
        allTxns: [Txn],
        now: Date = Date()
    ) -> Bool {
        guard !records.isEmpty, !removedBatchTxns.isEmpty else { return false }
        var changed = false
        for record in records {
            guard let anchor = allTxns.first(where: {
                $0.id == record.txnId
                    && $0.deletedAt == nil
                    && $0.type == .adjustment
                    && $0.accountId == record.accountId
            }) else { continue }
            var removedDelta: Int64 = 0
            var overflow = false
            for txn in removedBatchTxns where txn.occurredAt < record.cutoffDate {
                let d = balanceDelta(for: record.accountId, txn: txn)
                let (sum, ov) = removedDelta.addingReportingOverflow(d)
                if ov { overflow = true; break }
                removedDelta = sum
            }
            guard !overflow, removedDelta != 0 else { continue }
            let (restored, addOverflow) = anchor.amountMinor.addingReportingOverflow(removedDelta)
            guard !addOverflow else { continue }
            anchor.amountMinor = restored
            anchor.updatedAt = now
            changed = true
        }
        return changed
    }
}
