import SwiftUI
import SwiftData

/// 首页「今天」2.0 骨架：
/// 固定顶栏 + 固定紧凑月总览 Hero（含 Hero 2 页横滑与下拉「月份胶片拨盘」，不随列表滚动）
/// + 下方待处理 / 最近流水独立滚动；记一笔入口移至底栏正中央，右下 FAB 已取消。
struct TodayHomeView: View {
    var onQuickEntry: () -> Void = {}
    var onVoice: () -> Void
    var onText: () -> Void
    var onScreenshot: () -> Void
    var onImport: () -> Void
    var onSwitchTab: (LedgerTab) -> Void
    /// 预览/测试可指定初始展开态（默认正式入口均为收起态、第 1 页月总览）。
    var initialReelOpen: Bool = false
    var initialHeroPage: Int = 0
    var swipeArbiter: TabSwipeArbiter? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.ledgerIsActiveTab) private var isActiveTab
    @Environment(\.ledgerTabBarState) private var tabBarState
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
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
    @State private var selectedMonth: Date = AppCalendar.startOfMonth(Date())
    @State private var ignoreRevision = 0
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

    private struct DashboardSnapshot {
        let cards: [BrainCard]
        let summary: StatsSummary
        let insight: Insight?
        let todayList: [Txn]
        let recentGroups: [RecentDayGroup]
        let totalTxnCount: Int
        let monthTxnCount: Int
        let hasAnyTxn: Bool
        let trashedCount: Int
        let categoriesById: [UUID: Category]
        let monthAnchor: Date
        let reelItems: [MonthReelItem]
        let budgetProgress: BudgetProgress?
        let dailyValueMinor: Int64
        let dailyLabel: String
    }

    private struct RecentDayGroup: Identifiable {
        let id: Date
        let title: String
        let summary: String
        let txns: [Txn]
    }

    private static let recentDayLimit = 4
    private static let recentTxnLimit = 10

    private func makeRecentGroups(_ txns: [Txn]) -> [RecentDayGroup] {
        let calendar = AppCalendar.gregorian
        let sorted = TxnOrdering.newestFirst(txns)
        var groups: [RecentDayGroup] = []
        var day: Date?
        var bucket: [Txn] = []
        var total = 0

        func flush() {
            guard let day, !bucket.isEmpty else { return }
            groups.append(RecentDayGroup(
                id: day,
                title: Self.dayTitle(for: day, calendar: calendar),
                summary: Self.daySummaryText(bucket),
                txns: bucket
            ))
        }

        for txn in sorted {
            if total >= Self.recentTxnLimit { break }
            let start = calendar.startOfDay(for: txn.occurredAt)
            if day == nil {
                day = start
            } else if start != day! {
                flush()
                bucket = []
                if groups.count >= Self.recentDayLimit { break }
                day = start
            }
            bucket.append(txn)
            total += 1
        }
        if groups.count < Self.recentDayLimit { flush() }
        return groups
    }

    private static func dayTitle(for day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        return DateFormatter.ledgerDayHeading.string(from: day)
    }

    private static func daySummaryText(_ txns: [Txn]) -> String {
        var expense: Int64 = 0
        var refund: Int64 = 0
        var income: Int64 = 0
        for txn in txns {
            if txn.type == .expense && txn.source != .reimbursement { expense += txn.amountMinor }
            if txn.isRefund { refund += txn.amountMinor }
            if txn.type == .income && !txn.isRefund { income += txn.amountMinor }
        }
        let netExpense = RefundService.netExpense(expenseMinor: expense, refundMinor: refund)
        if income > 0 {
            return "支出 \(Money.format(netExpense)) · 收入 \(Money.format(income))"
        }
        return "支出 \(Money.format(netExpense))"
    }

    private var normalizedSelectedMonth: Date {
        AppCalendar.startOfMonth(selectedMonth)
    }

    private var dashboardKey: String {
        let revision = LedgerDataRevision.shared.value
        return "\(currentBookRaw)|\(AppCalendar.monthKey(normalizedSelectedMonth))|\(ignoreRevision)|\(revision)|\(allTxns.count)|\(claims.count)|\(accounts.count)|\(categories.count)|\(statements.count)|\(loans.count)|\(budgets.count)|\(recurringRules.count)|\(scheduleItems.count)"
    }

    private func makeDashboard() -> DashboardSnapshot {
        let now = Date()
        let anchorMonth = normalizedSelectedMonth
        let monthRange = AppCalendar.monthInterval(containing: anchorMonth)
        let isCurrentMonth = AppCalendar.gregorian.isDate(anchorMonth, equalTo: now, toGranularity: .month)
        let txns = liveTxns
        let liveClaimList = liveClaims
        let scopedCats = categories.filter { bookMatches($0.bookId) }
        let summary = StatsEngine.summary(range: monthRange, caliber: .cashFlow, txns: txns, claims: liveClaimList)
        let insight = InsightEngine.generate(
            monthAnchor: anchorMonth,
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
        let monthTxns = txns.filter { monthRange.contains($0.occurredAt) }
        let monthCount = monthTxns.count
        let trashed = allTxns.filter { $0.deletedAt != nil && bookMatches($0.bookId) }.count

        // 胶片拨盘月份序列：全部走 StatsEngine 现金流口径算微摘要，与 Hero 本月结余同源。
        let earliest = txns.map(\.occurredAt).min()
        let monthStarts = MonthReelMath.monthStarts(
            earliestTxnDate: earliest,
            now: now,
            calendar: calendar
        )
        let reelItems: [MonthReelItem] = monthStarts.map { monthStart in
            let interval = AppCalendar.monthInterval(containing: monthStart)
            let s = StatsEngine.summary(range: interval, caliber: .cashFlow, txns: txns, claims: liveClaimList)
            return MonthReelItem(
                monthStart: monthStart,
                title: DateFormatter.ledgerMonthYear.string(from: monthStart),
                expenseMinor: s.expenseMinor,
                balanceMinor: s.balanceMinor
            )
        }

        // Hero 第 2 页：本月总预算剩余与日均可用（复用 BudgetService，口径不改）。
        let totalBudgets = budgets.filter { $0.deletedAt == nil && $0.categoryId == nil && bookMatches($0.bookId) }
        let progress = BudgetService.progress(
            budgets: totalBudgets,
            txns: txns,
            period: monthRange
        ).first
        var dailyValue: Int64 = 0
        var dailyLabel = "日均可用"
        if let p = progress {
            if isCurrentMonth {
                dailyValue = BudgetService.dailyAllowance(
                    limitMinor: p.limitMinor,
                    spentMinor: p.spentMinor,
                    period: monthRange,
                    now: now,
                    calendar: calendar
                )
                dailyLabel = "日均可用"
            } else {
                let days = max(1, calendar.dateComponents([.day], from: monthRange.start, to: monthRange.end).day ?? 30)
                dailyValue = max(0, p.spentMinor) / Int64(days)
                dailyLabel = "全月日均支出"
            }
        }

        return DashboardSnapshot(
            cards: cards,
            summary: summary,
            insight: insight,
            todayList: today,
            recentGroups: makeRecentGroups(monthTxns),
            totalTxnCount: txns.count,
            monthTxnCount: monthCount,
            hasAnyTxn: !txns.isEmpty,
            trashedCount: trashed,
            categoriesById: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            monthAnchor: anchorMonth,
            reelItems: reelItems,
            budgetProgress: progress,
            dailyValueMinor: dailyValue,
            dailyLabel: dailyLabel
        )
    }

    private var dashboardTaskID: String {
        isActiveTab ? "active|\(dashboardKey)" : "hidden"
    }

    var body: some View {
        // 选月变化当帧立即算出新月快照（不显示上一帧旧月数字），相同月份命中缓存零重算。
        let dash = (cachedDash?.monthAnchor == normalizedSelectedMonth ? cachedDash : nil) ?? makeDashboard()
        return NavigationStack(path: $path) {
            VStack(spacing: 0) {
                topBar(greeting: greetingSubtitle(todayCount: dash.todayList.count))
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                // 月总览 Hero 固定在顶部：不放进 ScrollView，绝不随明细列表滚走。
                TodayHeroSection(
                    selectedMonth: $selectedMonth,
                    summary: dash.summary,
                    insightLine: insightLine(dash),
                    reelItems: dash.reelItems,
                    budgetProgress: dash.budgetProgress,
                    dailyAllowanceMinor: dash.dailyValueMinor,
                    budgetDailyLabel: dash.dailyLabel,
                    onOpenBudget: { path.append(.budget) },
                    initialReelOpen: initialReelOpen,
                    initialHeroPage: initialHeroPage,
                    swipeArbiter: swipeArbiter
                )

                LedgerHairline()
                    .padding(.horizontal, Theme.Spacing.l)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        if !dash.cards.isEmpty {
                            pendingSection(dash.cards)
                        }
                        todaySection(dash)
                        historyLinks(trashedCount: dash.trashedCount)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.m)
                    .padding(.bottom, Theme.Spacing.xxl)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.pageBackground.ignoresSafeArea())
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
                    onVoice()
                } label: {
                    Label("说一句（语音记账）", systemImage: "mic")
                }
                Button {
                    Haptics.tap()
                    onText()
                } label: {
                    Label("写一句（文字识别）", systemImage: "text.cursor")
                }
                Divider()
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
                Image(systemName: "plus.app")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Theme.controlBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .accessibilityLabel("采集与导入")
            .accessibilityHint("语音、文字、截图记账或导入账单")
            .accessibilityIdentifier("today.captureMenu")
        }
    }

    private func greetingSubtitle(todayCount: Int) -> String {
        let hour = AppCalendar.gregorian.component(.hour, from: Date())
        let prefix = hour < 6 ? "夜深了" : (hour < 11 ? "早上好" : (hour < 14 ? "中午好" : (hour < 18 ? "下午好" : "晚上好")))
        if todayCount == 0 {
            return "\(prefix) · 今天还没有记录"
        }
        return "\(prefix) · 今天已记 \(todayCount) 笔"
    }

    private func insightLine(_ dash: DashboardSnapshot) -> String {
        if let insight = dash.insight {
            return InsightCopy.homeHeroInsightLine(title: insight.title, detail: insight.detail)
        }
        let summary = dash.summary
        let isCurrent = AppCalendar.gregorian.isDate(dash.monthAnchor, equalTo: Date(), toGranularity: .month)
        if !dash.hasAnyTxn || dash.monthTxnCount == 0 {
            return isCurrent ? "本月还没有流水，记一笔后这里会出现结余与节奏。" : "这个月没有流水记录。"
        }
        if summary.incomeMinor > 0 {
            return "已记 \(dash.monthTxnCount) 笔，结余率 \(InsightCopy.percentText(Double(summary.balanceMinor) / Double(summary.incomeMinor)))。"
        }
        return "已记 \(dash.monthTxnCount) 笔，支出已按发生月份汇总。"
    }

    // MARK: - 待处理（≤3 卡）

    private func pendingSection(_ cards: [BrainCard]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            LedgerSectionHeader(title: "待处理", detail: "\(cards.count) 条")

            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    brainCardRow(card)
                    if index < cards.count - 1 {
                        LedgerHairline(leading: 48)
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
                    Image(systemName: card.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint(for: card.tintKey))
                        .frame(width: 34, height: 34)
                        .background(tint(for: card.tintKey).opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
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

    // MARK: - 最近流水（随胶片选月联动）

    private func todaySection(_ dash: DashboardSnapshot) -> some View {
        let groups = dash.recentGroups
        let isCurrentMonth = AppCalendar.gregorian.isDate(dash.monthAnchor, equalTo: Date(), toGranularity: .month)
        let sectionTitle = isCurrentMonth ? "最近流水" : "\(AppCalendar.gregorian.component(.month, from: dash.monthAnchor)) 月流水"
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(sectionTitle)
                    .font(Theme.Fonts.sectionTitle)
                if !groups.isEmpty {
                    Text("共 \(dash.monthTxnCount) 笔")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.leading, 2)
                }
                Spacer(minLength: Theme.Spacing.s)
                Button {
                    Haptics.selection()
                    onSwitchTab(.insights)
                } label: {
                    HStack(spacing: 2) {
                        Text("本月洞察")
                            .font(Theme.Fonts.smallStrong)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("切换到洞察页看本月统计")
            }

            if groups.isEmpty {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    LedgerIconBadge(systemImage: "sun.max", tint: Theme.accent, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isCurrentMonth ? "还没有流水" : "这个月还没有流水")
                            .font(Theme.Fonts.rowTitleStrong)
                        Text("点底部中间「记一笔」开始记账；右上角菜单可用语音或文字。")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Theme.Spacing.l)
                .cardStyle()
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                        dayHeader(group)
                        ForEach(Array(group.txns.enumerated()), id: \.element.id) { index, txn in
                            Button {
                                path.append(.txn(txn.id))
                            } label: {
                                txnRow(txn, categoriesById: dash.categoriesById)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityHint("打开这笔流水的详情")
                            if index < group.txns.count - 1 {
                                LedgerHairline(leading: 50)
                            }
                        }
                        if groupIndex < groups.count - 1 {
                            LedgerHairline(leading: Theme.Spacing.l)
                                .padding(.top, Theme.Spacing.xs)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.xs)
                .cardStyle()
            }
        }
    }

    private func dayHeader(_ group: RecentDayGroup) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text(group.title)
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: Theme.Spacing.s)
            Text(group.summary)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.top, Theme.Spacing.m)
        .padding(.bottom, Theme.Spacing.xs)
    }

    private func txnRow(_ txn: Txn, categoriesById: [UUID: Category]) -> some View {
        let category = txn.categoryId.flatMap { categoriesById[$0] }
        let isIncome = txn.type == .income
        let subtitleParts = [txn.payee, txn.note].compactMap { $0 }.filter { !$0.isEmpty }
        return HStack(spacing: Theme.Spacing.m) {
            CategoryIconView(category: category, size: 38)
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
            .accessibilityIdentifier("today.allTransactions")

            LedgerHairline(leading: 46)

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
                .font(.system(size: 11, weight: .semibold))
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
            case .transactions: TransactionListView(showsBackButton: true)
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

extension DateFormatter {
    static let ledgerTodayHeading: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    static let ledgerDayHeading: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEE"
        return formatter
    }()
}
