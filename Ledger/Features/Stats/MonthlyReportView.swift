import SwiftUI
import SwiftData
import Charts
import UIKit

/// 月度报告：收入/支出/结余、环比、储蓄率、分类排行、每日趋势、大额支出。
struct MonthlyReportView: View {
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var monthAnchor: Date
    @State private var pdfURL: URL?
    @State private var shareImage: UIImage?
    private let headerMode: LedgerHeaderMode

    /// 引用盒缓存：body 与分享任务读同一份报告，避免每次访问都重跑 MonthlyReportBuilder。
    private final class ReportBox {
        var key = ""
        var value: MonthlyReport?
    }
    @State private var reportBox = ReportBox()

    init(month: Date, headerMode: LedgerHeaderMode = .push) {
        self.headerMode = headerMode
        _monthAnchor = State(initialValue: month)
    }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveTxns: [Txn] { allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) } }

    private var reportKey: String {
        let txns = liveTxns
        let txnStamp = txns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let cats = categories.filter { bookMatches($0.bookId) }
        let categoryStamp = cats.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(monthAnchor.timeIntervalSince1970)|\(txns.count)|\(txnStamp)|\(cats.count)|\(categoryStamp)|\(currentBookRaw)"
    }

    private var report: MonthlyReport {
        let key = reportKey
        if reportBox.key == key, let cached = reportBox.value { return cached }
        let fresh = MonthlyReportBuilder.build(
            monthAnchor: monthAnchor,
            txns: liveTxns,
            categories: categories.filter { bookMatches($0.bookId) }
        )
        reportBox.key = key
        reportBox.value = fresh
        return fresh
    }

    var body: some View {
        let report = report
        VStack(spacing: 0) {
            LedgerPushHeader("月度报告", mode: headerMode) {
                HStack(spacing: Theme.Spacing.s) {
                    NavigationLink {
                        YearOverviewView(year: AppCalendar.gregorian.component(.year, from: monthAnchor))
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
                    .accessibilityLabel("年度视角")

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
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(report.hasData ? Color.primary : Theme.textSecondary)
                            .frame(width: 44, height: 44)
                            .background(Theme.controlBackground, in: Circle())
                            .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!report.hasData)
                    .accessibilityLabel("分享月报")
                }
            }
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
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: reportKey) {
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
        // PDF 渲染与落盘放到后台，主线程只做必须的 ImageRenderer 分享图。
        let data = await Task.detached(priority: .userInitiated) {
            MonthlyReportPDF.make(report, monthTitle: title)
        }.value
        guard !Task.isCancelled else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("轻账月报-\(title).pdf")
        do {
            try await Task.detached(priority: .utility) {
                try data.write(to: url, options: .atomic)
            }.value
            guard !Task.isCancelled else { return }
            pdfURL = url
        } catch {
            pdfURL = nil
            PersistenceFailureCenter.shared.report(action: "月报 PDF", error: error)
        }

        let renderer = ImageRenderer(content: MonthlyReportShareCard(report: report, monthTitle: title))
        renderer.scale = 2
        guard !Task.isCancelled else { return }
        shareImage = renderer.uiImage
    }

    private var monthSwitcher: some View {
        LedgerMonthSwitcher(monthAnchor: $monthAnchor)
            .padding(.top, Theme.Spacing.xs)
    }

    private func summaryCard(_ report: MonthlyReport) -> some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(
                    eyebrow: isCurrentMonth ? "本月支出" : "\(AppCalendar.gregorian.component(.month, from: monthAnchor))月支出",
                    trailing: "\(report.txnsCount) 笔流水"
                )

                HeroAmountText(text: Money.format(report.expenseMinor))

                HStack(alignment: .top, spacing: Theme.Spacing.l) {
                    HeroMetric(title: "收入", value: Money.format(report.incomeMinor))
                    HeroMetric(title: "结余", value: Money.format(report.netMinor))
                    HeroMetric(title: "储蓄率", value: report.savingsRatePercent.map { "\($0)%" } ?? "—")
                }
            }
        }
    }

    private func compareStrip(_ report: MonthlyReport) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            compareItem("支出", current: report.expenseMinor, previous: report.previousExpenseMinor, hasPrevious: report.previousHasData)
            compareItem("收入", current: report.incomeMinor, previous: report.previousIncomeMinor, hasPrevious: report.previousHasData)
            Spacer(minLength: 0)
            Text("对比上月")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    /// 历史 `changeStyle` 静态方法保留签名与行为以兼容既有单测 oracle；2.0 界面环比一律中性墨色，不再红绿评判。
    static func changeStyle(change: Int, isExpense: Bool) -> (isGood: Bool, tint: Color) {
        let good = isExpense ? change < 0 : change > 0
        if change == 0 { return (true, Theme.textSecondary) }
        return (good, good ? Theme.income : Theme.danger)
    }

    /// 2.0 环比展示：中性色 + 大比例改说差额（`InsightCopy.comparisonChangeText`），不再甩 `10,444%`。
    private func compareItem(_ title: String, current: Int64, previous: Int64, hasPrevious: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            if hasPrevious && previous > 0 {
                Text(InsightCopy.comparisonChangeText(current: current, previous: previous))
                    .font(Theme.Fonts.smallStrong)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
            ForEach(Array(report.categories.enumerated()), id: \.element.id) { _, category in
                let barColor = Color(hex: CategoryBarPalette.hex(forCategoryName: category.name))
                NavigationLink {
                    CategoryTxnListView(
                        categoryId: category.id,
                        range: AppCalendar.monthInterval(containing: report.monthStart),
                        title: category.name,
                        caliber: .cashFlow
                    )
                    .hidesLedgerTabBarOnPush()
                } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Text(category.emoji)
                        .font(.system(size: 15))
                        .frame(width: 30, height: 30)
                        .background(barColor.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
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
                                Capsule().fill(Theme.subtleBackground)
                                Capsule()
                                    .fill(barColor)
                                    .frame(width: max(4, proxy.size.width * min(max(category.share, 0), 1)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(category.name)
                .accessibilityValue("\(Money.format(category.amountMinor))，占比 \(Int((category.share * 100).rounded()))%")
                }
                .buttonStyle(.plain)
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
                .cornerRadius(Theme.Radius.xs)

                // 日均参考线：叠一条虚线，回答「这个月平均一天花多少」，比只看柱子更好读。
                // 空月不画，否则会贴着 0 轴画一条没意义的线。
                if report.expenseMinor > 0 {
                    // 分母用「本月已经过去的天数」而不是「有记账的天数」：
                    // 只看有记录的天会把日均抬高（一个月只记 3 天时，除以 3 得到的不是日均而是「记账日均」）。
                    RuleMark(y: .value("日均", dailyAverage(report)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(Theme.textTertiary.opacity(0.6))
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
                if let txn = liveTxns.first(where: { $0.id == item.id }) {
                    NavigationLink {
                        TxnDetailView(txn: txn)
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        topExpenseRow(item)
                    }
                    .buttonStyle(.plain)
                } else {
                    topExpenseRow(item)
                }
            }
        }
    }

    private func topExpenseRow(_ item: MonthlyReportItem) -> some View {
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
        .contentShape(Rectangle())
    }

    private var emptyState: some View {
        let fallsBack = isCurrentMonth
        return PremiumEmptyState(
            systemImage: "doc.text.magnifyingglass",
            title: "这个月还没有流水",
            message: "记几笔之后，这里会自动生成收支对比、分类占比和趋势。",
            actionTitle: fallsBack ? "看看上月" : "回到本月",
            action: {
                let calendar = AppCalendar.gregorian
                if fallsBack {
                    monthAnchor = calendar.date(byAdding: .month, value: -1, to: Date()) ?? Date()
                } else {
                    monthAnchor = Date()
                }
            }
        )
        .padding(.vertical, Theme.Spacing.l)
        .cardStyle()
    }

    // MARK: - 文本

    private func summaryLine(_ report: MonthlyReport) -> String {
        var parts: [String] = []
        parts.append("这个月收入 \(Money.format(report.incomeMinor))，支出 \(Money.format(report.expenseMinor))")
        parts.append("结余 \(Money.format(report.netMinor))")
        if let rate = report.savingsRatePercent {
            parts.append("储蓄率 \(rate)%")
        }
        if report.previousExpenseMinor > 0 {
            parts.append("支出\(InsightCopy.monthChangePhrase(current: report.expenseMinor, previous: report.previousExpenseMinor))")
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

}
