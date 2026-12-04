import SwiftUI
import SwiftData
import Charts

/// 年度视角：12 个月支出柱、年度三口径合计、分类 TOP 5、与去年对比。
///
/// 口径与统计页一致（现金流），避免「统计说 8 千、年报说 7 千」这类解释不通的数字。
struct YearOverviewView: View {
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

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveClaims: [Claim] { claims.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }
    private var liveCategories: [Category] { categories.filter { bookMatches($0.bookId) } }

    private var interval: DateInterval { Self.yearInterval(year) }

    /// 一年视角要算四份东西（今年合计、去年合计、12 个月、TOP5）。
    /// 都在 body 里现算的话，每次滚动重排都会把全年流水扫四遍；这里只在数据或年份变化时算一次。
    private struct YearSnapshot {
        let summary: StatsSummary
        let lastYear: StatsSummary
        let monthly: [MonthBucket]
        let top: [CategorySlice]
    }

    @State private var cached: YearSnapshot?

    private var snapshotKey: String {
        let stamp = liveTxns.reduce(Int64(0)) { $0 + Int64($1.updatedAt.timeIntervalSince1970) }
        return "\(year)|\(liveTxns.count)|\(stamp)|\(liveClaims.count)"
    }

    private func makeSnapshot() -> YearSnapshot {
        let endingAt = AppCalendar.gregorian.date(from: DateComponents(year: year, month: 12, day: 1)) ?? Date()
        let monthly = StatsEngine.byMonth(
            months: 12,
            endingAt: endingAt,
            txns: liveTxns,
            claims: liveClaims,
            caliber: .cashFlow
        )
        let top = Array(
            StatsEngine.byCategory(
                range: interval,
                caliber: .cashFlow,
                txns: liveTxns,
                claims: liveClaims,
                categories: liveCategories
            )
            .filter { $0.amountMinor > 0 }
            .sorted { $0.amountMinor > $1.amountMinor }
            .prefix(5)
        )
        return YearSnapshot(
            summary: StatsEngine.summary(range: interval, caliber: .cashFlow, txns: liveTxns, claims: liveClaims),
            lastYear: StatsEngine.summary(
                range: Self.yearInterval(year - 1),
                caliber: .cashFlow,
                txns: liveTxns,
                claims: liveClaims
            ),
            monthly: monthly,
            top: top
        )
    }

    // 首帧 `.task` 还没跑完时各算各的，只算一次；之后全部走缓存。
    private var summary: StatsSummary {
        if let cached { return cached.summary }
        return StatsEngine.summary(range: interval, caliber: .cashFlow, txns: liveTxns, claims: liveClaims)
    }

    private var lastYearSummary: StatsSummary {
        if let cached { return cached.lastYear }
        return StatsEngine.summary(
            range: Self.yearInterval(year - 1),
            caliber: .cashFlow,
            txns: liveTxns,
            claims: liveClaims
        )
    }

    /// 与去年同期的对比文案：没有去年数据就说没有，说得出数就算百分比。
    private var comparisonText: String {
        let previous = lastYearSummary.expenseMinor
        guard previous > 0 else {
            return "\(year - 1) 年没有支出记录"
        }
        let ratio = Double(summary.expenseMinor - previous) / Double(previous) * 100
        return String(format: "对比 %d 年 %+.0f%%", year - 1, ratio)
    }

    /// 1–12 月各一笔支出，用来画柱状图。
    private var monthly: [MonthBucket] {
        if let cached { return cached.monthly }
        let endingAt = AppCalendar.gregorian.date(from: DateComponents(year: year, month: 12, day: 1)) ?? Date()
        return StatsEngine.byMonth(
            months: 12,
            endingAt: endingAt,
            txns: liveTxns,
            claims: liveClaims,
            caliber: .cashFlow
        )
    }

    private var topCategories: [CategorySlice] {
        if let cached { return cached.top }
        return Array(
            StatsEngine.byCategory(
                range: interval,
                caliber: .cashFlow,
                txns: liveTxns,
                claims: liveClaims,
                categories: liveCategories
            )
            .filter { $0.amountMinor > 0 }
            .sorted { $0.amountMinor > $1.amountMinor }
            .prefix(5)
        )
    }

