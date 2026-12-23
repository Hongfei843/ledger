import SwiftUI
import SwiftData
import Charts

/// 年度视角：12 个月支出柱、年度三口径合计、分类 TOP 5、与去年对比。
///
/// 口径与统计页一致（现金流），避免「统计说 8 千、年报说 7 千」这类解释不通的数字。
struct YearOverviewView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var categories: [Category]
    @Query private var claims: [Claim]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var year: Int
    /// 点中的月份（1–12）；nil 表示没选。
    @State private var pickedMonth: Int?
    /// 要看月报的那个月（sheet 用；sheet 需要可空的状态驱动）。
    @State private var reportMonth: Date?

    init(year: Int = Calendar.current.component(.year, from: Date())) {
        _year = State(initialValue: year)
    }

    /// 月轴刻度：默认偶数月；只有 1 月有支出时把 1 月补进刻度，避免「有柱无标签」。
    static func monthAxisValues(hasJanuaryExpense: Bool) -> [Int] {
        hasJanuaryExpense ? [1, 4, 6, 8, 10, 12] : [2, 4, 6, 8, 10, 12]
    }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveClaims: [Claim] { claims.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveCategories: [Category] { categories.filter { bookMatches($0.bookId) } }

    private var interval: DateInterval { StatsEngine.yearInterval(year) }

    private struct YearSnapshot {
        let summary: StatsSummary
        let lastYearSummary: StatsSummary
        let comparisonText: String
        let monthly: [MonthBucket]
        let monthByNumber: [Int: MonthBucket]
        let axisMonths: [Int]
        let topCategories: [CategorySlice]
        let busiestMonth: MonthBucket?
    }

    private final class YearSnapBox {
        var value: YearSnapshot?
    }

    @State private var snapBox = YearSnapBox()
    @State private var cachedKey = ""
    @Environment(\.ledgerIsActiveTab) private var isActiveTab

    /// 一次算完整年所有派生数据：body 里多处访问 summary / monthly / topCategories 都读同一份快照，
    /// 不再每访问一个属性就重跑一遍 StatsEngine。
    private var snap: YearSnapshot {
        if let cached = snapBox.value { return cached }
        let fresh = makeSnapshot()
        snapBox.value = fresh
        return fresh
    }

    private func makeSnapshot() -> YearSnapshot {
        let txns = liveTxns
        let claimList = liveClaims
        let cats = liveCategories
        let current = StatsEngine.summary(range: interval, caliber: .cashFlow, txns: txns, claims: claimList)
        let previous = StatsEngine.summary(
            range: StatsEngine.yearInterval(year - 1),
            caliber: .cashFlow,
            txns: txns,
            claims: claimList
        )
        let comparison: String
        if previous.expenseMinor > 0 {
            let ratio = Double(current.expenseMinor - previous.expenseMinor) / Double(previous.expenseMinor) * 100
            comparison = String(format: "对比 %d 年 %+.0f%%", year - 1, ratio)
        } else {
            comparison = "\(year - 1) 年没有支出记录"
        }
        let calendar = AppCalendar.gregorian
        let endingAt = calendar.date(from: DateComponents(year: year, month: 12, day: 1)) ?? Date()
        let months = StatsEngine.byMonth(
            months: 12,
            endingAt: endingAt,
            txns: txns,
            claims: claimList,
            caliber: .cashFlow
        )
        let top = Array(
            StatsEngine.byCategory(
                range: interval,
                caliber: .cashFlow,
                txns: txns,
                claims: claimList,
                categories: cats
            )
            .filter { $0.amountMinor > 0 }
            .sorted { $0.amountMinor > $1.amountMinor }
            .prefix(5)
        )
        let monthByNumber = Dictionary(uniqueKeysWithValues: months.map { bucket in
            (calendar.component(.month, from: bucket.monthStart), bucket)
        })
        let hasJanuaryExpense = (monthByNumber[1]?.expenseMinor ?? 0) > 0
        let busiest = months.max { $0.expenseMinor < $1.expenseMinor }.flatMap { $0.expenseMinor > 0 ? $0 : nil }
        return YearSnapshot(
            summary: current,
            lastYearSummary: previous,
            comparisonText: comparison,
            monthly: months,
            monthByNumber: monthByNumber,
            axisMonths: Self.monthAxisValues(hasJanuaryExpense: hasJanuaryExpense),
            topCategories: top,
            busiestMonth: busiest
        )
    }

    private var snapshotKey: String {
        let txnStamp = allTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let claimStamp = claims.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let categoryStamp = categories.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(year)|\(currentBookRaw)|\(allTxns.count)|\(txnStamp)|\(claims.count)|\(claimStamp)|\(categories.count)|\(categoryStamp)"
    }

    private var snapshotTaskID: String {
        isActiveTab ? "active|\(snapshotKey)" : "hidden"
    }

    private var summary: StatsSummary { snap.summary }
    private var lastYearSummary: StatsSummary { snap.lastYearSummary }
    private var comparisonText: String { snap.comparisonText }
    private var monthly: [MonthBucket] { snap.monthly }
    private var topCategories: [CategorySlice] { snap.topCategories }
    private var busiestMonth: MonthBucket? { snap.busiestMonth }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.l) {
                yearSwitcher
                hero
                monthChart
                categorySection
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(Theme.pageBackground)
        .ledgerTabBarClearance()
        .sheet(isPresented: Binding(
            get: { reportMonth != nil },
            set: { if $0 == false { reportMonth = nil } }
        )) {
            if let month = reportMonth {
                NavigationStack {
                    MonthlyReportView(month: month)
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("关闭") { reportMonth = nil } } }
                }
            }
        }
        .navigationTitle("年度视角")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: year) { _, _ in
            pickedMonth = nil
        }
        .task(id: snapshotTaskID) {
            guard isActiveTab else { return }
            let key = snapshotKey
            if snapBox.value == nil {
                snapBox.value = makeSnapshot()
                cachedKey = key
            } else if cachedKey != key {
                snapBox.value = makeSnapshot()
                cachedKey = key
            }
        }
    }

    // MARK: - 头部

    private var yearSwitcher: some View {
        HStack(spacing: Theme.Spacing.m) {
            LedgerIconButton(systemName: "chevron.left", label: "上一年") {
                withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) { year -= 1 }
            }

            Spacer(minLength: Theme.Spacing.s)

            Text("\(String(year)) 年")
                .font(Theme.Fonts.cardTitle)
                .monospacedDigit()

            Spacer(minLength: Theme.Spacing.s)

            LedgerIconButton(systemName: "chevron.right", label: "下一年") {
                withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) { year += 1 }
            }
            .disabled(year >= Calendar.current.component(.year, from: Date()))
            .opacity(year >= Calendar.current.component(.year, from: Date()) ? 0.4 : 1)
        }
        .padding(.top, Theme.Spacing.xs)
    }

    private var hero: some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(alignment: .center, spacing: Theme.Spacing.s) {
                    Text("全年支出")
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: Theme.Spacing.s)
                    if let ratio = StatsEngine.yearOverYearRatio(
                        current: summary.expenseMinor,
                        previous: lastYearSummary.expenseMinor
                    ) {
                        Text(String(format: "%+.0f%%", ratio * 100))
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(ratio > 0 ? Theme.warning : Theme.income)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.cardBackground, in: Capsule())
                    }
                }

                HeroAmountText(text: Money.format(summary.expenseMinor))

                HStack(alignment: .top, spacing: Theme.Spacing.l) {
                    HeroMetric(title: "收入", value: Money.format(summary.incomeMinor))
                    HeroMetric(title: "结余", value: Money.format(summary.balanceMinor))
                    HeroMetric(title: "待报销", value: Money.format(summary.pendingMinor))
                }

                Rectangle()
                    .fill(Theme.divider)
                    .frame(height: 0.5)

                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                    Text(busiestMonthText)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: Theme.Spacing.s)
                    Text(comparisonText)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    private var busiestMonthText: String {
        guard let busiest = busiestMonth else { return "这一年还没有支出" }
        let month = AppCalendar.gregorian.component(.month, from: busiest.monthStart)
        return "花得最多的是 \(month) 月 · \(Money.format(busiest.expenseMinor))"
    }

    // MARK: - 月度柱

    private var monthChart: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("按月分布")
                .font(Theme.Fonts.sectionTitle)
            if monthly.contains(where: { $0.expenseMinor > 0 }) {
                Chart(monthly) { bucket in
                    let month = AppCalendar.gregorian.component(.month, from: bucket.monthStart)
                    BarMark(
                        x: .value("月份", month),
                        y: .value("支出", Double(bucket.expenseMinor) / 100)
                    )
                    .foregroundStyle(pickedMonth == month ? Theme.accent : Theme.accent.opacity(0.82))
                    .cornerRadius(3)
                }
                // 点柱子看这个月的数：年报的价值在「对比」，点一下比再翻一遍月报快。
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture().onEnded { value in
                                    guard let plotFrame = proxy.plotFrame else { return }
                                    let x = value.location.x - geo[plotFrame].origin.x
                                    guard let month: Int = proxy.value(atX: x) else { return }
                                    withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) {
                                        pickedMonth = (pickedMonth == month) ? nil : month
                                    }
                                    Haptics.selection()
                                }
                            )
                    }
                }
                // 右侧留出约一个多月的宽度：末月「12月」是一半在柱子外侧的标签，
                // 否则 Swift Charts 会把贴边的标签压缩成省略号。
                .chartXScale(domain: 0.0...13.2)
                .chartXAxis {
                    AxisMarks(values: snap.axisMonths) { value in
                        AxisGridLine().foregroundStyle(.clear)
                        AxisValueLabel {
                            if let month = value.as(Int.self) {
                                Text("\(month)月")
                                    .font(Theme.Fonts.micro)
                                    .foregroundStyle(Theme.textSecondary)
                                    // 自定义轴标签默认会被按刻度宽度压缩，数字月名必须固定自然宽度。
                                    .fixedSize()
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 4]))
                            .foregroundStyle(Theme.divider)
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(amount >= 1000 ? String(format: "¥%.1fk", amount / 1000) : String(format: "¥%.0f", amount))
                                    .font(Theme.Fonts.micro)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
                .frame(height: 150)
                if let picked = pickedMonth, let bucket = snap.monthByNumber[picked] {
                    pickedMonthCard(month: picked, bucket: bucket)
                }
            } else {
                Text("这一年还没有支出记录")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .padding(Theme.Spacing.l)
        .cardStyle()
    }

    // MARK: - 选中的月份

    private func pickedMonthCard(month: Int, bucket: MonthBucket) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                Text("\(year) 年 \(month) 月")
                    .font(Theme.Fonts.footnoteStrong)
                Spacer()
                Text("支出 \(Money.format(bucket.expenseMinor))")
                    .font(Theme.Fonts.footnoteStrong)
                    .monospacedDigit()
                if bucket.incomeMinor > 0 {
                    Text("收入 \(Money.format(bucket.incomeMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button {
                    reportMonth = bucket.monthStart
                    Haptics.selection()
                } label: {
                    Label("打开月报", systemImage: "doc.text")
                        .font(Theme.Fonts.smallStrong)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Theme.accentSoft, in: Capsule())
                        .foregroundStyle(Theme.accent)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开这一月的月度报告")
                Spacer()
                Button("收起") {
                    withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) { pickedMonth = nil }
                }
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
            }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }

    // MARK: - 分类

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("全年花得最多")
                .font(Theme.Fonts.sectionTitle)
            if topCategories.isEmpty {
                Text("还没有可统计的分类 · 本年在首页记几笔支出后自动出现")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let peak = max(topCategories.first?.amountMinor ?? 1, 1)
                ForEach(topCategories) { slice in
                    NavigationLink {
                        CategoryTxnListView(
                            categoryId: slice.id,
                            range: interval,
                            title: slice.name,
                            caliber: .cashFlow
                        )
                        .hidesLedgerTabBarOnPush()
                    } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hexString: slice.colorHex))
                            .frame(width: 3, height: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(slice.name)
                                    .font(Theme.Fonts.rowTitle)
                                Spacer()
                                Text(Money.format(slice.amountMinor))
                                    .font(Theme.Fonts.amountM)
                                    .monospacedDigit()
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Theme.subtleBackground)
                                    Capsule()
                                        .fill(Color(hexString: slice.colorHex))
                                        .frame(width: max(3, geo.size.width * CGFloat(slice.amountMinor) / CGFloat(peak)))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(slice.name)
                    .accessibilityValue("\(Money.format(slice.amountMinor))，占全年最大分类 \(Int((Double(slice.amountMinor) / Double(peak) * 100).rounded()))%")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(Theme.Spacing.l)
        .cardStyle()
    }
}
