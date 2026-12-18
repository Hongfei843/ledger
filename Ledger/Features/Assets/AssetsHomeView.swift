import SwiftUI
import SwiftData

/// 资产 Tab：净资产、投资持仓、账户、负债都在这一页，首页只留摘要和明细。
struct AssetsHomeView: View {
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]
    @Query private var loans: [Loan]
    @Query private var statements: [Statement]
    @Query private var debts: [Debt]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveAccounts: [Account] {
        accounts
            .filter { $0.deletedAt == nil && !$0.isArchived && bookMatches($0.bookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }
    private var liveStatements: [Statement] {
        let accountIds = Set(liveAccounts.map { $0.id })
        return statements.filter { accountIds.contains($0.accountId) }
    }
    private var liveDebts: [Debt] { debts.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    /// 派生数据一次算完：账户余额、净值、投资组合、信用卡欠款、贷款余额。
    /// 切页时父视图会重排，命中缓存就不再遍历流水（原来是每账户一次全表扫描）。
    private struct Totals {
        let balances: [UUID: Int64]
        let netWorth: NetWorthTotals
        let portfolio: InvestmentPortfolio
        let creditDebtMinor: Int64
        let loanOutstandingMinor: Int64
    }

    @State private var cachedTotals: Totals?

    private var snapshotKey: String {
        let stamp = allTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        // 账户的改名、类型、「计入净资产」开关都会改变总额，
        // 只算条数会漏掉这些改动，所以把账户的 updatedAt 也叠进来。
        let accountStamp = accounts.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(currentBookRaw)|\(accounts.count)|\(accountStamp)|\(allTxns.count)|\(stamp)|\(loans.count)|\(statements.count)|\(debts.count)"
    }

    private var totals: Totals { cachedTotals ?? makeTotals() }

    private func makeTotals() -> Totals {
        var credit: Int64 = 0
        for account in liveAccounts where account.type.isCreditLike {
            guard let info = CreditCardBillService.info(for: account, txns: liveTxns, statements: liveStatements) else { continue }
            credit += max(0, info.registered?.outstandingMinor ?? info.estimatedAmountMinor)
        }
        let outstanding = loans
            .filter { $0.deletedAt == nil && $0.status == .active && bookMatches($0.bookId) }
            .reduce(Int64(0)) { $0 + $1.outstandingPrincipalMinor }
        return Totals(
            balances: balances,
            netWorth: netWorthTotals,
            portfolio: portfolio,
            creditDebtMinor: credit,
            loanOutstandingMinor: outstanding
        )
    }

    private var balances: [UUID: Int64] {
        var map: [UUID: Int64] = [:]
        for account in liveAccounts {
            map[account.id] = BalanceService.balance(
                of: account,
                transactions: liveTxns,
                openingBalanceMinor: account.openingBalanceMinor
            )
        }
        return map
    }

    private var netWorthTotals: NetWorthTotals {
        BalanceService.totals(accounts: accounts, transactions: allTxns, bookId: BookScope.currentId)
    }

    private var assetTotalMinor: Int64 { netWorthTotals.assetsMinor }
    private var liabilityTotalMinor: Int64 { netWorthTotals.liabilitiesMinor }
    private var displayAccounts: [Account] { liveAccounts.filter { !$0.isSystem } }

    private var creditDebtMinor: Int64 { totals.creditDebtMinor }

    private var loanOutstandingMinor: Int64 { totals.loanOutstandingMinor }

    private var debtSummary: (receivable: Int64, payable: Int64) {
        DebtService.summary(liveDebts)
    }

    private var netWorthMinor: Int64 {
        netWorthTotals.netWorthMinor
    }

    /// 直接算，不能走 `totals`：`makeTotals()` 里要用 portfolio，
    /// 一旦这里回头读 totals 就是无限递归（CI 截图页 03-assets 崩栈的根因）。
    private var portfolio: InvestmentPortfolio {
        InvestmentService.portfolio(accounts: liveAccounts, txns: liveTxns)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.l) {
                    netWorthCard
                    if !portfolio.positions.isEmpty {
                        investmentCard
                    }
                    accountsCard
                    liabilitiesCard
                    quickLinks
                    Color.clear.frame(height: Theme.Layout.tabBarHeight + 20)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.m)
            }
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
            .task(id: snapshotKey) {
                // 必须每次都重算：加了流水之后条数会变，但改金额、改账户不会，
                // 只写 if cachedTotals == nil 的话资产页会一直显示旧数。
                cachedTotals = makeTotals()
            }
            .navigationTitle("资产")
            .navigationBarTitleDisplayMode(.inline)
            .tint(Theme.accent)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        AccountsView()
                    } label: {
                        Text("管理")
                            .font(.system(size: 14, weight: .semibold))
                            .toolbarCapsuleLabel()
                    }
                    .accessibilityLabel("管理账户")
                }
            }
        }
    }

    // MARK: - 净值

    private var netWorthCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack {
                Label("净资产", systemImage: "sparkles")
                    .font(.system(size: 15, weight: .medium))
                Spacer()
                Text("资产 − 负债")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.86))

            Text(Money.format(netWorthMinor))
                .font(Theme.Fonts.amountXL)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.52)

            HStack(spacing: Theme.Spacing.xl) {
                heroStat(title: "总资产", value: Money.format(assetTotalMinor))
                heroStat(title: "总负债", value: Money.format(liabilityTotalMinor))
                if portfolio.valueMinor > 0 {
                    heroStat(title: "投资市值", value: Money.format(portfolio.valueMinor))
                }
            }

            // 资产/负债占比条：一眼看出杠杆高低，比再摆两个数字直观
            VStack(spacing: 5) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.16))
                        Capsule()
                            .fill(.white.opacity(0.88))
                            .frame(width: proxy.size.width * CGFloat(assetSharePercent) / 100)
                    }
                }
                .frame(height: 5)
                HStack {
                    Text("资产占比 \(assetSharePercent)%")
                    Spacer()
                    Text("负债占比 \(100 - assetSharePercent)%")
                }
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.70))
                .monospacedDigit()
            }

            if loanOutstandingMinor > 0 {
                Label("贷款按计划单列 \(Money.format(loanOutstandingMinor))，不重复计入", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(Theme.Spacing.xl)
        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(.white.opacity(0.07))
                .frame(width: 150, height: 150)
                .offset(x: 54, y: -64)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
    }

    /// 资产在「资产 + 负债」里的占比（4…100，避免为 0 时条不可见）
    private var assetSharePercent: Int {
        let total = assetTotalMinor + liabilityTotalMinor
        guard total > 0 else { return 100 }
        return min(100, max(4, Int((Double(assetTotalMinor) / Double(total) * 100).rounded())))
    }

    private func heroStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.80))
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.58)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 投资

    private var investmentCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("投资理财").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                if let rate = portfolio.ratePercent {
                    Text(String(format: "%+.2f%%", rate))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(rate >= 0 ? Theme.income : Theme.danger)
                }
            }
            Text(Money.format(portfolio.valueMinor))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
            HStack(spacing: Theme.Spacing.l) {
                Label("成本 \(Money.format(portfolio.costMinor))", systemImage: "yensign.circle")
                if let profit = portfolio.profitMinor {
                    Label(
                        "浮动盈亏 \(Money.format(profit, showSign: true))",
                        systemImage: profit >= 0 ? "arrow.up.right" : "arrow.down.right"
                    )
                    .foregroundStyle(profit >= 0 ? Theme.income : Theme.danger)
                } else {
                    Label("未填成本", systemImage: "questionmark.circle")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            ForEach(portfolio.positions, id: \.accountId) { position in
                if let account = liveAccounts.first(where: { $0.id == position.accountId }) {
                    NavigationLink {
                        AccountDetailView(account: account)
                    } label: {
                        accountRow(account)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
    }

    // MARK: - 账户

    private var accountsCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text("账户").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                Text("共 \(displayAccounts.count) 个")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if displayAccounts.isEmpty {
                Text("还没有账户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(displayAccounts.enumerated()), id: \.element.id) { index, account in
                NavigationLink {
                    AccountDetailView(account: account)
                } label: {
                    accountRow(account)
                }
                .buttonStyle(.plain)
                if index < displayAccounts.count - 1 {
                    Divider()
                        .padding(.leading, 54)
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
    }

    private func accountRow(_ account: Account) -> some View {
        let balance = balances[account.id] ?? 0
        return HStack(spacing: Theme.Spacing.m) {
            AccountMarkView(account: account, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.displayName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Text(accountSubtitle(account))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Money.format(balance))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(balance < 0 ? Theme.warning : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.32))
        }
        .frame(minHeight: 54)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func accountSubtitle(_ account: Account) -> String {
        if account.type.isCreditLike, let info = CreditCardBillService.info(for: account, txns: liveTxns, statements: liveStatements) {
            let due = DateFormatter.ledgerShort.string(from: info.dueDate)
            if let statement = info.registered {
                return "待还 \(Money.format(statement.outstandingMinor)) · \(due)"
            }
            if info.estimatedAmountMinor > 0 {
                return "本期约 \(Money.format(info.estimatedAmountMinor)) · \(due)"
            }
            return "还款日 \(due)"
        }
        if account.type == .investment,
           let position = InvestmentService.position(for: account, txns: liveTxns),
           position.costMinor > 0 {
            return "成本 \(Money.format(position.costMinor)) · 盈亏 \(Money.format(position.profitMinor ?? 0, showSign: true))"
        }
        if let subtitle = account.typeSubtitle { return subtitle }
        return account.includeInNetWorth ? "计入净资产" : "不计净资产"
    }

    // MARK: - 负债

    private var liabilitiesCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("负债与往来").font(.system(size: 17, weight: .semibold, design: .rounded))

            NavigationLink {
                LoanListView()
            } label: {
                liabilityRow(
                    title: "贷款",
                    detail: "未还本金",
                    amount: loanOutstandingMinor,
                    icon: "house"
                )
            }
            .buttonStyle(.plain)

            if let creditAccount = liveAccounts.first(where: {
                $0.type.isCreditLike && $0.deletedAt == nil && !$0.isArchived && bookMatches($0.bookId)
            }) {
                NavigationLink {
                    AccountDetailView(account: creditAccount)
                } label: {
                    liabilityRow(
                        title: "信用卡",
                        detail: "本期待还",
                        amount: creditDebtMinor,
                        icon: "creditcard"
                    )
                }
                .buttonStyle(.plain)
            } else {
                liabilityRow(
                    title: "信用卡",
                    detail: "本期待还",
                    amount: creditDebtMinor,
                    icon: "creditcard"
                )
            }

            NavigationLink {
                DebtListView()
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    LedgerIconTile(symbol: "arrow.left.arrow.right", size: 30, symbolSize: 13)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("借入借出").font(.subheadline)
                        Text("应收 \(Money.format(debtSummary.receivable)) · 应付 \(Money.format(debtSummary.payable))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        }
        .cardStyle(padding: Theme.Spacing.l)
    }

    private func liabilityRow(title: String, detail: String, amount: Int64, icon: String) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            LedgerIconTile(symbol: icon, size: 30, symbolSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Money.format(amount))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(amount > 0 ? .primary : .secondary)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    // MARK: - 快捷入口

    private var quickLinks: some View {
        HStack(spacing: Theme.Spacing.m) {
            quickLink(title: "资产总览", icon: "chart.line.uptrend.xyaxis", destination: AnyView(AssetOverviewView()))
            quickLink(title: "资金计划", icon: "calendar.badge.clock", destination: AnyView(CashFlowPlanView()))
            quickLink(title: "对账", icon: "checklist", destination: AnyView(ReconciliationView()))
        }
    }

    private func quickLink(title: String, icon: String, destination: AnyView) -> some View {
        NavigationLink {
            destination
        } label: {
            VStack(spacing: Theme.Spacing.s) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(Theme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .cardStyle(radius: Theme.Radius.button, padding: Theme.Spacing.m)
        }
        .buttonStyle(.plain)
    }
}
