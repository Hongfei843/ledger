import Foundation

/// 导入两遍式「行级错误聚合 + 任一非法整批不写」纯函数守门（docs39 §2.6 / docs43 §4.2）。
/// 不改任何现有导入口径；调用方在写库前先跑一遍，有错误就整批拒绝并展示行号。
struct ImportBatchRow {
    let line: Int
    let amountMinor: Int64?
    let occurredAt: Date?
    let accountHint: String?
    let externalId: String?
}

struct ImportBatchIssue: Equatable, Identifiable {
    let line: Int
    let code: String
    let message: String
    var id: String { "\(line)|\(code)" }
}

struct ImportBatchVerdict: Equatable {
    let issues: [ImportBatchIssue]
    let validCount: Int
    /// 本批内重复 externalId 条数（属于错误，整批拒绝）；库里已存在的 externalId 属于跳过，不算错误。
    let batchDuplicateCount: Int
    /// 与库中已有记录重复的条数（导入期按幂等跳过）。
    let knownDuplicateCount: Int

    var shouldWrite: Bool { issues.isEmpty && validCount > 0 }
}

enum ImportBatchValidator {
    static func validate(
        rows: [ImportBatchRow],
        knownExternalIds: Set<String> = [],
        /// 导入器有默认账户兜底时，账户列为空是合法的，不判行级错误。
        requireAccountHint: Bool = true,
        /// 保留既有「同批重复 externalId 跳过而非整批拒绝」语义时传 true。
        allowDuplicateExternalIds: Bool = false
    ) -> ImportBatchVerdict {
        var issues: [ImportBatchIssue] = []
        var seenExternalIds: Set<String> = []
        var validCount = 0
        var batchDuplicateCount = 0
        var knownDuplicateCount = 0

        for row in rows {
            if let amount = row.amountMinor {
                if amount <= 0 {
                    issues.append(ImportBatchIssue(line: row.line, code: "NON_POSITIVE_AMOUNT", message: "第 \(row.line) 行金额必须为正"))
                }
            } else {
                issues.append(ImportBatchIssue(line: row.line, code: "MISSING_AMOUNT", message: "第 \(row.line) 行缺少金额"))
            }
            if row.occurredAt == nil {
                issues.append(ImportBatchIssue(line: row.line, code: "MISSING_DATE", message: "第 \(row.line) 行缺少交易日期"))
            }
            if requireAccountHint && (row.accountHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                issues.append(ImportBatchIssue(line: row.line, code: "MISSING_ACCOUNT", message: "第 \(row.line) 行缺少账户信息"))
            }
            if let externalId = row.externalId?.trimmingCharacters(in: .whitespacesAndNewlines), !externalId.isEmpty {
                if seenExternalIds.contains(externalId) {
                    batchDuplicateCount += 1
                    if !allowDuplicateExternalIds {
                        issues.append(ImportBatchIssue(line: row.line, code: "BATCH_DUPLICATE_ID", message: "第 \(row.line) 行订单号在本批内重复"))
                    }
                } else {
                    seenExternalIds.insert(externalId)
                    if knownExternalIds.contains(externalId) { knownDuplicateCount += 1 }
                }
            }
            validCount += 1
        }

        let amounts = rows.compactMap(\.amountMinor).filter { $0 > 0 }
        if MoneyArithmetic.saturatingSum(amounts).didOverflow {
            issues.append(ImportBatchIssue(line: 0, code: "AGGREGATE_OVERFLOW", message: "整批金额合计超过 Int64 分上限"))
        }

        return ImportBatchVerdict(
            issues: issues,
            validCount: validCount,
            batchDuplicateCount: batchDuplicateCount,
            knownDuplicateCount: knownDuplicateCount
        )
    }
}
