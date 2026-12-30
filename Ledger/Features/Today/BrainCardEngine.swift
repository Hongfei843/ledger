import Foundation

// MARK: - 待处理卡片模型

enum BrainCardKind: String, Equatable {
    case due        // 快到期 / 已逾期
    case anomaly    // 异常：疑似重复、涨价、预算超支
    case pending    // 待办：未分类、待报销
}

enum BrainCardAction: String, Equatable {
    case openAssets
    case openTransactions
    case openClaims
    case openBudget
    case openRecurring
    case none
}

struct BrainCard: Identifiable, Equatable {
    let id: String
    let kind: BrainCardKind
    let title: String
    let detail: String
    let symbol: String
    /// "danger" | "warning" | "accent" | "neutral"
    let tintKey: String
    let action: BrainCardAction
    /// 越小越靠前
    let priority: Int
}

/// 「忽略」记录：同一个卡片 7 天内不再出现（账目变了生成新的 id 会重新出现）。
enum BrainCardIgnoreStore {
    static let storageKey = "brain.ignoredCards"

    static func ignoredKeys(defaults: UserDefaults = .standard, now: Date = Date()) -> Set<String> {
        let raw = defaults.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        return Set(raw.filter { $0.value > now.timeIntervalSince1970 }.keys)
    }

    static func ignore(_ id: String, days: Int = 7, defaults: UserDefaults = .standard, now: Date = Date()) {
        var raw = defaults.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        raw[id] = now.addingTimeInterval(Double(days) * 86400).timeIntervalSince1970
        defaults.set(raw, forKey: storageKey)
    }
}

// MARK: - 财务大脑：把流水算成「现在要处理的事」

