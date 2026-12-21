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
        let assets = accounts
            .filter { !$0.type.isLiability && $0.includeInNetWorth && !$0.isSystem }
            .sorted { (balances[$0.id] ?? 0) > (balances[$1.id] ?? 0) }
        let liabilities = accounts
            .filter { $0.type.isLiability && $0.type != .loan && $0.includeInNetWorth && !$0.isSystem }
            .sorted { (balances[$0.id] ?? 0) < (balances[$1.id] ?? 0) }
        let total = BalanceService.totals(accounts: accounts, transactions: txns, bookId: BookScope.currentId)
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
        let txnStamp = allTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let accountStamp = accounts.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(currentBookRaw)|\(allTxns.count)|\(txnStamp)|\(accounts.count)|\(accountStamp)"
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
        List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text("净资产")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
                                .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("净资产趋势")
            } footer: {
                Text("按每个月最后一天重算余额，当前月份截止今天；贷款账户不重复计入。")
            }

            Section("资产结构") {
                if assetAccounts.isEmpty {
                    Text("还没有资产账户 · 到「资产」页右上角 + 新建").font(Theme.Fonts.footnote).foregroundStyle(Theme.textSecondary)
                }
                ForEach(assetAccounts, id: \.id) { account in
                    row(account, ratioBase: totalAssets)
                }
            }

            Section("负债结构") {
                if liabilityAccounts.isEmpty {
                    Text("还没有负债账户 · 到「资产」页右上角 + 新建").font(Theme.Fonts.footnote).foregroundStyle(Theme.textSecondary)
                }
                ForEach(liabilityAccounts, id: \.id) { account in
                    row(account, ratioBase: totalLiabilities)
                }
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
        .navigationTitle("资产总览")
        .navigationBarTitleDisplayMode(.inline)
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
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(Theme.Fonts.amountS)
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private func row(_ account: Account, ratioBase: Int64) -> some View {
        let value = Money.absMinor(balance(account))
        let ratio = ratioBase > 0 ? Double(value) / Double(ratioBase) : 0

        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                AccountMarkView(account: account, size: 20)
                Text(account.name).font(.subheadline)
                Spacer()
                Text(Money.format(value))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(account.type.isLiability ? Theme.warning : .primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.secondarySystemBackground))
                    Capsule()
                        .fill(account.type.isLiability ? Theme.warning : Theme.accent)
                        .frame(width: max(2, geo.size.width * ratio))
                }
            }
            .frame(height: 4)
            HStack {
                Text(account.typeSubtitle ?? "占比")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", ratio * 100))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 3)
    }
}
