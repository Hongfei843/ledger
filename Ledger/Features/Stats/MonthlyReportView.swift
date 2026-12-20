import SwiftUI
import SwiftData
import Charts

/// 月度报告：收入/支出/结余、环比、储蓄率、分类排行、每日趋势、大额支出。
struct MonthlyReportView: View {
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var monthAnchor: Date
    @State private var pdfURL: URL?
    @State private var shareImage: UIImage?

    init(month: Date) {
        _monthAnchor = State(initialValue: month)
    }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }

    private var report: MonthlyReport {
        MonthlyReportBuilder.build(
            monthAnchor: monthAnchor,
            txns: liveTxns,
            categories: categories.filter { bookMatches($0.bookId) }
        )
    }

    var body: some View {
        let report = report
        ScrollView {
            VStack(spacing: Theme.Spacing.l) {
                monthSwitcher
                summaryCard(report)
                if report.hasData {
                    compareStrip(report)
                    savingsCard(report)
                    categorySection(report)
                    trendSection(report)
                    topExpensesSection(report)
                } else {
                    emptyState
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(Theme.pageBackground)
        .ledgerTabBarClearance()
        .navigationTitle("月度报告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    YearOverviewView(year: AppCalendar.gregorian.component(.year, from: monthAnchor))
                } label: {
                    Image(systemName: "calendar")
                }
                .accessibilityLabel("年度视角")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: shareText(report)) {
                        Label("分享文字", systemImage: "text.alignleft")
                    }
                    if let url = pdfURL {
                        ShareLink(item: url) {
                            Label("分享 PDF", systemImage: "doc.richtext")
                        }
                    }
                    if let image = shareImage {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview("轻账月报 \(monthTitle)", image: Image(uiImage: image))
                        ) {
                            Label("分享图片", systemImage: "photo")
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(!report.hasData)
                .accessibilityLabel("分享月报")
            }
        }
        .task(id: monthAnchor) {
            await refreshShareAssets()
        }
    }

    /// 月报的 PDF 与图片都按需生成：关掉页面不占内存，切月自动重算。
    @MainActor
    private func refreshShareAssets() async {
        let report = self.report
        guard report.hasData else {
            pdfURL = nil
            shareImage = nil
            return
        }
        let title = monthTitle
        let data = MonthlyReportPDF.make(report, monthTitle: title)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("轻账月报-\(title).pdf")
        if (try? data.write(to: url, options: .atomic)) != nil {
            pdfURL = url
        } else {
            pdfURL = nil
        }

        let renderer = ImageRenderer(content: MonthlyReportShareCard(report: report, monthTitle: title))
        renderer.scale = 2
        shareImage = renderer.uiImage
    }

    private var monthSwitcher: some View {
        LedgerMonthSwitcher(monthAnchor: $monthAnchor)
            .padding(.top, Theme.Spacing.xs)
    }

    private func summaryCard(_ report: MonthlyReport) -> some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(eyebrow: "本月支出", trailing: "\(report.txnsCount) 笔流水")

                HeroAmountText(text: Money.format(report.expenseMinor))

                HStack(alignment: .top, spacing: Theme.Spacing.l) {
                    heroColumn("收入", Money.format(report.incomeMinor), tint: .white.opacity(0.92))
                    heroColumn("结余", Money.format(report.netMinor), tint: report.netMinor < 0 ? Color(hexString: "FFB4A2") : .white.opacity(0.92))
                    heroColumn("储蓄率", report.savingsRatePercent.map { "\($0)%" } ?? "—", tint: .white.opacity(0.92))
                }
            }
        }
    }

    private func heroColumn(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(.white.opacity(0.66))
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.56)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compareStrip(_ report: MonthlyReport) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            compareItem("支出", report.expenseChangePercent, report.previousHasData)
            compareItem("收入", report.incomeChangePercent, report.previousHasData)
            Spacer(minLength: 0)
            Text("对比上月")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    private func compareItem(_ title: String, _ change: Int?, _ hasPrevious: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            if let change {
                Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(change >= 0 ? Theme.income : Theme.danger)
                Text("\(abs(change))%")
                    .font(Theme.Fonts.smallStrong)
                    .monospacedDigit()
                    .foregroundStyle(change >= 0 ? Theme.income : Theme.danger)
            } else {
                Text(hasPrevious ? "无同类" : "无数据")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func sectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(Theme.Fonts.cardTitle)
                .foregroundStyle(.primary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: Theme.Spacing.l)
    }

    private func savingsCard(_ report: MonthlyReport) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Capsule()
                .fill(Theme.accent.opacity(0.55))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 5) {
                Text("一句话总结")
                    .font(Theme.Fonts.smallStrong)
                    .tracking(0.6)
                    .foregroundStyle(Theme.textSecondary)
                Text(summaryLine(report))
                    .font(Theme.Fonts.rowTitle)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: Theme.Spacing.l)
    }

    private func categorySection(_ report: MonthlyReport) -> some View {
        sectionCard("钱花在哪") {
            ForEach(report.categories) { category in
                HStack(spacing: Theme.Spacing.s) {
                    Text(category.emoji)
                        .font(.system(size: 15))
                        .frame(width: 30, height: 30)
                        .background(Color(hexString: category.colorHex).opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(category.name).font(Theme.Fonts.rowTitle)
                            Spacer()
                            Text(Money.format(category.amountMinor))
                                .font(Theme.Fonts.amountM)
                                .monospacedDigit()
                            Text("\(Int((category.share * 100).rounded()))%")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(.tertiarySystemFill))
                                Capsule()
                                    .fill(Color(hexString: category.colorHex))
                                    .frame(width: max(4, proxy.size.width * category.share))
                            }
                        }
                        .frame(height: 5)
                    }
                }
                .padding(.vertical, 4)
            }
            if report.refundOffsetMinor < 0 {
                Text("另有退款冲减 \(Money.format(-report.refundOffsetMinor)) 未分摊到分类，支出已按净额计算")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 2)
            }
        }
    }

    private func trendSection(_ report: MonthlyReport) -> some View {
        sectionCard("每日支出") {
            Chart(report.days) { day in
                BarMark(
                    x: .value("日期", day.day, unit: .day),
                    y: .value("支出", Double(day.expenseMinor) / 100)
                )
                .foregroundStyle(Theme.accent)
                .cornerRadius(2)

                // 日均参考线：叠一条虚线，回答「这个月平均一天花多少」，比只看柱子更好读。
                // 空月不画，否则会贴着 0 轴画一条没意义的线。
                if report.expenseMinor > 0 {
                    // 分母用「本月已经过去的天数」而不是「有记账的天数」：
                    // 只看有记录的天会把日均抬高（一个月只记 3 天时，除以 3 得到的不是日均而是「记账日均」）。
                    RuleMark(y: .value("日均", dailyAverage(report)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .annotation(position: .top, alignment: .trailing) {
                            Text(String(format: "日均 ¥%.0f", dailyAverage(report)))
                                .font(Theme.Fonts.micro)
                                .foregroundStyle(Theme.textSecondary)
                        }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day())
                }
            }
            .frame(height: 130)
        }
    }

    /// 日均：本月支出 ÷ 已经过去的天数（过去的月份按整月天数算）。
    private func dailyAverage(_ report: MonthlyReport) -> Double {
        let average = StatsEngine.dailyAverage(
            expenseMinor: report.expenseMinor,
            monthStart: report.monthStart,
            now: Date()
        )
        return average / 100
    }

    private func topExpensesSection(_ report: MonthlyReport) -> some View {
        sectionCard("本月最大几笔") {
            ForEach(report.topExpenses) { item in
                HStack(spacing: Theme.Spacing.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.payee)
                            .font(Theme.Fonts.rowTitle)
                            .lineLimit(1)
                        Text("\(item.categoryName) · \(DateFormatter.ledgerShort.string(from: item.occurredAt))")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text(Money.format(item.amountMinor))
                        .font(Theme.Fonts.amountM)
                        .monospacedDigit()
                }
                .padding(.vertical, 3)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text("这个月还没有流水")
                .font(Theme.Fonts.cardTitle)
            Text("记几笔之后，这里会自动生成报告")
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xl)
        .cardStyle()
    }

    // MARK: - 文本

    private func summaryLine(_ report: MonthlyReport) -> String {
        var parts: [String] = []
        parts.append("这个月收入 \(Money.format(report.incomeMinor))，支出 \(Money.format(report.expenseMinor))")
        if report.netMinor >= 0 {
            parts.append("结余 \(Money.format(report.netMinor))")
        } else {
            parts.append("超支 \(Money.format(-report.netMinor))")
        }
        if let rate = report.savingsRatePercent {
            parts.append("储蓄率 \(rate)%")
        }
        if let change = report.expenseChangePercent {
            parts.append(change >= 0 ? "支出比上月多 \(change)%" : "支出比上月少 \(abs(change))%")
        }
        if let top = report.categories.first {
            parts.append("花得最多的是\(top.name)")
        }
        return parts.joined(separator: "，") + "。"
    }

    private func shareText(_ report: MonthlyReport) -> String {
        guard report.hasData else { return "轻账月报：这个月还没有流水。" }
        var lines: [String] = []
        lines.append("【轻账月报】\(monthTitle)")
        lines.append("")
        lines.append(summaryLine(report))
        lines.append("")
        if !report.categories.isEmpty {
            lines.append("分类排行：")
            for category in report.categories.prefix(5) {
                lines.append("- \(category.emoji) \(category.name) \(Money.format(category.amountMinor))（\(Int((category.share * 100).rounded()))%）")
            }
            lines.append("")
        }
        if !report.topExpenses.isEmpty {
            lines.append("最大几笔：")
            for item in report.topExpenses {
                lines.append("- \(item.payee) \(Money.format(item.amountMinor))")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 月份

    private var monthTitle: String {
        let comps = AppCalendar.gregorian.dateComponents([.year, .month], from: monthAnchor)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }

    private var isCurrentMonth: Bool {
        AppCalendar.gregorian.isDate(monthAnchor, equalTo: Date(), toGranularity: .month)
    }

    private func shiftMonth(_ delta: Int) {
        monthAnchor = AppCalendar.gregorian.date(byAdding: .month, value: delta, to: monthAnchor) ?? monthAnchor
        Haptics.selection()
    }
}
