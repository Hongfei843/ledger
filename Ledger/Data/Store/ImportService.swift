import Foundation
import SwiftData

struct ImportSummary {
    var inserted: Int = 0
    var skippedDuplicate: Int = 0
    var skippedInvalid: Int = 0
    var skippedNeutral: Int = 0
    var categoriesCreated: Int = 0
    var categoriesMatched: Int = 0
    var unmatchedCategory: Int = 0
    var accountsCreated: Int = 0
    var unmatchedAccount: Int = 0

    var description: String {
        var parts = ["导入 \(inserted) 条"]
        if categoriesMatched > 0 { parts.append("\(categoriesMatched) 类自动归类") }
        if categoriesCreated > 0 { parts.append("新建 \(categoriesCreated) 类") }
        if unmatchedCategory > 0 { parts.append("\(unmatchedCategory) 条未见过的分类，先记「其他」") }
        if accountsCreated > 0 { parts.append("新建 \(accountsCreated) 个账户") }
        if skippedDuplicate > 0 { parts.append("重复跳过 \(skippedDuplicate) 条") }
        if skippedNeutral > 0 { parts.append("\(skippedNeutral) 条转账/还款类未计入收支") }
        if skippedInvalid > 0 { parts.append("无效 \(skippedInvalid) 条") }
        return parts.joined(separator: "，")
    }
}

/// 一次导入的回执：关掉预览之后，还能在导入页看到「上次导了多少、合计多少」。
/// 用 `UserDefaults` 存 JSON，不落数据库——它只是给人对账用的，不该进备份。
struct ImportReceipt: Codable, Equatable {
    var importedAt: Date
    var sourceName: String
    var inserted: Int
    var skippedDuplicate: Int
    var skippedNeutral: Int
    var expenseCount: Int
    var expenseMinor: Int64
    var incomeCount: Int
    var incomeMinor: Int64
    var accountsCreated: Int

    private static let key = "import.lastReceipt"

    static func load() -> ImportReceipt? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ImportReceipt.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }

    /// 「9 月 1 日 14:32 · 支付宝：支出 29 笔 ¥2,930.04 · 收入 6 笔 ¥24,078.00」
    var text: String {
        let stamp = DateFormatter.ledgerShort.string(from: importedAt)
        var parts = ["\(sourceName)：支出 \(expenseCount) 笔 \(Money.format(expenseMinor))",
                     "收入 \(incomeCount) 笔 \(Money.format(incomeMinor))"]
        if skippedNeutral > 0 { parts.append("转账 \(skippedNeutral) 条未计入") }
        if skippedDuplicate > 0 { parts.append("重复 \(skippedDuplicate) 条") }
        return stamp + " · " + parts.joined(separator: " · ")
    }
}

enum ImportError: LocalizedError {
    case invalidDefaultAccount
    case invalidCategory
    case invalidBatch([ImportBatchIssue])
    case saveFailed(String)
    case balanceRefreshFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDefaultAccount:
            return "默认账户不属于当前账本，或已归档/删除。请重新选择当前账本中的有效账户。"
        case .invalidCategory:
            return "导入分类不属于当前账本，或已归档/删除。"
        case .invalidBatch(let issues):
            let preview = issues.prefix(3).map(\.message).joined(separator: "；")
            return "整批导入未写入：\(issues.count) 处行级错误（\(preview)）。"
        case .saveFailed(let message):
            return "导入保存失败，未确认写入数据：\(message)"
        case .balanceRefreshFailed(let message):
            return "流水已导入，但余额缓存刷新失败。请重新打开 App 核对余额：\(message)"
        }
    }
}

