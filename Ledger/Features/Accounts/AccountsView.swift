import SwiftUI
import SwiftData

struct AccountsView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query private var txns: [Txn]
    @AppStorage(BookScope.key) private var currentBookRaw = ""
    @State private var showAdd = false
    @State private var editingAccount: Account?
    @State private var showBatchSetup = false

    private var activeAccounts: [Account] {
        accounts
            .filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var archivedAccounts: [Account] {
        accounts
            .filter { $0.deletedAt == nil && $0.isArchived && !$0.isSystem && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var liveTxns: [Txn] {
        txns.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("管理账户", mode: .push) {
                LedgerIconButton(systemName: "plus", label: "新建账户") { showAdd = true }
            }

            List {
                Section {
                    Button {
                        showBatchSetup = true
                    } label: {
                        HStack(spacing: Theme.Spacing.m) {
                            LedgerIconTile(symbol: "waveform.badge.plus", tint: Theme.accent, size: 38)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("批量语音 / 文字建账与校准")
                                    .font(Theme.Fonts.rowTitleStrong)
                                    .foregroundStyle(.primary)
                                Text("一次说多张卡与余额；新建记期初、校准记调整，不虚增收入")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: Theme.Spacing.s)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("accounts.batchAdd")
                }

                Section("资产") {
                    let items = activeAccounts.filter { !$0.type.isLiability }
                    if items.isEmpty {
                        LedgerEmptyRow(text: "还没有账户，点右上角 + 新建第一个账户", symbol: "tray")
                    }
                    ForEach(items, id: \.id) { account in
                        NavigationLink {
                            AccountDetailView(account: account)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            row(account, monthDelta: monthDeltas[account.id] ?? 0)
                        }
                        .swipeActions(edge: .trailing) {
                            Button {
                                editingAccount = account
                            } label: {
                                Text("编辑")
                            }
                            .tint(Theme.accent)
                        }
                    }
                }

                Section("负债") {
                    let items = activeAccounts.filter { $0.type.isLiability }
                    if items.isEmpty {
                        LedgerEmptyRow(text: "还没有负债账户，点右上角 + 新建信用卡或贷款", symbol: "creditcard")
                    }
                    ForEach(items, id: \.id) { account in
                        NavigationLink {
                            AccountDetailView(account: account)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            row(account, monthDelta: monthDeltas[account.id] ?? 0)
                        }
                        .swipeActions(edge: .trailing) {
                            Button {
                                editingAccount = account
                            } label: {
                                Text("编辑")
                            }
                            .tint(Theme.accent)
                        }
                    }
                }

                if !archivedAccounts.isEmpty {
                    Section("已归档") {
                        ForEach(archivedAccounts, id: \.id) { account in
                            Button {
                                editingAccount = account
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.displayName).foregroundStyle(.primary)
                                        Text("已隐藏 · 点此可恢复")
                                            .font(.caption2)
                                            .foregroundStyle(Theme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.uturn.backward")
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .ledgerListMargins()
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showAdd) {
            AccountEditView(account: nil)
        }
        .sheet(item: $editingAccount) { account in
            AccountEditView(account: account)
        }
        .sheet(isPresented: $showBatchSetup) {
            AccountBatchSetupSheet()
        }
    }

    /// 本月净变动：一次遍历算完，body 重算时才跑，不在每行里扫全表。
    private var monthDeltas: [UUID: Int64] {
        guard let month = AppCalendar.gregorian.dateInterval(of: .month, for: Date()) else { return [:] }
        var deltas: [UUID: Int64] = [:]
        for txn in liveTxns where month.contains(txn.occurredAt) {
            switch txn.type {
            case .expense:
                deltas[txn.accountId, default: 0] -= txn.amountMinor
            case .income:
                deltas[txn.accountId, default: 0] += txn.amountMinor
            case .transfer:
                deltas[txn.accountId, default: 0] -= txn.amountMinor
                if let counter = txn.counterAccountId {
                    deltas[counter, default: 0] += txn.amountMinor
                }
            default:
                break
            }
        }
        return deltas
    }

    private func signedDelta(_ minor: Int64) -> String {
        Money.format(minor, showSign: true)
    }

    private func row(_ account: Account, monthDelta: Int64) -> some View {
        let balance = BalanceService.balance(
            of: account,
            transactions: liveTxns,
            openingBalanceMinor: account.openingBalanceMinor
        )
        return HStack(spacing: Theme.Spacing.m) {
            AccountMarkView(account: account, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(Theme.Fonts.rowTitle)
                    .lineLimit(1)
                // 名字和类型经常同名（「现金」「信用卡」），副标题只在两者不同时出现；
                // 统一走 Account.typeSubtitle，避免各页面各写一遍判断。
                if let subtitle = account.typeSubtitle {
                    Text(monthDelta == 0 ? subtitle : subtitle + " · 本月 " + signedDelta(monthDelta))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    // 副标题为空（账户名就是类型名）时也要显示一行「本月」，
                    // 否则同一张卡里有的行两行、有的行一行，滚动时右边金额会跳。
                    Text("本月 " + signedDelta(monthDelta))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            // 余额一律显示内部符号：负债为负、资产为正，与净资产口径一致。
            Text(Money.format(balance))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}
