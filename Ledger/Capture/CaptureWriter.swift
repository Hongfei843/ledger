import Foundation
import SwiftData

// MARK: - 商家键归一

enum MerchantRuleKey {
    /// 商家名的归一化键：小写、去空格、去公司后缀。
    static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in ["有限责任公司", "股份有限公司", "有限公司", "分公司"] {
            if text.hasSuffix(suffix) { text = String(text.dropLast(suffix.count)) }
        }
        return text.replacingOccurrences(of: " ", with: "")
    }
}

// MARK: - 草稿写入（唯一入账口）

enum CaptureWriter {
    struct CommitOutcome: Equatable {
        let txnId: UUID
        let message: String
    }

    enum CommitError: LocalizedError {
        case invalidAmount
        case noAccount
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidAmount: return "金额需要大于 0。"
            case .noAccount: return "这个账本里还没有可用账户，先在「设置 → 账户」里加一个。"
            case .saveFailed(let reason): return "保存失败：\(reason)"
            }
        }
    }

    /// 把 CaptureDraft 写成 Txn。
    /// 四路输入（语音 / 截图 / 快捷指令 / 导入）最终都走这里，保证口径一致：
    /// - 账户：草稿里选中的有效账户 → 传入的兜底账户 → 本账本第一个有效账户
    /// - 分类：必须是同方向、同账本、未删除的分类，否则置空（未分类）
    /// - `explicitlyConfirmedCategory == true` 且最终分类非空、非转账时锁定该笔分类（`isCategoryLocked = true`）
    /// - 写 MerchantRule 学习层由 `learnRule` 控制：`learnRule == nil` 时默认等于 `explicitlyConfirmedCategory`（旧调用兼容）；
    ///   显式传 `learnRule: false` 可只锁定本笔分类而不写任何学习规则（只学支出，且不覆盖用户确认层）
    /// - 写一条 CaptureRecord 供后续评估（id 与 draft.id / txn.captureId 对齐）
    @MainActor
    static func commit(
        _ draft: CaptureDraft,
        context: ModelContext,
        bookId: UUID,
        accounts: [Account],
        categories: [Category],
        fallbackAccountId: UUID? = nil,
        now: Date = Date(),
        explicitlyConfirmedCategory: Bool = false,
        learnRule: Bool? = nil
    ) throws -> CommitOutcome {
        guard let amount = draft.amountMinor, amount > 0 else { throw CommitError.invalidAmount }

        let activeAccounts = accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && $0.bookId == bookId
        }
        let resolvedAccountId = draft.accountId.flatMap { id in activeAccounts.first { $0.id == id }?.id }
            ?? fallbackAccountId.flatMap { id in activeAccounts.first { $0.id == id }?.id }
            ?? activeAccounts.first?.id
        guard let accountId = resolvedAccountId else { throw CommitError.noAccount }

        let type: TxnType
        switch draft.type {
        case .income: type = .income
        default: type = .expense
        }
        let kind: CategoryKind = type == .income ? .income : .expense
        let validCategoryId = draft.categoryId.flatMap { id in
            categories.first {
                $0.id == id && $0.deletedAt == nil && !$0.isArchived
                    && $0.kind == kind && $0.bookId == bookId
            }?.id
        }

        // 退款：挂到原支出上冲减，分类沿用原支出分类（口径红线：退款回原分类，不计普通收入）。
        var linkedRefund: Txn? = nil
        var resolvedCategoryId = validCategoryId
        if type == .income && (draft.isRefund == true || draft.refundOfTxnId != nil) {
            let existing = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
            if let chosen = draft.refundOfTxnId {
                linkedRefund = existing.first {
                    $0.id == chosen && $0.bookId == bookId && $0.type == .expense && $0.deletedAt == nil
                }
            }
            if linkedRefund == nil {
                linkedRefund = RefundService.matchOriginal(
                    amountMinor: amount,
                    payee: draft.payee,
                    date: draft.occurredAt ?? now,
                    bookId: bookId,
                    all: existing
                )
            }
            if let original = linkedRefund, let originalCategory = original.categoryId,
               categories.contains(where: {
                   $0.id == originalCategory && $0.deletedAt == nil && !$0.isArchived && $0.bookId == bookId
               }) {
                resolvedCategoryId = originalCategory
            }
        }

        let txn = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: draft.occurredAt ?? now,
            categoryId: resolvedCategoryId,
            payee: cleaned(draft.payee),
            note: cleaned(draft.note),
            source: draft.source.txnSource
        )
        txn.captureId = draft.id
        txn.isCategoryLocked = explicitlyConfirmedCategory && type != .transfer && resolvedCategoryId != nil
        if let original = linkedRefund {
            txn.refundOfTxnId = original.id
        }
        context.insert(txn)

        // 停止把自动初判无脑写进规则库：学习规则由显式 learnRule（或兼容默认 explicitlyConfirmedCategory）且非退款关联决定。
        if (learnRule ?? explicitlyConfirmedCategory) && linkedRefund == nil {
            learnMerchantRule(
                context: context,
                payee: draft.payee,
                categoryId: resolvedCategoryId,
                kind: kind,
                bookId: bookId
            )
        }
        recordCapture(context: context, draft: draft)

        guard PersistenceGuard.save(context, "保存记账改动") else {
            context.delete(txn)
            throw CommitError.saveFailed("写入数据库未成功")
        }
        refreshBalances(context: context, accounts: accounts)

        let categoryName = categories.first { $0.id == resolvedCategoryId }?.name ?? "未分类"
        let verb: String
        if linkedRefund != nil {
            verb = "已记退款（冲减原支出）"
        } else if type == .income {
            verb = "已记收入"
        } else {
            verb = "已记"
        }
        return CommitOutcome(txnId: txn.id, message: "\(verb)：\(categoryName) \(Money.format(amount))")
    }

    // MARK: - 撤销 / 恢复

    /// 5 秒撤销：软删除刚写入的流水（进回收站，可在 30 天内恢复）。
    @MainActor
    @discardableResult
    static func softDelete(txnId: UUID, context: ModelContext, accounts: [Account], now: Date = Date()) -> Bool {
        guard let txn = fetchTxn(id: txnId, context: context) else { return false }
        txn.deletedAt = now
        txn.updatedAt = now
        guard PersistenceGuard.save(context, "撤销刚记的一笔") else { return false }
        refreshBalances(context: context, accounts: accounts)
        return true
    }

    @MainActor
    @discardableResult
    static func restore(txnId: UUID, context: ModelContext, accounts: [Account], now: Date = Date()) -> Bool {
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        guard let txn = all.first(where: { $0.id == txnId }) else { return false }
        var restoredCount = 0
        txn.deletedAt = nil
        txn.updatedAt = now
        restoredCount += 1
        // 与旧列表路径对齐：恢复支出时，连带恢复曾被一起软删的退款流水。
        if txn.type == .expense {
            for refund in all where refund.refundOfTxnId == txn.id && refund.id != txn.id && refund.deletedAt != nil {
                refund.deletedAt = nil
                refund.updatedAt = now
                restoredCount += 1
            }
        }
        _ = restoredCount
        guard PersistenceGuard.save(context, "恢复回收站流水") else { return false }
        // 转账流水恢复后重建信用卡账单结算，避免结算与账单脱节。
        if txn.type == .transfer, let creditAccountId = txn.counterAccountId {
            let statements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
            StatementSettlementService.rebuild(
                accountId: creditAccountId,
                transactions: all,
                statements: statements
            )
            _ = PersistenceGuard.save(context, "重建账单结算")
        }
        refreshBalances(context: context, accounts: accounts)
        return true
    }

    static func fetchTxn(id: UUID, context: ModelContext) -> Txn? {
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        return all.first { $0.id == id }
    }

    @MainActor
    static func refreshBalances(context: ModelContext, accounts: [Account], now: Date = Date()) {
        guard let all = BalanceService.fetchAllTransactions(context) else { return }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        _ = PersistenceGuard.save(context, "刷新账户余额")
    }

    // MARK: - 学习 / 记录

    @MainActor
    static func learnMerchantRule(
        context: ModelContext,
        payee: String?,
        categoryId: UUID?,
        kind: CategoryKind,
        bookId: UUID
    ) {
        guard kind == .expense, let payee, let categoryId else { return }
        guard RuleHubStore.canonicalKeyword(payee) != nil else { return }
        // 统一走规则中枢安全写入：按 key+bookId 隔离、认领 bookId=nil 旧规则、绝不覆盖用户确认层规则。
        // save: false 交由外层 commit 的 PersistenceGuard.save 随流水一起原子提交（失败一起回滚）。
        _ = try? RuleHubStore.rememberRule(
            context: context,
            keyword: payee,
            categoryId: categoryId,
            kind: kind,
            bookId: bookId,
            asUserConfirmed: false,
            save: false
        )
    }

    /// 批准冻结提案：先回放零误伤，再写 MerchantRule 并重分类「自动未确认」流水。
    /// 已存在的不同分类规则视为用户 confirmed，永不覆盖。
    @MainActor
    @discardableResult
    static func applyApprovedProposal(
        context: ModelContext,
        proposal: StoredRuleProposal,
        txns: [Txn]
    ) -> Bool {
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        if let existing = rules.first(where: {
            $0.deletedAt == nil && $0.payeeKey == proposal.key && ($0.bookId == proposal.bookID || $0.bookId == nil)
        }) {
            guard existing.categoryId == proposal.categoryID else { return false }
            existing.hitCount += 1
            existing.lastUsedAt = Date()
            existing.updatedAt = Date()
        } else {
            let rule = MerchantRule(payeeKey: proposal.key, categoryId: proposal.categoryID, bookId: proposal.bookID)
            context.insert(rule)
        }

        let candidate = MerchantRuleSandbox.Candidate(
            key: proposal.key, categoryID: proposal.categoryID,
            hits: proposal.hits, distinctMerchants: 1, precision: proposal.precision, thinking: proposal.thinking
        )
        let samples: [MerchantRuleReplay.Sample] = txns.compactMap { txn in
            guard txn.deletedAt == nil, txn.type == .expense else { return nil }
            return MerchantRuleReplay.Sample(
                id: txn.id,
                payee: txn.payee ?? "",
                categoryID: txn.categoryId,
                isConfirmed: MerchantRuleReclassifier.isUserConfirmed(txn) || txn.isCategoryLocked,
                isInterAccount: false,
                isSameDirection: true,
                expectedCategoryID: txn.categoryId
            )
        }
        if case .wouldHurt = MerchantRuleReplay.evaluate(candidate: candidate, samples: samples) {
            context.rollback()
            return false
        }

        let ids = Set(MerchantRuleReclassifier.plan(txns: txns, ruleKey: proposal.key, categoryID: proposal.categoryID))
        for txn in txns where ids.contains(txn.id) {
            txn.categoryId = proposal.categoryID
            txn.updatedAt = Date()
        }
        return PersistenceGuard.save(context, "应用商家规则提案")
    }

    @MainActor
    static func recordCapture(context: ModelContext, draft: CaptureDraft, accepted: Bool = true) {
        let record = CaptureRecord(
            ocrText: String((draft.rawText ?? "").prefix(600)),
            sourceType: draft.source.rawValue
        )
        record.id = draft.id
        record.parsedAmountMinor = draft.amountMinor
        record.parsedPayee = draft.payee
        record.parsedAccountId = draft.accountId
        record.parsedCategoryId = draft.categoryId
        record.confidence = draft.confidence.amount
        record.isAccepted = accepted
        context.insert(record)
    }

    private static func cleaned(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - 回收站（30 天）

enum TrashService {
    static let retentionDays = 30

    static func trashed(_ txns: [Txn]) -> [Txn] {
        txns.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    /// 回收站剩余天数（1…30）
    static func daysRemaining(deletedAt: Date, now: Date = Date(), calendar: Calendar = AppCalendar.gregorian) -> Int {
        let expiry = calendar.date(byAdding: .day, value: retentionDays, to: deletedAt) ?? deletedAt
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiry)).day ?? 0
        return max(0, days)
    }

    /// 清掉回收站里超过 30 天的流水（硬删除）。启动时调用。
    @MainActor
    @discardableResult
    static func purgeExpired(context: ModelContext, now: Date = Date(), calendar: Calendar = AppCalendar.gregorian) -> Int {
        let cutoff = calendar.date(byAdding: .day, value: -retentionDays, to: now) ?? now
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let expired = all.filter { txn in
            guard let deletedAt = txn.deletedAt else { return false }
            return deletedAt < cutoff
        }
        guard !expired.isEmpty else { return 0 }
        let expiredIds = Set(expired.map(\.id))
        // 硬删除原支出时，连带清理挂在其上的退款流水，避免孤儿引用；
        // 并重建受影响账户的账单结算，保证信用卡已还/未还口径一致。
        let linkedRefunds = all.filter { txn in
            guard let original = txn.refundOfTxnId else { return false }
            return expiredIds.contains(original) && !expiredIds.contains(txn.id)
        }
        let toDelete = expired + linkedRefunds
        let affectedAccountIds = Set(toDelete.map(\.accountId))
        let deletedIds = Set(toDelete.map(\.id))
        for txn in toDelete { context.delete(txn) }
        let remaining = all.filter { !deletedIds.contains($0.id) }
        let statements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
        for accountId in affectedAccountIds {
            StatementSettlementService.rebuild(
                accountId: accountId,
                transactions: remaining,
                statements: statements
            )
        }
        _ = PersistenceGuard.save(context, "清理回收站")
        return expired.count
    }

    /// 彻底删除指定流水（单笔或清空回收站）：连带清理挂靠退款、重建账单结算并刷新余额。
    @MainActor
    @discardableResult
    static func deletePermanently(_ ids: Set<UUID>, context: ModelContext) -> Int {
        guard !ids.isEmpty else { return 0 }
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let targets = all.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return 0 }
        let targetIds = Set(targets.map(\.id))
        let linkedRefunds = all.filter { txn in
            guard let original = txn.refundOfTxnId else { return false }
            return targetIds.contains(original) && !targetIds.contains(txn.id)
        }
        let toDelete = targets + linkedRefunds
        let deletedIds = Set(toDelete.map(\.id))
        let affectedAccountIds = Set(toDelete.map(\.accountId))
        for txn in toDelete { context.delete(txn) }
        let remaining = all.filter { !deletedIds.contains($0.id) }
        let statements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
        for accountId in affectedAccountIds {
            StatementSettlementService.rebuild(
                accountId: accountId,
                transactions: remaining,
                statements: statements
            )
        }
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        BalanceService.refreshAll(accounts: accounts, transactions: remaining)
        guard PersistenceGuard.save(context, "彻底删除流水") else { return 0 }
        return targets.count
    }
}

