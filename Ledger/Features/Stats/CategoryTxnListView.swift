import SwiftUI
import SwiftData
import Charts

/// 某个分类在指定时间范围内的明细列表（从统计页下钻进入）
struct CategoryTxnListView: View {
    let categoryId: UUID
    let range: DateInterval
    let title: String
    let caliber: StatsCaliber

    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var claims: [Claim]

    private var openClaims: Set<UUID> { StatsEngine.openClaimIds(claims: claims) }
    private var claimsById: [UUID: Claim] { Dictionary(uniqueKeysWithValues: claims.map { ($0.id, $0) }) }

    /// 退款归到「原支出」的分类，与统计页的分类构成保持同一归属。
    private func displayCategoryId(_ txn: Txn, txnsById: [UUID: Txn]) -> UUID {
        if RefundService.isRefund(txn),
           let originalId = txn.refundOfTxnId,
           let original = txnsById[originalId], original.deletedAt == nil {
            return original.categoryId ?? StatsEngine.uncategorizedId
        }
        return txn.categoryId ?? StatsEngine.uncategorizedId
    }

    private var items: [Txn] {
        let txnsById = StatsEngine.indexById(allTxns)
        return allTxns.filter { txn in
            guard txn.deletedAt == nil,
                  range.contains(txn.occurredAt),
                  displayCategoryId(txn, txnsById: txnsById) == categoryId else { return false }
            return StatsEngine.includesExpense(txn, caliber: caliber, openClaims: openClaims, claimsById: claimsById)
                || StatsEngine.includesRefund(txn, caliber: caliber, txnsById: txnsById, openClaims: openClaims, claimsById: claimsById)
        }
    }

    private var expenseItems: [Txn] {
        items.filter { StatsEngine.includesExpense($0, caliber: caliber, openClaims: openClaims, claimsById: claimsById) }
    }

    private var totalMinor: Int64 {
        let gross = expenseItems.reduce(Int64(0)) { $0 + $1.amountMinor }
        let refunds = items.filter { RefundService.isRefund($0) }.reduce(Int64(0)) { $0 + $1.amountMinor }
        return max(0, gross - refunds)
    }

    /// 同一分类下的二级分布：从备注前缀取标签，没打标签的归到「未标注」。
    private var subcategoryBreakdown: [(name: String, minor: Int64, count: Int)] {
        var buckets: [String: (minor: Int64, count: Int)] = [:]
        for txn in expenseItems {
            let tag = SeedData.subcategoryTag(in: txn.note) ?? "未标注"
            let current = buckets[tag] ?? (0, 0)
            buckets[tag] = (current.0 + txn.amountMinor, current.1 + 1)
        }
        return buckets
            .map { (name: $0.key, minor: $0.value.minor, count: $0.value.count) }
            .sorted { lhs, rhs in
                if lhs.minor != rhs.minor { return lhs.minor > rhs.minor }
                return lhs.name < rhs.name
            }
    }

