import SwiftUI
import SwiftData
import Charts

/// 资产总览：一屏看清总资产、总负债、净资产与结构。
struct AssetOverviewView: View {
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var liveAccounts: [Account] {
        accounts.filter { $0.deletedAt == nil && !$0.isArchived && bookMatches($0.bookId) }
    }

    private var liveTxns: [Txn] {
        allTxns.filter { $0.deletedAt == nil && bookMatches($0.bookId) }
    }

    private func balance(_ account: Account) -> Int64 {
        snap.balances[account.id] ?? account.openingBalanceMinor
    }

    private struct OverviewSnapshot {
        let balances: [UUID: Int64]
        let totals: NetWorthTotals
        let assetAccounts: [Account]
        let liabilityAccounts: [Account]
        let history: [NetWorthPoint]
    }

    private final class OverviewSnapBox {
        var value: OverviewSnapshot?
    }

    @State private var snapBox = OverviewSnapBox()
    @State private var cachedKey = ""
    @Environment(\.ledgerIsActiveTab) private var isActiveTab

    /// 一次 body 求值只构建一份快照：余额字典 / 总资产 / 账户排序 / 6 个月趋势都从同一批流水算一次，
    /// 排序比较器不再逐次调用 O(N) 的 balance 扫描。
    private var snap: OverviewSnapshot {
        if let cached = snapBox.value { return cached }
        let fresh = makeSnapshot()
        snapBox.value = fresh
        return fresh
    }

    private func makeSnapshot() -> OverviewSnapshot {
        let accounts = liveAccounts
        let txns = liveTxns
        var balances: [UUID: Int64] = [:]
        for account in accounts {
            balances[account.id] = BalanceService.balance(
                of: account,
                transactions: txns,
                openingBalanceMinor: account.openingBalanceMinor
            )
        }
        // 严格 B 口径：按账户带符号余额的正负分组（与 BalanceService.totals 完全同一划分），
        // 贷款负债、借入应付自然落入负债侧，借出应收与信用卡溢缴款落入资产侧，
        // 因此下方两栏明细逐行加总严格等于 totalAssets / totalLiabilities。
        let included = accounts.filter { $0.includeInNetWorth }
        let assets = included
            .filter { (balances[$0.id] ?? 0) >= 0 }
            .sorted { (balances[$0.id] ?? 0) > (balances[$1.id] ?? 0) }
        let liabilities = included
            .filter { (balances[$0.id] ?? 0) < 0 }
            .sorted { (balances[$0.id] ?? 0) < (balances[$1.id] ?? 0) }
        let total = BalanceService.totals(accounts: accounts, transactions: txns, bookId: nil)
        let monthly = NetWorthHistory.monthly(months: 6, accounts: accounts, transactions: txns)
        return OverviewSnapshot(
            balances: balances,
            totals: total,
            assetAccounts: assets,
            liabilityAccounts: liabilities,
            history: monthly
        )
    }

    private var overviewKey: String {
        let revision = LedgerDataRevision.shared.value
        return "\(currentBookRaw)|\(revision)|\(allTxns.count)|\(accounts.count)"
    }

    private var overviewTaskID: String {
        isActiveTab ? "active|\(overviewKey)" : "hidden"
    }

    private var assetAccounts: [Account] { snap.assetAccounts }

    private var liabilityAccounts: [Account] { snap.liabilityAccounts }

    private var totals: NetWorthTotals { snap.totals }

    private var totalAssets: Int64 { totals.assetsMinor }

    private var totalLiabilities: Int64 { totals.liabilitiesMinor }