// MARK: - 导入批次（30 天内可整批撤销）

struct ImportBatch: Codable, Equatable, Identifiable {
    /// 导入瞬间的字段快照：整批撤销时逐笔比对，只软删没被手工改过的流水。
    struct TxnSnapshot: Codable, Equatable {
        var txnId: UUID
        var amountMinor: Int64
        var accountId: UUID
        var categoryId: UUID?
        var typeRaw: String
        var occurredAt: Date
        var payee: String?
        var note: String?
        /// 报销标记与报销单归属纳入「是否被手工改过」比对；可选属性保证旧版本 UserDefaults JSON 无此键也能正常解码。
        var isReimbursable: Bool? = nil
        var claimId: UUID? = nil

        init(txn: Txn) {
            txnId = txn.id
            amountMinor = txn.amountMinor
            accountId = txn.accountId
            categoryId = txn.categoryId
            typeRaw = txn.typeRaw
            occurredAt = txn.occurredAt
            payee = txn.payee
            note = txn.note
            isReimbursable = txn.isReimbursable
            claimId = txn.claimId
        }

        func matches(_ txn: Txn) -> Bool {
            let reimbMatches: Bool
            if let expectedReimb = isReimbursable {
                reimbMatches = (txn.isReimbursable == expectedReimb) && (txn.claimId == claimId)
            } else {
                // 旧快照无报销字段：若流水现在勾了报销或挂了报销单，保守视为已编辑不撤，防误删报销明细
                reimbMatches = !txn.isReimbursable && txn.claimId == nil
            }
            return txn.amountMinor == amountMinor
                && txn.accountId == accountId
                && txn.categoryId == categoryId
                && txn.typeRaw == typeRaw
                && abs(txn.occurredAt.timeIntervalSince(occurredAt)) < 0.5
                && (txn.payee ?? "") == (payee ?? "")
                && (txn.note ?? "") == (note ?? "")
                && reimbMatches
        }
    }

