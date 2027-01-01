import SwiftUI
import SwiftData

/// 对账页：一屏看到所有账户的「账面 vs 实际」，填完一起校准。
/// 目的：把对账从「散落在各账户详情里」变成一个可完成的任务。
struct ReconciliationView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var inputs: [UUID: String] = [:]
    @State private var message: String?
    @State private var undoSnapshot: ReconciliationUndo?
    @State private var undoTimer: Task<Void, Never>?

    private struct ReconciliationUndo {
        let txnIds: [UUID]
        let priorReconciled: [UUID: Date?]
        let runId: UUID?
        let message: String
    }

    @Query(sort: \ReconciliationRun.createdAt, order: .reverse) private var runs: [ReconciliationRun]

    private var liveAccounts: [Account] {
        accounts
            .filter {
                $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                    && $0.type != .receivable && $0.type != .payable
                    && BookScope.matches($0.bookId, raw: currentBookRaw)
            }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var liveTxns: [Txn] {
        allTxns.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    private var assets: [Account] { liveAccounts.filter { !$0.type.isLiability } }
    private var liabilities: [Account] { liveAccounts.filter { $0.type.isLiability } }

    private var recentRuns: [ReconciliationRun] {
        runs.filter { BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    private var pendingCount: Int {
        liveAccounts.filter { account in
            guard let text = inputs[account.id] else { return false }
            return Money.parse(text) != nil
        }.count
    }

    private var staleCount: Int {
        let threshold = AppCalendar.gregorian.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        return liveAccounts.filter { ($0.lastReconciledAt ?? .distantPast) < threshold }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("对账", mode: .push)
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("未对账账户")
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                            Text("\(staleCount) 个")
                                .font(.headline)
                                .foregroundStyle(staleCount > 0 ? Theme.warning : Theme.income)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("已填写")
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                            Text("\(pendingCount) 个")
                                .font(.headline)
                        }
                    }
                } footer: {
                    Text("超过 30 天没对账的账户会计入上方。填了实际余额才会参与校准。")
                }

                section(title: "资产", accounts: assets)
                section(title: "负债", accounts: liabilities)

                Section {
                    Button {
                        applyAll()
                    } label: {
                        Text("保存并校准（\(pendingCount) 个）")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(pendingCount == 0)
                    .foregroundStyle(pendingCount == 0 ? Theme.textTertiary : .white)
                    .listRowBackground(pendingCount == 0 ? Theme.subtleBackground : Theme.accentSolid)

                    if let message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.income)
                    }
                }

                if !recentRuns.isEmpty {
                    Section {
                        ForEach(recentRuns.prefix(5), id: \.id) { run in
                            HStack {
                                Text(DateFormatter.ledgerDateTime.string(from: run.createdAt))
                                    .font(.subheadline)
                                Spacer()
                                if run.diffCount == 0 {
                                    Text("全部一致")
                                        .font(.caption)
                                        .foregroundStyle(Theme.income)
                                } else {
                                    Text("\(run.diffCount) 处差异 · \(Money.format(run.totalDiffMinor))")
                                        .font(.caption)
                                        .foregroundStyle(Theme.warning)
                                }
                            }
                        }
                    } header: {
                        Text("最近对账")
                    } footer: {
                        Text("每次保存校准都会留一条记录，方便回头查「这个月账到底差了多少」。")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
            .safeAreaInset(edge: .bottom) {
                if let undoSnapshot {
                    HStack(spacing: Theme.Spacing.m) {
                        Text(undoSnapshot.message)
                            .font(Theme.Fonts.smallStrong)
                            .lineLimit(2)
                        Spacer(minLength: Theme.Spacing.s)
                        Button("撤销") { undoReconciliation() }
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.accent)
                            .frame(minWidth: 52, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.vertical, Theme.Spacing.s)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .strokeBorder(Theme.divider, lineWidth: 0.5)
                    )
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.bottom, Theme.Spacing.s)
                }
            }
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear { undoTimer?.cancel() }
    }

    private func section(title: String, accounts: [Account]) -> some View {
        Section(title) {
            if accounts.isEmpty {
                Text("还没有可对账账户 · 先到资产页新建账户").font(Theme.Fonts.footnote).foregroundStyle(Theme.textSecondary)
            }
            ForEach(accounts, id: \.id) { account in
                row(account)
            }
        }
    }

    private func row(_ account: Account) -> some View {
        let current = BalanceService.balance(
            of: account,
            transactions: liveTxns,
            openingBalanceMinor: account.openingBalanceMinor
        )
        let actualInput = inputs[account.id].flatMap { Money.parse($0) }
        let actual = actualInput.map { BalanceService.signedBalance(fromActualInput: $0, accountType: account.type) }
        let delta = actual.map { $0 - current }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                // 对账页原本用 emoji 当账户图标，和资产页的线条图标/品牌色不是一套。
                AccountMarkView(account: account, size: 26)
                Text(account.name).font(.subheadline)
                Spacer()
                Text(Money.format(current))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: Theme.Spacing.s) {
                TextField(account.type.isLiability ? "实际欠款" : "实际余额", text: binding(for: account.id))
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Theme.controlBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .strokeBorder(Theme.divider, lineWidth: 0.5)
                    )

                if let delta {
                    Text(delta == 0 ? "一致" : Money.format(delta, showSign: true))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(delta == 0 ? Theme.income : Theme.warning)
                        .frame(width: 90, alignment: .trailing)
                }
            }
            Text(reconcileHint(account))
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.vertical, 2)
    }

    private func reconcileHint(_ account: Account) -> String {
        let base = account.lastReconciledAt.map {
            "上次对账 \(DateFormatter.ledgerShort.string(from: $0))"
        } ?? "从未对账"
        return account.type.isLiability ? "\(base) · 填全部欠款，溢缴填负数" : base
    }

    private func binding(for id: UUID) -> Binding<String> {
        Binding(
            get: { inputs[id] ?? "" },
            set: { inputs[id] = $0 }
        )
    }

    private func applyAll() {
        var adjusted = 0
        var diffTotal: Int64 = 0
        var checkedCount = 0
        var createdTxnIds: [UUID] = []
        var priorReconciled: [UUID: Date?] = [:]
        let now = Date()

        for account in liveAccounts {
            guard let text = inputs[account.id], let actualInput = Money.parse(text) else { continue }
            let actual = BalanceService.signedBalance(fromActualInput: actualInput, accountType: account.type)
            checkedCount += 1
            let current = BalanceService.balance(
                of: account,
                transactions: liveTxns,
                openingBalanceMinor: account.openingBalanceMinor
            )
            let delta = actual - current
            priorReconciled[account.id] = account.lastReconciledAt
            if delta != 0 {
                let txn = Txn(
                    bookId: account.bookId,
                    type: .adjustment,
                    amountMinor: delta,
                    accountId: account.id,
                    note: "对账校准"
                )
                context.insert(txn)
                createdTxnIds.append(txn.id)
                adjusted += 1
                diffTotal += Money.absMinor(delta)
            }
            account.lastReconciledAt = now
            account.updatedAt = now
        }

        var runId: UUID?
        if checkedCount > 0 {
            let bookId = liveAccounts.first?.bookId ?? UUID()
            let run = ReconciliationRun(
                bookId: bookId,
                accountCount: checkedCount,
                diffCount: adjusted,
                totalDiffMinor: diffTotal
            )
            context.insert(run)
            runId = run.id
        }

        guard PersistenceGuard.save(context, "保存对账结果") else {
            message = "保存失败，已保留填写内容"
            return
        }

        guard let all = BalanceService.fetchAllTransactions(context),
              let accounts = BalanceService.fetchAllAccounts(context) else {
            message = "已保存，但刷新余额失败，请重新进入对账页"
            return
        }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        guard PersistenceGuard.save(context, "刷新对账后余额") else {
            message = "余额刷新失败，请重新进入对账页"
            return
        }

        inputs = [:]
        let summary = adjusted == 0 ? "账面与实际全部一致，对账时间已更新" : "已校准 \(adjusted) 个账户"
        message = summary
        Haptics.success()

        if checkedCount > 0 {
            undoSnapshot = ReconciliationUndo(
                txnIds: createdTxnIds,
                priorReconciled: priorReconciled,
                runId: runId,
                message: "\(summary)，5 秒内可撤销"
            )
            undoTimer?.cancel()
            undoTimer = Task {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                await MainActor.run { undoSnapshot = nil }
            }
        }
    }

    /// 5 秒内撤销本次对账：软删校准流水、恢复对账时间、移除本次历史记录。
    private func undoReconciliation() {
        guard let snapshot = undoSnapshot else { return }
        undoTimer?.cancel()
        let now = Date()

        if !snapshot.txnIds.isEmpty,
           let all = BalanceService.fetchAllTransactions(context) {
            let ids = Set(snapshot.txnIds)
            for txn in all where ids.contains(txn.id) {
                txn.deletedAt = now
                txn.updatedAt = now
            }
        }
        for account in liveAccounts {
            if let prior = snapshot.priorReconciled[account.id] {
                account.lastReconciledAt = prior
                account.updatedAt = now
            }
        }
        if let runId = snapshot.runId, let allRuns = try? context.fetch(FetchDescriptor<ReconciliationRun>()) {
            for run in allRuns where run.id == runId {
                context.delete(run)
            }
        }
        guard PersistenceGuard.save(context, "撤销对账校准") else {
            undoSnapshot = nil
            message = "撤销失败，校准结果仍然保留"
            return
        }
        if let all = BalanceService.fetchAllTransactions(context),
           let accounts = BalanceService.fetchAllAccounts(context) {
            BalanceService.refreshAll(accounts: accounts, transactions: all)
            _ = PersistenceGuard.save(context, "撤销对账后刷新余额")
        }
        undoSnapshot = nil
        inputs = [:]
        message = "已撤销本次对账校准"
        Haptics.selection()
    }
}
