import Foundation
import SwiftData

/// 借入借出的严格双边台账（口径 B）。
///
/// 每笔未删除 `Debt` 对应一个确定性 UUID 的系统往来账户（`receivable` 借出应收 / `payable` 借入应付）。
/// 往来账户的余额完全由 `BalanceService` 统一公式算出，因此自动进入 `totals`、`NetWorthHistory`
/// 与 `refreshAll`，无需在 `totals` 里额外加 debts 参数，也不会重复计账。
///
/// 资金守恒关系（金额均为正数分，转账方向 accountId → counterAccountId）：
/// - 借出（记资金联动）：付款账户 → 应收账户。资产内部一减一增，总资产与净资产不变。
/// - 借入（记资金联动）：应付账户 → 收款账户。收款账户资产 +A、应付账户余额 -A（负债 +A），总资产/总负债同增，净资产不变。
/// - 收回（lend 结算）：应收账户 → 资金账户。应收减少、现金增加，总资产与净资产不变。
/// - 归还（borrow 结算）：资金账户 → 应付账户。现金减少、应付减少，净资产不变。
/// - 非现金结清：应收豁免写负 adjustment（余额归零，净资产减少）；应付免债写正 adjustment（余额归零，净资产增加）。
///
/// `createLinkedDebt` / `recordSettlement` / `settleWithoutCash` / `softDeleteDebt` 内部完成
/// 刷新缓存余额并调用一次 `PersistenceGuard.save`；`ensureTrackingAccount` 只负责内存建模，交由调用方统一保存。
enum DebtLedger {
    /// 固定 namespace 掩码：与 debtId 的 16 字节逐字节 XOR，构成严格双射（不同 debtId 必得不同 UUID）。
    private static let namespaceMask: [UInt8] = [
        0x44, 0x45, 0x42, 0x54, // "DEBT"
        0x4C, 0x45, 0x44, 0x47, // "LEDG"
        0x42, 0x41, 0x4C, 0x32, // "BAL2"
        0x9F, 0x37, 0x5A, 0xC3  // 固定盐值
    ]

    struct NonCashSettlementResult {
        /// 本次写入的差额调整流水；剩余已为 0 直接标记结清时为 nil。撤销时把它软删即可。
        let adjustment: Txn?
        let previousIsSettled: Bool
        let previousSettledAt: Date?
    }

    // MARK: - 确定性 ID 与命名（纯函数）