enum ImportService {
    /// 把解析后的 Cookie 记录写入本地库。幂等：靠 externalId 去重。
    @discardableResult
    static func importCookie(
        records: [CookieRecord],
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext,
        autoMatchCategories: Bool = true
    ) throws -> ImportSummary {
        var summary = ImportSummary()

        let existingTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        // 软删除的记录不应继续占用 externalId，否则删掉后无法重新导入同一批账单。
        var knownExternalIds = Set(existingTxns.filter { $0.deletedAt == nil }.compactMap { $0.externalId })

        let allCategories = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { $0.bookId == bookId }
        var categoryIndex: [String: Category] = [:]
        for category in allCategories where category.deletedAt == nil && !category.isArchived {
            categoryIndex["\(category.kind.rawValue)|\(category.name)"] = category
        }

        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        guard allAccounts.contains(where: {
            $0.id == defaultAccountId && $0.bookId == bookId
                && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
        }) else {
            throw ImportError.invalidDefaultAccount
        }
        var accountIndex: [String: Account] = [:]
        for account in allAccounts where account.deletedAt == nil && !account.isArchived && account.bookId == bookId {
            accountIndex[account.name] = account
        }

        var maxSort = (allCategories.map { $0.sortOrder }.max() ?? 0) + 1

        // 两遍式整批原子：写任何分类/账户/流水之前先跑行级错误聚合，
        // 任一非法行或合计溢出则整批拒绝，绝不留下半截导入。
        if !records.isEmpty {
            let rows = records.enumerated().map { index, record in
                ImportBatchRow(
                    line: index + 3,
                    amountMinor: record.amountMinor,
                    occurredAt: record.occurredAt,
                    accountHint: nil,
                    externalId: record.externalId
                )
            }
            let verdict = ImportBatchValidator.validate(
                rows: rows,
                knownExternalIds: knownExternalIds,
                requireAccountHint: false,
                allowDuplicateExternalIds: true
            )
            guard verdict.shouldWrite else {
                throw ImportError.invalidBatch(verdict.issues.filter { $0.code != "BATCH_DUPLICATE_ID" })
            }
        }

        for record in records {
            if let externalId = record.externalId {
                if knownExternalIds.contains(externalId) {
                    summary.skippedDuplicate += 1
                    continue
                }
            }

            let kind: CategoryKind = record.isIncome ? .income : .expense
            let categoryKey = "\(kind.rawValue)|\(record.primaryCategory)"
            let category: Category
            if let existing = categoryIndex[categoryKey] {
                category = existing
            } else if autoMatchCategories,
                      let matched = CategoryMatcher.match(
                          name: record.primaryCategory,
                          kind: kind,
                          categories: allCategories.filter { $0.deletedAt == nil && !$0.isArchived }
                      ) {
                // 外部叫法（美食 / App 订阅 / 电费）落到已有分类，避免分类表膨胀
                category = matched
                categoryIndex[categoryKey] = matched
                summary.categoriesMatched += 1
            } else {
                let created = Category(
                    bookId: bookId,
                    name: record.primaryCategory,
                    kind: kind,
                    iconEmoji: record.emoji ?? (kind == .income ? "💰" : "📦"),
                    sortOrder: maxSort
                )
                maxSort += 1
                context.insert(created)
                categoryIndex[categoryKey] = created
                summary.categoriesCreated += 1
                category = created
            }

            var accountId = defaultAccountId
            if let name = record.accountName {
                if let existing = accountIndex[name] {
                    accountId = existing.id
                } else {
                    let created = Account(
                        bookId: bookId,
                        name: name,
                        type: inferAccountType(from: name),
                        iconEmoji: "💳",
                        sortOrder: 90
                    )
                    created.bankId = BankPreset.match(name: name)?.id
                    context.insert(created)
                    accountIndex[name] = created
                    summary.accountsCreated += 1
                    accountId = created.id
                }
            }

            let txn = Txn(
                bookId: bookId,
                type: record.isIncome ? .income : .expense,
                amountMinor: record.amountMinor,
                accountId: accountId,
                occurredAt: record.occurredAt,
                categoryId: category.id,
                payee: nil,
                note: record.note,
                source: .imported
            )
            txn.externalId = record.externalId
            txn.isReimbursable = record.needReimbursement

            context.insert(txn)
            if let externalId = record.externalId {
                knownExternalIds.insert(externalId)
            }
            summary.inserted += 1
        }

        guard PersistenceGuard.save(context, "导入账单") else {
            throw ImportError.saveFailed("保存失败，已回滚")
        }

        guard let allTxns = BalanceService.fetchAllTransactions(context),
              let refreshedAccounts = BalanceService.fetchAllAccounts(context) else {
            throw ImportError.balanceRefreshFailed("读取流水失败，余额未重算（数据已导入，下次打开会自动修正）")
        }
        BalanceService.refreshAll(accounts: refreshedAccounts, transactions: allTxns)
        do {
            try context.save()
            LedgerDataRevision.shared.bump()
        } catch {
            context.rollback()
            throw ImportError.balanceRefreshFailed(error.localizedDescription)
        }

        return summary
    }