    /// 近 6 个自然月的月初（含本月），用于该分类的趋势条。
    private var recentMonths: [Date] {
        let calendar = AppCalendar.gregorian
        let current = AppCalendar.startOfMonth(Date())
        return (0..<6).reversed().compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: current)
        }
    }

    /// 近 6 个月里属于这个分类的支出与退款（与上面的 items 同一套归属与口径）。
    private var recentItems: [Txn] {
        guard let first = recentMonths.first, let last = recentMonths.last else { return [] }
        let start = first
        let end = AppCalendar.startOfNextMonth(last)
        let recentRange = DateInterval(start: start, end: end)
        let txnsById = StatsEngine.indexById(allTxns)
        return allTxns.filter { txn in
            guard txn.deletedAt == nil,
                  recentRange.contains(txn.occurredAt),
                  displayCategoryId(txn, txnsById: txnsById) == categoryId else { return false }
            return StatsEngine.includesExpense(txn, caliber: caliber, openClaims: openClaims, claimsById: claimsById)
                || StatsEngine.includesRefund(txn, caliber: caliber, txnsById: txnsById, openClaims: openClaims, claimsById: claimsById)
        }
    }

    private var recentValues: [Int64] {
        let expenses = recentItems.filter { StatsEngine.includesExpense($0, caliber: caliber, openClaims: openClaims, claimsById: claimsById) }
        let refunds = recentItems.filter { RefundService.isRefund($0) }
        let gross = StatsEngine.bucketByMonth(expenses, months: recentMonths)
        let back = StatsEngine.bucketByMonth(refunds, months: recentMonths)
        return zip(gross, back).map { max(0, $0 - $1) }
    }
    private var hasTrend: Bool {
        recentValues.filter { $0 > 0 }.count >= 2
    }

    private var showSubcategories: Bool {
        subcategoryBreakdown.count > 1 || subcategoryBreakdown.first?.name != "未标注"
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(title, mode: .push)
            ScrollView {
            VStack(spacing: Theme.Spacing.l) {
                summaryCard

                if hasTrend {
                    trendCard
                }

                if showSubcategories {
                    subcategoryCard
                }

                detailCard
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, Theme.Spacing.l)
            }
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var summaryCard: some View {
        VStack(spacing: 0) {
            metricRow("合计", value: Money.format(totalMinor), emphasized: true)
            LedgerHairline().padding(.vertical, 2)
            metricRow("笔数", value: "\(expenseItems.count)")
            if expenseItems.count > 1 {
                LedgerHairline().padding(.vertical, 2)
                metricRow("单笔均值", value: Money.format(totalMinor / Int64(expenseItems.count)))
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .cardStyle()
    }

    private func metricRow(_ title: String, value: String, emphasized: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(emphasized ? Theme.Fonts.amountM : Theme.Fonts.rowTitle)
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .frame(minHeight: 42)
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("近 6 个月")
                .font(Theme.Fonts.sectionTitle)
            Chart(Array(zip(recentMonths, recentValues)), id: \.0) { month, value in
                BarMark(
                    x: .value("月份", month, unit: .month),
                    y: .value("支出", Double(value) / 100)
                )
                .foregroundStyle(Theme.accent)
                .cornerRadius(Theme.Radius.xs)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month())
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .chartYScale(domain: 0...(Double(recentValues.max() ?? 0) / 100 * 1.15 + 0.01))
            .chartYAxis(.hidden)
            .frame(height: 120)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var subcategoryCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("二级分布")
                .font(Theme.Fonts.sectionTitle)
            ForEach(Array(subcategoryBreakdown.enumerated()), id: \.offset) { index, row in
                HStack(spacing: Theme.Spacing.s) {
                    Text(row.name)
                        .font(Theme.Fonts.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: Theme.Spacing.s)
                    Text("\(row.count) 笔")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textTertiary)
                    Text(Money.format(row.minor))
                        .font(Theme.Fonts.rowTitle)
                        .monospacedDigit()
                }
                .frame(minHeight: 36)
                if index < subcategoryBreakdown.count - 1 {
                    LedgerHairline()
                }
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var detailCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text("该时间段内没有记录")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, txn in
                    NavigationLink {
                        TxnDetailView(txn: txn)
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        detailRow(txn)
                    }
                    .buttonStyle(.plain)
                    if index < items.count - 1 {
                        LedgerHairline().padding(.leading, 2)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .cardStyle()
    }

    private func detailRow(_ txn: Txn) -> some View {
        let note = txn.note ?? ""
        let fallbackName = categories.first { $0.id == txn.categoryId }?.name ?? "未分类"
        let accountName = accounts.first { $0.id == txn.accountId }?.name ?? "—"
        return HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(note.isEmpty ? fallbackName : note)
                    .font(Theme.Fonts.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(DateFormatter.ledgerShort.string(from: txn.occurredAt)) · \(accountName)")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            Text((RefundService.isRefund(txn) ? "-" : "") + Money.format(txn.amountMinor))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(RefundService.isRefund(txn) ? Theme.income : .primary)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(minHeight: 58)
        .contentShape(Rectangle())
    }
}
