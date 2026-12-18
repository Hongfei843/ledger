import SwiftUI
import SwiftData
import Charts

struct StatsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var claims: [Claim]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var monthAnchor = Date()
    /// 口径记在本地：上次看的是「个人消费 / 现金流 / 垫付」，下次进来还是它。
    @AppStorage("stats.lastCaliber") private var lastCaliberRaw = StatsCaliber.personal.rawValue
    @State private var caliber: StatsCaliber = .personal
    @State private var selectedSliceIndex: Int?
    /// 趋势卡看几个月：6 个月够看节奏，12 个月够看年度。
    @State private var trendMonths = 6
    /// 统计页快照（口径汇总 + 洞察 + 趋势）比较重，切页时父视图重排会让 body 再算一遍。
    /// 这里缓存一份，只有月份 / 口径 / 流水条数 / 报销单条数变化才重算（1.0.301 切页优化）。
    @State private var cachedSnap: Snapshot?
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
            incomeSlices: incomeSlices
        )
    }

    /// 缓存失效键：月份、口径、流水条数、报销单条数任一变化就重算。
    /// 编辑一笔已存在的流水时条数不变，所以不能只看 count——
    /// 用 updatedAt 的和做戳，改金额/改分类/改状态都会让缓存失效。
    private var snapshotKey: String {
        let txnStamp = liveTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let claimStamp = liveClaims.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(monthAnchor.timeIntervalSince1970)|\(caliber)|\(trendMonths)|\(liveTxns.count)|\(txnStamp)|\(liveClaims.count)|\(claimStamp)"
    }

    var body: some View {
        let snap = cachedSnap ?? makeSnapshot()
        return NavigationStack {
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(spacing: Theme.Spacing.l) {
                        caliberPicker
                        caliberHint(snap)
                        summaryCard(snap)
                        insightSection(snap)
                        donutSection(snap)
                        rankSection(snap)
                        trendSection(snap)
                        yearComparisonCard(snap)
                        Color.clear.frame(height: Theme.Layout.tabBarHeight + 20)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.s)
                    .padding(.bottom, Theme.Spacing.xxl)
                }
                .background(Theme.pageBackground)
                .ledgerTabBarClearance()
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: snapshotKey) { cachedSnap = makeSnapshot() }
        .onAppear {
            if let saved = StatsCaliber(rawValue: lastCaliberRaw), saved != caliber {
                caliber = saved
            }
        }
        .onChange(of: caliber) { _, newValue in
            lastCaliberRaw = newValue.rawValue
            // 换口径后金额构成完全变了，旧的选中下标没有意义，越界还会读错数。
            selectedSliceIndex = nil
        }
    }

    /// 与明细页一致的顶部栏：左上角月份切换，右上角月报，中间一栏标题。
    private var topBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            monthCapsule
            Spacer(minLength: 8)
            NavigationLink {
                MonthlyReportView(month: monthAnchor)
            } label: {
                Label("月报", systemImage: "doc.text")
                    .font(Theme.Fonts.groupTitle)
            }
            .foregroundStyle(Theme.accent)
            .toolbarCapsuleStyle()
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(height: Theme.Layout.topBarHeight)
        .background(Theme.pageBackground)
        .overlay {
            Text("统计")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .allowsHitTesting(false)
        }
    }

    private var monthCapsule: some View {
        HStack(spacing: 0) {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.Layout.chevronButtonSize, height: Theme.Layout.toolbarControlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(monthTitle)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.accent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 56)

            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isCurrentMonth ? Color.secondary.opacity(0.35) : Color.secondary)
                    .frame(width: Theme.Layout.chevronButtonSize, height: Theme.Layout.toolbarControlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCurrentMonth)
        }
        .toolbarCapsuleStyle()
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
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.accent : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Theme.cardBackground)
                                    .shadow(color: .black.opacity(0.07), radius: 5, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "caliberPill", in: caliberNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    /// 口径说明压成一行：原来那段三行小字把首屏挤得很散，值钱的只有「剔除了多少」。
    private func caliberHint(_ snap: Snapshot) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "info.circle")
                .font(.caption2)
                .foregroundStyle(Theme.accent.opacity(0.8))
            Text(hintLine(snap))
                .font(.caption2)
                .foregroundStyle(.secondary)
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

    private var caliberDescription: String {
        switch caliber {
        case .cashFlow:
            return "所有收支都计入，反映账户里钱的实际进出。"
        case .personal:
            return "垫付中的报销不算你花的，报销到账也不算收入——看你自己真正花掉多少。"
        case .advance:
            return "只看标记为「可报销」的垫付与对应到账，用来核对报销。"
        }
    }

    private func summaryCard(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack {
                Text(snap.caliber == .advance ? "本期垫付" : "本期支出")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(1.0)
                Spacer()
                LedgerBadge(text: snap.caliber.displayName, tint: .white)
            }
            .foregroundStyle(.white.opacity(0.80))

            Text(Money.format(snap.summary.expenseMinor))
                .font(Theme.Fonts.amountXL)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.58)

            yearLine(snap)

            HStack(spacing: Theme.Spacing.l) {
                heroStat(title: snap.caliber == .advance ? "报销到账" : "收入", value: snap.summary.incomeMinor)
                heroStat(title: "净额", value: snap.summary.balanceMinor)
                if snap.summary.pendingMinor > 0 {
                    heroStat(title: "待报销", value: snap.summary.pendingMinor)
                }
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

    /// 主卡底部的一行年度累计：只在本年（默认视图）出现，避免看往月时口径打架。
    @ViewBuilder
    private func yearLine(_ snap: Snapshot) -> some View {
        let year = AppCalendar.gregorian.component(.year, from: snap.interval.start)
        let thisYear = AppCalendar.gregorian.component(.year, from: Date())
        if year == thisYear {
            // 年份走 String(year)：Text 里直接插值 Int 会按数字格式化成「2,026」。
                            Text("\(String(year)) 年累计 \(Money.format(snap.yearSummary.expenseMinor))")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.78))
        }
    }

    private func heroStat(title: String, value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.80))
            Text(Money.format(value))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private func insightSection(_ snap: Snapshot) -> some View {
        Group {
            if !snap.insights.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    LedgerSectionHeader(title: "现金流洞察", detail: "固定按现金流口径")

                    ForEach(snap.insights) { insight in
                        HStack(alignment: .top, spacing: Theme.Spacing.m) {
                            Image(systemName: insight.symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(insightColor(insight.level))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(insight.title)
                                    .font(.system(size: 15, weight: .medium))
                                Text(insight.detail)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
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

    private func donutSection(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            LedgerSectionHeader(title: snap.caliber == .advance ? "垫付构成" : "支出构成")

            if snap.slices.isEmpty {
                emptyHint(snap)
            } else {
                Chart(0..<snap.chartSlices.count, id: \.self) { index in
                    let slice = snap.chartSlices[index]
                    SectorMark(
                        angle: .value("金额", slice.amountMinor),
                        innerRadius: .ratio(0.62),
                        angularInset: 1.5
                    )
                    .foregroundStyle(categoryColor(for: slice, in: snap))
                    .opacity(isDimmed(index, in: snap) ? 0.45 : 1)
                    .annotation(position: .overlay) {
                        let ratio = snap.percentBase > 0 ? Double(slice.amountMinor) / Double(snap.percentBase) : 0
                        if ratio >= 0.08 {
                            Text(String(format: "%.0f%%", ratio * 100))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .frame(height: 170)
                // 环形图整体当作一个可读元素：图上的百分比只有颜色区分，读屏必须给文字版。
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("支出构成环形图")
                .accessibilityValue(
                    snap.chartSlices.isEmpty
                    ? "本月没有支出"
                    : "合计 \(Money.format(snap.totalExpense))，\(snap.chartSlices.count) 个分类"
                )
                // `chartAngleSelection` 是拖动手势，点一下没有反应；
                // 这里按扇区角度自己换算：12 点为 0、顺时针累计，点哪段选哪段。
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                guard let plotFrame = proxy.plotFrame else { return }
                                let frame = geo[plotFrame]
                                let dx = location.x - frame.midX
                                let dy = location.y - frame.midY
                                guard dx * dx + dy * dy > 1 else { return }
                                selectedSliceIndex = StatsChartMath.sliceIndex(
                                    atClockwise: StatsChartMath.clockwiseAngle(dx: dx, dy: dy),
                                    values: snap.chartSlices.map { $0.amountMinor }
                                )
                            }
                    }
                }
                .overlay {
                    VStack(spacing: 2) {
                        Text(selectedSlice(in: snap)?.name ?? "合计")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(Money.format(selectedSlice(in: snap)?.amountMinor ?? snap.totalExpense))
                            .font(Theme.Fonts.amountM)
                            .monospacedDigit()
                    }
                }

                legendGrid(snap)

                // 点中某一段后给一条直达入口：图上看占比，点进去看具体是哪几笔。
                if let slice = selectedSlice(in: snap),
                   let category = snap.categoriesById[slice.id] {
                    NavigationLink {
                        CategoryTxnListView(
                            categoryId: category.id,
                            range: snap.interval,
                            title: category.name,
                            caliber: snap.caliber
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Text("查看「\(category.name)」的 \(slice.count) 笔")
                                .font(Theme.Fonts.small.weight(.medium))
                            Image(systemName: "chevron.right")
                                .font(Theme.Fonts.micro.weight(.semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if snap.breakdown.refundOffsetMinor < 0 {
                    Text("另有退款冲减 \(Money.format(-snap.breakdown.refundOffsetMinor))，未分摊到具体分类；上方合计已扣除。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if snap.breakdown.refundOffsetMinor > 0 {
                    Text("另有 \(Money.format(snap.breakdown.refundOffsetMinor)) 支出未归入分类；上方合计已包含。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 环形图图例：颜色 + 分类名 + 占比
    private func legendGrid(_ snap: Snapshot) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
            ForEach(Array(snap.chartSlices.enumerated()), id: \.element.id) { _, slice in
                HStack(spacing: 6) {
                    Circle()
                        .fill(categoryColor(for: slice, in: snap))
                        .frame(width: 9, height: 9)
                    Text(slice.name)
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(String(format: "%.0f%%", percent(of: slice, in: snap)))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(slice.name)
                .accessibilityValue(
                    "\(Money.format(slice.amountMinor))，占比 \(String(format: "%.0f", percent(of: slice, in: snap)))%"
                )
            }
        }
    }


    private func selectedSlice(in snap: Snapshot) -> CategorySlice? {
        guard let index = selectedSliceIndex, snap.chartSlices.indices.contains(index) else { return nil }
        return snap.chartSlices[index]
    }

    private func isDimmed(_ index: Int, in snap: Snapshot) -> Bool {
        guard let selectedSliceIndex else { return false }
        return index != selectedSliceIndex
    }

    private func categoryColor(for slice: CategorySlice, in snap: Snapshot) -> Color {
        guard let category = snap.categoriesById[slice.id] else { return Theme.accent }
        return Color(hexString: category.colorHex)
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
                                Text(slice.name).font(.subheadline)
                                Text("\(slice.count) 笔").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Money.format(slice.amountMinor))
                                .font(.subheadline)
                                .monospacedDigit()
                            Text(String(format: "%.0f%%", Double(slice.amountMinor) / Double(total) * 100))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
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
                    } label: {
                        rankRow(slice, rank: index + 1, color: categoryColor(for: slice, in: snap), percentBase: snap.percentBase)
                    }
                    .buttonStyle(.plain)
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
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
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
                    Text(slice.name).font(.system(size: 15, weight: .medium))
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
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slice.name)
        .accessibilityValue(
            "\(Money.format(slice.amountMinor))，\(slice.count) 笔，占比 \(String(format: "%.0f", ratio * 100))%"
        )
    }

    private func trendSection(_ snap: Snapshot) -> some View {
        let averageMinor = snap.buckets.isEmpty
            ? 0
            : snap.buckets.map(\.expenseMinor).reduce(0, +) / Int64(snap.buckets.count)

        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.xs) {
                LedgerSectionHeader(title: (snap.caliber == .advance ? "近 \(trendMonths) 个月垫付" : "近 \(trendMonths) 个月支出"))
                Spacer()
                Menu {
                    Picker("范围", selection: $trendMonths) {
                        Text("近 6 个月").tag(6)
                        Text("近 12 个月").tag(12)
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(trendMonths == 6 ? "6 个月" : "12 个月")
                        Image(systemName: "chevron.down")
                            .font(Theme.Fonts.micro.weight(.semibold))
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.accent)
                }
                Text("均 \(Money.format(averageMinor))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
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
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                        .foregroundStyle(Theme.divider.opacity(0.85))
                    AxisValueLabel()
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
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
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !hasBase {
                    Text("去年没有记录")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            if hasBase {
                comparisonRow(title: "支出", value: snap.summary.expenseMinor, ratio: expenseRatio, risingIsBad: true)
                comparisonRow(title: "收入", value: snap.summary.incomeMinor, ratio: incomeRatio, risingIsBad: false)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerSurface()
    }

    private func comparisonRow(title: String, value: Int64, ratio: Double?, risingIsBad: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            Text(Money.format(value))
                .font(Theme.Fonts.amountS)
                .monospacedDigit()
            Spacer()
            if let ratio {
                // 支出涨是坏消息、收入涨是好消息，所以颜色方向按「涨得对不对劲」决定。
                let rising = ratio > 0
                let color = rising == risingIsBad ? Theme.warning : Theme.income
                Text(String(format: "%+.0f%%", ratio * 100))
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
            } else {
                Text("—")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func monthTitle(of date: Date) -> String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: date)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }
    private var monthTitle: String {
        let comps = AppCalendar.gregorian.dateComponents([.month], from: monthAnchor)
        return "\(comps.month ?? 1)月"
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
