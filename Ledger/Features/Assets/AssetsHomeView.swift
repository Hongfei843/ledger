import SwiftUI
import SwiftData

/// 资产 Tab：净资产、投资持仓、账户、负债都在这一页，首页只留摘要和明细。
struct AssetsHomeView: View {
    @Environment(\.ledgerIsActiveTab) private var isActiveTab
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
        let debtReceivable: Int64
        let debtPayable: Int64
        /// 信用卡本期账单信息（每张卡一次，账户列表复用，不再逐行重扫全量流水）。
        let creditInfos: [UUID: CreditCardBillInfo]
    }

    /// 引用盒子：首帧同步算一次后立即放进盒子，避免同一帧里十几个 `totals.xxx` 计算属性
/// 各自触发一次 `makeTotals()`（那会在首帧对全量流水重复扫描十几遍）。
    private final class TotalsBox {
        var value: Totals?
    }

    @State private var totalsBox = TotalsBox()
    @State private var cachedKey = ""

    private var snapshotKey: String {
        let stamp = allTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        // 账户的改名、类型、「计入净资产」开关都会改变总额，
        // 只算条数会漏掉这些改动，所以把账户的 updatedAt 也叠进来。
        let accountStamp = accounts.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        // 还款 / 改账单出账日 / 借入借出还款 / 往来结清往往不改变条数，
        // 只看 count 会让资产页停在旧值；把三张表的 updatedAt 也叠进失效键。
        let statementStamp = statements.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let loanStamp = loans.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let debtStamp = debts.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(currentBookRaw)|\(accounts.count)|\(accountStamp)|\(allTxns.count)|\(stamp)|\(loans.count)|\(loanStamp)|\(statements.count)|\(statementStamp)|\(debts.count)|\(debtStamp)"
    }

    private var totalsTaskID: String {
        isActiveTab ? "active|\(snapshotKey)" : "hidden"
    }

    private var totals: Totals {
        if let cached = totalsBox.value { return cached }
        let fresh = makeTotals()
        // 首帧同步结果直接留在盒子里；后续数据变更由 .task 重算并通过 cachedKey 触发刷新。
        totalsBox.value = fresh
        return fresh
    }

    /// 一次 body 求值只算这一份：账户余额、净值、投资、信用卡、贷款、往来全部从同一批流水算出。
    /// 之前 `netWorthTotals` / `portfolio` / `balances` 是各自独立计算属性，同一帧里被读几次就全表扫几次。
    private func makeTotals() -> Totals {
        let scopedAccounts = liveAccounts
        let txns = liveTxns
        let accountIds = Set(scopedAccounts.map { $0.id })
        let scopedStatements = statements.filter { accountIds.contains($0.accountId) }

        var map: [UUID: Int64] = [:]
        for account in scopedAccounts {
            map[account.id] = BalanceService.balance(
                of: account,
                transactions: txns,
                openingBalanceMinor: account.openingBalanceMinor
            )
        }
        let netWorth = BalanceService.totals(accounts: accounts, transactions: allTxns, bookId: BookScope.currentId)
        let portfolioValue = InvestmentService.portfolio(accounts: scopedAccounts, txns: txns)

        var credit: Int64 = 0
        var creditInfos: [UUID: CreditCardBillInfo] = [:]
        for account in scopedAccounts where account.type.isCreditLike {
            guard let info = CreditCardBillService.info(for: account, txns: txns, statements: scopedStatements) else { continue }
            creditInfos[account.id] = info
            credit += max(0, info.registered?.outstandingMinor ?? info.estimatedAmountMinor)
        }
        let outstanding = loans
            .filter { $0.deletedAt == nil && $0.status == .active && bookMatches($0.bookId) }
            .reduce(Int64(0)) { $0 + $1.outstandingPrincipalMinor }
        let debt = DebtService.summary(liveDebts)
        return Totals(
            balances: map,
            netWorth: netWorth,
            portfolio: portfolioValue,
            creditDebtMinor: credit,
            loanOutstandingMinor: outstanding,
            debtReceivable: debt.receivable,
            debtPayable: debt.payable,
            creditInfos: creditInfos
        )
    }

    private var balances: [UUID: Int64] { totals.balances }

    private var assetTotalMinor: Int64 { totals.netWorth.assetsMinor }
    private var liabilityTotalMinor: Int64 { totals.netWorth.liabilitiesMinor }
    private var displayAccounts: [Account] { liveAccounts.filter { !$0.isSystem } }

    private var creditDebtMinor: Int64 { totals.creditDebtMinor }

    private var loanOutstandingMinor: Int64 { totals.loanOutstandingMinor }

    private var debtSummary: (receivable: Int64, payable: Int64) {
        (totals.debtReceivable, totals.debtPayable)
    }

    private var netWorthMinor: Int64 { totals.netWorth.netWorthMinor }

    private var portfolio: InvestmentPortfolio { totals.portfolio }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 顶栏固定：滚动时标题/按钮不再跟着滑走，内容也不会穿过状态栏。
                pageHeader
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                ScrollView {
                    // 首屏三张主卡（净值 / 账户 / 负债）保持完整可见：间距用 m，
                    // 负债卡内边距与行高按 44pt 触控下限收紧，避免底栏切到行中间。
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        netWorthCard
                        if !portfolio.positions.isEmpty {
                            investmentCard
                        }
                        accountsCard
                        liabilitiesCard
                        quickLinks
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    // Tab 栏之外再留余量：快捷入口卡不再被栏体压掉一半。
                    .padding(.bottom, 112)
                }
            }
            .background(Theme.pageBackground.ignoresSafeArea())
            .revealsLedgerTabBarOnRoot()
            .task(id: totalsTaskID) {
                guard isActiveTab else { return }
                let key = snapshotKey
                guard totalsBox.value != nil else {
                    totalsBox.value = makeTotals()
                    cachedKey = key
                    return
                }
                // 首帧 body 已同步算过一次放进盒子里，这里只登记 key，避免同一份数据首帧算两遍。
                guard cachedKey != key else { return }
                totalsBox.value = makeTotals()
                cachedKey = key
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    /// 与今天/统计一致的页面顶栏：大标题 + 副标题 + 44pt 圆形图标按钮。
    private var pageHeader: some View {
        LedgerPageHeader("资产", subtitle: "净资产、账户与负债") {
            NavigationLink {
                AccountsView()
                    .hidesLedgerTabBarOnPush()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Theme.controlBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.divider.opacity(0.9), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("管理账户")
        }
    }

    // MARK: - 净值

    private var netWorthCard: some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HeroCardHeader(eyebrow: "净资产", trailing: "资产 − 负债")
                HeroAmountText(text: Money.format(netWorthMinor))

                HStack(spacing: Theme.Spacing.l) {
                    HeroMetric(title: "总资产", value: Money.format(assetTotalMinor))
                    HeroMetric(title: "总负债", value: Money.format(liabilityTotalMinor))
                    if portfolio.valueMinor > 0 {
                        HeroMetric(title: "投资市值", value: Money.format(portfolio.valueMinor))
                    }
                }

                // 资产/负债占比条：一眼看出杠杆高低，比再摆两个数字直观
                VStack(spacing: 6) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.divider)
                            Capsule()
                                .fill(Theme.accent)
                                .frame(width: proxy.size.width * CGFloat(assetSharePercent) / 100)
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text("资产占比 \(assetSharePercent)%")
                        Spacer()
                        Text("负债占比 \(100 - assetSharePercent)%")
                    }
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                }

                if loanOutstandingMinor > 0 {
                    Label("贷款按计划单列 \(Money.format(loanOutstandingMinor))，不重复计入", systemImage: "info.circle")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    /// 资产在「资产 + 负债」里的占比（4…100，避免为 0 时条不可见）
    private var assetSharePercent: Int {
        let total = assetTotalMinor + liabilityTotalMinor
        guard total > 0 else { return 100 }
        return min(100, max(4, Int((Double(assetTotalMinor) / Double(total) * 100).rounded())))
    }

    // MARK: - 投资

    private var investmentCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("投资理财").font(Theme.Fonts.sectionTitle)
                Spacer()
                if let rate = portfolio.ratePercent {
                    Text(String(format: "%+.2f%%", rate))
                        .font(Theme.Fonts.smallStrong)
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
            .font(Theme.Fonts.small)
            .foregroundStyle(Theme.textSecondary)

            ForEach(portfolio.positions, id: \.accountId) { position in
                if let account = liveAccounts.first(where: { $0.id == position.accountId }) {
                    NavigationLink {
                        AccountDetailView(account: account)
                            .hidesLedgerTabBarOnPush()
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
            LedgerSectionHeader(title: "账户", detail: "共 \(displayAccounts.count) 个")
                .padding(.bottom, 2)
            if displayAccounts.isEmpty {
                Text("还没有账户")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(Array(displayAccounts.enumerated()), id: \.element.id) { index, account in
                NavigationLink {
                    AccountDetailView(account: account)
                            .hidesLedgerTabBarOnPush()
                } label: {
                    accountRow(account)
                }
                .buttonStyle(.plain)
                if index < displayAccounts.count - 1 {
                    Divider()
                        .padding(.leading, 52)
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
    }

    private func accountRow(_ account: Account) -> some View {
        let balance = balances[account.id] ?? 0
        return HStack(spacing: Theme.Spacing.m) {
            AccountMarkView(account: account, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(Theme.Fonts.rowTitle)
                    .lineLimit(1)
                Text(accountSubtitle(account))
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Money.format(balance))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func accountSubtitle(_ account: Account) -> String {
        if account.type.isCreditLike, let info = totals.creditInfos[account.id] {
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
           let position = totals.portfolio.positions.first(where: { $0.accountId == account.id }),
           position.costMinor > 0 {
            return "成本 \(Money.format(position.costMinor)) · 盈亏 \(Money.format(position.profitMinor ?? 0, showSign: true))"
        }
        if let subtitle = account.typeSubtitle { return subtitle }
        return account.includeInNetWorth ? "计入净资产" : "不计净资产"
    }

    // MARK: - 负债

    private var liabilitiesCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("负债与往来")
                .font(Theme.Fonts.sectionTitle)
                .padding(.bottom, 2)

            NavigationLink {
                LoanListView()
                    .hidesLedgerTabBarOnPush()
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
                        .hidesLedgerTabBarOnPush()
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
                    .hidesLedgerTabBarOnPush()
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    LedgerIconTile(symbol: "arrow.left.arrow.right", size: 36, symbolSize: 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("借入借出").font(Theme.Fonts.rowTitle)
                        Text("应收 \(Money.format(debtSummary.receivable)) · 应付 \(Money.format(debtSummary.payable))")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .cardStyle(padding: Theme.Spacing.m)
    }

    private func liabilityRow(title: String, detail: String, amount: Int64, icon: String) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            LedgerIconTile(symbol: icon, size: 36, symbolSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Fonts.rowTitle)
                Text(detail).font(Theme.Fonts.small).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text(Money.format(amount))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(amount > 0 ? .primary : Theme.textTertiary)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: - 快捷入口

    private var quickLinks: some View {
        HStack(spacing: 0) {
            quickLink(title: "资产总览", icon: "chart.line.uptrend.xyaxis", destination: AnyView(AssetOverviewView()))
            quickDivider
            quickLink(title: "资金计划", icon: "calendar.badge.clock", destination: AnyView(CashFlowPlanView()))
            quickDivider
            quickLink(title: "对账", icon: "checklist", destination: AnyView(ReconciliationView()))
        }
        .padding(.vertical, Theme.Spacing.s)
        .cardStyle()
    }

    private var quickDivider: some View {
        Rectangle()
            .fill(Theme.divider)
            .frame(width: 0.5, height: 28)
    }

    private func quickLink(title: String, icon: String, destination: AnyView) -> some View {
        NavigationLink {
            destination.hidesLedgerTabBarOnPush()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(height: 24)
                Text(title)
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}