    var id: UUID = UUID()
    var createdAt: Date = Date()
    var sourceName: String
    var txnIds: [UUID]
    /// 整批撤销后保留批次记录（30 天内仍可查看），不再显示撤销按钮。
    var revokedAt: Date? = nil
    /// 旧批次没有快照，撤销时回退到 updatedAt 时间窗口判断。
    var snapshots: [TxnSnapshot]? = nil
    /// 本批导入时吸收的「早于校准锚点历史流水」校准差额调整记录；Optional 保证旧版本 JSON 正常解码。
    var calibrationAbsorptions: [CalibrationAbsorptionRecord]? = nil
    var count: Int { txnIds.count }
    var isRevoked: Bool { revokedAt != nil }
}

struct ImportBatchUndoOutcome: Equatable {
    let revoked: Int
    let skippedEdited: Int
}

enum ImportBatchStore {
    static let storageKey = "import.batches"
    static let retentionDays = 30
    static let maxBatches = 20

    static func load(defaults: UserDefaults = .standard, now: Date = Date()) -> [ImportBatch] {
        guard let data = defaults.data(forKey: storageKey),
              let batches = try? JSONDecoder().decode([ImportBatch].self, from: data) else { return [] }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86400)
        return batches.filter { $0.createdAt >= cutoff }
    }

    static func latest(defaults: UserDefaults = .standard, now: Date = Date()) -> ImportBatch? {
        load(defaults: defaults, now: now).first
    }

    static func save(_ batches: [ImportBatch], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(Array(batches.prefix(maxBatches))) else { return }
        defaults.set(data, forKey: storageKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }

    static func record(_ batch: ImportBatch, defaults: UserDefaults = .standard) {
        guard !batch.txnIds.isEmpty else { return }
        var all = load(defaults: defaults)
        all.insert(batch, at: 0)
        save(all, defaults: defaults)
    }

    /// 整批撤销：软删除批次内仍然有效的流水（进回收站，30 天内还能恢复）。
    @MainActor
    @discardableResult
    static func undo(
        batchId: UUID,
        context: ModelContext,
        accounts: [Account],
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> Int {
        undoDetailed(batchId: batchId, context: context, accounts: accounts, defaults: defaults, now: now).revoked
    }

    /// 带明细的整批撤销：除撤回条数外，还返回因手工编辑而被保留的条数。
    @MainActor
    static func undoDetailed(
        batchId: UUID,
        context: ModelContext,
        accounts: [Account],
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> ImportBatchUndoOutcome {
        var batches = load(defaults: defaults, now: now)
        guard let index = batches.firstIndex(where: { $0.id == batchId }) else {
            return ImportBatchUndoOutcome(revoked: 0, skippedEdited: 0)
        }
        let batch = batches[index]
        guard batch.revokedAt == nil else {
            return ImportBatchUndoOutcome(revoked: 0, skippedEdited: 0)
        }
        let ids = Set(batch.txnIds)
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let snapshotById = Dictionary(
            (batch.snapshots ?? []).map { ($0.txnId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // 旧批次没有字段快照，回退到 updatedAt 时间窗口；新批次逐字段比对，只撤未改动的流水。
        let editCutoff = batch.createdAt.addingTimeInterval(2)
        var toRevoke: [Txn] = []
        var skippedEdited = 0
        var revokedAccountIds = Set<UUID>()
        var revokedCounterAccountIds = Set<UUID>()
        for txn in all where ids.contains(txn.id) && txn.deletedAt == nil {
            let unchanged: Bool
            if let snapshot = snapshotById[txn.id] {
                unchanged = snapshot.matches(txn)
            } else {
                unchanged = txn.updatedAt <= editCutoff
            }
            if unchanged {
                toRevoke.append(txn)
                revokedAccountIds.insert(txn.accountId)
                if let counterId = txn.counterAccountId {
                    revokedCounterAccountIds.insert(counterId)
                }
            } else {
                skippedEdited += 1
            }
        }
        let count = toRevoke.count

        // 必须先补偿校准锚点再软删流水：balanceDelta 对 deletedAt != nil 返回 0，顺序不能颠倒。
        var anchorChanged = false
        if let absorptions = batch.calibrationAbsorptions, !absorptions.isEmpty {
            anchorChanged = CalibrationTimelineGuard.restoreAbsorptions(
                absorptions,
                removedBatchTxns: toRevoke,
                allTxns: all,
                now: now
            )
        }
        for txn in toRevoke {
            txn.deletedAt = now
            txn.updatedAt = now
        }

        if count > 0 || anchorChanged {
            // 先刷新账户余额与受影响信用卡账单核销，再一次原子保存（原先先 save 后 refreshBalance 会导致余额改动未及时落盘且不刷账单状态）
            let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? accounts
            BalanceService.refreshAll(accounts: allAccounts, transactions: all)
            let allStatements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
            let affectedIds = revokedAccountIds.union(revokedCounterAccountIds)
            for account in allAccounts where affectedIds.contains(account.id) && account.type.isCreditLike && account.deletedAt == nil {
                StatementSettlementService.rebuild(
                    accountId: account.id,
                    transactions: all,
                    statements: allStatements
                )
            }
            guard PersistenceGuard.save(context, "撤销本次导入") else {
                return ImportBatchUndoOutcome(revoked: 0, skippedEdited: skippedEdited)
            }
            // 保留下批次历史并标记已撤销，便于核对；随 30 天窗口自然过期。
            batches[index].revokedAt = now
            save(batches, defaults: defaults)
        }
        return ImportBatchUndoOutcome(revoked: count, skippedEdited: skippedEdited)
    }
}