    /// 补录「账单里有、App 里没有」的行    /// 一次账单导入的结果。以前只返回「插入了几条」，
    /// 于是「有多少条因为重复被跳过」「有多少条退款找不到原支出」全都不可见（K26）。
    struct BillImportSummary: Equatable {
        let inserted: Int
        let duplicates: Int
        /// 退款行里没能安全匹配到原支出的条数——这些**不会**被硬塞成收入。
        let unmatchedRefunds: Int

        var message: String {
            var parts = ["已补录 \(inserted) 条"]
            if duplicates > 0 { parts.append("跳过 \(duplicates) 条重复") }
            if unmatchedRefunds > 0 { parts.append("\(unmatchedRefunds) 条退款未匹配到原支出，请在明细里手动记退款") }
            return parts.joined(separator: " · ")
        }
    }

    @discardableResult
    static func importBillRows(
        _ rows: [BillRow],
        accountId: UUID,
        bookId: UUID,
        categoryId: UUID?,
        context: ModelContext
    ) throws -> BillImportSummary {
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        guard accounts.contains(where: {
            $0.id == accountId && $0.bookId == bookId
                && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
        }) else {
            throw ImportError.invalidDefaultAccount
        }
        if let categoryId {
            let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
            guard categories.contains(where: {
                $0.id == categoryId && $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived
            }) else {
                throw ImportError.invalidCategory
            }
        }
        let existing = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let live = existing.filter { $0.deletedAt == nil }

        // 去重键：有订单号用订单号；没有就用到分钟的稳定指纹。
        // 旧数据里没有 externalId 的导入流水也补算一次指纹，避免升级后把同一份账单再导一遍。
        var knownKeys = Set<String>()
        for txn in live {
            if let externalId = txn.externalId {
                knownKeys.insert(externalId)
            } else if txn.source == .imported {
                knownKeys.insert(
                    BillCSVParser.fingerprint(
                        occurredAt: txn.occurredAt,
                        amountMinor: txn.amountMinor,
                        counterparty: txn.payee,
                        subject: txn.note
                    )
                )
            }
        }
        // 已被退掉多少，按流水累计；本次新插入的退款也要算进去，否则同一次导入会重复匹配同一笔。
        var refundedByTxn: [UUID: Int64] = [:]
        for txn in live where RefundService.isRefund(txn) {
            if let originalId = txn.refundOfTxnId {
                refundedByTxn[originalId, default: 0] += txn.amountMinor
            }
        }

        var inserted = 0
        var duplicates = 0
        var unmatchedRefunds = 0

        for row in rows {
            let key = row.importKey
            if knownKeys.contains(key) {
                duplicates += 1
                continue
            }

            var original: Txn?
            if row.isRefund {
                original = matchOriginal(
                    for: row,
                    accountId: accountId,
                    in: live,
                    refundedByTxn: refundedByTxn
                )
                guard let matched = original else {
                    // 宁可少记一笔并明确提示，也不把退款记成收入。
                    unmatchedRefunds += 1
                    continue
                }
                refundedByTxn[matched.id, default: 0] += row.amountMinor
            }

            let isIncome = row.isRefund ? true : row.isIncome
            let txn = Txn(
                bookId: bookId,
                type: isIncome ? .income : .expense,
                amountMinor: row.amountMinor,
                accountId: accountId,
                occurredAt: row.occurredAt,
                categoryId: row.isRefund ? (original?.categoryId ?? categoryId) : categoryId,
                payee: row.counterparty,
                note: row.isRefund ? (row.subject ?? "账单退款") : row.subject,
                source: .imported
            )
            txn.refundOfTxnId = original?.id
            txn.externalId = key
            context.insert(txn)
            knownKeys.insert(key)
            inserted += 1
        }

        guard PersistenceGuard.save(context, "导入账单") else {
            throw ImportError.saveFailed("保存失败，已回滚")
        }

        guard let allTxns = BalanceService.fetchAllTransactions(context) else {
            throw ImportError.balanceRefreshFailed("读取流水失败，余额未重算（数据已导入，下次打开会自动修正）")
        }
        BalanceService.refreshAll(accounts: accounts, transactions: allTxns)
        do {
            try context.save()
            LedgerDataRevision.shared.bump()
        } catch {
            context.rollback()
            throw ImportError.balanceRefreshFailed(error.localizedDescription)
        }

        return BillImportSummary(inserted: inserted, duplicates: duplicates, unmatchedRefunds: unmatchedRefunds)
    }

