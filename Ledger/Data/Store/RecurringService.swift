import Foundation
import SwiftData

/// 把周期性规则落成真实流水。
enum RecurringService {
    struct RunResult {
        var createdCount: Int = 0
        var ruleTitles: [String] = []
    }

    /// 周期流水的幂等键（按规则 + 日期）：中途崩溃/重复执行时靠它跳过已生成的流水。
    /// 前缀 rec: 与 CSV 导入的 externalId 命名空间隔离。
    static func recurringKey(ruleId: UUID, date: Date) -> String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "rec:%@:%04d%02d%02d",
            ruleId.uuidString,
            comps.year ?? 0, comps.month ?? 0, comps.day ?? 0
        )
    }

    @discardableResult
    static func run(
        context: ModelContext,
        today: Date = Date()
    ) -> RunResult {
        var result = RunResult()

        let rules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        let active = rules.filter { $0.deletedAt == nil && !$0.isPaused && $0.autoCreate }
        guard !active.isEmpty else { return result }

        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let txns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        // 已生成的周期流水幂等键：崩溃恢复/重复执行时不产生重复流水
        var knownRecurringKeys = Set(
            txns
                .filter { $0.deletedAt == nil && $0.source == .recurring }
                .compactMap { $0.externalId }
        )
        var touchedAccounts = Set<UUID>()

        for rule in active {
            guard rule.amountMinor > 0,
                  let sourceAccount = accounts.first(where: {
                      $0.id == rule.accountId && $0.deletedAt == nil && !$0.isArchived && $0.bookId == rule.bookId
                  }) else { continue }
            if rule.templateType == .transfer {
                guard let targetId = rule.counterAccountId, targetId != sourceAccount.id,
                      accounts.contains(where: {
                          $0.id == targetId && $0.deletedAt == nil && !$0.isArchived && $0.bookId == rule.bookId
                      }) else { continue }
            } else if let categoryId = rule.categoryId {
                let expectedKind: CategoryKind = rule.templateType == .income ? .income : .expense
                guard categories.contains(where: {
                    $0.id == categoryId && $0.bookId == rule.bookId
                        && $0.deletedAt == nil && !$0.isArchived && $0.kind == expectedKind
                }) else { continue }
            }
            let dates = RecurringEngine.dueDates(rule: rule, upTo: today)
            guard !dates.isEmpty else { continue }

            for date in dates {
                let key = recurringKey(ruleId: rule.id, date: date)
                if knownRecurringKeys.contains(key) { continue }
                let txn = Txn(
                    bookId: rule.bookId,
                    type: rule.templateType,
                    amountMinor: rule.amountMinor,
                    accountId: rule.accountId,
                    occurredAt: date,
                    categoryId: rule.categoryId,
                    counterAccountId: rule.counterAccountId,
                    note: rule.note ?? rule.title,
                    source: .recurring
                )
                txn.externalId = key
                knownRecurringKeys.insert(key)
                context.insert(txn)
                touchedAccounts.insert(rule.accountId)
                if let counter = rule.counterAccountId {
                    touchedAccounts.insert(counter)
                }
                result.createdCount += 1
            }

            if let last = dates.last,
               let next = RecurringEngine.nextDate(
                   after: last,
                   frequency: rule.frequency,
                   interval: rule.interval,
                   anchor: rule.startDate
               ) {
                rule.nextDate = next
            }
            rule.updatedAt = Date()
            result.ruleTitles.append(rule.title)
        }

        PersistenceGuard.save(context, "补记周期记账")

        if !touchedAccounts.isEmpty {
            let latest = (try? context.fetch(FetchDescriptor<Txn>())) ?? txns
            let statements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
            for account in accounts where touchedAccounts.contains(account.id) && account.type.isCreditLike {
                StatementSettlementService.rebuild(
                    accountId: account.id,
                    transactions: latest,
                    statements: statements
                )
            }
            BalanceService.refreshAll(accounts: accounts, transactions: latest)
            PersistenceGuard.save(context, "补记周期记账")
        }

        return result
    }
}
