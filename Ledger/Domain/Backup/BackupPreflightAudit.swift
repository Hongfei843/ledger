import Foundation

/// 恢复前备份完整性预检（docs39 §2.5 / docs43 §4.2 / DEF-16）：
/// 在删除本机数据之前审计备份 DTO；重复 UUID 会触发 SwiftData 唯一约束冲突，必须整批拒恢复，
/// 其余悬空引用/非正金额只报告不自动修，兼容旧备份的哨兵 bookId 纠正逻辑。
struct BackupPreflightReport: Equatable {
    let findings: [LedgerIntegrityAudit.Finding]
    var isClean: Bool { findings.isEmpty }

    var duplicateSummary: (entity: String, count: Int)? {
        guard let first = findings.first(where: { $0.code == "DUPLICATE_ID" }) else { return nil }
        let count = findings.filter { $0.code == "DUPLICATE_ID" && $0.entity == first.entity }.count
        return (first.entity, count)
    }
}

enum BackupPreflightAudit {
    static func audit(_ backup: LedgerBackup) -> BackupPreflightReport {
        var findings: [LedgerIntegrityAudit.Finding] = []
        func add(_ code: String, _ entity: String, _ id: UUID?, _ detail: String) {
            findings.append(LedgerIntegrityAudit.Finding(
                code: code, severity: .error, entity: entity, entityID: id, detail: detail
            ))
        }

        func checkDuplicates(_ ids: [UUID], entity: String) {
            var seen = Set<UUID>()
            for id in ids where !seen.insert(id).inserted {
                add("DUPLICATE_ID", entity, id, "备份中重复的 \(entity) UUID")
            }
        }

        checkDuplicates(backup.books.map(\.id), entity: "Book")
        checkDuplicates(backup.accounts.map(\.id), entity: "Account")
        checkDuplicates(backup.categories.map(\.id), entity: "Category")
        checkDuplicates(backup.txns.map(\.id), entity: "Txn")
        checkDuplicates(backup.claims.map(\.id), entity: "Claim")
        checkDuplicates(backup.loans.map(\.id), entity: "Loan")
        checkDuplicates(backup.budgets?.map(\.id) ?? [], entity: "Budget")

        let accountIDs = Set(backup.accounts.map(\.id))
        let categoryIDs = backup.categories.isEmpty ? nil : Set(backup.categories.map(\.id))
        let claimIDs = backup.claims.isEmpty ? nil : Set(backup.claims.map(\.id))
        let loanIDs = backup.loans.isEmpty ? nil : Set(backup.loans.map(\.id))

        for txn in backup.txns where txn.deletedAt == nil {
            if txn.amountMinor <= 0 {
                add("NON_POSITIVE_AMOUNT", "Txn", txn.id, "备份流水金额必须为正（分）")
            }
            if !accountIDs.contains(txn.accountId) {
                add("DANGLING_ACCOUNT", "Txn", txn.id, "备份流水 accountId 无对应账户")
            }
            if let counter = txn.counterAccountId, !accountIDs.contains(counter) {
                add("DANGLING_COUNTER_ACCOUNT", "Txn", txn.id, "备份流水 counterAccountId 无对应账户")
            }
            if let categoryIDs, let categoryId = txn.categoryId, !categoryIDs.contains(categoryId) {
                add("DANGLING_CATEGORY", "Txn", txn.id, "备份流水 categoryId 无对应分类")
            }
            if let claimIDs, let claimId = txn.claimId, !claimIDs.contains(claimId) {
                add("DANGLING_CLAIM", "Txn", txn.id, "备份流水 claimId 无对应报销")
            }
            if let loanIDs, let loanId = txn.loanId, !loanIDs.contains(loanId) {
                add("DANGLING_LOAN", "Txn", txn.id, "备份流水 loanId 无对应贷款")
            }
        }

        return BackupPreflightReport(findings: findings)
    }
}
