import SwiftUI
import SwiftData

/// 首页「今天」：财务大脑卡 + 待处理（≤3 卡）+ 今日流水。
/// 记一笔入口是右下角悬浮按钮：轻点打开记账面板，长按弹出「说一句 / 写一句」菜单；
/// 截图记账与导入账单收进右上角菜单，占掉原来四个大图标那一行。
struct TodayHomeView: View {
    var onQuickEntry: () -> Void = {}
    var onVoice: () -> Void
    var onText: () -> Void
    var onScreenshot: () -> Void
    var onImport: () -> Void
    var onSwitchTab: (LedgerTab) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.ledgerIsActiveTab) private var isActiveTab
    @Environment(\.ledgerTabBarState) private var tabBarState
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var claims: [Claim]
    @Query private var budgets: [Budget]
    @Query private var statements: [Statement]
    @Query private var loans: [Loan]
    @Query private var scheduleItems: [LoanScheduleItem]
    @Query private var recurringRules: [RecurringRule]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var path: [TodayRoute] = []
    /// 忽略某张卡片后 +1，触发重新计算
    @State private var ignoreRevision = 0
    /// 首页派生数据快照：切 Tab 回来时不重跑 BrainCardEngine / InsightEngine / StatsEngine。
    @State private var cachedDash: DashboardSnapshot?
    @State private var cachedKey = ""

    private enum TodayRoute: Hashable {
        case transactions, budget, claims, recurring, trash
        case txn(UUID)
    }

    private var bookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] {
        allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) }
    }

    private var liveClaims: [Claim] {
        claims.filter { $0.deletedAt == nil && bookMatches($0.bookId) }
    }

    /// 首页一次刷新所需的全部派生数据。切 Tab 回来若数据未变，直接读缓存，不重跑引擎。
    private struct DashboardSnapshot {
        let cards: [BrainCard]
        let summary: StatsSummary
        let insight: Insight?
        let todayList: [Txn]
        let monthTxnCount: Int
        let hasAnyTxn: Bool
        let trashedCount: Int
        let categoriesById: [UUID: Category]
    }

    /// 缓存失效键：任一数据源条数 / updatedAt 戳、账本或忽略操作变化都重算。
    private var dashboardKey: String {
        func stamp(_ items: [(UUID, Date)]) -> Double {
            items.reduce(0.0) { $0 + $1.1.timeIntervalSince1970 }
        }
        let txnStamp = stamp(allTxns.map { ($0.id, $0.updatedAt) })
        let claimStamp = stamp(claims.map { ($0.id, $0.updatedAt) })
        let accountStamp = stamp(accounts.map { ($0.id, $0.updatedAt) })
        let categoryStamp = stamp(categories.map { ($0.id, $0.updatedAt) })
        // 账单还款、借贷、预算改额、周期暂停、待办完成通常不改变条数，
        // 只拼 count 会让首页大脑卡与待处理停在旧值；这里对五类辅助表同样叠 updatedAt 戳。
        let statementStamp = stamp(statements.map { ($0.id, $0.updatedAt) })
        let loanStamp = stamp(loans.map { ($0.id, $0.updatedAt) })
        let budgetStamp = stamp(budgets.map { ($0.id, $0.updatedAt) })
        let recurringStamp = stamp(recurringRules.map { ($0.id, $0.updatedAt) })
        let scheduleStamp = stamp(scheduleItems.map { ($0.id, $0.updatedAt) })
        return "\(currentBookRaw)|\(ignoreRevision)|\(allTxns.count)|\(txnStamp)|\(claims.count)|\(claimStamp)|\(accounts.count)|\(accountStamp)|\(categories.count)|\(categoryStamp)|\(statements.count)|\(statementStamp)|\(loans.count)|\(loanStamp)|\(budgets.count)|\(budgetStamp)|\(recurringRules.count)|\(recurringStamp)|\(scheduleItems.count)|\(scheduleStamp)"
    }

    private func makeDashboard() -> DashboardSnapshot {
        let now = Date()
        let monthRange = AppCalendar.monthInterval(containing: now)
        let txns = liveTxns
        let liveClaimList = liveClaims
        let scopedCats = categories.filter { bookMatches($0.bookId) }
        let summary = StatsEngine.summary(range: monthRange, caliber: .cashFlow, txns: txns, claims: liveClaimList)
        let insight = InsightEngine.generate(
            monthAnchor: now,
            txns: txns,
            categories: scopedCats,
            claims: liveClaimList,
            limit: 1
        ).first
        let cards = BrainCardEngine.make(
            txns: allTxns,
            accounts: accounts,
            categories: categories,
            statements: statements,
            loans: loans,
            scheduleItems: scheduleItems,
            claims: claims,
            budgets: budgets,
            recurring: recurringRules,
            bookId: bookId,
            ignored: BrainCardIgnoreStore.ignoredKeys(),
            limit: 3
        )
        let calendar = AppCalendar.gregorian
        let today = txns.filter { calendar.isDateInToday($0.occurredAt) }
        let monthCount = txns.filter { monthRange.contains($0.occurredAt) }.count
        let trashed = allTxns.filter { $0.deletedAt != nil && bookMatches($0.bookId) }.count
        return DashboardSnapshot(
            cards: cards,
            summary: summary,
            insight: insight,
            todayList: today,
            monthTxnCount: monthCount,
            hasAnyTxn: !txns.isEmpty,
            trashedCount: trashed,
            categoriesById: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        )
    }

    private var dashboardTaskID: String {
        isActiveTab ? "active|\(dashboardKey)" : "hidden"
    }

    var body: some View {
        let dash = cachedDash ?? makeDashboard()
        return NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    // 顶栏固定在状态栏下方，滚动内容不会再钻到时间和电池图标下面。
                    topBar(greeting: greetingSubtitle(todayCount: dash.todayList.count))
                        .padding(.horizontal, Theme.Spacing.l)
                        .padding(.top, Theme.Spacing.xs)
                        .padding(.bottom, Theme.Spacing.xs)

                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                            heroCard(dash)
                            if !dash.cards.isEmpty {
                                pendingSection(dash.cards)
                            }
                            todaySection(dash.todayList, dash: dash)
                            historyLinks(trashedCount: dash.trashedCount)
                        }
                        .padding(.horizontal, Theme.Spacing.l)
                        .padding(.top, Theme.Spacing.xs)
                        .padding(.bottom, 96)
                    }
                }
                .background(Theme.pageBackground.ignoresSafeArea())

                entryFAB
            }
            .revealsLedgerTabBarOnRoot()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TodayRoute.self) { route in
                destination(for: route)
            }
        }
        .task(id: dashboardTaskID) {
            guard isActiveTab else { return }
            let key = dashboardKey
            guard cachedDash == nil || cachedKey != key else { return }
            cachedDash = makeDashboard()
            cachedKey = key
        }
        .onChange(of: path.isEmpty) { _, isEmpty in
            if isEmpty { tabBarState?.revealIfAtRoot(.today) }
        }
    }

    // MARK: - 顶部栏

    private func topBar(greeting: String) -> some View {
        LedgerPageHeader(
            DateFormatter.ledgerTodayHeading.string(from: Date()),
            subtitle: greeting
        ) {
            Menu {
                Button {
                    Haptics.tap()
                    onScreenshot()
                } label: {
                    Label("截图记账", systemImage: "text.viewfinder")
                }
                Button {
                    Haptics.tap()
                    onImport()
                } label: {
                    Label("导入账单", systemImage: "tray.and.arrow.down")
                }
            } label: {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Theme.controlBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.divider.opacity(0.9), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .accessibilityLabel("导入与截图")
            .accessibilityHint("截图记账或导入账单")
        }
    }

    /// 首页右下角悬浮记一笔：轻点直达键盘记账，长按弹出语音 / 文字入口。
    private var entryFAB: some View {
        Menu {
            Button {
                Haptics.tap()
                onVoice()
            } label: {
                Label("说一句", systemImage: "mic")
            }
            Button {
                Haptics.tap()
                onText()
            } label: {
                Label("写一句", systemImage: "text.cursor")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Theme.accentSolid, in: Circle())
                .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
                .contentShape(Circle())
        } primaryAction: {
            Haptics.tap()
            onQuickEntry()
        }
        .padding(.trailing, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.l)
        .accessibilityLabel("记一笔")
        .accessibilityHint("轻点打开记账面板；长按选择说一句或写一句")
    }

    private func greetingSubtitle(todayCount: Int) -> String {
        let hour = AppCalendar.gregorian.component(.hour, from: Date())
        let prefix = hour < 6 ? "夜深了" : (hour < 11 ? "早上好" : (hour < 14 ? "中午好" : (hour < 18 ? "下午好" : "晚上好")))
        if todayCount == 0 {
            return "\(prefix) · 今天记一笔，大脑就更懂你"
        }
        return "\(prefix) · 今天已记 \(todayCount) 笔"
    }

    // MARK: - 财务大脑卡

    private func heroCard(_ dash: DashboardSnapshot) -> some View {
        let summary = dash.summary
        return HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(eyebrow: monthTitle, trailing: "本月结余")
                HeroAmountText(text: Money.format(summary.balanceMinor))
                HStack(spacing: Theme.Spacing.l) {
                    HeroMetric(title: "收入", value: Money.format(summary.incomeMinor))
                    HeroMetric(title: "支出", value: Money.format(summary.expenseMinor))
                }
                Rectangle()
                    .fill(Theme.divider)
                    .frame(height: 0.5)
                HStack(alignment: .top, spacing: Theme.Spacing.s) {
                    Image(systemName: dash.insight?.symbol ?? "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 18)
                    Text(insightLine(dash))
                        .font(Theme.Fonts.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var monthTitle: String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: Date())
        return "\(comps.year ?? 0) 年 \(comps.month ?? 0) 月"
    }

    private func insightLine(_ dash: DashboardSnapshot) -> String {
        if let insight = dash.insight {
            return "\(insight.title)。\(insight.detail)"
        }
        if !dash.hasAnyTxn {
            return "还没有流水，点右下角加号记下第一笔。"
        }
        let summary = dash.summary
        if summary.incomeMinor > 0 {
            let rate = Int((Double(summary.balanceMinor) / Double(summary.incomeMinor) * 100).rounded())
            return "本月已记 \(dash.monthTxnCount) 笔，结余率 \(rate)%。"
        }
        if summary.expenseMinor > 0 {
            return "本月已记 \(dash.monthTxnCount) 笔，继续记满几笔后这里会给出消费趋势。"
        }
        return "本月已记 \(dash.monthTxnCount) 笔，点右下角加号记一笔就能看到洞察。"
    }

    // MARK: - 待处理（≤3 卡）

    private func pendingSection(_ cards: [BrainCard]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            LedgerSectionHeader(title: "待处理", detail: "\(cards.count) 条")

            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    brainCardRow(card)
                    if index < cards.count - 1 {
                        Divider().padding(.leading, 48)
                    }
                }
            }
            .cardStyle()
        }
    }

    private func brainCardRow(_ card: BrainCard) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Button {
                Haptics.selection()
                handle(card.action)
            } label: {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(tint(for: card.tintKey))
                        .frame(width: 3, height: 34)
                        .padding(.top, 2)
                    Image(systemName: card.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint(for: card.tintKey))
                        .frame(width: 36, height: 36)
                        .background(tint(for: card.tintKey).opacity(0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title)
                            .font(Theme.Fonts.rowTitleStrong)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(card.detail)
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.leading)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.m)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                BrainCardIgnoreStore.ignore(card.id)
                ignoreRevision += 1
                Haptics.tap()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .padding(.trailing, 2)
            .accessibilityLabel("忽略这条提醒")
        }
    }

    private func tint(for key: String) -> Color {
        switch key {
        case "danger": return Theme.danger
        case "warning": return Theme.warning
        case "neutral": return Color.primary.opacity(0.62)
        default: return Theme.accent
        }
    }

    private func handle(_ action: BrainCardAction) {
        switch action {
        case .openAssets: onSwitchTab(.assets)
        case .openTransactions: path.append(.transactions)
        case .openClaims: path.append(.claims)
        case .openBudget: path.append(.budget)
        case .openRecurring: path.append(.recurring)
        case .none: break
        }
    }

    // MARK: - 今日流水

    private func todaySection(_ txns: [Txn], dash: DashboardSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            LedgerSectionHeader(
                title: "今天",
                detail: txns.isEmpty ? nil : todaySummaryText(txns)
            )

            if txns.isEmpty {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    LedgerIconBadge(systemImage: "sun.max", tint: Theme.accent, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("今天还没有记账")
                            .font(Theme.Fonts.rowTitleStrong)
                        Text("点右下角 + 记一笔；长按 + 可说一句或写一句。")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Theme.Spacing.l)
                .cardStyle()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(txns.prefix(4).enumerated()), id: \.element.id) { index, txn in
                        Button {
                            path.append(.txn(txn.id))
                        } label: {
                            txnRow(txn, categoriesById: dash.categoriesById)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityHint("打开这笔流水的详情")
                        if index < min(txns.count, 4) - 1 {
                            Divider()
                                .padding(.leading, 50)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .cardStyle()
            }
        }
    }

    private func todaySummaryText(_ txns: [Txn]) -> String {
        var expense: Int64 = 0
        var income: Int64 = 0
        for txn in txns {
            if txn.type == .expense && txn.source != .reimbursement { expense += txn.amountMinor }
            if txn.type == .income && !txn.isRefund { income += txn.amountMinor }
        }
        if income > 0 {
            return "支出 \(Money.format(expense)) · 收入 \(Money.format(income))"
        }
        return "共 \(txns.count) 笔 · 支出 \(Money.format(expense))"
    }

    private func txnRow(_ txn: Txn, categoriesById: [UUID: Category]) -> some View {
        let category = txn.categoryId.flatMap { categoriesById[$0] }
        let isIncome = txn.type == .income
        let subtitleParts = [txn.payee, txn.note].compactMap { $0 }.filter { !$0.isEmpty }
        return HStack(spacing: Theme.Spacing.m) {
            Text(category?.iconEmoji ?? (isIncome ? "💰" : "📦"))
                .font(.system(size: 17))
                .frame(width: 38, height: 38)
                .background(Theme.subtleBackground, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(category?.name ?? (isIncome ? "收入" : "未分类"))
                    .font(Theme.Fonts.rowTitle)
                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text((isIncome ? "+" : "−") + Money.format(txn.amountMinor))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(isIncome ? Theme.income : Color.primary)
        }
        .frame(minHeight: 56)
    }

    // MARK: - 全部流水 / 回收站

    /// 把「全部流水」和「回收站」收进同一张卡片，少两个各自带边框的孤立按钮。
    private func historyLinks(trashedCount: Int) -> some View {
        VStack(spacing: 0) {
            Button {
                path.append(.transactions)
            } label: {
                historyRow(
                    symbol: "list.bullet",
                    title: "全部流水",
                    trailingText: nil
                )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 46)

            Button {
                path.append(.trash)
            } label: {
                historyRow(
                    symbol: "trash",
                    title: "回收站",
                    trailingText: trashedCount > 0 ? "\(trashedCount) 笔待清理" : nil
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .cardStyle()
    }

    private func historyRow(symbol: String, title: String, trailingText: String?) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22)
            Text(title)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: Theme.Spacing.s)
            if let trailingText {
                Text(trailingText)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textTertiary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    // MARK: - 子页面

    @ViewBuilder
    private func destination(for route: TodayRoute) -> some View {
        Group {
            switch route {
            case .transactions: TransactionListView()
            case .budget: BudgetView()
            case .claims: ClaimListView()
            case .recurring: RecurringListView()
            case .trash: TrashView()
            case .txn(let id):
                if let txn = allTxns.first(where: { $0.id == id && $0.deletedAt == nil }) {
                    TxnDetailView(txn: txn)
                } else {
                    ContentUnavailableView("这笔流水已不存在", systemImage: "doc.questionmark", description: Text("可能已被删除，返回首页刷新即可。"))
                }
            }
        }
        .hidesLedgerTabBarOnPush()
    }
}

// MARK: - 日期标题

extension DateFormatter {
    /// 「12月17日 星期四」
    static let ledgerTodayHeading: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()
}