    /// 给退款行找原支出：同账户、支出、发生在退款之前 120 天内、金额够退、对方一致（双方都有值时）。
    /// 同一天还有另一笔「同金额同对方」的候选时视为歧义——不猜，交给人工。
    private static func matchOriginal(
        for row: BillRow,
        accountId: UUID,
        in pool: [Txn],
        refundedByTxn: [UUID: Int64]
    ) -> Txn? {
        let windowStart = row.occurredAt.addingTimeInterval(-120 * 24 * 3600)
        var candidates: [Txn] = []
        for txn in pool {
            guard txn.type == .expense, txn.accountId == accountId else { continue }
            guard txn.source != .reimbursement else { continue }
            guard txn.occurredAt <= row.occurredAt, txn.occurredAt >= windowStart else { continue }
            let remaining = txn.amountMinor - (refundedByTxn[txn.id] ?? 0)
            guard remaining >= row.amountMinor, remaining > 0 else { continue }
            if let originalPayee = txn.payee?.trimmingCharacters(in: .whitespaces),
               let rowPayee = row.counterparty?.trimmingCharacters(in: .whitespaces),
               !originalPayee.isEmpty, !rowPayee.isEmpty, originalPayee != rowPayee {
                continue
            }
            candidates.append(txn)
        }
        let sorted = candidates.sorted { $0.occurredAt > $1.occurredAt }
        guard let best = sorted.first else { return nil }
        if sorted.count > 1, sorted[1].amountMinor == best.amountMinor,
           abs(sorted[1].occurredAt.timeIntervalSince(best.occurredAt)) < 24 * 3600 {
            return nil
        }
        return best
    }

    // MARK: - 支付宝 / 微信账单（1.0.27x）

    /// 支付宝、微信两份导出格式不同，但落库语义一样，先归一成这一种。
    struct ExternalBillRow {
        let occurredAt: Date
        let externalId: String?
        let amountMinor: Int64
        /// 金额方向：支出/收入进统计，中性（不计收支）不落账。
        let kind: CategoryKind?
        /// 账单自带的分类（支付宝有、微信是交易类型），只作为归类提示。
        let categoryHint: String
        let payee: String?
        /// 商品说明 / 备注，写进流水备注。
        let note: String?
        /// 原始付款方式，用来认账户。
        let accountRaw: String?
        /// 银行表格里的「还款/充值/提现/跨行转出」等账户间搬运摘要：kind 为 nil 但仍要落账，
        /// 否则银行账户余额会跟 App 对不上（审查 P1：注释说落账、代码却当无关行跳过）。
        let isBankTransfer: Bool
        /// 该搬运是「转入」（余额增加）：转出用 transfer 扣款，转入用 adjustment 加款，都不进收支统计。
        let bankTransferIncoming: Bool

