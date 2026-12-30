import Foundation

/// 数据健康度的一次计算结果。
///
/// 原来这套判断写死在 `DataHealthView` 的 computed property 里，没有测试覆盖，
/// 阈值（30 天未对账 / 45 天未提交 / 5% 未分类 / 50% 无备注）只能靠肉眼确认。
/// 抽成纯函数之后，逻辑可以单测，视图只负责渲染。
enum DataHealthRoute: String, Equatable {
    case reconciliation
    case reimbursement
    case accounts
    case categories
    case duplicates
}

struct DataHealthIssue: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let level: InsightLevel
    let route: DataHealthRoute?
}

struct DataHealthReport: Equatable {
    let score: Int
    let issues: [DataHealthIssue]
    let txnCount: Int
    let accountCount: Int
    let unclassifiedRatio: Double

    /// 建议阈值：未对账 30 天、垫付 45 天、未分类 5%、无备注 50%。
    /// - Parameter bookId: 只看这个账本的数据；传 nil 表示不区分账本（仅测试用）。
    static func make(
        txns: [Txn],
        accounts: [Account],
        claims: [Claim],
        statements: [Statement],
        bookId: UUID? = nil,
        categories: [Ledger.Category] = [],
        seedVersion: Int = SeedData.storedVersion,
        targetSeedVersion: Int = SeedData.currentVersion,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> DataHealthReport {
        let inBook: (UUID) -> Bool = { id in bookId == nil || id == bookId }
        let liveTxns = txns.filter { $0.deletedAt == nil && inBook($0.bookId) }
        let liveAccounts = accounts.filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && inBook($0.bookId) }
        let liveClaims = Dictionary(
            claims.filter { $0.deletedAt == nil && inBook($0.bookId) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // 账单没有 bookId，只能按「属于本账本的账户」反查
        let accountIds = Set(liveAccounts.map(\.id))
        let liveStatements = statements.filter { $0.deletedAt == nil && accountIds.contains($0.accountId) }

        // 分类表为空时不做孤儿判断：调用方没传分类，不能因此把每笔带分类的流水都算成孤儿。
        let liveCategoryIds = Set(categories.filter { $0.deletedAt == nil && inBook($0.bookId) }.map(\.id))
        let orphanTxns: [Txn]
        if categories.isEmpty {
            orphanTxns = []
        } else {
            orphanTxns = liveTxns.filter { txn in
                guard txn.type.countsAsCashFlow, let categoryId = txn.categoryId else { return false }
                return !liveCategoryIds.contains(categoryId)
            }
        }

        let classifiable = liveTxns.filter { $0.type.countsAsCashFlow }
        let uncategorized = classifiable.filter { $0.categoryId == nil }
        let unclassifiedRatio: Double = classifiable.isEmpty
            ? 0
            : Double(uncategorized.count) / Double(classifiable.count)

        let reconcileThreshold = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let activeAccountIds = Set(liveTxns.flatMap { [$0.accountId, $0.counterAccountId].compactMap { $0 } })
        let staleAccounts = liveAccounts.filter {
            ($0.lastReconciledAt ?? .distantPast) < reconcileThreshold
                && (activeAccountIds.contains($0.id) || $0.openingBalanceMinor != 0)
        }

        let claimThreshold = calendar.date(byAdding: .day, value: -45, to: now) ?? now
        let overdueClaims = liveTxns.filter { txn in
            guard txn.type == .expense, txn.isReimbursable, txn.occurredAt < claimThreshold else { return false }
            guard let claimId = txn.claimId, let claim = liveClaims[claimId] else { return true }
            return claim.status == .draft
        }

        let openStatements = liveStatements.filter { !$0.isSettled }

        var buckets: [String: Int] = [:]
        for txn in liveTxns {
            let day = AppCalendar.startOfDay(txn.occurredAt).timeIntervalSince1970
            let key = "\(Int(day))|\(txn.typeRaw)|\(txn.amountMinor)|\(txn.accountId.uuidString)|\(txn.counterAccountId?.uuidString ?? "")|\(txn.note ?? "")"
            buckets[key, default: 0] += 1
        }
        let duplicateGroupCount = buckets.values.filter { $0 > 1 }.count

        let withoutNoteRatio: Double = classifiable.isEmpty
            ? 0
            : Double(classifiable.filter { ($0.note ?? "").isEmpty }.count) / Double(classifiable.count)

        var issues: [DataHealthIssue] = []

        if !staleAccounts.isEmpty {
            issues.append(DataHealthIssue(
                id: "stale",
                title: "\(staleAccounts.count) 个账户超过 30 天未对账",
                detail: "账面可能已经和银行实际对不上，建议逐账户核对一次",
                symbol: "arrow.triangle.2.circlepath",
                level: .warning,
                route: .reconciliation
            ))
        }

        if !overdueClaims.isEmpty {
            let total = overdueClaims.reduce(Int64(0)) { $0 + $1.amountMinor }
            issues.append(DataHealthIssue(
                id: "claim",
                title: "\(overdueClaims.count) 笔垫付超过 45 天未提交",
                detail: "合计 \(Money.format(total))，越拖越难报",
                symbol: "clock.badge.exclamationmark",
                level: .warning,
                route: .reimbursement
            ))
        }

        if !openStatements.isEmpty {
            let total = openStatements.reduce(Int64(0)) { $0 + $1.outstandingMinor }
            issues.append(DataHealthIssue(
                id: "statement",
                title: "\(openStatements.count) 张信用卡账单未结清",
                detail: "待还合计 \(Money.format(total))",
                symbol: "creditcard",
                level: .warning,
                route: .accounts
            ))
        }

        if unclassifiedRatio > 0.05 {
            issues.append(DataHealthIssue(
                id: "uncategorized",
                title: "\(uncategorized.count) 笔流水没有分类",
                detail: "占全部记录 \(String(format: "%.0f%%", unclassifiedRatio * 100))，会让统计失真",
                symbol: "questionmark.circle",
                level: .info,
                route: .categories
            ))
        }

        if duplicateGroupCount > 0 {
            issues.append(DataHealthIssue(
                id: "duplicate",
                title: "\(duplicateGroupCount) 组疑似重复记录",
                detail: "同一天、同金额、同账户、同备注出现多次，可能是重复记账",
                symbol: "doc.on.doc",
                level: .info,
                route: .duplicates
            ))
        }

        if withoutNoteRatio > 0.5 && liveTxns.count > 20 {
            issues.append(DataHealthIssue(
                id: "note",
                title: "过半记录没有备注",
                detail: "备注是日后回忆和 AI 分析的关键，建议至少写个关键词",
                symbol: "text.alignleft",
                level: .info,
                route: nil
            ))
        }

        if !orphanTxns.isEmpty {
            issues.append(DataHealthIssue(
                id: "orphan-category",
                title: "\(orphanTxns.count) 笔流水的分类已不存在",
                detail: "这些记录会显示成「未分类」；可以在分类管理里重建同名分类，或逐笔改分类",
                symbol: "questionmark.folder",
                level: .warning,
                route: .categories
            ))
        }

        if seedVersion < targetSeedVersion {
            issues.append(DataHealthIssue(
                id: "seed-upgrade",
                title: "分类表还是旧版本（v\(seedVersion)）",
                detail: "最新是 v\(targetSeedVersion)；下次启动会自动合并旧分类、补齐新分类，不用手动处理",
                symbol: "arrow.triangle.2.circlepath",
                level: .info,
                route: .categories
            ))
        }

        if issues.isEmpty && !liveTxns.isEmpty {
            issues.append(DataHealthIssue(
                id: "ok",
                title: "账本状态良好",
                detail: "没有发现未对账、超期报销或疑似重复的问题",
                symbol: "checkmark.seal",
                level: .positive,
                route: nil
            ))
        }

        var score = 100
        if !staleAccounts.isEmpty { score -= min(30, staleAccounts.count * 10) }
        if !overdueClaims.isEmpty { score -= 15 }
        if !openStatements.isEmpty { score -= 10 }
        if unclassifiedRatio > 0.05 { score -= Int(min(25, unclassifiedRatio * 100)) }
        if duplicateGroupCount > 0 { score -= 5 }
        if !orphanTxns.isEmpty { score -= min(15, orphanTxns.count) }

        return DataHealthReport(
            score: max(0, score),
            issues: issues,
            txnCount: liveTxns.count,
            accountCount: liveAccounts.count,
            unclassifiedRatio: unclassifiedRatio
        )
    }
}
