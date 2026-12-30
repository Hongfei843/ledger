import Foundation

/// 全库结构完整性审计（docs39 §2.5 / docs43 §4.2）。
/// 只报告、绝不自动修复；用于导入后 / 备份恢复前的安全闸门。
enum LedgerIntegrityAudit {
    enum Severity: String, Equatable {
        case error
        case warning
    }

    struct Finding: Identifiable, Equatable {
        let code: String
        let severity: Severity
        let entity: String
        let entityID: UUID?
        let detail: String
        var id: String { "\(code)|\(entity)|\(entityID?.uuidString ?? "-")|\(detail)" }
    }

    struct Report: Equatable {
        let findings: [Finding]
        let txnCount: Int
        let accountCount: Int
        let categoryCount: Int
        let claimCount: Int
        let loanCount: Int

        var isClean: Bool { findings.isEmpty }
        var errorCount: Int { findings.filter { $0.severity == .error }.count }
    }

    /// 审计输入；不持有 SwiftData 上下文，视图/导入/恢复都可用同一纯函数。
    /// 传空 bookIDs / accountIDs / categoryIDs 表示「调用方没有提供该表」，跳过对应存在性校验以免误报。
    struct Input {
        var txns: [Txn] = []
        var accounts: [Account] = []
        var categories: [Ledger.Category] = []
        var claims: [Claim] = []
        var loans: [Loan] = []
        var books: [Book] = []
    }

    static func audit(_ input: Input) -> Report {
        var findings: [Finding] = []
        func add(_ code: String, _ severity: Severity, _ entity: String, _ id: UUID?, _ detail: String) {
            findings.append(Finding(code: code, severity: severity, entity: entity, entityID: id, detail: detail))
        }

        let liveTxns = input.txns.filter { $0.deletedAt == nil }
        let liveAccounts = input.accounts.filter { $0.deletedAt == nil }
        let liveCategories = input.categories.filter { $0.deletedAt == nil }
        let liveClaims = input.claims.filter { $0.deletedAt == nil }
        let liveLoans = input.loans.filter { $0.deletedAt == nil }
        let liveBooks = input.books.filter { $0.deletedAt == nil }

        let bookIDs = liveBooks.isEmpty ? nil : Set(liveBooks.map(\.id))
        let accountIDs = Set(liveAccounts.map(\.id))
        let categoryIDs = liveCategories.isEmpty ? nil : Set(liveCategories.map(\.id))
        let claimIDs = liveClaims.isEmpty ? nil : Set(liveClaims.map(\.id))
        let loanIDs = liveLoans.isEmpty ? nil : Set(liveLoans.map(\.id))
        let validTypes = Set(TxnType.allCases.map(\.rawValue))

        // 重复 UUID（导入 / 恢复前最关键的一条）
        checkDuplicateIDs(liveTxns.map(\.id), entity: "Txn", add: add)
        checkDuplicateIDs(liveAccounts.map(\.id), entity: "Account", add: add)
        checkDuplicateIDs(liveCategories.map(\.id), entity: "Category", add: add)
        checkDuplicateIDs(liveClaims.map(\.id), entity: "Claim", add: add)
        checkDuplicateIDs(liveLoans.map(\.id), entity: "Loan", add: add)
        checkDuplicateIDs(liveBooks.map(\.id), entity: "Book", add: add)

        // 账户 / 分类 / 报销 / 贷款的账本归属
        for account in liveAccounts {
            if let bookIDs, !bookIDs.contains(account.bookId) {
                add("ORPHAN_BOOK", .error, "Account", account.id, "账户归属不存在的账本")
            }
        }
        for category in liveCategories {
            if let bookIDs, !bookIDs.contains(category.bookId) {
                add("ORPHAN_BOOK", .error, "Category", category.id, "分类归属不存在的账本")
            }
        }
        for claim in liveClaims {
            if let bookIDs, !bookIDs.contains(claim.bookId) {
                add("ORPHAN_BOOK", .error, "Claim", claim.id, "报销归属不存在的账本")
            }
        }
        for loan in liveLoans {
            if let bookIDs, !bookIDs.contains(loan.bookId) {
                add("ORPHAN_BOOK", .error, "Loan", loan.id, "贷款归属不存在的账本")
            }
        }

        // 流水结构
        for txn in liveTxns {
            if txn.amountMinor <= 0 {
                add("NON_POSITIVE_AMOUNT", .error, "Txn", txn.id, "金额必须为正（分），实际 \(txn.amountMinor)")
            }
            if !validTypes.contains(txn.typeRaw) {
                add("INVALID_TXN_TYPE", .error, "Txn", txn.id, "未知流水类型 \(txn.typeRaw)")
            }
            if !accountIDs.contains(txn.accountId) {
                add("DANGLING_ACCOUNT", .error, "Txn", txn.id, "accountId 无对应账户")
            }
            if let counter = txn.counterAccountId, !accountIDs.contains(counter) {
                add("DANGLING_COUNTER_ACCOUNT", .error, "Txn", txn.id, "counterAccountId 无对应账户")
            }
            if let categoryIDs, let categoryId = txn.categoryId, !categoryIDs.contains(categoryId) {
                add("DANGLING_CATEGORY", .error, "Txn", txn.id, "categoryId 无对应分类")
            }
            if let claimIDs, let claimId = txn.claimId, !claimIDs.contains(claimId) {
                add("DANGLING_CLAIM", .error, "Txn", txn.id, "claimId 无对应报销")
            }
            if let loanIDs, let loanId = txn.loanId, !loanIDs.contains(loanId) {
                add("DANGLING_LOAN", .error, "Txn", txn.id, "loanId 无对应贷款")
            }
            if let bookIDs, !bookIDs.contains(txn.bookId) {
                add("ORPHAN_BOOK", .error, "Txn", txn.id, "流水归属不存在的账本")
            }
        }

        // 聚合溢出检查：按账本求流水总额（纯报告，不改任何统计口径）
        let byBook = Dictionary(grouping: liveTxns, by: { $0.bookId })
        for (bookId, txns) in byBook {
            let sum = MoneyArithmetic.saturatingSum(txns.map(\.amountMinor))
            if sum.didOverflow {
                add("AGGREGATE_OVERFLOW", .warning, "Book", bookId, "账本流水金额简单加总超过 Int64 分范围")
            }
        }

        return Report(
            findings: findings,
            txnCount: liveTxns.count,
            accountCount: liveAccounts.count,
            categoryCount: liveCategories.count,
            claimCount: liveClaims.count,
            loanCount: liveLoans.count
        )
    }

    private static func checkDuplicateIDs(
        _ ids: [UUID],
        entity: String,
        add: (String, Severity, String, UUID?, String) -> Void
    ) {
        var seen = Set<UUID>()
        for id in ids where !seen.insert(id).inserted {
            add("DUPLICATE_ID", .error, entity, id, "重复的 \(entity) UUID")
        }
    }
}