        init(
            occurredAt: Date,
            externalId: String?,
            amountMinor: Int64,
            kind: CategoryKind?,
            categoryHint: String,
            payee: String?,
            note: String?,
            accountRaw: String?,
            isBankTransfer: Bool = false,
            bankTransferIncoming: Bool = false
        ) {
            self.occurredAt = occurredAt
            self.externalId = externalId
            self.amountMinor = amountMinor
            self.kind = kind
            self.categoryHint = categoryHint
            self.payee = payee
            self.note = note
            self.accountRaw = accountRaw
            self.isBankTransfer = isBankTransfer
            self.bankTransferIncoming = bankTransferIncoming
        }
    }

    /// 交易状态里这些词代表这笔没有真正发生（关闭 / 失败 / 撤销）：导入时直接丢弃，
    /// 不能记成真实支出。此前支付宝/微信解析出了 status 却没过滤，与 BillCSV 的过滤口径打架（审查 P0）。
    private static let voidStatusWords = ["交易关闭", "已关闭", "失败", "已取消", "已撤销"]

    static func isVoidStatus(_ status: String) -> Bool {
        let trimmed = status.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return voidStatusWords.contains { trimmed.contains($0) }
    }

    /// 支付宝 CSV → 统一行
    static func rows(fromAlipay records: [AlipayCSVImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        var neutral = 0
        for record in records {
            if isVoidStatus(record.status) { continue }
            let kind: CategoryKind?
            switch record.direction {
            case .expense: kind = .expense
            case .income: kind = .income
            case .neutral:
                kind = nil
                neutral += 1
            }
            // 支付宝收入行的「交易分类」一律是「收入」，光看它会全落到「其他收入」；
            // 收入改看商品说明（「10 月工资」「房租」），支出仍先看账单分类。
            let hint = kind == .income && !record.product.isEmpty ? record.product : record.category
            rows.append(
                ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: record.amountMinor,
                    kind: kind,
                    categoryHint: hint,
                    payee: BillText.composePayee([record.counterparty]),
                    note: BillText.composeNote([record.product, record.note]),
                    accountRaw: record.accountRaw
                )
            )
        }
        return (rows, neutral)
    }

    /// 微信 XLSX → 统一行
    /// 银行表格（从手机银行/网银复制出来的制表符文本）。
    ///
    /// 关键差别：银行的「还款 / 充值 / 提现 / 跨行转出」是账户间搬钱，
    /// 记成支出会把同一笔钱算两次——这些行按「转账」落账，不进统计。
    static func rows(fromBankTable records: [BankTableImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        var neutral = 0
        for record in records {
            if BankTableImporter.isTransferSummary(record.summary) {
                // 转账仍然落账（否则账户余额对不上），但 kind 为 nil 表示不进消费统计。
                rows.append(
                    ExternalBillRow(
                        occurredAt: record.occurredAt,
                        externalId: record.externalId,
                        amountMinor: record.amountMinor,
                        kind: nil,
                        categoryHint: record.summary,
                        payee: BillText.composePayee([record.payee, record.note]),
                        note: BillText.composeNote([record.summary, record.note]),
                        accountRaw: record.accountRaw,
                        isBankTransfer: true,
                        bankTransferIncoming: record.isIncome
                    )
                )
                neutral += 1
                continue
            }
            rows.append(
                ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: record.amountMinor,
                    kind: record.isIncome ? .income : .expense,
                    categoryHint: record.summary,
                    payee: BillText.composePayee([record.payee, record.note]),
                    note: BillText.composeNote([record.summary, record.note]),
                    accountRaw: record.accountRaw
                )
            )
        }
        return (rows, neutral)
    }

    static func rows(fromWeChat records: [WeChatXLSXImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        var neutral = 0
        for record in records {
            if isVoidStatus(record.status) { continue }
            let kind: CategoryKind?
            switch record.direction {
            case .expense: kind = .expense
            case .income: kind = .income
            case .neutral:
                kind = nil
                neutral += 1
            }
            rows.append(
                ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: record.amountMinor,
                    kind: kind,
                    categoryHint: record.tradeType == "商户消费" || record.tradeType.isEmpty
                        ? [record.product, record.counterparty].filter { !$0.isEmpty }.joined(separator: " ")
                        : record.tradeType,
                    payee: BillText.composePayee([record.counterparty]),
                    note: BillText.composeNote([record.product, record.note]),
                    accountRaw: record.accountRaw
                )
            )
        }
        return (rows, neutral)
    }