    private var netWorth: Int64 { totals.netWorthMinor }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("资产总览", mode: .push)
            List {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        Text("净资产")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                        Text(Money.format(netWorth))
                            .font(Theme.Fonts.amountXL)
                            .monospacedDigit()
                            .foregroundStyle(netWorth < 0 ? Theme.danger : .primary)

                        HStack(spacing: Theme.Spacing.xl) {
                            summary("总资产", Money.format(totalAssets), Theme.income)
                            summary("总负债", Money.format(totalLiabilities), Theme.warning)
                        }
                    }
                    .padding(.vertical, Theme.Spacing.s)
                }

                Section {
                    if history.count >= 2 {
                        Chart(history) { point in
                            LineMark(
                                x: .value("月份", monthLabel(point)),
                                y: .value("净资产", Double(point.netWorthMinor) / 100.0)
                            )
                            .foregroundStyle(Theme.accent)
                            .interpolationMethod(.catmullRom)

                            AreaMark(
                                x: .value("月份", monthLabel(point)),
                                y: .value("净资产", Double(point.netWorthMinor) / 100.0)
                            )
                            .foregroundStyle(Theme.accent.opacity(0.12))
                        }
                        .frame(height: 150)
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let yuan = value.as(Double.self) {
                                        Text(shortYuan(yuan))
                                    }
                                }
                            }
                        }

                        if let latest = history.last {
                            HStack(spacing: Theme.Spacing.m) {
                                Text("本月净资产 \(Money.format(latest.netWorthMinor))")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                if let delta = latestDelta {
                                    Text(deltaText(delta))
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(delta >= 0 ? Theme.income : Theme.danger)
                                }
                            }
                        }
                    } else {
                        Text("数据还太少，记几笔后这里会自动生成趋势。")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } header: {
                    Text("净资产趋势")
                } footer: {
                    Text("按每个月最后一天重算余额，当前月份截止今天；贷款未还本金与借入应付计入总负债，借出应收计入总资产。")
                }

                Section {
                    if assetAccounts.isEmpty {
                        Text("还没有计入净资产的资产账户 · 到「资产」页右上角 + 新建").font(Theme.Fonts.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(assetAccounts, id: \.id) { account in
                        row(account, ratioBase: totalAssets)
                    }
                } header: {
                    Text("资产结构")
                } footer: {
                    Text("含现金储蓄、投资、借出应收及信用卡溢缴等正余额账户，明细加总等于总资产。")
                }

                Section {
                    if liabilityAccounts.isEmpty {
                        Text("还没有计入净资产的负债账户 · 到「资产」页右上角 + 新建").font(Theme.Fonts.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(liabilityAccounts, id: \.id) { account in
                        row(account, ratioBase: totalLiabilities)
                    }
                } header: {
                    Text("负债结构")
                } footer: {
                    Text("含信用卡欠款、贷款负债与借入应付等负余额账户，明细加总等于总负债。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
            .task(id: overviewTaskID) {
                guard isActiveTab else { return }
                let key = overviewKey
                if snapBox.value == nil {
                    snapBox.value = makeSnapshot()
                    cachedKey = key
                } else if cachedKey != key {
                    snapBox.value = makeSnapshot()
                    cachedKey = key
                }
            }
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: - 趋势

    private var history: [NetWorthPoint] { snap.history }

    private var latestDelta: Int64? {
        guard history.count >= 2, let last = history.last else { return nil }
        return last.netWorthMinor - history[history.count - 2].netWorthMinor
    }

    private func deltaText(_ delta: Int64) -> String {
        let prefix = delta >= 0 ? "+" : "-"
        return prefix + Money.format(abs(delta)) + " 较上月"
    }

    private func monthLabel(_ point: NetWorthPoint) -> String {
        String(point.id.suffix(2)) + "月"
    }

    private func shortYuan(_ yuan: Double) -> String {
        if abs(yuan) >= 10_000 { return String(format: "%.1f万", yuan / 10_000) }
        return String(format: "%.0f", yuan)
    }

    private func summary(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(Theme.Fonts.amountS)
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func row(_ account: Account, ratioBase: Int64) -> some View {
        let signed = balance(account)
        let value = Money.absMinor(signed)
        let isNegative = signed < 0
        let ratio = ratioBase > 0 ? Double(value) / Double(ratioBase) : 0

        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                AccountMarkView(account: account, size: 20)
                Text(account.name).font(.subheadline)
                Spacer()
                Text(Money.format(value))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(isNegative ? Theme.warning : .primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.secondarySystemBackground))
                    Capsule()
                        .fill(isNegative ? Theme.warning : Theme.accent)
                        .frame(width: max(2, geo.size.width * ratio))
                }
            }
            .frame(height: 4)
            HStack {
                Text(account.typeSubtitle ?? "占比")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(String(format: "%.0f%%", ratio * 100))
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 3)
    }
}
