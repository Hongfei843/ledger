import Foundation

/// 记账页的账户排序与余额展示逻辑（纯逻辑，方便单测）。
enum AccountUsageService {
    /// 账户使用频次：转账两边都算一次，忽略已删除流水
    static func usageCounts(txns: [Txn]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for txn in txns where txn.deletedAt == nil {
            counts[txn.accountId, default: 0] += 1
            if let counter = txn.counterAccountId {
                counts[counter, default: 0] += 1
            }
        }
        return counts
    }

    /// 用得多的在前；次数相同按 sortOrder，再按名称兜底
    static func orderedAccounts(_ accounts: [Account], usage: [UUID: Int]) -> [Account] {
        accounts.sorted { lhs, rhs in
            let left = usage[lhs.id] ?? 0
            let right = usage[rhs.id] ?? 0
            if left != right { return left > right }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// 账户弹层搜索：空关键词返回全部；否则按账户显示名或类型显示名忽略大小写匹配。
    static func filterAccounts(_ accounts: [Account], keyword: String) -> [Account] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return accounts }
        return accounts.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.type.displayName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// 账户弹层分组：资产与现金在前、信用与负债在后；空组不展示，组内顺序沿用传入顺序（使用频率）。
    static func pickerGroups(_ accounts: [Account]) -> [(title: String, accounts: [Account])] {
        let assets = accounts.filter { !$0.type.isLiability }
        let liabilities = accounts.filter { $0.type.isLiability }
        var groups: [(title: String, accounts: [Account])] = []
        if !assets.isEmpty { groups.append(("资产与现金", assets)) }
        if !liabilities.isEmpty { groups.append(("信用与负债", liabilities)) }
        return groups
    }

    /// 账户 chip 的副标题：信用卡显示可用额度，负债显示欠款，资产显示余额
    static func subtitle(account: Account, balanceMinor: Int64) -> String {
        if account.type.isCreditLike, let limit = account.creditLimitMinor {
            return "可用 " + Money.format(limit + balanceMinor)
        }
        if account.type.isLiability {
            return balanceMinor < 0 ? "欠 " + Money.format(-balanceMinor) : "余额 " + Money.format(balanceMinor)
        }
        return "余额 " + Money.format(balanceMinor)
    }
}
