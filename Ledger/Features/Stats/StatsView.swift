import SwiftUI
import SwiftData
import Charts

struct StatsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ledgerIsActiveTab) private var isActiveTab
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var claims: [Claim]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var monthAnchor = Date()
    /// 口径记在本地：上次看的是「个人消费 / 现金流 / 垫付」，下次进来还是它。
    @AppStorage("stats.lastCaliber") private var lastCaliberRaw = StatsCaliber.personal.rawValue
    @State private var caliber: StatsCaliber = .personal
    /// 趋势卡看几个月：6 个月够看节奏，12 个月够看年度。
    @State private var trendMonths = 6
    /// 统计页快照（口径汇总 + 洞察 + 趋势）比较重，切页时父视图重排会让 body 再算一遍。
    /// 这里缓存一份，只有月份 / 口径 / 流水条数 / 报销单条数变化才重算（1.0.301 切页优化）。
    @State private var cachedSnap: Snapshot?
    @State private var cachedKey = ""
    @Namespace private var caliberNamespace

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }
    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveClaims: [Claim] { claims.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var scopedCategories: [Category] { categories.filter { bookMatches($0.bookId) } }
    private var interval: DateInterval { AppCalendar.monthInterval(containing: monthAnchor) }

    // MARK: - 快照

    /// 一次 `body` 求值只算一份快照：统计口径、分类构成、环形图、排行、趋势、洞察都从同一份数据读，
    /// 避免同一帧里把 `StatsEngine` / `InsightEngine` 反复跑五六遍（几千笔流水时会直接把切页拖成卡顿）。
    private struct Snapshot {
        let interval: DateInterval
        let caliber: StatsCaliber
        let summary: StatsSummary
        let breakdown: CategoryBreakdown
        let slices: [CategorySlice]
        let chartSlices: [CategorySlice]
        let totalExpense: Int64
        let percentBase: Int64
        let cashFlowExpense: Int64
        let insights: [Insight]
        let buckets: [MonthBucket]
        let categoriesById: [UUID: Category]
        /// 去年同月，用于「比去年同月」卡片；去年没有记录时展示「去年无记录」。
        let previous: StatsSummary
        let previousInterval: DateInterval
        /// 当年累计（1 月 1 日到月底），主卡底部用它回答「今年一共花了多少」。
        let yearSummary: StatsSummary
        let yearInterval: DateInterval
        /// 收入来源（按分类），只有收入 > 0 时才出卡片。
        let incomeSlices: [CategorySlice]
        /// 环形图配色只算一次：之前每个扇区、图例、排行都重新跑 `chartPalette` 并新建动态 UIColor。
        let palette: [Color]
    }

    private func makeSnapshot() -> Snapshot {
        let range = interval
        let txns = liveTxns
        let claims = liveClaims
        let categories = scopedCategories

        // 三个口径一次遍历：统计页要「个人消费」和「现金流」两份，洞察还要一份现金流。
        // 1 万笔时分开调三次会多出两次完整扫描（K30 记录的 933 ms 里有很大一块在这里）。
        let summaries = StatsEngine.summaries(range: range, txns: txns, claims: claims)
        let summary = summaries[caliber]
        let yearInterval = AppCalendar.gregorian.dateInterval(of: .year, for: range.start) ?? range
        let yearSummary = StatsEngine.summary(range: yearInterval, caliber: caliber, txns: txns, claims: claims)
        let incomeSlices = StatsEngine.incomeByCategory(range: range, txns: txns, categories: categories)
        let breakdown = StatsEngine.breakdown(
            range: range,
            caliber: caliber,
            txns: txns,
            claims: claims,
            categories: categories
        )
        let slices = breakdown.slices
        // 主卡净支出是唯一口径：环形图、排行、下钻都按它算占比；
        // 占比分母在退款把某分类冲成负数时改用分类合计，避免出现 300% 这种结果。
        let totalExpense = summary.expenseMinor
        let percentBase = max(totalExpense, breakdown.sliceTotalMinor)
        // 环形图最多画 8 块，其余合并为「其他 N 类」，保证图上占比合计与圆心总额一致。
        let chartSlices: [CategorySlice]
        if slices.count > 8 {
            let rest = slices.dropFirst(8)
            let merged = CategorySlice(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000008") ?? UUID(),
                name: "其他 \(rest.count) 类",
                emoji: "•••",
                colorHex: "9AA39E",
                amountMinor: rest.reduce(Int64(0)) { $0 + $1.amountMinor },
                count: rest.reduce(0) { $0 + $1.count }
            )
            chartSlices = Array(slices.prefix(8)) + [merged]
        } else {
            chartSlices = slices
        }

        let cashFlowExpense = summaries.cashFlow.expenseMinor
        let insights = InsightEngine.generate(
            monthAnchor: monthAnchor,
            txns: txns,
            categories: categories,
            claims: claims,
            cashFlowSummary: summaries.cashFlow
        )
        let previousInterval = StatsEngine.previousYearInterval(containing: monthAnchor)
        let previous = StatsEngine.summary(
            range: previousInterval,
            caliber: caliber,
            txns: txns,
            claims: claims
        )
        let buckets = StatsEngine.byMonth(
            months: trendMonths,
            endingAt: monthAnchor,
            txns: txns,
            claims: claims,
            caliber: caliber
        )

        return Snapshot(
            interval: range,
            caliber: caliber,
            summary: summary,
            breakdown: breakdown,
            slices: slices,
            chartSlices: chartSlices,
            totalExpense: totalExpense,
            percentBase: percentBase,
            cashFlowExpense: cashFlowExpense,
            insights: insights,
            buckets: buckets,
            categoriesById: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            previous: previous,
            previousInterval: previousInterval,
            yearSummary: yearSummary,
            yearInterval: yearInterval,
            incomeSlices: incomeSlices,
            palette: Theme.chartPalette(max(chartSlices.count, 1))
        )
    }

    /// 缓存失效键（O(1)）：修订号保证条数不变的编辑也会重算。
    private var snapshotKey: String {
        let revision = LedgerDataRevision.shared.value
        return "\(currentBookRaw)|\(monthAnchor.timeIntervalSince1970)|\(caliber)|\(trendMonths)|\(revision)|\(liveTxns.count)|\(liveClaims.count)|\(scopedCategories.count)"
    }

    private var snapshotTaskID: String {
        isActiveTab ? "active|\(snapshotKey)" : "hidden"
    }

    var body: some View {
        let snap = cachedSnap ?? makeSnapshot()
        return NavigationStack {
            VStack(spacing: 0) {
                // 顶栏固定：滚动时内容不再穿过状态栏；月份切换与口径选择留在下方滚动区。
                pageHeader
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                ScrollView {
                    // 章节级留白：段间 24pt，不再全程 16pt 等距。
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxl) {
                        monthRow
                        caliberPicker
                        caliberHint(snap)
                        summaryCard(snap)
                        insightSection(snap)
                        rankSection(snap)
                        if snap.caliber == .cashFlow {
                            incomeSection(snap)
                        }
                        trendSection(snap)
                        yearComparisonCard(snap)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    // Tab 栏之外再留余量：最后一张卡不被栏体和底部安全区挤压。
                    .padding(.bottom, 112)
                }
            }
            .background(Theme.pageBackground.ignoresSafeArea())
            .revealsLedgerTabBarOnRoot()
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: snapshotTaskID) {
            guard isActiveTab else { return }
            let key = snapshotKey
            guard cachedSnap == nil || cachedKey != key else { return }
            cachedSnap = makeSnapshot()
            cachedKey = key
        }
        .onAppear {
            if let saved = StatsCaliber(rawValue: lastCaliberRaw), saved != caliber {
                caliber = saved
            }
        }
        .onChange(of: caliber) { _, newValue in
            lastCaliberRaw = newValue.rawValue
            // 换口径后金额构成完全变了，旧的选中下标没有意义，越界还会读错数。
        }
    }

    /// 与今天/资产一致的页面顶栏：大标题 + 副标题 + 右侧 44pt 圆形图标按钮。
    private var pageHeader: some View {
        LedgerPageHeader("统计", subtitle: "看清每个月的去向") {
            NavigationLink {
                MonthlyReportView(month: monthAnchor)
                    .hidesLedgerTabBarOnPush()
            } label: {
                Image(systemName: "doc.text")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.cardBackground, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("月报")
        }
    }

    /// 月份切换：单层圆角框 + 44pt 触控区，深色下不再依赖系统玻璃胶囊。
    private var monthRow: some View {
        HStack(spacing: 0) {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上个月")

            Menu {
                ForEach(recentMonthAnchors, id: \.self) { month in
                    Button {
                        Haptics.selection()
                        withAnimation(Theme.Motion.resolved(Theme.Motion.selection, reduceMotion: reduceMotion)) {
                            monthAnchor = month
                                        }
                    } label: {
                        if AppCalendar.gregorian.isDate(month, equalTo: monthAnchor, toGranularity: .month) {
                            Label(DateFormatter.ledgerMonthYear.string(from: month), systemImage: "checkmark")
                        } else {
                            Text(DateFormatter.ledgerMonthYear.string(from: month))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(monthTitle)
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, Theme.Spacing.s)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("选择月份，当前 \(monthTitle)")

            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isCurrentMonth ? Theme.textTertiary.opacity(0.4) : Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCurrentMonth)
            .accessibilityLabel("下个月")
        }
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5)
        )
    }

    /// 月份胶囊可点选近 13 个月（含本月），不用连点箭头跨月。
    private var recentMonthAnchors: [Date] {
        let calendar = AppCalendar.gregorian
        let now = Date()
        return (0..<13).compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: now).map { AppCalendar.startOfMonth($0) }
        }
    }

    private var isCurrentMonth: Bool {
        AppCalendar.gregorian.isDate(monthAnchor, equalTo: Date(), toGranularity: .month)
    }

    /// 自绘口径切换：系统 segmented 控件在深色下是一条灰底，和整套卡片语言不搭，
    /// 这里用「胶囊里滑一块白片」的做法，跟悬浮 Tab 栏是同一套动效。
    private var caliberPicker: some View {
        HStack(spacing: 2) {
            ForEach(StatsCaliber.allCases, id: \.self) { item in
                let selected = caliber == item
                Button {
                    guard !selected else { return }
                    Haptics.selection()
                    withAnimation(Theme.Motion.resolved(Theme.Motion.selection, reduceMotion: reduceMotion)) {
                        caliber = item
                    }
                } label: {
                    Text(item.displayName)
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .fill(Theme.cardBackground)
                                    .matchedGeometryEffect(id: "caliberPill", in: caliberNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
    }

    /// 口径说明压成一行：原来那段三行小字把首屏挤得很散，值钱的只有「剔除了多少」。
    private func caliberHint(_ snap: Snapshot) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "info.circle")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Theme.textTertiary)
            Text(hintLine(snap))
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    private func hintLine(_ snap: Snapshot) -> String {
        switch snap.caliber {
        case .cashFlow:
            return "账户里钱的实际进出"
        case .advance:
            return "只看可报销的垫付与到账"
        case .personal:
            if snap.summary.pendingMinor > 0 {
                return "已剔除待报销 \(Money.format(snap.summary.pendingMinor))"
            }
            return "只算你自己真正花掉的"
        }
    }


    private func summaryCard(_ snap: Snapshot) -> some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(
                    eyebrow: snap.caliber == .advance ? "本期垫付" : "本期支出",
                    trailing: snap.caliber.displayName
                )
                HeroAmountText(text: Money.format(snap.summary.expenseMinor))
                let conclusion = StatsHeroConclusion.make(
                    expenseMinor: snap.summary.expenseMinor,
                    previousMinor: snap.previous.expenseMinor,
                    hasAnyTxn: !liveTxns.isEmpty
                )
                Text(conclusion)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel(conclusion)
                yearLine(snap)
                HStack(spacing: Theme.Spacing.l) {
                    HeroMetric(
                        title: snap.caliber == .advance ? "报销到账" : "收入",
                        value: Money.format(snap.summary.incomeMinor)
                    )
                    HeroMetric(title: "净额", value: Money.format(snap.summary.balanceMinor))
                    if snap.summary.pendingMinor > 0 {
                        HeroMetric(title: "待报销", value: Money.format(snap.summary.pendingMinor))
                    }
                }
            }
        }
    }

    /// 主卡底部的一行年度累计：只在本年（默认视图）出现，避免看往月时口径打架。
    @ViewBuilder
    private func yearLine(_ snap: Snapshot) -> some View {
        let year = AppCalendar.gregorian.component(.year, from: snap.interval.start)
        let thisYear = AppCalendar.gregorian.component(.year, from: Date())
        if year == thisYear {
            Text("\(String(year)) 年累计 \(Money.format(snap.yearSummary.expenseMinor))")
                .font(Theme.Fonts.footnote)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func insightSection(_ snap: Snapshot) -> some View {
        Group {
            if !snap.insights.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    LedgerSectionHeader(title: "现金流口径洞察", detail: "按账户实际进出")

                    if snap.caliber != .cashFlow {
                        Text("本卡固定按现金流口径，不随上方切换。")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ForEach(snap.insights) { insight in
                        HStack(alignment: .top, spacing: Theme.Spacing.m) {
                            Image(systemName: insight.symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(insightColor(insight.level))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(insight.title)
                                    .font(Theme.Fonts.rowTitle)
                                Text(insight.detail)
                                    .font(Theme.Fonts.footnote)
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .cardStyle(padding: Theme.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func insightColor(_ level: InsightLevel) -> Color {
        switch level {
        case .warning: return Theme.warning
        case .positive: return Theme.income
        case .info: return Theme.accent
        }
    }

    /// 占比只用横条表达（Echo 禁令：不用饼图/环图）；同一组数据只在「分类排行」画一次，
    /// 不再环图 + 排行重复画两遍。点分类行直达明细下钻，收入/口径不变。
    /// 排行横条按 chartSlices 顺序取固定 8 数据色，超出前 8 的分类（已计入「其他」）回落主题色。
    private func chartColor(at index: Int, in snap: Snapshot) -> Color {
        snap.palette.indices.contains(index) ? snap.palette[index] : Theme.accent
    }

    private func categoryColor(for slice: CategorySlice, in snap: Snapshot) -> Color {
        if let index = snap.chartSlices.firstIndex(where: { $0.id == slice.id }) {
            return chartColor(at: index, in: snap)
        }
        return Theme.accent
    }

    private func percent(of slice: CategorySlice, in snap: Snapshot) -> Double {
        guard snap.percentBase > 0 else { return 0 }
        return Double(slice.amountMinor) / Double(snap.percentBase) * 100
    }


    /// 收入来源：收入侧没有环图（收入通常就几笔），排行更能看清「钱从哪来」。
    private func incomeSection(_ snap: Snapshot) -> some View {
        let total = snap.incomeSlices.reduce(Int64(0)) { $0 + $1.amountMinor }
        return Group {
            if total > 0 {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    LedgerSectionHeader(title: "收入来源", detail: Money.format(total))
                    ForEach(Array(snap.incomeSlices.prefix(5).enumerated()), id: \.element.id) { _, slice in
                        HStack(spacing: Theme.Spacing.m) {
                            CategoryIconView(emoji: slice.emoji, name: slice.name, colorHex: slice.colorHex, size: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(slice.name).font(Theme.Fonts.rowTitle)
                                Text("\(slice.count) 笔").font(Theme.Fonts.small).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(Money.format(slice.amountMinor))
                                .font(Theme.Fonts.rowTitle)
                                .monospacedDigit()
                            Text(String(format: "%.0f%%", Double(slice.amountMinor) / Double(total) * 100))
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                .cardStyle(padding: Theme.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func rankSection(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            LedgerSectionHeader(title: "分类排行", detail: "点击查看明细")

            if snap.slices.isEmpty {
                emptyHint(snap)
            } else {
                ForEach(Array(snap.slices.prefix(10).enumerated()), id: \.element.id) { index, slice in
                    NavigationLink {
                        CategoryTxnListView(
                            categoryId: slice.id,
                            range: snap.interval,
                            title: slice.name,
                            caliber: snap.caliber
                        )
                        .hidesLedgerTabBarOnPush()
                    } label: {
                        rankRow(slice, rank: index + 1, color: categoryColor(for: slice, in: snap), percentBase: snap.percentBase)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rankRow(_ slice: CategorySlice, rank: Int, color: Color, percentBase: Int64) -> some View {
        let ratio = percentBase > 0 ? Double(slice.amountMinor) / Double(percentBase) : 0
        return HStack(spacing: Theme.Spacing.m) {
            // 序号是给色觉障碍用户的第二条线索：不靠颜色也能读出排名。
            Text("\(rank)")
                .font(Theme.Fonts.footnoteStrong)
                .monospacedDigit()
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 18, alignment: .trailing)

            CategoryIconView(emoji: slice.emoji, name: slice.name, colorHex: slice.colorHex, size: 32)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                        .offset(x: 1, y: 1)
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(slice.name).font(Theme.Fonts.rowTitle)
                    Spacer()
                    Text(Money.format(slice.amountMinor)).font(Theme.Fonts.amountM).monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.subtleBackground)
                        Capsule()
                            .fill(color)
                            .frame(width: max(4, geo.size.width * ratio))
                    }
                }
                .frame(height: 6)
                HStack {
                    Text("\(slice.count) 笔")
                    Spacer()
                    Text(String(format: "%.0f%%", ratio * 100))
                }
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slice.name)
        .accessibilityValue(
            "\(Money.format(slice.amountMinor))，\(slice.count) 笔，占比 \(String(format: "%.0f", ratio * 100))%"
        )
        .accessibilityHint("查看\(slice.name)的分类明细")
    }

    private func trendSection(_ snap: Snapshot) -> some View {
        let averageMinor = snap.buckets.isEmpty
            ? 0
            : snap.buckets.map(\.expenseMinor).reduce(0, +) / Int64(snap.buckets.count)

        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                Text(snap.caliber == .advance ? "近 \(trendMonths) 个月垫付" : "近 \(trendMonths) 个月支出")
                    .font(Theme.Fonts.sectionTitle)
                Spacer(minLength: Theme.Spacing.s)
                Text("均 \(Money.format(averageMinor))")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                Menu {
                    Picker("范围", selection: $trendMonths) {
                        Text("近 6 个月").tag(6)
                        Text("近 12 个月").tag(12)
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(trendMonths == 6 ? "6 个月" : "12 个月")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }

            Chart {
                ForEach(Array(snap.buckets.enumerated()), id: \.offset) { index, bucket in
                    BarMark(
                        x: .value("月份", monthLabel(bucket.monthStart)),
                        y: .value("支出", Double(bucket.expenseMinor) / 100.0)
                    )
                    // 最新一个月用实色，往前几个月淡一档：一眼看出「这个月相对平时」。
                    .foregroundStyle(index == snap.buckets.count - 1 ? Theme.accent : Theme.accent.opacity(0.42))
                    .cornerRadius(6)
                }
                if averageMinor > 0 {
                    RuleMark(y: .value("平均", Double(averageMinor) / 100.0))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Theme.accent.opacity(0.45))
                }
            }
            .frame(height: 160)
            .chartXAxis {
                AxisMarks(values: .automatic) { _ in
                    AxisValueLabel()
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                        .foregroundStyle(Theme.divider.opacity(0.85))
                    AxisValueLabel()
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(snap.caliber == .advance ? "近 \(trendMonths) 个月垫付趋势" : "近 \(trendMonths) 个月支出趋势")
            .accessibilityValue(
                snap.buckets.isEmpty
                ? "没有数据"
                : snap.buckets.map { "\(monthLabel($0.monthStart)) \(Money.format($0.expenseMinor))" }.joined(separator: "，")
            )
            // 趋势柱可点：点哪个月就跳到那个月，省得用顶部箭头一格一格退。
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plotFrame = proxy.plotFrame, !snap.buckets.isEmpty else { return }
                            let frame = geo[plotFrame]
                            guard frame.contains(location) else { return }
                            let step = frame.width / CGFloat(max(snap.buckets.count, 1))
                            let raw = Int((location.x - frame.minX) / max(step, 1))
                            let index = min(max(raw, 0), snap.buckets.count - 1)
                            monthAnchor = snap.buckets[index].monthStart
                        }
                }
            }
            if snap.buckets.contains(where: { $0.expenseMinor == 0 }) {
                Text("空柱表示当月暂无支出。")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let conclusion = StatsTrendConclusion.make(
                buckets: snap.buckets.map { StatsTrendConclusion.Bucket(monthStart: $0.monthStart, expenseMinor: $0.expenseMinor) },
                averageMinor: averageMinor
            )
            Text(conclusion)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("趋势结论：\(conclusion)")
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyHint(_ snap: Snapshot) -> some View {
        PremiumEmptyState(
            systemImage: "chart.pie",
            title: snap.caliber == .advance ? "本月还没有垫付记录" : "本月还没有支出记录",
            message: "记几笔之后，这里会出现支出构成、分类排行和趋势。"
        )
    }

    /// 比去年同月：支出、收入两行，各带同比变化。
    /// 去年同月没有记录时不出百分比，避免「+100%」这类噪音。
    private func yearComparisonCard(_ snap: Snapshot) -> some View {
        let previous = snap.previous
        let expenseRatio = StatsEngine.yearOverYearRatio(current: snap.summary.expenseMinor, previous: previous.expenseMinor)
        let incomeRatio = StatsEngine.yearOverYearRatio(current: snap.summary.incomeMinor, previous: previous.incomeMinor)
        let hasBase = previous.expenseMinor != 0 || previous.incomeMinor != 0

        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("比 \(monthTitle(of: snap.previousInterval.start))")
                    .font(Theme.Fonts.cardTitle)
                Spacer()
                if !hasBase {
                    Text("去年没有记录")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if hasBase {
                comparisonRow(title: "支出", value: snap.summary.expenseMinor, ratio: expenseRatio)
                comparisonRow(title: "收入", value: snap.summary.incomeMinor, ratio: incomeRatio)
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparisonRow(title: String, value: Int64, ratio: Double?) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, alignment: .leading)
            Text(Money.format(value))
                .font(Theme.Fonts.amountS)
                .monospacedDigit()
            Spacer()
            if let ratio {
                // Echo：环比只陈述事实，不用红绿评判好坏（中性次文字色 + 正负号）。
                Text(String(format: "%+.0f%%", ratio * 100))
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text("—")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func monthTitle(of date: Date) -> String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: date)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }
    private var monthTitle: String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: monthAnchor)
        return "\(comps.year ?? 0) 年 \(comps.month ?? 1) 月"
    }

    /// 趋势图横轴标签去掉前导零（"01月" → "1月"）
    private func monthLabel(_ date: Date) -> String {
        let comps = AppCalendar.gregorian.dateComponents([.month], from: date)
        return "\(comps.month ?? 1)月"
    }

    private func shiftMonth(_ delta: Int) {
        if let next = AppCalendar.gregorian.date(byAdding: .month, value: delta, to: monthAnchor) {
            monthAnchor = next
        }
    }
}