    static func trackingAccountId(for debtId: UUID) -> UUID {
        let raw = withUnsafeBytes(of: debtId.uuid) { Array($0) }
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 {
            bytes[index] = raw[index] ^ namespaceMask[index]
        }
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple)
    }

    static func trackingAccount(for debt: Debt, in accounts: [Account]) -> Account? {
        let targetId = trackingAccountId(for: debt.id)
        if let live = accounts.first(where: { $0.id == targetId && $0.deletedAt == nil }) {
            return live
        }
        return accounts.first { $0.id == targetId }
    }

    static func trackingAccountName(for debt: Debt) -> String {
        let prefix = debt.direction == .lend ? "借出" : "借入"
        return "\(prefix) · \(debt.counterparty)"
    }

    /// 历史未联动台账迁移时的期初余额：应收为正、应付为负；已结清为 0。
    static func signedOpening(for debt: Debt) -> Int64 {
        if debt.isSettled { return 0 }
        return debt.direction == .lend ? debt.amountMinor : -debt.amountMinor
    }

    // MARK: - 方向与金额纯计算（供无 SwiftData 单测与内部写入共用）

    /// 新建联动时资金转账的 (转出账户, 转入账户)。
    static func creationTransferAccounts(
        direction: DebtDirection,
        fundingAccountId: UUID,
        trackingAccountId: UUID
    ) -> (accountId: UUID, counterAccountId: UUID) {
        switch direction {
        case .lend:
            return (fundingAccountId, trackingAccountId)
        case .borrow:
            return (trackingAccountId, fundingAccountId)
        }
    }

    /// 收回 / 归还时资金转账的 (转出账户, 转入账户)。
    static func settlementTransferAccounts(
        direction: DebtDirection,
        fundingAccountId: UUID,
        trackingAccountId: UUID
    ) -> (accountId: UUID, counterAccountId: UUID) {
        switch direction {
        case .lend:
            // 收回：钱从往来应收账户回到资金账户
            return (trackingAccountId, fundingAccountId)
        case .borrow:
            // 归还：钱从资金账户还回往来应付账户
            return (fundingAccountId, trackingAccountId)
        }
    }

    /// 非现金结清在往来账户上写的 `.adjustment` 带符号金额（`BalanceService` 对 adjustment 做加法）。
    static func nonCashAdjustmentAmount(direction: DebtDirection, remainingMinor: Int64) -> Int64 {
        switch direction {
        case .lend:
            // 应收余额为 +remaining，加 -remaining 归零
            return -remainingMinor
        case .borrow:
            // 应付余额为 -remaining，加 +remaining 归零
            return remainingMinor
        }
    }

    /// 部分收回 / 归还金额边界：必须大于 0 且不超过当前剩余未结清额。
    static func isValidSettlementAmount(_ amountMinor: Int64, outstandingMinor: Int64) -> Bool {
        amountMinor > 0 && outstandingMinor > 0 && amountMinor <= outstandingMinor
    }

    /// 结算后的剩余金额。
    static func remainingAfterSettlement(outstandingMinor: Int64, settledAmountMinor: Int64) -> Int64 {
        max(0, outstandingMinor - settledAmountMinor)
    }

    // MARK: - 余额与汇总（纯函数）

    static func outstandingMinor(for debt: Debt, trackingAccount: Account?, transactions: [Txn]) -> Int64 {
        if let account = trackingAccount, account.deletedAt == nil {
            let balance = BalanceService.balance(
                of: account,
                transactions: transactions,
                openingBalanceMinor: account.openingBalanceMinor
            )
            return debt.direction == .lend ? max(0, balance) : max(0, -balance)
        }
        return debt.isSettled ? 0 : debt.amountMinor
    }

    static func outstandingMinor(for debt: Debt, in accounts: [Account], transactions: [Txn]) -> Int64 {
        let tracking = trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
        return outstandingMinor(for: debt, trackingAccount: tracking, transactions: transactions)
    }

    /// 当前未结清的应收 / 应付合计。关联账户存在且未软删时按账户真实剩余余额计；账户尚未建立时按未结清金额兜底。
    static func summary(
        debts: [Debt],
        accounts: [Account],
        transactions: [Txn]
    ) -> (receivable: Int64, payable: Int64) {
        var accountById: [UUID: Account] = [:]
        for account in accounts where accountById[account.id] == nil {
            accountById[account.id] = account
        }
        let liveTxns = transactions.filter { $0.deletedAt == nil }
        var receivable: Int64 = 0
        var payable: Int64 = 0
        for debt in debts where debt.deletedAt == nil {
            let tracking = accountById[trackingAccountId(for: debt.id)]
            let amount: Int64
            if let tracking, tracking.deletedAt == nil {
                amount = outstandingMinor(for: debt, trackingAccount: tracking, transactions: liveTxns)
            } else {
                amount = debt.isSettled ? 0 : debt.amountMinor
            }
            guard amount > 0 else { continue }
            switch debt.direction {
            case .lend: receivable += amount
            case .borrow: payable += amount
            }
        }
        return (receivable, payable)
    }

    // MARK: - 建模与写入

    /// 找到（或创建）某笔 Debt 对应的系统往来账户，并同步类型、系统标记、计净资产标记与名称。
    /// 已有账户绝不重置 `openingBalanceMinor`、绝不重复建流水。调用方负责 `PersistenceGuard.save`。
    @MainActor
    @discardableResult
    static func ensureTrackingAccount(
        for debt: Debt,
        in context: ModelContext,
        existingAccounts: [Account]? = nil
    ) -> Account {
        let targetId = trackingAccountId(for: debt.id)
        var found: Account?
        if let fromList = existingAccounts?.first(where: { $0.id == targetId }) {
            found = fromList
        } else {
            found = (try? context.fetch(FetchDescriptor<Account>()))?.first { $0.id == targetId }
        }

        if let account = found {
            var changed = false
            let expectedType: AccountType = debt.direction == .lend ? .receivable : .payable
            let expectedName = trackingAccountName(for: debt)
            let expectedEmoji = debt.direction == .lend ? "📤" : "📥"
            if account.type != expectedType { account.type = expectedType; changed = true }
            if !account.isSystem { account.isSystem = true; changed = true }
            if !account.includeInNetWorth { account.includeInNetWorth = true; changed = true }
            if account.name != expectedName { account.name = expectedName; changed = true }
            if account.iconEmoji != expectedEmoji { account.iconEmoji = expectedEmoji; changed = true }
            if debt.deletedAt == nil, account.deletedAt != nil {
                account.deletedAt = nil
                changed = true
            }
            if changed { account.updatedAt = Date() }
            return account
        }

        let expectedType: AccountType = debt.direction == .lend ? .receivable : .payable
        let account = Account(
            bookId: debt.bookId,
            name: trackingAccountName(for: debt),
            type: expectedType,
            openingBalanceMinor: signedOpening(for: debt),
            iconEmoji: debt.direction == .lend ? "📤" : "📥",
            colorHex: "5B7C99",
            sortOrder: 200
        )
        account.id = targetId
        account.isSystem = true
        account.includeInNetWorth = true
        context.insert(account)
        return account
    }

    /// 新建一笔 Debt（可选资金联动）。`fundingAccountId` 非空时写双边 `.transfer`（期初 0），
    /// 为 nil 时按历史台账 `signedOpening` 直接形成往来期初、不写资金流水。
    @MainActor
    @discardableResult
    static func createLinkedDebt(
        bookId: UUID,
        direction: DebtDirection,
        counterparty: String,
        amountMinor: Int64,
        fundingAccountId: UUID? = nil,
        occurredAt: Date = Date(),
        dueDate: Date? = nil,
        note: String? = nil,
        context: ModelContext
    ) -> Debt? {
        let trimmed = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard amountMinor > 0, !trimmed.isEmpty else { return nil }
        guard let accounts = BalanceService.fetchAllAccounts(context) else { return nil }

        let debt = Debt(
            bookId: bookId,
            direction: direction,
            counterparty: trimmed,
            amountMinor: amountMinor,
            occurredAt: occurredAt,
            dueDate: dueDate
        )

        if let fundingId = fundingAccountId {
            guard fundingId != trackingAccountId(for: debt.id),
                  let funding = accounts.first(where: { $0.id == fundingId }),
                  funding.deletedAt == nil else {
                return nil
            }
        }

        debt.note = note
        context.insert(debt)

        let tracking = ensureTrackingAccount(for: debt, in: context, existingAccounts: accounts)
        var createdTxn: Txn?
        if let fundingId = fundingAccountId {
            // 联动新建的往来账户期初必须为 0，由第一笔双边转账形成余额，避免期初与转账重复计入。
            tracking.openingBalanceMinor = 0
            tracking.cachedBalanceMinor = 0
            let pair = creationTransferAccounts(
                direction: direction,
                fundingAccountId: fundingId,
                trackingAccountId: tracking.id
            )
            let verb = direction == .lend ? "借出" : "借入"
            let txn = Txn(
                bookId: bookId,
                type: .transfer,
                amountMinor: amountMinor,
                accountId: pair.accountId,
                occurredAt: occurredAt,
                counterAccountId: pair.counterAccountId,
                note: "\(verb) · \(trimmed)"
            )
            // 不设 loanId（避免污染贷款查询与审计），不设 externalId。
            context.insert(txn)
            createdTxn = txn
        }

        refreshBalancesAfterChange(
            context,
            extraAccounts: [tracking],
            extraTxns: createdTxn.map { [$0] } ?? []
        )
        guard PersistenceGuard.save(context, "保存借入借出") else { return nil }
        return debt
    }

    @MainActor
    @discardableResult
    static func recordSettlement(
        debt: Debt,
        in context: ModelContext,
        trackingAccount: Account? = nil,
        fundingAccountId: UUID,
        amountMinor: Int64,
        occurredAt: Date = Date()
    ) -> Txn? {
        recordSettlementImpl(
            debt: debt,
            trackingAccount: trackingAccount,
            fundingAccountId: fundingAccountId,
            amountMinor: amountMinor,
            occurredAt: occurredAt,
            context: context
        )
    }

    @MainActor
    @discardableResult
    static func recordSettlement(
        debt: Debt,
        trackingAccount: Account? = nil,
        fundingAccountId: UUID,
        amountMinor: Int64,
        occurredAt: Date = Date(),
        context: ModelContext
    ) -> Txn? {
        recordSettlementImpl(
            debt: debt,
            trackingAccount: trackingAccount,
            fundingAccountId: fundingAccountId,
            amountMinor: amountMinor,
            occurredAt: occurredAt,
            context: context
        )
    }

    /// 非现金结清：不动资金账户，按剩余未结清额在往来账户写差额 `.adjustment` 归零；剩余已为 0 则直接标记结清。
    @MainActor
    static func settleWithoutCash(
        debt: Debt,
        occurredAt: Date = Date(),
        context: ModelContext
    ) -> NonCashSettlementResult? {
        guard debt.deletedAt == nil else { return nil }
        guard let accounts = BalanceService.fetchAllAccounts(context),
              let allTxns = BalanceService.fetchAllTransactions(context) else { return nil }

        let previousIsSettled = debt.isSettled
        let previousSettledAt = debt.settledAt
        let existingTracking = trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
        let remaining = outstandingMinor(for: debt, trackingAccount: existingTracking, transactions: allTxns)

        let tracking = ensureTrackingAccount(for: debt, in: context, existingAccounts: accounts)
        var adjustment: Txn?
        if remaining > 0 {
            let txn = Txn(
                bookId: debt.bookId,
                type: .adjustment,
                amountMinor: nonCashAdjustmentAmount(direction: debt.direction, remainingMinor: remaining),
                accountId: tracking.id,
                occurredAt: occurredAt,
                note: "结清调整 · \(debt.counterparty)"
            )
            context.insert(txn)
            adjustment = txn
        }

        debt.isSettled = true
        debt.settledAt = occurredAt
        debt.updatedAt = Date()

        refreshBalancesAfterChange(
            context,
            extraAccounts: [tracking],
            extraTxns: adjustment.map { [$0] } ?? []
        )
        guard PersistenceGuard.save(context, "结清借入借出台账") else { return nil }
        return NonCashSettlementResult(
            adjustment: adjustment,
            previousIsSettled: previousIsSettled,
            previousSettledAt: previousSettledAt
        )
    }

    /// 软删 Debt，并连带软删它独占的往来台账账户与指向该往来账户的同账本未删除流水。
    /// 绝不触碰其它普通账户或其他 Debt 的账户。返回本次软删的流水供撤销恢复。
    @MainActor
    @discardableResult
    static func softDeleteDebt(
        _ debt: Debt,
        in context: ModelContext,
        accounts: [Account],
        transactions: [Txn]
    ) -> [Txn] {
        let now = Date()
        debt.deletedAt = now
        debt.updatedAt = now

        let targetId = trackingAccountId(for: debt.id)
        var accountPool = accounts
        if let fetchedAccounts = BalanceService.fetchAllAccounts(context) {
            let knownIds = Set(accountPool.map(\.id))
            for item in fetchedAccounts where !knownIds.contains(item.id) { accountPool.append(item) }
        }
        var txnPool = transactions
        if let fetchedTxns = BalanceService.fetchAllTransactions(context) {
            let knownIds = Set(txnPool.map(\.id))
            for item in fetchedTxns where !knownIds.contains(item.id) { txnPool.append(item) }
        }

        var softDeletedTxns: [Txn] = []
        for txn in txnPool where txn.deletedAt == nil {
            guard txn.bookId == debt.bookId,
                  txn.accountId == targetId || txn.counterAccountId == targetId else { continue }
            txn.deletedAt = now
            txn.updatedAt = now
            softDeletedTxns.append(txn)
        }
        if let tracking = accountPool.first(where: { $0.id == targetId }) {
            tracking.deletedAt = now
            tracking.updatedAt = now
        }

        refreshBalancesAfterChange(context)
        PersistenceGuard.save(context, "删除借入借出")
        return softDeletedTxns
    }

    /// 幂等全量迁移 / 校准：为所有未删除且账本有效的 Debt 补齐往来账户（历史数据用 `signedOpening` 轻迁移），
    /// 顺带补齐缺失活跃负债系统账户的贷款（`reconcileLoanAccounts` 同一规则），一次刷新与保存。
    /// 已有账户只同步名称 / 类型 / 系统与计净资产标记，绝不改期初、绝不补重复流水、不擅自改 `isSettled`。
    @MainActor
    static func reconcileAll(context: ModelContext) {
        // D19/H11：任一 fetch 失败直接返回，不写库、不清余额。
        guard let debts = try? context.fetch(FetchDescriptor<Debt>()),
              let loans = try? context.fetch(FetchDescriptor<Loan>()),
              let accounts = try? context.fetch(FetchDescriptor<Account>()),
              let txns = try? context.fetch(FetchDescriptor<Txn>()),
              let books = try? context.fetch(FetchDescriptor<Book>()) else {
            return
        }
        let liveBookIds = Set(books.filter { $0.deletedAt == nil }.map(\.id))
        var workingAccounts = accounts

        for debt in debts where debt.deletedAt == nil {
            if !liveBookIds.isEmpty, !liveBookIds.contains(debt.bookId) { continue }
            let targetId = trackingAccountId(for: debt.id)
            let existedBefore = workingAccounts.contains { $0.id == targetId }
            let tracking = ensureTrackingAccount(for: debt, in: context, existingAccounts: workingAccounts)
            if !existedBefore {
                workingAccounts.append(tracking)
            }
        }

        let createdLoanAccounts = backfillMissingLoanAccounts(
            loans: loans,
            accounts: workingAccounts,
            liveBookIds: liveBookIds,
            context: context
        )
        workingAccounts.append(contentsOf: createdLoanAccounts)

        BalanceService.refreshAll(accounts: workingAccounts, transactions: txns)
        PersistenceGuard.save(context, "校准借贷往来与贷款台账")
    }

    /// 幂等补齐贷款负债系统账户：活跃（或仍有未还本金）的未删除贷款若缺少 `linkedLoanId` 匹配、
    /// 未删除且未归档的负债账户（与 `LoanDetailView.liabilityAccount` 条件一致），按期初 `-outstandingPrincipalMinor` 补建。
    /// 已有活跃账户绝不动期初、余额或流水，连续调用幂等。
    @MainActor
    static func reconcileLoanAccounts(context: ModelContext) {
        guard let loans = try? context.fetch(FetchDescriptor<Loan>()),
              let accounts = try? context.fetch(FetchDescriptor<Account>()),
              let txns = try? context.fetch(FetchDescriptor<Txn>()),
              let books = try? context.fetch(FetchDescriptor<Book>()) else {
            return
        }
        let liveBookIds = Set(books.filter { $0.deletedAt == nil }.map(\.id))
        let created = backfillMissingLoanAccounts(
            loans: loans,
            accounts: accounts,
            liveBookIds: liveBookIds,
            context: context
        )
        var allAccounts = accounts
        allAccounts.append(contentsOf: created)
        BalanceService.refreshAll(accounts: allAccounts, transactions: txns)
        PersistenceGuard.save(context, "补齐贷款负债账户")
    }

    // MARK: - Private

    @MainActor
    private static func backfillMissingLoanAccounts(
        loans: [Loan],
        accounts: [Account],
        liveBookIds: Set<UUID>,
        context: ModelContext
    ) -> [Account] {
        var created: [Account] = []
        for loan in loans {
            guard loan.deletedAt == nil else { continue }
            guard loan.status != .paidOff || loan.outstandingPrincipalMinor > 0 else { continue }
            if !liveBookIds.isEmpty, !liveBookIds.contains(loan.bookId) { continue }
            let hasActiveLiability = accounts.contains {
                $0.linkedLoanId == loan.id && $0.deletedAt == nil && !$0.isArchived
            } || created.contains(where: {
                $0.linkedLoanId == loan.id
            })
            guard !hasActiveLiability else { continue }

            let liability = Account(
                bookId: loan.bookId,
                name: loan.name,
                type: .loan,
                openingBalanceMinor: -loan.outstandingPrincipalMinor,
                iconEmoji: "🏦",
                colorHex: "C2410C",
                sortOrder: 100
            )
            liability.isSystem = true
            liability.linkedLoanId = loan.id
            liability.includeInNetWorth = true
            context.insert(liability)
            created.append(liability)
        }
        return created
    }

    @MainActor
    private static func recordSettlementImpl(
        debt: Debt,
        trackingAccount: Account?,
        fundingAccountId: UUID,
        amountMinor: Int64,
        occurredAt: Date,
        context: ModelContext
    ) -> Txn? {
        guard debt.deletedAt == nil else { return nil }
        guard let accounts = BalanceService.fetchAllAccounts(context),
              let allTxns = BalanceService.fetchAllTransactions(context) else { return nil }

        let targetTrackingId = trackingAccountId(for: debt.id)
        let existingTracking: Account?
        if let trackingAccount, trackingAccount.id == targetTrackingId, trackingAccount.deletedAt == nil {
            existingTracking = trackingAccount
        } else {
            existingTracking = Self.trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
        }

        // 先纯校验，全部通过后再做任何写入，失败时保证零副作用。
        let outstanding = outstandingMinor(for: debt, trackingAccount: existingTracking, transactions: allTxns)
        guard isValidSettlementAmount(amountMinor, outstandingMinor: outstanding) else { return nil }
        guard fundingAccountId != targetTrackingId,
              let funding = accounts.first(where: { $0.id == fundingAccountId }),
              funding.deletedAt == nil else { return nil }

        let tracking = ensureTrackingAccount(for: debt, in: context, existingAccounts: accounts)
        let pair = settlementTransferAccounts(
            direction: debt.direction,
            fundingAccountId: fundingAccountId,
            trackingAccountId: tracking.id
        )
        let verb = debt.direction == .lend ? "收回" : "归还"
        let txn = Txn(
            bookId: debt.bookId,
            type: .transfer,
            amountMinor: amountMinor,
            accountId: pair.accountId,
            occurredAt: occurredAt,
            counterAccountId: pair.counterAccountId,
            note: "\(verb) · \(debt.counterparty)"
        )
        context.insert(txn)

        let remaining = remainingAfterSettlement(outstandingMinor: outstanding, settledAmountMinor: amountMinor)
        debt.isSettled = remaining == 0
        debt.settledAt = remaining == 0 ? occurredAt : nil
        debt.updatedAt = Date()

        refreshBalancesAfterChange(context, extraAccounts: [tracking], extraTxns: [txn])
        guard PersistenceGuard.save(context, "借入借出结算") else { return nil }
        return txn
    }

    /// 刷新余额前必须 fetch 成功（D19/H11）；失败直接跳过，绝不拿空数组清零余额。
    @MainActor
    private static func refreshBalancesAfterChange(
        _ context: ModelContext,
        extraAccounts: [Account] = [],
        extraTxns: [Txn] = []
    ) {
        guard var accounts = BalanceService.fetchAllAccounts(context),
              var txns = BalanceService.fetchAllTransactions(context) else {
            return
        }
        var accountIds = Set(accounts.map(\.id))
        for account in extraAccounts where !accountIds.contains(account.id) {
            accounts.append(account)
            accountIds.insert(account.id)
        }
        var txnIds = Set(txns.map(\.id))
        for txn in extraTxns where !txnIds.contains(txn.id) {
            txns.append(txn)
            txnIds.insert(txn.id)
        }
        BalanceService.refreshAll(accounts: accounts, transactions: txns)
    }
}