    /// 导入支付宝/微信的统一行：按付款方式自动建账户、按账单分类映射到内置分类、靠订单号去重。
    /// 中性行（不计收支：提现、还款、理财申赎）不落账，只计数——它们是账户之间的搬运，缺对方账户时记进来会双计支出。
    @discardableResult
    static func importExternalRows(
        _ rows: [ExternalBillRow],
        skippedNeutral: Int,
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext
    ) throws -> ImportSummary {
        var summary = ImportSummary()
        summary.skippedNeutral = skippedNeutral

        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        guard allAccounts.contains(where: {
            $0.id == defaultAccountId && $0.bookId == bookId
                && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
        }) else {
            throw ImportError.invalidDefaultAccount
        }

        let existingTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        var knownExternalIds = Set(existingTxns.filter { $0.deletedAt == nil }.compactMap { $0.externalId })
        var knownFingerprints = Set(existingTxns.filter { $0.deletedAt == nil }.compactMap { ImportDuplicateDetector.fingerprint(for: $0) })

        let allCategories = ((try? context.fetch(FetchDescriptor<Category>())) ?? [])
            .filter { $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived }
        var accountIndex: [String: Account] = [:]
        for account in allAccounts where account.bookId == bookId && account.deletedAt == nil && !account.isArchived {
            accountIndex[AccountHint.canonicalKey(account.name)] = account
        }

        for row in rows {
            // 支付宝/微信的不计收支行（kind == nil 且非银行转账）继续跳过；
            // 银行表格的搬运摘要（isBankTransfer）要落账才能保证余额对得上，但不进统计、不挂分类。
            let statisticalKind: CategoryKind?
            let txnType: TxnType
            if let kind = row.kind {
                statisticalKind = kind
                txnType = kind == .income ? .income : .expense
            } else if row.isBankTransfer {
                statisticalKind = nil
                txnType = row.bankTransferIncoming ? .adjustment : .transfer
            } else {
                continue
            }
            var rowFingerprint: ImportDuplicateDetector.Fingerprint?
            if let externalId = row.externalId, !externalId.isEmpty {
                if knownExternalIds.contains(externalId) {
                    summary.skippedDuplicate += 1
                    continue
                }
            } else {
                rowFingerprint = ImportDuplicateDetector.fingerprint(
                    occurredAt: row.occurredAt,
                    amountMinor: row.amountMinor,
                    payee: row.payee,
                    isIncome: statisticalKind == .income
                )
                if let fp = rowFingerprint, knownFingerprints.contains(fp) {
                    summary.skippedDuplicate += 1
                    continue
                }
            }

            let account = resolveAccount(
                raw: row.accountRaw,
                fallbackId: defaultAccountId,
                bookId: bookId,
                context: context,
                index: &accountIndex,
                summary: &summary
            )

            // 分类名（支付宝交易分类 / 微信商户拼接 / 银行摘要）太粗时，用交易对方 + 商品说明/附言补齐线索：
            // 例如支付宝「商业服务」+「DeepSeek-API服务」应该落到软件订阅，而不是生活服务。
            let detailText = [row.payee, row.note].compactMap { $0 }.joined(separator: " ")
            let category: Category? = statisticalKind.map {
                CategoryMatcher.match(
                    name: row.categoryHint,
                    kind: $0,
                    categories: allCategories,
                    detail: detailText
                )
            } ?? nil
            if statisticalKind != nil, category == nil {
                summary.unmatchedCategory += 1
            }

            var note = row.note ?? ""
            var subcategory: String?
            if statisticalKind != nil {
                subcategory = SeedData.subcategory(of: category?.name ?? row.categoryHint, text: row.note ?? row.categoryHint)
            }
            if let subcategory, !note.contains(subcategory) {
                note = note.isEmpty ? subcategory : "\(subcategory) · \(note)"
            }

            let txn = Txn(
                bookId: bookId,
                type: txnType,
                amountMinor: row.amountMinor,
                accountId: account.id,
                occurredAt: row.occurredAt,
                categoryId: category?.id,
                payee: row.payee,
                note: note.isEmpty ? nil : note,
                source: .imported
            )
            txn.externalId = row.externalId
            context.insert(txn)
            if let externalId = row.externalId, !externalId.isEmpty {
                knownExternalIds.insert(externalId)
            }
            if let fp = rowFingerprint { knownFingerprints.insert(fp) }
            summary.inserted += 1
        }

        guard PersistenceGuard.save(context, "导入账单") else {
            throw ImportError.saveFailed("保存失败，已回滚")
        }

        guard let allTxns = BalanceService.fetchAllTransactions(context),
              let refreshedAccounts = BalanceService.fetchAllAccounts(context) else {
            throw ImportError.balanceRefreshFailed("读取流水失败，余额未重算（数据已导入，下次打开会自动修正）")
        }
        BalanceService.refreshAll(accounts: refreshedAccounts, transactions: allTxns)
        do {
            try context.save()
            LedgerDataRevision.shared.bump()
        } catch {
            context.rollback()
            throw ImportError.balanceRefreshFailed(error.localizedDescription)
        }

        return summary
    }

