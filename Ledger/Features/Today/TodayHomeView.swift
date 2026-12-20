import SwiftUI
import SwiftData

/// 首页「今天」：顶部财务大脑卡（本月结余 + 一句话洞察）+ 四路快速记账 + 待处理（≤3 卡）+ 今日流水。
/// 右上角齿轮进设置；底部中间 + 打开键盘记账，长按 + 直接语音。
struct TodayHomeView: View {
    var onOpenSettings: () -> Void
    var onQuickEntry: () -> Void = {}
    var onVoice: () -> Void
    var onText: () -> Void
    var onScreenshot: () -> Void
    var onImport: () -> Void
    var onSwitchTab: (LedgerTab) -> Void

    @Environment(\.modelContext) private var context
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

    private var categoriesById: [UUID: Category] {
        Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var accountsById: [UUID: Account] {
        Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var monthSummary: StatsSummary {
        StatsEngine.summary(
            range: AppCalendar.monthInterval(containing: Date()),
            caliber: .cashFlow,
            txns: liveTxns,
            claims: liveClaims
        )
    }

    private var topInsight: Insight? {
        let scopedCategories = categories.filter { bookMatches($0.bookId) }
        return InsightEngine.generate(
            monthAnchor: Date(),
            txns: liveTxns,
            categories: scopedCategories,
            claims: liveClaims,
            limit: 1
        ).first
    }

    private var brainCards: [BrainCard] {
        _ = ignoreRevision
        return BrainCardEngine.make(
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
    }

    private var todayTxns: [Txn] {
        let calendar = AppCalendar.gregorian
        return liveTxns.filter { calendar.isDateInToday($0.occurredAt) }
    }

    var body: some View {
        // 每次刷新只算一遍：大脑卡与今日流水在子视图里会被多处引用，
        // 若直接读计算属性会在同一次 body 求值里重复扫描全量流水。
        let cards = brainCards
        let todayList = todayTxns
        return NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    topBar(greeting: greetingSubtitle(todayCount: todayList.count))
                    heroCard
                    quickGrid
                    if !cards.isEmpty {
                        pendingSection(cards)
                    }
                    todaySection(todayList)
                    historyLinks
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.l)
            }
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TodayRoute.self) { route in
                destination(for: route)
            }
        }
    }

    // MARK: - 顶部栏

    private func topBar(greeting: String) -> some View {
        LedgerPageHeader(
            DateFormatter.ledgerTodayHeading.string(from: Date()),
            subtitle: greeting
        ) {
            LedgerIconButton(systemName: "gearshape", label: "设置") {
                Haptics.tap()
                onOpenSettings()
            }
        }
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

    private var heroCard: some View {
        // 一次求值内复用，避免余额 / 收入 / 支出 / 洞察各重算一遍全量统计。
        let summary = monthSummary
        let insight = topInsight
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
                    Image(systemName: insight?.symbol ?? "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 18)
                    Text(insightLine(insight, summary: summary))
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

    private func insightLine(_ insight: Insight?, summary: StatsSummary) -> String {
        if let insight {
            return "\(insight.title)。\(insight.detail)"
        }
        if liveTxns.isEmpty {
            return "还没有流水，从上面记下第一笔。"
        }
        let count = monthTxnCount
        if summary.incomeMinor > 0 {
            let rate = Int((Double(summary.balanceMinor) / Double(summary.incomeMinor) * 100).rounded())
            return "本月已记 \(count) 笔，结余率 \(rate)%。"
        }
        return "本月已记 \(count) 笔，支出 \(Money.format(summary.expenseMinor))。"
    }

    private var monthTxnCount: Int {
        let range = AppCalendar.monthInterval(containing: Date())
        return liveTxns.filter { range.contains($0.occurredAt) }.count
    }

    // MARK: - 四路快速记账

    private var quickGrid: some View {
        HStack(spacing: 0) {
            quickButton("说一句", "mic", action: onVoice)
            quickButton("一句话", "text.cursor", action: onText)
            quickButton("截图", "photo.on.rectangle", action: onScreenshot)
            quickButton("导入", "tray.and.arrow.down", action: onImport)
        }
        .padding(.vertical, Theme.Spacing.s)
        .cardStyle()
    }

    private func quickButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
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
        .accessibilityLabel(title)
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

    private func todaySection(_ txns: [Txn]) -> some View {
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
                        Text("用下方 + 记一笔，或说一句、截个图。")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Theme.Spacing.s)
                    Button {
                        Haptics.tap()
                        onQuickEntry()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                            Text("记一笔")
                                .font(Theme.Fonts.footnoteStrong)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 44)
                        .background(Theme.accentSolid, in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("记一笔")
                    .accessibilityHint("打开记账面板")
                }
                .padding(Theme.Spacing.l)
                .cardStyle()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(txns.prefix(4).enumerated()), id: \.element.id) { index, txn in
                        Button {
                            path.append(.txn(txn.id))
                        } label: {
                            txnRow(txn)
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

    private func txnRow(_ txn: Txn) -> some View {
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
    private var historyLinks: some View {
        let trashedCount = allTxns.filter { $0.deletedAt != nil && bookMatches($0.bookId) }.count
        return VStack(spacing: 0) {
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