    private var busiestMonth: MonthBucket? {
        monthly.max { $0.expenseMinor < $1.expenseMinor }.flatMap { $0.expenseMinor > 0 ? $0 : nil }
    }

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
        .task(id: snapshotKey) { cached = makeSnapshot() }
        .navigationTitle("年度视角")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 头部

    private var yearSwitcher: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button {
                withAnimation(Theme.Motion.quick) { year -= 1 }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .accessibilityLabel("上一年")

            Text("\(String(year)) 年")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()

            Button {
                withAnimation(Theme.Motion.quick) { year += 1 }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .disabled(year >= Calendar.current.component(.year, from: Date()))
            .accessibilityLabel("下一年")
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("全年支出")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                    Text(Money.format(summary.expenseMinor))
                        .font(Theme.Fonts.amountL)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                if let ratio = StatsEngine.yearOverYearRatio(
                    current: summary.expenseMinor,
                    previous: lastYearSummary.expenseMinor
                ) {
                    Text(String(format: "%+.0f%%", ratio * 100))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
            }

            HStack(spacing: Theme.Spacing.l) {
                heroColumn("收入", summary.incomeMinor)
                heroColumn("结余", summary.balanceMinor)
                heroColumn("待报销", summary.pendingMinor)
            }

            Rectangle()
                .fill(.white.opacity(0.18))
                .frame(height: 0.5)

            HStack {
                Image(systemName: "calendar")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Text(busiestMonthText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()
                Text(comparisonText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(Theme.Spacing.l)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous)
                .fill(Theme.heroGradient)
        )
    }

    private func heroColumn(_ title: String, _ minor: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.66))
            Text(Money.format(minor))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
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
            LedgerSectionLabel(title: "按月分布")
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
                                    withAnimation(Theme.Motion.quick) {
                                        pickedMonth = (pickedMonth == month) ? nil : month
                                    }
                                    Haptics.selection()
                                }
                            )
                    }
                }
                .chartXScale(domain: 1...12)
                .chartXAxis {
                    AxisMarks(values: [1, 3, 5, 7, 9, 11]) { value in
                        AxisGridLine().foregroundStyle(.clear)
                        AxisValueLabel {
                            if let month = value.as(Int.self) {
                                Text("\(month)月").font(.system(size: 9))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 4]))
                            .foregroundStyle(Theme.divider)
                        AxisValueLabel()
                            .font(.system(size: 9))
                    }
                }
                .frame(height: 150)
                if let picked = pickedMonth, let bucket = monthly.first(where: {
                    AppCalendar.gregorian.component(.month, from: $0.monthStart) == picked
                }) {
                    pickedMonthCard(month: picked, bucket: bucket)
                }
            } else {
                Text("这一年还没有支出记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    // MARK: - 选中的月份

    private func pickedMonthCard(month: Int, bucket: MonthBucket) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.xs) {
                Text("\(year) 年 \(month) 月")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("支出 \(Money.format(bucket.expenseMinor))")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if bucket.incomeMinor > 0 {
                    Text("收入 \(Money.format(bucket.incomeMinor))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button {
                    reportMonth = bucket.monthStart
                    Haptics.selection()
                } label: {
                    Label("打开月报", systemImage: "doc.text")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                Spacer()
                Button("收起") {
                    withAnimation(Theme.Motion.quick) { pickedMonth = nil }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
        }
        .padding(Theme.Spacing.m)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }

    // MARK: - 分类

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            LedgerSectionLabel(title: "全年花得最多")
            if topCategories.isEmpty {
                Text("还没有可统计的分类")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let peak = max(topCategories.first?.amountMinor ?? 1, 1)
                ForEach(topCategories) { slice in
                    HStack(spacing: Theme.Spacing.m) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hexString: slice.colorHex) ?? Theme.accent)
                            .frame(width: 3, height: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(slice.name)
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Text(Money.format(slice.amountMinor))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Theme.subtleBackground)
                                    Capsule()
                                        .fill(Color(hexString: slice.colorHex) ?? Theme.accent)
                                        .frame(width: max(3, geo.size.width * CGFloat(slice.amountMinor) / CGFloat(peak)))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
        }
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    // MARK: - 工具

    static func yearInterval(_ year: Int) -> DateInterval {
        let calendar = AppCalendar.gregorian
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? start
        return DateInterval(start: start, end: end)
    }
}