    /// 认账户：先按付款方式的展示名精确找，找不到就按提示建（银行+卡种+尾号 / 钱包 / 先买后付）。
    /// 这些「付款方式」是抵扣/优惠/红包，不是真实账户——遇到就走默认账户，别建卡。
    private static let accountIgnoreWords = ["福利金", "抵扣", "红包", "优惠", "立减", "积分", "代金", "礼金", "券"]

    private static func resolveAccount(
        raw: String?,
        fallbackId: UUID,
        bookId: UUID,
        context: ModelContext,
        index: inout [String: Account],
        summary: inout ImportSummary
    ) -> Account {
        guard let raw,
              !accountIgnoreWords.contains(where: { raw.contains($0) }),
              let hint = AccountHint.parse(raw) else {
            if let fallback = index.values.first(where: { $0.id == fallbackId }) {
                return fallback
            }
            summary.unmatchedAccount += 1
            let created = Account(bookId: bookId, name: "现金", type: .cash, iconEmoji: "💵", sortOrder: 99)
            context.insert(created)
            index[AccountHint.canonicalKey(created.name)] = created
            return created
        }
        let key = AccountHint.canonicalKey(hint.displayName)
        if let existing = index[key] {
            return existing
        }
        let created = Account(
            bookId: bookId,
            name: AccountHint.canonical(hint.displayName),
            type: hint.accountType,
            iconEmoji: walletEmoji(for: hint),
            sortOrder: 90
        )
        created.bankId = hint.bankName.flatMap { BankPreset.match(name: $0)?.id }
        context.insert(created)
        index[key] = created
        summary.accountsCreated += 1
        return created
    }


    /// 钱包类账户用能一眼认出的单字图标；银行账户保持 🏦 / 💳。
    private static func walletEmoji(for hint: AccountHint) -> String {
        switch AccountHint.canonical(hint.displayName) {
        case "花呗": return "花"
        case "分付": return "分"
        case "余额": return "余"
        case "零钱": return "零"
        case "零钱通": return "通"
        case "余额宝": return "余"
        default: return hint.accountType == .credit ? "💳" : "🏦"
        }
    }
    static func inferAccountType(from name: String) -> AccountType {
        if name.contains("信用卡") { return .credit }
        if name.contains("花呗") || name.contains("白条") { return .bnpl }
        if name.contains("支付宝") || name.contains("微信") || name.contains("零钱") { return .ewallet }
        if name.contains("现金") { return .cash }
        if name.contains("公积金") { return .providentFund }
        return .debit
    }
}
