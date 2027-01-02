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
    /// 本批补录因「早于最近余额校准时刻」被吸收进校准锚点差额的记录（供 ImportBatch 记录与撤销恢复）。
    var calibrationAbsorptions: [CalibrationAbsorptionRecord] = []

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
    /// 把解析后的 Cookie 记录写入本地库（合流进统一外部行管线）。幂等：靠 externalId 去重。
    @discardableResult
    static func importCookie(
        records: [CookieRecord],
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext,
        autoMatchCategories: Bool = true
    ) throws -> ImportSummary {
        let rows = externalRows(fromCookie: records)
        let result = try performUnifiedImport(
            rows: rows,
            skippedNeutral: 0,
            defaultAccountId: defaultAccountId,
            bookId: bookId,
            context: context,
            autoMatchCategories: autoMatchCategories,
            importTransfersAsTransfer: true,
            explicitSkipExternalIds: []
        )
        return result.summary
    }

    /// Cookie 记录 → 统一外部行（预览与写库共用同一映射，保留 `needReimbursement`）。
    static func externalRows(fromCookie records: [CookieRecord]) -> [ExternalBillRow] {
        records.map { record in
            ExternalBillRow(
                occurredAt: record.occurredAt,
                externalId: record.externalId,
                amountMinor: Money.absMinor(record.amountMinor),
                kind: record.isIncome ? .income : .expense,
                categoryHint: record.primaryCategory,
                payee: nil,
                note: BillText.composeNote([record.note]),
                accountRaw: record.accountName,
                isTransferLike: false,
                isReimbursable: record.needReimbursement,
                sourceCategoryDetail: record.secondaryCategory
            )
        }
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
        var insertedModels: [Txn] = []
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
            insertedModels.append(txn)
            knownKeys.insert(key)
            inserted += 1
        }

        // 账单比对补录同样遵守「早于最近校准的历史不冲偏当前余额」原则，与本次保存一起落盘
        let allForAbsorb = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        _ = CalibrationTimelineGuard.absorbPreCalibrationHistory(insertedTxns: insertedModels, allTxns: allForAbsorb)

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

    /// 统一导入行（支付宝 / 微信 / 银行 / 招行 PDF / Cookie 合流共用）。
    struct ExternalBillRow {
        let occurredAt: Date
        let externalId: String?
        /// 金额（分）。写库时统一取 `Money.absMinor` 恒正，方向由 `kind` / 互转决定。
        let amountMinor: Int64
        /// 金额方向：支出/收入进统计，中性（不计收支）且非互转时不落账。
        let kind: CategoryKind?
        /// 账单自带的分类或摘要（支付宝交易分类、微信交易类型/人情往来、银行摘要），作为规则中枢源分类提示。
        let categoryHint: String
        let payee: String?
        /// 商品说明 / 备注，写进流水备注（不再拼「二级名 · 」前缀）。
        let note: String?
        /// 原始付款方式 / 本行账户提示，用来认账户。
        let accountRaw: String?
        /// 兼容旧字段：账户搬运行。新代码请优先使用 `isTransferLike`。
        let isBankTransfer: Bool
        /// 互转方向：`true` 表示钱流入本行（主）账户（`counterAccountId` 收本行账户，转出方为 `transferCounterpartyHint` 钱包/账户）；
        /// `false` 表示钱从本行（主）账户流出（`accountId` 扣本行账户，`counterAccountId` 为匹配到的对侧或 nil）。
        let bankTransferIncoming: Bool
        /// 是否互转行（微信提现/零钱充值/还款、支付宝投资理财/信用借还/账户存取、银行还款/提现/互转等）。
        let isTransferLike: Bool
        /// 互转对侧账户提示（如「零钱」「账户余额」「余额宝」或对方账户提示）。
        let transferCounterpartyHint: String?
        /// 预览页手改分类后的 categoryId，写库优先使用。
        let categoryIdOverride: UUID?
        /// 预览页手改或批量指定的账户 id，写库优先使用。
        let accountIdOverride: UUID?
        /// 是否可报销（Cookie `needReimbursement` 透传）。
        let isReimbursable: Bool
        /// 额外源分类明细（如 Cookie 二级分类），只参与规则匹配不写进备注。
        let sourceCategoryDetail: String?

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
            bankTransferIncoming: Bool = false,
            isTransferLike: Bool = false,
            transferCounterpartyHint: String? = nil,
            categoryIdOverride: UUID? = nil,
            accountIdOverride: UUID? = nil,
            isReimbursable: Bool = false,
            sourceCategoryDetail: String? = nil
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
            self.isTransferLike = isTransferLike
            self.transferCounterpartyHint = transferCounterpartyHint
            self.categoryIdOverride = categoryIdOverride
            self.accountIdOverride = accountIdOverride
            self.isReimbursable = isReimbursable
            self.sourceCategoryDetail = sourceCategoryDetail
        }

        var treatsAsTransferLike: Bool { isTransferLike || isBankTransfer }
    }

    /// 交易状态里这些词代表这笔没有真正发生（关闭 / 失败 / 撤销）：导入时直接丢弃，
    /// 不能记成真实支出。此前支付宝/微信解析出了 status 却没过滤，与 BillCSV 的过滤口径打架（审查 P0）。
    private static let voidStatusWords = ["交易关闭", "已关闭", "失败", "已取消", "已撤销"]

    static func isVoidStatus(_ status: String) -> Bool {
        let trimmed = status.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return voidStatusWords.contains { trimmed.contains($0) }
    }

    // MARK: - 支付宝 / 微信 / 银行 → 统一行转换

    /// 支付宝 CSV → 统一行。
    /// 投资/信用借还/账户存取、提现、余额宝存取等按互转标记（`isTransferLike`），不再当消费也不静默丢弃；
    /// 其余无法确认本人互转的 `不计收支` 行保留 `kind == nil` 并计入 `skippedNeutral`。
    static func rows(fromAlipay records: [AlipayCSVImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        var neutral = 0
        for record in records {
            if isVoidStatus(record.status) { continue }
            let category = record.category.trimmingCharacters(in: .whitespacesAndNewlines)
            let product = record.product.trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = "\(category) \(product)"
            let isPhoneTopUp = combined.contains("话费") || combined.contains("流量") || category.contains("充值缴费")

            var isTransfer = false
            if category == "投资理财" || category == "信用借还" || category == "账户存取" {
                isTransfer = true
            } else if combined.contains("提现") {
                isTransfer = true
            } else if record.direction == .neutral {
                if (combined.contains("充值") && !isPhoneTopUp)
                    || combined.contains("余额宝") || combined.contains("零钱")
                    || combined.contains("转入") || combined.contains("转出")
                    || (combined.contains("还款") && (combined.contains("信用") || combined.contains("卡"))) {
                    isTransfer = true
                }
            }

            if isTransfer {
                var primaryAccountRaw = record.accountRaw.isEmpty ? "账户余额" : record.accountRaw
                var counterHint: String? = record.counterparty.isEmpty ? nil : record.counterparty
                var incoming = false

                if combined.contains("余额宝") {
                    if product.contains("转出") {
                        // 余额宝转出到余额：钱进余额钱包
                        primaryAccountRaw = "账户余额"
                        counterHint = "余额宝"
                        incoming = true
                    } else {
                        // 余额宝转入：钱从支付宝余额进余额宝
                        primaryAccountRaw = "余额宝"
                        counterHint = "账户余额"
                        incoming = true
                    }
                } else if record.accountRaw.contains("零钱") || record.accountRaw.contains("账户余额") {
                    // 支付方式本身是钱包且对方是银行卡（如余额提现到银行卡）：钱从钱包流入银行卡
                    if AccountHint.parse(record.counterparty)?.bankName != nil {
                        primaryAccountRaw = record.counterparty
                        counterHint = record.accountRaw
                        incoming = true
                    }
                }

                rows.append(ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: Money.absMinor(record.amountMinor),
                    kind: nil,
                    categoryHint: category.isEmpty ? "互转" : category,
                    payee: BillText.composePayee([record.counterparty]),
                    note: BillText.composeNote([product, record.note]),
                    accountRaw: primaryAccountRaw,
                    isBankTransfer: true,
                    bankTransferIncoming: incoming,
                    isTransferLike: true,
                    transferCounterpartyHint: counterHint
                ))
                continue
            }

            let kind: CategoryKind?
            switch record.direction {
            case .expense: kind = .expense
            case .income: kind = .income
            case .neutral:
                kind = nil
                neutral += 1
            }
            let hint = kind == .income && !product.isEmpty ? product : category
            rows.append(ExternalBillRow(
                occurredAt: record.occurredAt,
                externalId: record.externalId,
                amountMinor: Money.absMinor(record.amountMinor),
                kind: kind,
                categoryHint: hint,
                payee: BillText.composePayee([record.counterparty]),
                note: BillText.composeNote([record.product, record.note]),
                accountRaw: record.accountRaw
            ))
        }
        return (rows, neutral)
    }

    /// 银行表格 / 建行 .xls → 统一行。
    /// 所有行 `amountMinor` 一律取 `abs` 正数，方向由 `kind`（普通收支）或互转双边表达。
    static func rows(fromBankTable records: [BankTableImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        for record in records {
            let amount = Money.absMinor(record.amountMinor)
            let payee = record.payee.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanPayee: String? = payee.isEmpty ? nil : payee
            let note = BillText.composeNote([record.summary, record.note])

            if BankTableImporter.isTransferSummary(record.summary) {
                let combinedText = [record.summary, record.note, payee].joined(separator: " ")
                if record.isIncome {
                    // 本行卡收到回流钱：必须能认出对侧钱包来源才记互转，否则退回普通 .income 避免来源不明互转。
                    var walletHint: String? = nil
                    if combinedText.contains("余额宝") {
                        walletHint = "余额宝"
                    } else if combinedText.contains("支付宝") || combinedText.contains("账户余额") {
                        walletHint = "账户余额"
                    } else if combinedText.contains("零钱") || combinedText.contains("微信") {
                        walletHint = "零钱"
                    }
                    if let walletHint {
                        rows.append(ExternalBillRow(
                            occurredAt: record.occurredAt,
                            externalId: record.externalId,
                            amountMinor: amount,
                            kind: nil,
                            categoryHint: record.summary,
                            payee: cleanPayee,
                            note: note,
                            accountRaw: record.accountRaw,
                            isBankTransfer: true,
                            bankTransferIncoming: true,
                            isTransferLike: true,
                            transferCounterpartyHint: walletHint
                        ))
                        continue
                    }
                    // 普通他行汇入/来源不明转入 → 普通收入
                    rows.append(ExternalBillRow(
                        occurredAt: record.occurredAt,
                        externalId: record.externalId,
                        amountMinor: amount,
                        kind: .income,
                        categoryHint: record.summary,
                        payee: cleanPayee,
                        note: note,
                        accountRaw: record.accountRaw
                    ))
                    continue
                }

                // 银行转出（钱从本行卡出去）：对侧只匹配已有账户，找不到 counterAccountId 为 nil（只减银行卡，不凭空加钱）
                var counterHint: String? = cleanPayee ?? note
                if combinedText.contains("零钱") || (combinedText.contains("微信") && combinedText.contains("提现")) {
                    counterHint = "零钱"
                } else if combinedText.contains("余额宝") {
                    counterHint = "余额宝"
                } else if combinedText.contains("支付宝") {
                    counterHint = "支付宝"
                }

                rows.append(ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: amount,
                    kind: nil,
                    categoryHint: record.summary,
                    payee: cleanPayee,
                    note: note,
                    accountRaw: record.accountRaw,
                    isBankTransfer: true,
                    bankTransferIncoming: false,
                    isTransferLike: true,
                    transferCounterpartyHint: counterHint
                ))
                continue
            }

            rows.append(ExternalBillRow(
                occurredAt: record.occurredAt,
                externalId: record.externalId,
                amountMinor: amount,
                kind: record.isIncome ? .income : .expense,
                categoryHint: record.summary,
                payee: cleanPayee,
                note: note,
                accountRaw: record.accountRaw
            ))
        }
        return (rows, 0)
    }

    /// 微信 XLSX → 统一行。
    /// 个人转账归消费（支出落「人情往来」、收入落「转账收入」）；零钱提现/零钱充值/还款/理财通等记互转。
    static func rows(fromWeChat records: [WeChatXLSXImporter.Record]) -> (rows: [ExternalBillRow], skippedNeutral: Int) {
        var rows: [ExternalBillRow] = []
        var neutral = 0
        for record in records {
            if isVoidStatus(record.status) { continue }
            let tradeType = record.tradeType.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = "\(tradeType) \(record.product) \(record.note)"
            let amount = Money.absMinor(record.amountMinor)
            let payee = BillText.composePayee([record.counterparty])

            // 1. 微信个人转账（非零钱/银行卡互转）归消费/收入
            let isPersonalTransfer = tradeType.contains("转账")
                && !tradeType.contains("零钱") && !tradeType.contains("银行卡") && !tradeType.contains("提现")
            if isPersonalTransfer {
                if record.direction == .expense {
                    rows.append(ExternalBillRow(
                        occurredAt: record.occurredAt,
                        externalId: record.externalId,
                        amountMinor: amount,
                        kind: .expense,
                        categoryHint: "人情往来",
                        payee: payee,
                        note: BillText.composeNote([record.product, record.note]),
                        accountRaw: record.accountRaw
                    ))
                    continue
                } else if record.direction == .income {
                    rows.append(ExternalBillRow(
                        occurredAt: record.occurredAt,
                        externalId: record.externalId,
                        amountMinor: amount,
                        kind: .income,
                        categoryHint: "转账收入",
                        payee: payee,
                        note: BillText.composeNote([record.product, record.note]),
                        accountRaw: record.accountRaw
                    ))
                    continue
                }
            }

            // 2. 提现 / 零钱充值 / 信用卡还款 / 理财通等本人互转
            let isWalletTopUp = tradeType.contains("充值") && !text.contains("话费") && !text.contains("流量")
            let isWeChatTransfer = tradeType.contains("提现")
                || isWalletTopUp
                || tradeType.contains("信用卡还款")
                || (tradeType.contains("还款") && record.direction == .neutral)
                || tradeType.contains("理财通")
                || (record.direction == .neutral && (text.contains("转入") || text.contains("转出")))

            if isWeChatTransfer {
                var primaryAccountRaw = record.accountRaw
                var counterHint: String? = record.counterparty.isEmpty || record.counterparty == "/"
                    ? nil : record.counterparty
                var incoming = false

                if tradeType.contains("提现") {
                    if AccountHint.parse(record.counterparty)?.bankName != nil {
                        // 零钱提现到银行卡：支付方式「零钱」出钱，交易对方「xx银行…」收进钱
                        primaryAccountRaw = record.counterparty
                        counterHint = record.accountRaw.isEmpty ? "零钱" : record.accountRaw
                        incoming = true
                    }
                } else if isWalletTopUp {
                    // 零钱/零钱通充值：从支付方式（银行卡）出钱，进钱包
                    let walletName = tradeType.contains("零钱通") ? "零钱通" : "零钱"
                    counterHint = record.accountRaw.isEmpty ? nil : record.accountRaw
                    primaryAccountRaw = walletName
                    incoming = true
                }

                rows.append(ExternalBillRow(
                    occurredAt: record.occurredAt,
                    externalId: record.externalId,
                    amountMinor: amount,
                    kind: nil,
                    categoryHint: tradeType.isEmpty ? "互转" : tradeType,
                    payee: payee,
                    note: BillText.composeNote([tradeType, record.product, record.note]),
                    accountRaw: primaryAccountRaw,
                    isBankTransfer: true,
                    bankTransferIncoming: incoming,
                    isTransferLike: true,
                    transferCounterpartyHint: counterHint
                ))
                continue
            }

            // 3. 普通收支 / 红包 / 其他中性行
            let kind: CategoryKind?
            switch record.direction {
            case .expense: kind = .expense
            case .income: kind = .income
            case .neutral:
                kind = nil
                neutral += 1
            }
            let hint: String
            if kind == .income && tradeType.contains("红包") {
                hint = "红包收入"
            } else {
                hint = tradeType == "商户消费" || tradeType.isEmpty
                    ? [record.product, record.counterparty].filter { !$0.isEmpty }.joined(separator: " ")
                    : tradeType
            }
            rows.append(ExternalBillRow(
                occurredAt: record.occurredAt,
                externalId: record.externalId,
                amountMinor: amount,
                kind: kind,
                categoryHint: hint,
                payee: payee,
                note: BillText.composeNote([record.product, record.note]),
                accountRaw: record.accountRaw
            ))
        }
        return (rows, neutral)
    }

    // MARK: - 统一导入入口（合流）

    @discardableResult
    static func importExternalRows(
        _ rows: [ExternalBillRow],
        skippedNeutral: Int,
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext,
        importTransfersAsTransfer: Bool = true,
        explicitSkipExternalIds: Set<String> = []
    ) throws -> ImportSummary {
        try performUnifiedImport(
            rows: rows,
            skippedNeutral: skippedNeutral,
            defaultAccountId: defaultAccountId,
            bookId: bookId,
            context: context,
            autoMatchCategories: true,
            importTransfersAsTransfer: importTransfersAsTransfer,
            explicitSkipExternalIds: explicitSkipExternalIds
        ).summary
    }

    /// 供预览页写库并精确拿到本次插入的 `Txn` 列表（用于 `ImportBatch` 快照与 `txnIds`，不再全库差集猜）。
    @discardableResult
    static func importRowsDetailed(
        _ rows: [ExternalBillRow],
        skippedNeutral: Int,
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext,
        importTransfersAsTransfer: Bool = true,
        explicitSkipExternalIds: Set<String> = []
    ) throws -> (summary: ImportSummary, insertedTxns: [Txn]) {
        let result = try performUnifiedImport(
            rows: rows,
            skippedNeutral: skippedNeutral,
            defaultAccountId: defaultAccountId,
            bookId: bookId,
            context: context,
            autoMatchCategories: true,
            importTransfersAsTransfer: importTransfersAsTransfer,
            explicitSkipExternalIds: explicitSkipExternalIds
        )
        return (result.summary, result.insertedTxns)
    }

    private struct UnifiedImportResult {
        let summary: ImportSummary
        let insertedTxns: [Txn]
    }

    /// 统一原子写库核心：
    /// 1. 任何 `context.insert` 之前先验默认账户并跑 `ImportBatchValidator` 原子预检；
    /// 2. 过滤 explicitSkip / 硬重复 externalId / 开关不导入的互转 / 非互转中性行；
    /// 3. 内存插入账户与流水（互转一律双边 `.transfer`，绝不写 `.adjustment`），分类走 `RuleEngineHub`；
    /// 4. fetch 全量账户与流水刷新 `BalanceService` 缓存（fetch 失败 rollback + throw），只调一次 `PersistenceGuard.save`。
    private static func performUnifiedImport(
        rows: [ExternalBillRow],
        skippedNeutral: Int,
        defaultAccountId: UUID,
        bookId: UUID,
        context: ModelContext,
        autoMatchCategories: Bool,
        importTransfersAsTransfer: Bool,
        explicitSkipExternalIds: Set<String>
    ) throws -> UnifiedImportResult {
        var summary = ImportSummary()
        summary.skippedNeutral = skippedNeutral

        let allAccounts: [Account]
        let existingTxns: [Txn]
        let allCategories: [Category]
        do {
            allAccounts = try context.fetch(FetchDescriptor<Account>())
            existingTxns = try context.fetch(FetchDescriptor<Txn>())
            allCategories = try context.fetch(FetchDescriptor<Category>())
        } catch {
            throw ImportError.saveFailed("预检读取数据失败：\(error.localizedDescription)")
        }

        guard allAccounts.contains(where: {
            $0.id == defaultAccountId && $0.bookId == bookId
                && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
        }) else {
            throw ImportError.invalidDefaultAccount
        }

        // 1. 去重与开关过滤（在任何 insert 之前）
        var knownExternalIds = Set(existingTxns.filter { $0.deletedAt == nil }.compactMap { txn -> String? in
            guard let id = txn.externalId, !id.isEmpty else { return nil }
            return id
        })
        var candidates: [(originalIndex: Int, row: ExternalBillRow)] = []
        for (index, row) in rows.enumerated() {
            if let externalId = row.externalId, !externalId.isEmpty {
                if explicitSkipExternalIds.contains(externalId) || knownExternalIds.contains(externalId) {
                    summary.skippedDuplicate += 1
                    continue
                }
            }
            let transferCandidate = row.treatsAsTransferLike
            if transferCandidate {
                if !importTransfersAsTransfer {
                    summary.skippedNeutral += 1
                    continue
                }
            } else if row.kind == nil {
                // 非互转的中性行不落账（计数已由 skippedNeutral 参数带入，不重复累加）
                continue
            }
            if let externalId = row.externalId, !externalId.isEmpty {
                knownExternalIds.insert(externalId)
            }
            candidates.append((originalIndex: index, row: row))
        }

        // 2. 原子预检：任一候选行金额为 0 / 非法或整批溢出 → 整批拒写，0 账户/0 流水残留
        if !candidates.isEmpty {
            let batchRows = candidates.map { item in
                ImportBatchRow(
                    line: item.originalIndex + 1,
                    amountMinor: Money.absMinor(item.row.amountMinor),
                    occurredAt: item.row.occurredAt,
                    accountHint: item.row.accountRaw,
                    externalId: item.row.externalId
                )
            }
            let verdict = ImportBatchValidator.validate(
                rows: batchRows,
                knownExternalIds: [],
                requireAccountHint: false,
                allowDuplicateExternalIds: true
            )
            guard verdict.shouldWrite else {
                throw ImportError.invalidBatch(verdict.issues.filter { $0.code != "BATCH_DUPLICATE_ID" })
            }
        }

        if candidates.isEmpty {
            return UnifiedImportResult(summary: summary, insertedTxns: [])
        }

        let activeCategories = allCategories.filter { $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived }
        let categoriesById = Dictionary(activeCategories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ruleEntries = RuleHubStore.loadEntries(context: context, bookId: bookId)
        // 当前账本活跃、非系统、未归档账户池（含本次新建追加），严格不跨账本借用账户
        var liveAccounts = allAccounts.filter { $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem }
        guard let defaultFallbackAccount = liveAccounts.first(where: { $0.id == defaultAccountId }) else {
            throw ImportError.invalidDefaultAccount
        }

        var insertedTxns: [Txn] = []
        insertedTxns.reserveCapacity(candidates.count)

        for item in candidates {
            let row = item.row
            let amount = Money.absMinor(row.amountMinor)
            let isTransferRow = row.treatsAsTransferLike && importTransfersAsTransfer

            // 主账户（accountIdOverride 优先，且必须属于本账本）
            let primaryAccount: Account
            if let overrideId = row.accountIdOverride,
               let found = liveAccounts.first(where: { $0.id == overrideId }) {
                primaryAccount = found
            } else {
                primaryAccount = resolveAccount(
                    raw: row.accountRaw,
                    fallback: defaultFallbackAccount,
                    bookId: bookId,
                    context: context,
                    liveAccounts: &liveAccounts,
                    summary: &summary
                )
            }

            let txnType: TxnType
            var txnAccountId = primaryAccount.id
            var txnCounterAccountId: UUID? = nil
            var categoryId: UUID? = nil
            var categoryLocked = false

            if isTransferRow {
                txnType = .transfer
                categoryId = nil
                if row.bankTransferIncoming {
                    // 钱进主账户：counterAccountId 收主账户，accountId 为对侧来源账户（钱包找不到则建钱包账户）
                    let sourceAccount = resolveTransferSourceAccount(
                        hint: row.transferCounterpartyHint,
                        fallback: defaultFallbackAccount,
                        bookId: bookId,
                        context: context,
                        liveAccounts: &liveAccounts,
                        summary: &summary
                    )
                    if sourceAccount.id != primaryAccount.id {
                        txnAccountId = sourceAccount.id
                        txnCounterAccountId = primaryAccount.id
                    } else {
                        // 兜底防自转自：不会正常触发（来源钱包与本行卡不同）
                        txnAccountId = primaryAccount.id
                        txnCounterAccountId = nil
                    }
                } else {
                    // 钱从主账户出：accountId 扣主账户，counterAccountId 只匹配已有账户（找不到 nil，不凭空加钱）
                    txnAccountId = primaryAccount.id
                    if let counter = matchCounterpartyAccount(hint: row.transferCounterpartyHint, in: liveAccounts),
                       counter.id != primaryAccount.id {
                        txnCounterAccountId = counter.id
                    }
                }
            } else {
                let kind = row.kind ?? (row.amountMinor < 0 ? .expense : .income)
                txnType = kind == .income ? .income : .expense
                let textDetail = [row.sourceCategoryDetail, row.note]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")

                if let overrideId = row.categoryIdOverride,
                   let overrideCat = categoriesById[overrideId], overrideCat.bookId == bookId {
                    categoryId = overrideCat.id
                    categoryLocked = true
                } else if autoMatchCategories {
                    let match = RuleEngineHub.classify(
                        kind: kind,
                        payee: row.payee,
                        text: textDetail,
                        sourceCategoryName: row.categoryHint,
                        categories: activeCategories,
                        rules: ruleEntries,
                        bookId: bookId
                    )
                    categoryId = match.categoryId
                    if match.isFallbackOther || match.categoryId == nil {
                        summary.unmatchedCategory += 1
                    } else {
                        summary.categoriesMatched += 1
                    }
                } else {
                    let exact = activeCategories.first { $0.kind == kind && $0.name == row.categoryHint }
                    let fallback = activeCategories.first {
                        $0.kind == kind && $0.name == (kind == .income ? "其他收入" : "其他")
                    }
                    categoryId = exact?.id ?? fallback?.id
                    if exact == nil { summary.unmatchedCategory += 1 }
                }
            }

            let cleanNote = BillText.composeNote([row.note])
            let txn = Txn(
                bookId: bookId,
                type: txnType,
                amountMinor: amount,
                accountId: txnAccountId,
                occurredAt: row.occurredAt,
                categoryId: categoryId,
                counterAccountId: txnCounterAccountId,
                payee: row.payee,
                note: cleanNote,
                source: .imported
            )
            if let externalId = row.externalId, !externalId.isEmpty {
                txn.externalId = externalId
            }
            txn.isReimbursable = row.isReimbursable
            txn.isCategoryLocked = categoryLocked

            context.insert(txn)
            insertedTxns.append(txn)
            summary.inserted += 1
        }

        // 3. 刷新缓存余额 + 单次原子保存；fetch 失败立即 rollback 并 throw，绝不当空数组刷余额
        let refreshedAccounts: [Account]
        let allTxns: [Txn]
        let allStatements: [Statement]
        do {
            refreshedAccounts = try context.fetch(FetchDescriptor<Account>())
            allTxns = try context.fetch(FetchDescriptor<Txn>())
            allStatements = try context.fetch(FetchDescriptor<Statement>())
        } catch {
            context.rollback()
            throw ImportError.balanceRefreshFailed("读取全量账户或流水失败：\(error.localizedDescription)")
        }
        // 用户拍板第 18 条：先校准余额、后导入早于校准时刻的历史流水时，把历史净变动吸收进校准锚点差额，
        // 保持已对齐的当前余额不变；校准时刻之后的新交易照常影响余额。从未校准过的账户不吸收，历史正常累加。
        summary.calibrationAbsorptions = CalibrationTimelineGuard.absorbPreCalibrationHistory(
            insertedTxns: insertedTxns,
            allTxns: allTxns
        )
        BalanceService.refreshAll(accounts: refreshedAccounts, transactions: allTxns)
        // 导入含还信用卡互转或信用卡消费时，同步重建账单核销（paidAmountMinor/statusRaw 为持久化字段），与启动自检同口径
        for account in refreshedAccounts where account.type.isCreditLike && account.deletedAt == nil {
            StatementSettlementService.rebuild(
                accountId: account.id,
                transactions: allTxns,
                statements: allStatements
            )
        }

        guard PersistenceGuard.save(context, "导入账单") else {
            context.rollback()
            throw ImportError.saveFailed("保存失败，已回滚")
        }

        return UnifiedImportResult(summary: summary, insertedTxns: insertedTxns)
    }

    // MARK: - 账户解析

    private static let accountIgnoreWords = ["福利金", "抵扣", "红包", "优惠", "立减", "积分", "代金", "礼金", "券"]

    /// 解析主账户：按 AccountHint（银行+卡种+尾号 / 钱包）或普通昵称匹配当前账本活跃账户，找不到才建账户。
    private static func resolveAccount(
        raw: String?,
        fallback: Account,
        bookId: UUID,
        context: ModelContext,
        liveAccounts: inout [Account],
        summary: inout ImportSummary
    ) -> Account {
        guard let raw,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !BillText.isPlaceholder(raw),
              !accountIgnoreWords.contains(where: { raw.contains($0) }) else {
            return fallback
        }

        if let hint = AccountHint.parse(raw), hint.isUsable {
            let key = AccountHint.canonicalKey(hint.displayName)
            if let existing = liveAccounts.first(where: {
                AccountHint.canonicalKey($0.name) == key || AccountHint.canonicalKey($0.displayName) == key
            }) {
                return existing
            }
            if let walletName = hint.walletName,
               let existing = liveAccounts.first(where: { $0.name == walletName || AccountHint.canonicalKey($0.name) == AccountHint.canonicalKey(walletName) }) {
                return existing
            }
            if let tail = hint.tail, !tail.isEmpty {
                if let byTail = liveAccounts.first(where: { account in
                    let tailHit = account.cardTail == tail || account.name.contains("(\(tail))") || account.name.contains("（\(tail)）")
                    guard tailHit else { return false }
                    if let bank = hint.bankName {
                        let shortBank = bank.replacingOccurrences(of: "中国", with: "")
                        return account.name.contains(bank) || account.name.contains(shortBank) || account.cardTail == tail
                    }
                    return true
                }) {
                    return byTail
                }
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
            liveAccounts.append(created)
            summary.accountsCreated += 1
            return created
        }

        // 普通昵称（如 Cookie 的「储蓄卡」「招商」或未命中关键词的「支付宝余额」）：先按归一名匹配，再新建
        let canonicalName = AccountHint.canonical(raw)
        let canonicalKey = AccountHint.canonicalKey(raw)
        if let existing = liveAccounts.first(where: {
            $0.name == raw || AccountHint.canonicalKey($0.name) == canonicalKey
        }) {
            return existing
        }
        let created = Account(
            bookId: bookId,
            name: canonicalName.isEmpty ? raw : canonicalName,
            type: inferAccountType(from: raw),
            iconEmoji: "💳",
            sortOrder: 90
        )
        created.bankId = BankPreset.match(name: raw)?.id
        context.insert(created)
        liveAccounts.append(created)
        summary.accountsCreated += 1
        return created
    }

    /// 互转对侧已有账户匹配（只查不改库）。
    private static func matchCounterpartyAccount(hint: String?, in accounts: [Account]) -> Account? {
        guard let raw = hint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, !BillText.isPlaceholder(raw) else { return nil }

        // 钱包关键词优先（零钱 / 零钱通 / 余额宝 / 余额）
        if raw.contains("零钱通") {
            if let hit = accounts.first(where: { $0.name.contains("零钱通") }) { return hit }
        }
        if raw.contains("零钱") && !raw.contains("零钱通") {
            if let exact = accounts.first(where: { AccountHint.canonicalKey($0.name) == "零钱" }) { return exact }
            if let hit = accounts.first(where: { $0.name.contains("零钱") && !$0.name.contains("零钱通") }) { return hit }
        }
        if raw.contains("余额宝") {
            if let hit = accounts.first(where: { $0.name.contains("余额宝") }) { return hit }
        }
        if raw.contains("账户余额") || raw == "余额" || raw == "支付宝余额" {
            if let exact = accounts.first(where: { AccountHint.canonicalKey($0.name) == "余额" }) { return exact }
            if let hit = accounts.first(where: { $0.name.contains("支付宝") && !$0.name.contains("花呗") }) { return hit }
        }

        // AccountHint 规范名匹配
        if let hintObj = AccountHint.parse(raw), hintObj.isUsable {
            let key = AccountHint.canonicalKey(hintObj.displayName)
            if let existing = accounts.first(where: {
                AccountHint.canonicalKey($0.name) == key || AccountHint.canonicalKey($0.displayName) == key
            }) {
                return existing
            }
            if let wallet = hintObj.walletName,
               let hit = accounts.first(where: { $0.name == wallet || AccountHint.canonicalKey($0.name) == AccountHint.canonicalKey(wallet) }) {
                return hit
            }
            if let tail = hintObj.tail, !tail.isEmpty,
               let byTail = accounts.first(where: {
                   $0.cardTail == tail || $0.name.contains("(\(tail))") || $0.name.contains("（\(tail)）")
               }) {
                return byTail
            }
        }

        // 普通名称归一匹配
        let key = AccountHint.canonicalKey(raw)
        if !key.isEmpty, let hit = accounts.first(where: { AccountHint.canonicalKey($0.name) == key }) {
            return hit
        }
        // 含 4–6 位卡尾提示时按尾号匹配
        if let tailMatch = LedgerRegex.firstRange(#"\d{4,6}"#, in: raw) {
            let tail = String(raw[tailMatch])
            if let hit = accounts.first(where: { $0.cardTail == tail || $0.name.contains(tail) }) {
                return hit
            }
        }
        return nil
    }

    /// 互转「流入本行/主账户」时的转出方（对侧来源）账户：优先匹配已有，钱包类找不到则新建对侧钱包账户。
    private static func resolveTransferSourceAccount(
        hint: String?,
        fallback: Account,
        bookId: UUID,
        context: ModelContext,
        liveAccounts: inout [Account],
        summary: inout ImportSummary
    ) -> Account {
        if let existing = matchCounterpartyAccount(hint: hint, in: liveAccounts) {
            return existing
        }
        let cleanedHint = (hint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedHint.isEmpty else {
            // 无明确对侧提示时不能与本行卡自转，退而用 fallback（调用方再防同 id 自转）
            return fallback
        }

        if let hintObj = AccountHint.parse(cleanedHint), let walletName = hintObj.walletName {
            let created = Account(
                bookId: bookId,
                name: walletName,
                type: hintObj.accountType,
                iconEmoji: walletEmoji(for: hintObj),
                sortOrder: 90
            )
            context.insert(created)
            liveAccounts.append(created)
            summary.accountsCreated += 1
            return created
        }

        // 来源是银行/普通账户提示：用统一账户解析（会按提示建账户）
        return resolveAccount(
            raw: cleanedHint,
            fallback: fallback,
            bookId: bookId,
            context: context,
            liveAccounts: &liveAccounts,
            summary: &summary
        )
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
