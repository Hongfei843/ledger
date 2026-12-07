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
            .sorted { $0.minor > $1.minor }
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
    var body: some View {
        List {
            Section {
                HStack {
                    Text("合计").foregroundStyle(.secondary)
                    Spacer()
                    Text(Money.format(totalMinor))
                        .font(Theme.Fonts.amountM)
                        .monospacedDigit()
                }
                HStack {
                    Text("笔数").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(expenseItems.count)")
                }
                if expenseItems.count > 1 {
                    HStack {
                        Text("单笔均值").foregroundStyle(.secondary)
                        Spacer()
                        Text(Money.format(totalMinor / Int64(expenseItems.count)))
                            .monospacedDigit()
                    }
                }
            }

            if recentValues.contains(where: { $0 > 0 }) {
                Section("近 6 个月") {
                    Chart(Array(zip(recentMonths, recentValues)), id: \.0) { month, value in
                        BarMark(
                            x: .value("月份", month, unit: .month),
                            y: .value("支出", Double(value) / 100)
                        )
                        .foregroundStyle(Theme.accent)
                        .cornerRadius(3)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .month)) { _ in
                            AxisValueLabel(format: .dateTime.month())
                        }
                    }
                    // 最高那根柱会顶到卡片边缘，留 15% 余量再画。
                    .chartYScale(domain: 0...(Double(recentValues.max() ?? 0) / 100 * 1.15 + 0.01))
                    .chartYAxis(.hidden)
                    .frame(height: 96)
                    .padding(.vertical, Theme.Spacing.xs)
                }
            }
            if subcategoryBreakdown.count > 1 || subcategoryBreakdown.first?.name != "未标注" {
                Section("二级分布") {
                    ForEach(subcategoryBreakdown, id: \.name) { row in
                        HStack {
                            Text(row.name).font(.subheadline)
                            Spacer()
                            Text("\(row.count) 笔").font(.caption2).foregroundStyle(.secondary)
                            Text(Money.format(row.minor))
                                .font(.subheadline)
                                .monospacedDigit()
                        }
                    }
                }
            }

            Section {
                if items.isEmpty {
                    Text("该时间段内没有记录").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.id) { txn in
                    NavigationLink {
                        TxnDetailView(txn: txn)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(txn.note?.isEmpty == false ? (txn.note ?? "") : (categories.first { $0.id == txn.categoryId }?.name ?? "未分类"))
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text("\(DateFormatter.ledgerShort.string(from: txn.occurredAt)) · \(accounts.first { $0.id == txn.accountId }?.name ?? "—")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((RefundService.isRefund(txn) ? "-" : "") + Money.format(txn.amountMinor))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(RefundService.isRefund(txn) ? Theme.income : .primary)
                        }
                    }
                }
            }
        }
        .ledgerTabBarClearance()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
