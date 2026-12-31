import SwiftUI
import SwiftData
import Charts

/// 洞察页 2.0（页面标题与底栏统一为「洞察」）：
/// - 三口径与垫付底层 `StatsEngine` 完全不改，仅展示收敛（默认个人消费 + 紧凑切换，「垫付」有数据才出入口）；
/// - 时间范围「月 / 年 / 自定义」快切（复用 `StatsEngine` 任意 `DateInterval` 能力，公式不变）；
/// - 分类排行用固定柔彩色盘（同分类跨页同色，「其他」中性灰），柱图 / 日历热力切换（单主题色纯色阶，非渐变）；
/// - 文案去惊吓：涨幅超阈值改说差额、储蓄率无 `-0%`、环比中性不红绿；图标与标题保持中性统一。
struct StatsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ledgerIsActiveTab) private var isActiveTab
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var claims: [Claim]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    private enum TrendViewMode: String {
        case bars
        case calendar
    }

    /// 预览/截图可指定初始视图（正式入口默认 .bars）。
    var initialTrendModeIsCalendar: Bool = false
    var initialSelectedDay: Date? = nil

    /// 口径记在本地：默认「个人消费」；若本地曾存了「垫付」但当前无垫付数据，会自动收敛回个人消费。
    @AppStorage("stats.lastCaliber") private var lastCaliberRaw = StatsCaliber.personal.rawValue
    @State private var caliber: StatsCaliber = .personal
    @State private var scope: InsightTimeScope = .month
    @State private var anchorDate: Date = Date()
    @State private var customStart: Date = AppCalendar.startOfMonth(Date())
    @State private var customEnd: Date = Date()
    @State private var trendMonths = 6
    @State private var trendMode: TrendViewMode = .bars
    @State private var selectedDay: Date? = nil
    @State private var showCustomRangeSheet = false
    @State private var cachedSnap: Snapshot?
    @State private var cachedKey = ""
    @Namespace private var scopeNamespace
    @Namespace private var caliberNamespace
    @Namespace private var trendModeNamespace

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }
    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveClaims: [Claim] { claims.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var scopedCategories: [Category] { categories.filter { bookMatches($0.bookId) } }

    private var selection: InsightTimeSelection {
        InsightTimeSelection(scope: scope, anchor: anchorDate, customStart: customStart, customEnd: customEnd)
    }

    private var hasAdvanceData: Bool {
        StatsCaliberVisibility.hasAdvanceData(txns: liveTxns, claims: liveClaims)
    }

    // MARK: - 快照

    private struct Snapshot {
        let interval: DateInterval
        let caliber: StatsCaliber
        let summary: StatsSummary
        let slices: [CategorySlice]
        let percentBase: Int64
        let insights: [Insight]
        let buckets: [MonthBucket]
        let bucketsAreDaily: Bool
        let incomeSlices: [CategorySlice]
        let previous: StatsSummary
        let yearSummary: StatsSummary
        let heatCells: [CalendarHeatmapMath.Cell]
        let heatMaxDayMinor: Int64
        let scopedRangeTxnCount: Int
    }

    private func makeSnapshot() -> Snapshot {
        let range = selection.interval()
        let txns = liveTxns
        let claims = liveClaims
        let categories = scopedCategories

        let summaries = StatsEngine.summaries(range: range, txns: txns, claims: claims)
        let summary = summaries[caliber]
        let incomeSlices = StatsEngine.incomeByCategory(range: range, txns: txns, categories: categories)
        let breakdown = StatsEngine.breakdown(
            range: range,
            caliber: caliber,
            txns: txns,
            claims: claims,
            categories: categories
        )
        let slices = breakdown.slices
        let totalExpense = summary.expenseMinor
        let percentBase = max(totalExpense, breakdown.sliceTotalMinor)
        let insights = InsightEngine.generate(
            monthAnchor: range.start,
            txns: txns,
            categories: categories,
            claims: claims,
            cashFlowSummary: summaries.cashFlow
        )
        let previous = StatsEngine.summary(
            range: selection.comparisonInterval(),
            caliber: caliber,
            txns: txns,
            claims: claims
        )
        let yearInterval = AppCalendar.gregorian.dateInterval(of: .year, for: range.start) ?? range
        let yearSummary = StatsEngine.summary(range: yearInterval, caliber: caliber, txns: txns, claims: claims)
        let buckets = InsightTrendMath.buckets(
            scope: scope,
            interval: range,
            anchor: range.start,
            txns: txns,
            claims: claims,
            caliber: caliber,
            trendMonths: trendMonths
        )
        let heatAnchor = scope == .month ? range.start : AppCalendar.startOfMonth(anchorDate)
        let heatCells = CalendarHeatmapMath.cells(
            monthAnchor: heatAnchor,
            txns: txns,
            claims: claims,
            caliber: caliber
        )
        let heatMax = heatCells.map(\.expenseMinor).max() ?? 0

        return Snapshot(
            interval: range,
            caliber: caliber,
            summary: summary,
            slices: slices,
            percentBase: percentBase,
            insights: insights,
            buckets: buckets,
            bucketsAreDaily: InsightTrendMath.isDailyGranularity(scope: scope, interval: range),
            incomeSlices: incomeSlices,
            previous: previous,
            yearSummary: yearSummary,
            heatCells: heatCells,
            heatMaxDayMinor: heatMax,
            scopedRangeTxnCount: txns.filter { range.contains($0.occurredAt) }.count
        )
    }

    private var snapshotKey: String {
        let revision = LedgerDataRevision.shared.value
        return "\(currentBookRaw)|\(scope.rawValue)|\(anchorDate.timeIntervalSince1970)|\(customStart.timeIntervalSince1970)|\(customEnd.timeIntervalSince1970)|\(caliber)|\(trendMonths)|\(revision)|\(liveTxns.count)|\(liveClaims.count)|\(scopedCategories.count)"
    }

    private var snapshotTaskID: String {
        isActiveTab ? "active|\(snapshotKey)" : "hidden"
    }

    var body: some View {
        let snap = (cachedSnap != nil && cachedKey == snapshotKey ? cachedSnap : nil) ?? makeSnapshot()
        return NavigationStack {
            VStack(spacing: 0) {
                pageHeader
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        controlsTopRow
                        caliberBlock(snap)
                        summaryCard(snap)
                        trendSection(snap)
                        rankSection(snap)
                        if !snap.insights.isEmpty {
                            insightSection(snap)
                        }
                        if snap.caliber == .cashFlow {
                            incomeSection(snap)
                        }
                        yearComparisonCard(snap)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xxl)
                }
            }
            .background(Theme.pageBackground.ignoresSafeArea())
            .revealsLedgerTabBarOnRoot()
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showCustomRangeSheet) {
                customRangeSheet
                    .presentationDetents([.height(320)])
            }
        }
        .task(id: snapshotTaskID) {
            guard isActiveTab else { return }
            let key = snapshotKey
            guard cachedKey != key || cachedSnap == nil else { return }
            cachedSnap = makeSnapshot()
            cachedKey = key
        }
        .onAppear {
            if initialTrendModeIsCalendar {
                trendMode = .calendar
                scope = .month
            }
            if let initialSelectedDay {
                selectedDay = initialSelectedDay
            }
            let saved = StatsCaliber(rawValue: lastCaliberRaw) ?? .personal
            let resolved = StatsCaliberVisibility.resolvedCaliber(saved, hasAdvanceData: hasAdvanceData)
            caliber = resolved
            lastCaliberRaw = resolved.rawValue
        }
        .onChange(of: hasAdvanceData) { _, hasAdvance in
            let resolved = StatsCaliberVisibility.resolvedCaliber(caliber, hasAdvanceData: hasAdvance)
            if resolved != caliber {
                caliber = resolved
                lastCaliberRaw = resolved.rawValue
            }
        }
    }

    // MARK: - 顶栏

    private var pageHeader: some View {
        LedgerPageHeader("洞察", subtitle: "看清每一分钱的去向") {
            HStack(spacing: Theme.Spacing.s) {
                NavigationLink {
                    YearOverviewView(year: AppCalendar.gregorian.component(.year, from: anchorDate))
                        .hidesLedgerTabBarOnPush()
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .background(Theme.controlBackground, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("年度账单")

                NavigationLink {
                    MonthlyReportView(month: anchorDate)
                        .hidesLedgerTabBarOnPush()
                } label: {
                    Image(systemName: "doc.text")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .background(Theme.controlBackground, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("月报")
            }
        }
    }

    // MARK: - 时间范围快切与口径收敛

    private var controlsTopRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.s) {
                scopePicker
                Spacer(minLength: 0)
                periodNavigation
            }
            VStack(spacing: Theme.Spacing.s) {
                HStack { scopePicker; Spacer() }
                HStack { Spacer(); periodNavigation }
            }
        }
    }

    private var scopePicker: some View {
        HStack(spacing: 2) {
            ForEach(InsightTimeScope.allCases) { item in
                let selected = scope == item
                Button {
                    guard !selected else { return }
                    Haptics.selection()
                    withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
                        scope = item
                    }
                } label: {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, item == .custom ? 11 : 12)
                        .frame(height: 34)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Theme.cardBackground)
                                    .matchedGeometryEffect(id: "scopePill", in: scopeNamespace)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("时间范围：\(item.displayName)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.subtleBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    private var periodNavigation: some View {
        HStack(spacing: 0) {
            Button { shiftPeriod(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一期")

            periodTitleButton

            Button { shiftPeriod(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selection.canShiftForward() ? Theme.textSecondary : Theme.textTertiary.opacity(0.5))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!selection.canShiftForward())
            .accessibilityLabel("下一期")
        }
        .padding(.horizontal, 2)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var periodTitleButton: some View {
        if scope == .custom {
            Button {
                customStart = selection.interval().start
                let lastDay = AppCalendar.gregorian.date(byAdding: .day, value: -1, to: selection.interval().end) ?? selection.interval().start
                customEnd = lastDay
                showCustomRangeSheet = true
            } label: {
                periodTitleLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("自定义日期范围，当前 \(selection.title())")
        } else {
            Menu {
                if scope == .month {
                    ForEach(recentMonthAnchors, id: \.self) { month in
                        Button {
                            Haptics.selection()
                            anchorDate = month
                        } label: {
                            if AppCalendar.gregorian.isDate(month, equalTo: anchorDate, toGranularity: .month) {
                                Label(DateFormatter.ledgerMonthYear.string(from: month), systemImage: "checkmark")
                            } else {
                                Text(DateFormatter.ledgerMonthYear.string(from: month))
                            }
                        }
                    }
                } else {
                    ForEach(recentYearAnchors, id: \.self) { yearDate in
                        let year = AppCalendar.gregorian.component(.year, from: yearDate)
                        Button {
                            Haptics.selection()
                            anchorDate = yearDate
                        } label: {
                            if AppCalendar.gregorian.component(.year, from: anchorDate) == year {
                                Label("\(year) 年", systemImage: "checkmark")
                            } else {
                                Text("\(year) 年")
                            }
                        }
                    }
                }
            } label: {
                periodTitleLabel
            }
            .accessibilityLabel("选择日期，当前 \(selection.title())")
        }
    }

    private var periodTitleLabel: some View {
        HStack(spacing: 4) {
            Text(selection.title())
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(minWidth: 96)
        .frame(minHeight: 44)
        .padding(.horizontal, 2)
        .contentShape(Rectangle())
    }

    private var recentMonthAnchors: [Date] {
        let calendar = AppCalendar.gregorian
        let now = Date()
        return (0..<13).compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: now).map { AppCalendar.startOfMonth($0) }
        }
    }

    private var recentYearAnchors: [Date] {
        let calendar = AppCalendar.gregorian
        let now = Date()
        return (0..<8).compactMap { offset in
            calendar.date(byAdding: .year, value: -offset, to: now)
        }
    }

    private func shiftPeriod(_ delta: Int) {
        let next = selection.shifted(by: delta)
        if delta > 0 && !next.canShiftForward() && scope != .custom { return }
        Haptics.selection()
        withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) {
            scope = next.scope
            anchorDate = next.anchor
            customStart = next.customStart
            customEnd = next.customEnd
        }
    }

    private func caliberBlock(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.m) {
                caliberPicker
                Spacer(minLength: 0)
            }
            caliberHint(snap)
        }
    }

    /// 口径紧凑切换：白底轨道 + `accentSoft` 选中胶囊（accentSoft 与卡片底对比 ≥1.12，其上主题色字 ≥4.6）。
    private var caliberPicker: some View {
        HStack(spacing: 2) {
            ForEach(StatsCaliberVisibility.visibleCaliberOrder(hasAdvanceData: hasAdvanceData), id: \.self) { item in
                let selected = caliber == item
                Button {
                    guard !selected else { return }
                    Haptics.selection()
                    withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
                        caliber = item
                    }
                } label: {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(height: 34)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Theme.accentSoft)
                                    .matchedGeometryEffect(id: "caliberPill", in: caliberNamespace)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("统计口径：\(item.displayName)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.cardBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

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
            return "账户里钱的实际进出（不含账户互转）"
        case .advance:
            return "只看可报销的垫付与报销到账"
        case .personal:
            if snap.summary.pendingMinor > 0 {
                return "你自己的实际花销，已剔除待报销 \(Money.format(snap.summary.pendingMinor))"
            }
            return "你自己实际花掉的钱（垫付报销不计入）"
        }
    }

    // MARK: - Hero 摘要

    private func summaryCard(_ snap: Snapshot) -> some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack {
                    Text(snap.caliber == .advance ? "\(scope.summaryLabel)垫付" : "\(scope.summaryLabel)支出")
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(snap.caliber.displayName)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
                LedgerNumericText(minor: snap.summary.expenseMinor, size: 38)
                    .frame(maxWidth: .infinity, alignment: .leading)

                let conclusion = StatsHeroConclusion.make(
                    expenseMinor: snap.summary.expenseMinor,
                    previousMinor: snap.previous.expenseMinor,
                    hasAnyTxn: snap.scopedRangeTxnCount > 0,
                    comparisonLabel: selection.comparisonLabel
                )
                Text(conclusion)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(conclusion)

                HStack(spacing: Theme.Spacing.m) {
                    heroStripMetric(
                        title: snap.caliber == .advance ? "报销到账" : "收入",
                        value: Money.format(snap.summary.incomeMinor)
                    )
                    LedgerHairline(axis: .vertical, length: 26)
                    heroStripMetric(title: "净额", value: Money.format(snap.summary.balanceMinor))
                    if snap.summary.pendingMinor > 0 {
                        LedgerHairline(axis: .vertical, length: 26)
                        heroStripMetric(title: "待报销", value: Money.format(snap.summary.pendingMinor))
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .padding(.top, Theme.Spacing.xs)
            }
        }
    }

    private func heroStripMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 趋势柱图 / 日历热力

    private var heatPalette: (fills: [UInt32], textHexes: [UInt32]) {
        let dark = colorScheme == .dark
        let cardHex = Theme.skin.palette(dark: dark).card
        let cleanHex = Theme.accentHex.replacingOccurrences(of: "#", with: "")
        let accentHex = UInt32(cleanHex, radix: 16) ?? 0x2F4A40
        let fills = CalendarHeatScale.fills(accentHex: accentHex, cardHex: cardHex, dark: dark)
        let texts = fills.map { CalendarHeatScale.textHex(forFill: $0) }
        return (fills, texts)
    }

    private func trendSection(_ snap: Snapshot) -> some View {
        let averageMinor = snap.buckets.isEmpty
            ? 0
            : snap.buckets.map(\.expenseMinor).reduce(Int64(0), +) / Int64(snap.buckets.count)

        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                Text("走势")
                    .font(Theme.Fonts.sectionTitle)
                Spacer(minLength: Theme.Spacing.s)
                trendModeSwitch
            }

            if trendMode == .bars {
                trendBarsView(snap, averageMinor: averageMinor)
            } else {
                calendarHeatView(snap)
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trendModeSwitch: some View {
        HStack(spacing: 2) {
            ForEach([TrendViewMode.bars, TrendViewMode.calendar], id: \.self) { mode in
                let selected = trendMode == mode
                Button {
                    guard !selected else { return }
                    Haptics.selection()
                    withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
                        trendMode = mode
                        if mode == .calendar && scope != .month {
                            scope = .month
                        }
                    }
                } label: {
                    Text(mode == .bars ? "趋势柱图" : "日历热力")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, Theme.Spacing.s)
                        .frame(height: 32)
                        .background {
                            if selected {
                                Capsule().fill(Theme.cardBackground)
                                    .matchedGeometryEffect(id: "trendModePill", in: trendModeNamespace)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.subtleBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    @ViewBuilder
    private func trendBarsView(_ snap: Snapshot, averageMinor: Int64) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(trendTitle(snap))
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: Theme.Spacing.s)
                if scope == .month {
                    Menu {
                        Picker("范围", selection: $trendMonths) {
                            Text("近 6 个月").tag(6)
                            Text("近 12 个月").tag(12)
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(trendMonths == 6 ? "6 个月" : "12 个月")
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                } else {
                    Text("均 \(Money.format(averageMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                }
            }

            Chart {
                ForEach(Array(snap.buckets.enumerated()), id: \.offset) { index, bucket in
                    BarMark(
                        x: .value("时间", bucketAxisLabel(bucket.monthStart, daily: snap.bucketsAreDaily)),
                        y: .value("支出", Double(bucket.expenseMinor) / 100.0)
                    )
                    .foregroundStyle(barIsHighlighted(index: index, snap: snap) ? Theme.accent : Theme.accent.opacity(0.42))
                    .cornerRadius(Theme.Radius.sm)
                }
                if averageMinor > 0 {
                    RuleMark(y: .value("平均", Double(averageMinor) / 100.0))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Theme.accent.opacity(0.45))
                }
            }
            .frame(height: 160)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: snap.buckets.count <= 7 ? 7 : 6)) { _ in
                    AxisValueLabel()
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                        .foregroundStyle(Theme.divider)
                    AxisValueLabel()
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("支出趋势柱图")
            .accessibilityValue(
                snap.buckets.isEmpty
                ? "没有数据"
                : snap.buckets.map { "\(bucketAxisLabel($0.monthStart, daily: snap.bucketsAreDaily)) \(Money.format($0.expenseMinor))" }.joined(separator: "，")
            )
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard scope != .custom, let plotFrame = proxy.plotFrame, !snap.buckets.isEmpty else { return }
                            let frame = geo[plotFrame]
                            guard frame.contains(location) else { return }
                            let step = frame.width / CGFloat(max(snap.buckets.count, 1))
                            let raw = Int((location.x - frame.minX) / max(step, 1))
                            let index = min(max(raw, 0), snap.buckets.count - 1)
                            Haptics.selection()
                            // 年度范围内点某月柱只移动 anchorDate 高亮该月，年份区间不变。
                            anchorDate = snap.buckets[index].monthStart
                        }
                }
            }

            if snap.buckets.contains(where: { $0.expenseMinor == 0 }) {
                Text("空柱表示该时段暂无支出。")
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
    }

    private func barIsHighlighted(index: Int, snap: Snapshot) -> Bool {
        guard !snap.buckets.isEmpty else { return false }
        if scope == .custom { return index == snap.buckets.count - 1 }
        let selectedMonth = AppCalendar.startOfMonth(anchorDate)
        return AppCalendar.gregorian.isDate(snap.buckets[index].monthStart, equalTo: selectedMonth, toGranularity: .month)
    }

    private func trendTitle(_ snap: Snapshot) -> String {
        switch scope {
        case .month: return snap.caliber == .advance ? "近 \(trendMonths) 个月垫付" : "近 \(trendMonths) 个月支出"
        case .year: return "\(AppCalendar.gregorian.component(.year, from: anchorDate)) 年各月\(snap.caliber == .advance ? "垫付" : "支出")"
        case .custom: return snap.bucketsAreDaily ? "区间按日支出" : "区间按月支出"
        }
    }

    private func bucketAxisLabel(_ date: Date, daily: Bool) -> String {
        let comps = AppCalendar.gregorian.dateComponents([.month, .day], from: date)
        if daily {
            return "\(comps.month ?? 1)/\(comps.day ?? 1)"
        }
        return "\(comps.month ?? 1)月"
    }

    // MARK: 日历热力（单主题色纯色阶，点日看当天账）

    private func calendarHeatView(_ snap: Snapshot) -> some View {
        let palette = heatPalette
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("\(DateFormatter.ledgerMonthYear.string(from: AppCalendar.startOfMonth(anchorDate))) · 每日支出")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { weekday in
                    Text(weekday)
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                }
                ForEach(snap.heatCells) { cell in
                    heatCellView(cell, maxDayMinor: snap.heatMaxDayMinor, palette: palette)
                }
            }

            if let day = selectedDay {
                selectedDayCard(day: day)
            } else {
                Text("点日期格子查看当天流水；颜色深浅只表示当天支出多少。")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func heatCellView(
        _ cell: CalendarHeatmapMath.Cell,
        maxDayMinor: Int64,
        palette: (fills: [UInt32], textHexes: [UInt32])
    ) -> AnyView {
        guard let day = cell.day else {
            return AnyView(
                RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
                    .fill(Color.clear)
                    .frame(height: 44)
            )
        }
        let level = CalendarHeatmapMath.level(expenseMinor: cell.expenseMinor, maxExpenseMinor: maxDayMinor)
        let fillHex = palette.fills[min(max(level, 0), palette.fills.count - 1)]
        let textHex = palette.textHexes[min(max(level, 0), palette.textHexes.count - 1)]
        let isSelected = selectedDay.map { AppCalendar.gregorian.isDate($0, inSameDayAs: day) } ?? false
        let dayNum = AppCalendar.gregorian.component(.day, from: day)

        return AnyView(
            Button {
                Haptics.selection()
                selectedDay = isSelected ? nil : day
            } label: {
                VStack(spacing: 2) {
                    Text("\(dayNum)")
                        .font(.system(size: 11, weight: cell.isToday || isSelected ? .bold : .medium))
                        .monospacedDigit()
                    Text(cell.expenseMinor > 0 ? "\(cell.expenseMinor / 100)" : "·")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(Color(hex: textHex))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color(hex: fillHex), in: RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous))
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    } else if cell.isToday {
                        RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
                            .strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(AppCalendar.gregorian.component(.month, from: day))月\(dayNum)日，\(cell.expenseMinor > 0 ? "支出 \(Money.format(cell.expenseMinor))" : "无支出")")
        )
    }

    private func selectedDayCard(day: Date) -> some View {
        let calendar = AppCalendar.gregorian
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let items = TxnOrdering.newestFirst(liveTxns.filter { $0.occurredAt >= start && $0.occurredAt < end })
        let dayExpenses = items.filter { $0.type == .expense && !$0.isRefund }
        let dayTotal = dayExpenses.reduce(Int64(0)) { $0 + $1.amountMinor }
        let cats = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(AppCalendar.dayTitle(day))
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(.primary)
                Spacer()
                Text("支出 \(Money.format(dayTotal))")
                    .font(Theme.Fonts.footnoteStrong)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
            if items.isEmpty {
                Text("当天没有记录")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.vertical, Theme.Spacing.xs)
            } else {
                ForEach(items.prefix(6)) { txn in
                    HStack(spacing: Theme.Spacing.s) {
                        CategoryIconView(category: txn.categoryId.flatMap { cats[$0] }, size: 28)
                        Text(txn.categoryId.flatMap { cats[$0]?.name } ?? (txn.type == .income ? "收入" : "未分类"))
                            .font(Theme.Fonts.small)
                            .foregroundStyle(.primary)
                        if let note = txn.note, !note.isEmpty {
                            Text(note)
                                .font(Theme.Fonts.micro)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: Theme.Spacing.s)
                        Text(Money.format(txn.amountMinor))
                            .font(Theme.Fonts.smallStrong)
                            .monospacedDigit()
                            .foregroundStyle(txn.type == .income ? Theme.income : Color.primary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .padding(.top, Theme.Spacing.xs)
    }

    // MARK: - 分类排行（柔彩固定色横条）

    private func categoryBarColor(for slice: CategorySlice) -> Color {
        Color(hex: CategoryBarPalette.hex(forCategoryName: slice.name))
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
                        rankRow(slice, rank: index + 1, color: categoryBarColor(for: slice), percentBase: snap.percentBase)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    if index < min(snap.slices.count, 10) - 1 {
                        LedgerHairline()
                    }
                }
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rankRow(_ slice: CategorySlice, rank: Int, color: Color, percentBase: Int64) -> some View {
        let ratio = percentBase > 0 ? Double(slice.amountMinor) / Double(percentBase) : 0
        return HStack(spacing: Theme.Spacing.m) {
            Text("\(rank)")
                .font(Theme.Fonts.footnoteStrong)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18, alignment: .trailing)

            CategoryIconView(emoji: slice.emoji, name: slice.name, colorHex: slice.colorHex, size: 34)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(slice.name).font(Theme.Fonts.rowTitle).foregroundStyle(.primary)
                    Spacer(minLength: Theme.Spacing.s)
                    Text(Money.format(slice.amountMinor)).font(Theme.Fonts.amountM).monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.subtleBackground)
                        Capsule()
                            .fill(color)
                            .frame(width: max(4, geo.size.width * min(max(ratio, 0), 1)))
                    }
                }
                .frame(height: 7)
                HStack {
                    Text("\(slice.count) 笔")
                    Spacer()
                    Text(String(format: "%.0f%%", min(max(ratio * 100, 0), 100)))
                }
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slice.name)
        .accessibilityValue(
            "\(Money.format(slice.amountMinor))，\(slice.count) 笔，占比 \(String(format: "%.0f", min(max(ratio * 100, 0), 100)))%"
        )
        .accessibilityHint("查看\(slice.name)的分类明细")
    }

    private func insightSection(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            LedgerSectionHeader(title: "观察与提醒")

            VStack(spacing: 0) {
                ForEach(Array(snap.insights.enumerated()), id: \.element.id) { index, insight in
                    HStack(alignment: .top, spacing: Theme.Spacing.m) {
                        Image(systemName: insight.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(insightColor(insight.level))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(insight.title)
                                .font(Theme.Fonts.rowTitle)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(insight.detail)
                                .font(Theme.Fonts.footnote)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Theme.Spacing.s)
                    if index < snap.insights.count - 1 {
                        LedgerHairline(leading: 34)
                    }
                }
            }
            .cardStyle(padding: Theme.Spacing.l)
        }
    }

    private func insightColor(_ level: InsightLevel) -> Color {
        switch level {
        case .warning: return Theme.warning
        case .positive: return Theme.income
        case .info: return Theme.accent
        }
    }

    private func incomeSection(_ snap: Snapshot) -> some View {
        let total = snap.incomeSlices.reduce(Int64(0)) { $0 + $1.amountMinor }
        return Group {
            if total > 0 {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    LedgerSectionHeader(title: "收入来源", detail: Money.format(total))
                    ForEach(Array(snap.incomeSlices.prefix(5).enumerated()), id: \.element.id) { index, slice in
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
                        .padding(.vertical, 2)
                        if index < min(snap.incomeSlices.count, 5) - 1 {
                            LedgerHairline()
                        }
                    }
                }
                .cardStyle(padding: Theme.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func emptyHint(_ snap: Snapshot) -> some View {
        PremiumEmptyState(
            systemImage: "chart.bar",
            title: snap.caliber == .advance ? "这段时期还没有垫付记录" : "这段时期还没有支出记录",
            message: "记几笔之后，这里会出现分类排行、柔彩横条和走势。"
        )
    }

    private func yearComparisonCard(_ snap: Snapshot) -> some View {
        let previous = snap.previous
        let hasBase = previous.expenseMinor != 0 || previous.incomeMinor != 0

        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(selection.comparisonShortLabel)
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.primary)
                Spacer()
                if !hasBase {
                    Text("\(selection.comparisonLabel)没有记录")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if hasBase {
                comparisonRow(title: "支出", value: snap.summary.expenseMinor, previous: previous.expenseMinor)
                LedgerHairline()
                comparisonRow(title: "收入", value: snap.summary.incomeMinor, previous: previous.incomeMinor)
            }
        }
        .cardStyle(padding: Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 环比/同比中性不红绿；基数小造成的大幅比例改说差额，不再甩 `+4280%`。
    private func comparisonRow(title: String, value: Int64, previous: Int64) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(title)
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 32, alignment: .leading)
            Text(Money.format(value))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
            Spacer()
            Text(InsightCopy.comparisonChangeText(current: value, previous: previous))
                .font(Theme.Fonts.footnoteStrong)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    // MARK: - 自定义区间 sheet

    private var customRangeSheet: some View {
        NavigationStack {
            Form {
                Section("日期范围") {
                    DatePicker("开始日期", selection: $customStart, displayedComponents: .date)
                    DatePicker("结束日期", selection: $customEnd, displayedComponents: .date)
                }
            }
            .navigationTitle("自定义区间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showCustomRangeSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        if customEnd < customStart { customEnd = customStart }
                        scope = .custom
                        anchorDate = customStart
                        showCustomRangeSheet = false
                    }
                }
            }
        }
    }
}
