import SwiftUI
import SwiftData

/// 首页「今天」：顶部财务大脑卡（本月结余 + 一句话洞察）+ 四路快速记账 + 待处理（≤3 卡）+ 今日流水。
/// 右上角齿轮进设置；底部中间 + 打开键盘记账，长按 + 直接语音。
struct TodayHomeView: View {
    var onOpenSettings: () -> Void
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
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    topBar(greeting: greetingSubtitle(todayCount: todayList.count))
                    heroCard
                    quickGrid
                    if !cards.isEmpty {
                        pendingSection(cards)
                    }
                    todaySection(todayList)
                    trashLink
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.xxl)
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
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(DateFormatter.ledgerTodayHeading.string(from: Date()))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(greeting)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Haptics.tap()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Theme.cardBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.divider, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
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
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text(monthTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                Spacer()
                Text("本月结余")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
            }
            Text(Money.format(summary.balanceMinor))
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.55)

            HStack(spacing: Theme.Spacing.xl) {
                heroMetric("收入", summary.incomeMinor)
                heroMetric("支出", summary.expenseMinor)
                Spacer(minLength: 0)
            }

            Rectangle()
                .fill(.white.opacity(0.16))
                .frame(height: 1)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: insight?.symbol ?? "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 18)
                Text(insightLine(insight))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
        .accessibilityElement(children: .combine)
    }

    private var monthTitle: String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: Date())
        return "\(comps.year ?? 0) 年 \(comps.month ?? 0) 月"
    }

    private func insightLine(_ insight: Insight?) -> String {
        if let insight {
            return "\(insight.title)。\(insight.detail)"
        }
        if liveTxns.isEmpty {
            return "还没有流水。点上面的快捷入口，说一句或截个图，3 秒记完第一笔。"
        }
        return "本月已记 \(monthTxnCount) 笔，继续保持。"
    }

    private var monthTxnCount: Int {
        let range = AppCalendar.monthInterval(containing: Date())
        return liveTxns.filter { range.contains($0.occurredAt) }.count
    }

    private func heroMetric(_ title: String, _ minor: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.Fonts.micro)
                .foregroundStyle(.white.opacity(0.68))
            Text(Money.format(minor))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.96))
        }
    }

    // MARK: - 四路快速记账

    private var quickGrid: some View {
        HStack(spacing: Theme.Spacing.s) {
            quickButton("说一句", "mic.fill", action: onVoice)
            quickButton("一句话", "text.cursor", action: onText)
            quickButton("截图", "photo.on.rectangle", action: onScreenshot)
            quickButton("导入", "tray.and.arrow.down", action: onImport)
        }
    }

    private func quickButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 64)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.divider, lineWidth: 0.5)
            )
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }

    // MARK: - 待处理（≤3 卡）

    private func pendingSection(_ cards: [BrainCard]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("待处理")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text("\(cards.count)")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top, Theme.Spacing.xs)

            VStack(spacing: Theme.Spacing.s) {
                ForEach(cards) { card in
                    brainCardRow(card)
                }
            }
        }
    }

    private func brainCardRow(_ card: BrainCard) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Button {
                Haptics.selection()
                handle(card.action)
            } label: {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    Image(systemName: card.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint(for: card.tintKey))
                        .frame(width: 34, height: 34)
                        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(card.detail)
                            .font(Theme.Fonts.small)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("忽略这条提醒")
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, 2)
        .padding(.vertical, 4)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(alignment: .leading) {
            // 规范：左侧 3pt 语义竖条（到期橙 / 异常红 / 建议品牌色 / 待核灰）
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint(for: card.tintKey))
                .frame(width: 3)
                .padding(.vertical, 10)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.divider, lineWidth: 0.5)
        )
    }

    private func tint(for key: String) -> Color {
        switch key {
        case "danger": return Theme.danger
        case "warning": return Theme.warning
        case "neutral": return .secondary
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
            HStack(alignment: .firstTextBaseline) {
                Text("今天")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                if !txns.isEmpty {
                    Text(todaySummaryText(txns))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, Theme.Spacing.xs)

            if txns.isEmpty {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    LedgerIconBadge(systemImage: "sun.max", tint: Theme.accent, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("今天还没有记账")
                            .font(.system(size: 14, weight: .semibold))
                        Text("点底部中间的 + 记一笔，或试试上面的「说一句」「截图」。")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            Haptics.tap()
                            onText()
                        } label: {
                            Text("说一句记一笔")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("打开一句话记账面板")
                    }
                    Spacer(minLength: 0)
                }
                .padding(Theme.Spacing.m)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.divider, lineWidth: 0.5)
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(txns.prefix(4).enumerated()), id: \.element.id) { index, txn in
                        txnRow(txn)
                        if index < min(txns.count, 4) - 1 {
                            Divider()
                                .padding(.leading, 48)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.divider, lineWidth: 0.5)
                )
            }

            Button {
                path.append(.transactions)
            } label: {
                HStack {
                    Text("全部流水")
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 44)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(Theme.divider, lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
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
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
                .background(Theme.subtleBackground, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(category?.name ?? (isIncome ? "收入" : "未分类"))
                    .font(.system(size: 14, weight: .medium))
                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(.secondary)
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

    // MARK: - 回收站入口

    private var trashLink: some View {
        let trashedCount = allTxns.filter { $0.deletedAt != nil && bookMatches($0.bookId) }.count
        return Button {
            path.append(.trash)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(trashedCount > 0 ? "回收站 · \(trashedCount) 笔待清理" : "回收站")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Theme.Spacing.s)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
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