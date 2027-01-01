import Foundation
import SwiftData

/// 余额计算：资产为正、负债为负，统一一个公式。
/// balance = opening + Σincome − Σexpense + ΣtransferIn − ΣtransferOut + Σadjustment
/// 同一批账户下的资产、负债与净资产。总资产 - 总负债始终等于净资产。
struct NetWorthTotals: Equatable {
    var assetsMinor: Int64
    var liabilitiesMinor: Int64

    var netWorthMinor: Int64 { assetsMinor - liabilitiesMinor }
}

enum BalanceService {
    /// 读全量流水，失败时返回 nil。
    ///
    /// 调用方拿到 nil 必须「跳过这次重算」，不能当成空库去重算——
    /// 空数组会把所有账户的缓存余额算成期初值再落盘（D19/H11 明令禁止）。
    static func fetchAllTransactions(_ context: ModelContext) -> [Txn]? {
        do {
            return try context.fetch(FetchDescriptor<Txn>())
        } catch {
            return nil
        }
    }

    /// 读全部账户，失败时返回 nil。规则同上。
    static func fetchAllAccounts(_ context: ModelContext) -> [Account]? {
        do {
            return try context.fetch(FetchDescriptor<Account>())
        } catch {
            return nil
        }
    }

    static func balance(of account: Account, transactions: [Txn], openingBalanceMinor: Int64) -> Int64 {
        var balance = openingBalanceMinor
        for txn in transactions where txn.deletedAt == nil {
            switch txn.type {
            case .transfer:
                if txn.accountId == account.id {
                    balance -= txn.amountMinor
                }
                if txn.counterAccountId == account.id {
                    balance += txn.amountMinor
                }
            case .expense:
                if txn.accountId == account.id { balance -= txn.amountMinor }
            case .income:
                if txn.accountId == account.id { balance += txn.amountMinor }
            case .adjustment:
                if txn.accountId == account.id { balance += txn.amountMinor }
            case .loanPayment:
                break
            }
        }
        return balance
    }

    /// 就地刷新账户缓存余额
    static func refresh(account: Account, transactions: [Txn]) {
        account.cachedBalanceMinor = balance(
            of: account,
            transactions: transactions,
            openingBalanceMinor: account.openingBalanceMinor
        )
        account.updatedAt = Date()
    }

    /// 单遍累加器：`refreshAll` 与 `totals` 共用的按账户累加逻辑，保证同一账户集合下余额完全一致。
    private static func accumulate(_ txn: Txn, bookId: UUID? = nil, into balances: inout [UUID: Int64]) {
        guard txn.deletedAt == nil, bookId == nil || txn.bookId == bookId else { return }
        switch txn.type {
        case .expense:
            if balances[txn.accountId] != nil { balances[txn.accountId, default: 0] -= txn.amountMinor }
        case .income, .adjustment:
            if balances[txn.accountId] != nil { balances[txn.accountId, default: 0] += txn.amountMinor }
        case .transfer:
            if balances[txn.accountId] != nil { balances[txn.accountId, default: 0] -= txn.amountMinor }
            if let targetId = txn.counterAccountId, balances[targetId] != nil {
                balances[targetId, default: 0] += txn.amountMinor
            }
        case .loanPayment:
            break
        }
    }

    /// 刷新所有账户（增删改流水后调用）。
    /// 一次遍历流水按账户累加，而不是每个账户都扫一遍流水：100 账户 + 3,000 笔时，
    /// 旧写法是 30 万次 @Model 属性读取（CI 实测 3.9 秒），现在只读 3,000 次。
    static func refreshAll(accounts: [Account], transactions: [Txn]) {
        var balances: [UUID: Int64] = [:]
        var refreshed: [Account] = []
        for account in accounts where account.deletedAt == nil {
            balances[account.id] = account.openingBalanceMinor
            refreshed.append(account)
        }
        for txn in transactions {
            accumulate(txn, into: &balances)
        }
        let now = Date()
        for account in refreshed {
            account.cachedBalanceMinor = balances[account.id] ?? account.openingBalanceMinor
            account.updatedAt = now
        }
    }

    /// 净资产口径的唯一入口：严格资产负债表口径 B。所有未删除、未归档且计入净资产的账户
    /// （含贷款系统负债账户、借出应收/借入应付往来账户）按带符号余额计入；
    /// 正余额入总资产，负余额绝对值入总负债（信用卡溢缴款仍计资产）。
    /// 恒等式：总资产 − 总负债 == 所有 eligible 账户带符号余额之和。
    static func totals(
        accounts: [Account],
        transactions: [Txn],
        bookId: UUID? = nil
    ) -> NetWorthTotals {
        let eligible = accounts.filter { account in
            (bookId == nil || account.bookId == bookId)
                && account.deletedAt == nil
                && !account.isArchived
                && account.includeInNetWorth
        }
        var balances: [UUID: Int64] = [:]
        for account in eligible {
            balances[account.id] = account.openingBalanceMinor
        }
        for txn in transactions {
            accumulate(txn, bookId: bookId, into: &balances)
        }

        var assets: Int64 = 0
        var liabilities: Int64 = 0
        for balance in balances.values {
            if balance >= 0 { assets += balance } else { liabilities += -balance }
        }
        return NetWorthTotals(assetsMinor: assets, liabilitiesMinor: liabilities)
    }

    static func netWorth(accounts: [Account], transactions: [Txn]) -> Int64 {
        totals(accounts: accounts, transactions: transactions).netWorthMinor
    }

    /// 负债账户在校准界面填写「实际欠款」，领域层内部仍使用带符号余额。
    /// 溢缴款可输入负数，转换后即正余额。
    static func signedBalance(fromActualInput amountMinor: Int64, accountType: AccountType) -> Int64 {
        accountType.isLiability ? -amountMinor : amountMinor
    }

    /// 把内部带符号余额换算回「实际欠款/期初欠款」录入框要显示的正数。
    /// ⚠️ 只用于录入框回显。余额展示一律直接用带符号余额（负债为负），
    /// 否则账户列表/详情/资产页会出现「欠 6000 却显示 +6,000」的假资产观感。
    static func inputBalance(_ amountMinor: Int64, accountType: AccountType) -> Int64 {
        accountType.isLiability ? -amountMinor : amountMinor
    }
}