enum BrainCardEngine {
    /// 生成今天要处理的卡片（默认最多 3 张，按优先级排序）。
    ///
    /// 纯函数，不访问数据库，方便单测锁定每条规则的阈值与文案。
    static func make(
        txns: [Txn],
        accounts: [Account],
        categories: [Category],
        statements: [Statement] = [],
        loans: [Loan] = [],
        scheduleItems: [LoanScheduleItem] = [],
        claims: [Claim] = [],
        budgets: [Budget] = [],
        recurring: [RecurringRule] = [],
        bookId: UUID? = nil,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian,
        ignored: Set<String> = [],
        limit: Int = 3
    ) -> [BrainCard] {
        let inBook: (UUID) -> Bool = { id in bookId == nil || id == bookId }
        let liveTxns = txns.filter { $0.deletedAt == nil && inBook($0.bookId) && $0.occurredAt <= now }
        let liveAccounts = accounts.filter { $0.deletedAt == nil && inBook($0.bookId) }
        let accountsById = Dictionary(liveAccounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let categoriesById = Dictionary(
            categories.filter { $0.deletedAt == nil && inBook($0.bookId) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let today = calendar.startOfDay(for: now)
        let soon = calendar.date(byAdding: .day, value: 3, to: today) ?? today

        var cards: [BrainCard] = []

        // 1) 到期：信用卡账单 / 贷款 / 周期账
        let liveStatements = statements.filter { statement in
            guard statement.deletedAt == nil, !statement.isSettled else { return false }
            guard let bookId else { return true }
            return accountsById[statement.accountId]?.bookId == bookId
        }
        for statement in liveStatements {
            let dueDay = calendar.startOfDay(for: statement.dueDate)
            guard dueDay <= soon else { continue }
            let accountName = accountsById[statement.accountId]?.name ?? "信用卡"
            let overdue = dueDay < today
            let days = calendar.dateComponents([.day], from: today, to: dueDay).day ?? 0
            let whenText = overdue ? "已逾期 \(max(1, -days)) 天" : (days == 0 ? "今天到期" : "\(days) 天后到期")
            cards.append(BrainCard(
                id: "due.statement.\(statement.id.uuidString).\(Int(dueDay.timeIntervalSince1970))",
                kind: .due,
                title: "\(accountName) 账单\(whenText)",
                detail: "账单 \(Money.format(statement.outstandingMinor)) 待还，到期日 \(dayText(dueDay, calendar: calendar))",
                symbol: "creditcard.fill",
                tintKey: overdue ? "danger" : "warning",
                action: .openAssets,
                priority: overdue ? 0 : 5
            ))
        }

        let dueLoanIds = Set(loans.filter { $0.deletedAt == nil && $0.status == .active && inBook($0.bookId) }.map(\.id))
        let dueItems = scheduleItems.filter { item in
            item.deletedAt == nil && !item.isPaid && dueLoanIds.contains(item.loanId)
                && calendar.startOfDay(for: item.dueDate) <= soon
        }
        if let next = dueItems.min(by: { lhs, rhs in
            if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }) {
            let loanName = loans.first(where: { $0.id == next.loanId })?.name ?? "贷款"
            let dueDay = calendar.startOfDay(for: next.dueDate)
            let overdue = dueDay < today
            let days = calendar.dateComponents([.day], from: today, to: dueDay).day ?? 0
            let whenText = overdue ? "已逾期 \(max(1, -days)) 天" : (days == 0 ? "今天还款" : "\(days) 天后还款")
            cards.append(BrainCard(
                id: "due.loan.\(next.id.uuidString)",
                kind: .due,
                title: "\(loanName) 第 \(next.periodIndex) 期\(whenText)",
                detail: "本期应还 \(Money.format(next.totalMinor))",
                symbol: "calendar.badge.clock",
                tintKey: overdue ? "danger" : "warning",
                action: .openAssets,
                priority: overdue ? 1 : 6
            ))
        }

        for rule in recurring where rule.deletedAt == nil && !rule.isPaused && inBook(rule.bookId) && rule.templateType.countsAsCashFlow {
            let nextDay = calendar.startOfDay(for: rule.nextDate)
            guard nextDay <= soon else { continue }
            let overdue = nextDay < today
            let days = calendar.dateComponents([.day], from: today, to: nextDay).day ?? 0
            let whenText = overdue ? "已过 \(max(1, -days)) 天" : (days == 0 ? "今天" : "\(days) 天后")
            cards.append(BrainCard(
                id: "due.recurring.\(rule.id.uuidString).\(Int(nextDay.timeIntervalSince1970))",
                kind: .due,
                title: "周期账「\(rule.title)」\(whenText)到期",
                detail: "\(rule.templateType.displayName) \(Money.format(rule.amountMinor))",
                symbol: "arrow.triangle.2.circlepath",
                tintKey: "warning",
                action: .openRecurring,
                priority: 7
            ))
        }

        // 2) 异常：疑似重复 > 预算超支 > 商家涨价
        let recentCutoff = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let recentExpenses = liveTxns.filter { $0.type == .expense && $0.source != .reimbursement && $0.occurredAt >= recentCutoff }
        var buckets: [String: [Txn]] = [:]
        for txn in recentExpenses {
            let day = Int(calendar.startOfDay(for: txn.occurredAt).timeIntervalSince1970)
            let note = (txn.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(day)|\(txn.amountMinor)|\(txn.accountId.uuidString)|\(note)"
            buckets[key, default: []].append(txn)
        }
        if let duplicate = buckets
            .filter({ $0.value.count > 1 })
            .sorted(by: { lhs, rhs in
                let left = lhs.value.map(\.occurredAt).max() ?? .distantPast
                let right = rhs.value.map(\.occurredAt).max() ?? .distantPast
                if left != right { return left > right }
                return lhs.key < rhs.key
            })
            .first,
           let sample = TxnOrdering.newestFirst(duplicate.value).first {
            let count = duplicate.value.count
            let dateText = dayText(sample.occurredAt, calendar: calendar)
            let payeePart = sample.payee.map { "（\($0)）" } ?? ""
            cards.append(BrainCard(
                id: "anomaly.duplicate.\(duplicate.key)",
                kind: .anomaly,
                title: "可能重复记账：\(dateText) \(Money.format(sample.amountMinor)) ×\(count)",
                detail: "同一账户同一金额出现 \(count) 次\(payeePart)，点开明细核对，重复的那笔删掉即可。",
                symbol: "doc.on.doc.fill",
                tintKey: "warning",
                action: .openTransactions,
                priority: 10
            ))
        }

        // 预算超支
        let monthRange = AppCalendar.monthInterval(containing: now)
        var bestOver: (budget: Budget, spent: Int64, ratio: Double)?
        for budget in budgets where budget.deletedAt == nil && inBook(budget.bookId) && budget.limitMinor > 0 {
            let spent = BudgetService.spent(categoryId: budget.categoryId, txns: liveTxns, period: monthRange)
            guard spent > budget.limitMinor else { continue }
            let ratio = Double(spent - budget.limitMinor) / Double(budget.limitMinor)
            if bestOver == nil || ratio > bestOver!.ratio
                || (ratio == bestOver!.ratio && budget.id.uuidString < bestOver!.budget.id.uuidString) {
                bestOver = (budget, spent, ratio)
            }
        }
        if let over = bestOver {
            let name = over.budget.categoryId.flatMap { categoriesById[$0]?.name } ?? "本月总预算"
            let excess = over.spent - over.budget.limitMinor
            cards.append(BrainCard(
                id: "anomaly.budget.\(over.budget.id.uuidString).\(monthRange.start.timeIntervalSince1970)",
                kind: .anomaly,
                title: "预算超支：\(name) 已超出 \(Money.format(excess))",
                detail: "本月已花 \(Money.format(over.spent))，预算 \(Money.format(over.budget.limitMinor))。",
                symbol: "exclamationmark.triangle.fill",
                tintKey: "danger",
                action: .openBudget,
                priority: 11
            ))
        }

        // 商家涨价：同一商家最近一笔比之前均价高 10% 以上（至少 1 元）
        var byPayee: [String: [Txn]] = [:]
        let priceCutoff = calendar.date(byAdding: .day, value: -60, to: now) ?? now
        for txn in liveTxns where txn.type == .expense && txn.occurredAt >= priceCutoff {
            guard let payee = txn.payee?.trimmingCharacters(in: .whitespacesAndNewlines), !payee.isEmpty else { continue }
            byPayee[MerchantRuleKey.normalize(payee), default: []].append(txn)
        }
        var bestJump: (key: String, payee: String, latest: Txn, previousAvg: Int64, delta: Int64)?
        for (key, list) in byPayee where list.count >= 2 {
            let sorted = list.sorted { lhs, rhs in
                if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt < rhs.occurredAt }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            guard let latest = sorted.last else { continue }
            let earlier = sorted.dropLast()
            let avg = earlier.reduce(Int64(0)) { $0 + $1.amountMinor } / Int64(earlier.count)
            guard avg > 0, latest.amountMinor > avg else { continue }
            let delta = latest.amountMinor - avg
            let threshold = max(100, avg / 10)
            guard delta >= threshold else { continue }
            if let current = bestJump {
                if delta > current.delta || (delta == current.delta && key < current.key) {
                    bestJump = (key, latest.payee ?? "商家", latest, avg, delta)
                }
            } else {
                bestJump = (key, latest.payee ?? "商家", latest, avg, delta)
            }
        }
        if let jump = bestJump {
            cards.append(BrainCard(
                id: "anomaly.price.\(MerchantRuleKey.normalize(jump.payee))",
                kind: .anomaly,
                title: "一笔消费比平时高",
                detail: "「\(jump.payee)」本次 \(Money.format(jump.latest.amountMinor))，近 60 天均价 \(Money.format(jump.previousAvg))，高出 \(Money.format(jump.delta))。",
                symbol: "arrow.up.right.circle.fill",
                tintKey: "warning",
                action: .openTransactions,
                priority: 12
            ))
        }

        // 3) 待办：待报销、未分类
        let openClaims = claims.filter { claim in
            claim.deletedAt == nil && inBook(claim.bookId) && (claim.status == .draft || claim.status == .submitted)
        }
        let openClaimIds = Set(openClaims.map(\.id))
        let pendingClaimMinor = liveTxns
            .filter { $0.claimId.map { openClaimIds.contains($0) } ?? false }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
        if !openClaims.isEmpty && pendingClaimMinor > 0 {
            let latestSubmit = openClaims.compactMap { $0.submittedAt ?? $0.createdAt }.max() ?? now
            cards.append(BrainCard(
                id: "pending.claims.\(openClaims.count).\(pendingClaimMinor).\(Int(latestSubmit.timeIntervalSince1970))",
                kind: .pending,
                title: "待报销 \(openClaims.count) 单 · \(Money.format(pendingClaimMinor))",
                detail: "已提交或待提交的报销还没到账，点开跟进进度。",
                symbol: "doc.text.fill",
                tintKey: "neutral",
                action: .openClaims,
                priority: 20
            ))
        }

        let uncategorized = liveTxns.filter {
            $0.type.countsAsCashFlow && $0.categoryId == nil && $0.occurredAt >= monthRange.start
        }
        if !uncategorized.isEmpty {
            cards.append(BrainCard(
                id: "pending.uncategorized.\(uncategorized.count)",
                kind: .pending,
                title: "\(uncategorized.count) 笔还没选分类",
                detail: "补上分类，统计、预算和洞察才准。",
                symbol: "tag.fill",
                tintKey: "neutral",
                action: .openTransactions,
                priority: 21
            ))
        }

        return cards
            .filter { !ignored.contains($0.id) }
            .sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
            .prefix(max(0, limit))
            .map { $0 }
    }

    static func dayText(_ date: Date, calendar: Calendar = AppCalendar.gregorian) -> String {
        let comps = calendar.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 0)月\(comps.day ?? 0)日"
    }
}