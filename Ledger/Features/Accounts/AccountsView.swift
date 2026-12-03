import SwiftUI
import SwiftData

struct AccountsView: View {
    @Environment(\.modelContext) private var context
    @Query private var accounts: [Account]
    @Query private var txns: [Txn]
    @AppStorage(BookScope.key) private var currentBookRaw = ""
    @State private var showAdd = false
    @State private var editingAccount: Account?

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
        List {
            Section("资产") {
                let items = activeAccounts.filter { !$0.type.isLiability }
                if items.isEmpty {
                    Text("暂无").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.id) { account in
                    NavigationLink {
                        AccountDetailView(account: account)
                    } label: {
                        row(account)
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
                    Text("暂无").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.id) { account in
                    NavigationLink {
                        AccountDetailView(account: account)
                    } label: {
                        row(account)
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
                                        .foregroundStyle(.secondary)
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
        .ledgerTabBarClearance()
        .navigationTitle("账户")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus").toolbarCapsuleLabel()
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            AccountEditView(account: nil)
        }
        .sheet(item: $editingAccount) { account in
            AccountEditView(account: account)
        }
    }

    private func row(_ account: Account) -> some View {
        let balance = BalanceService.balance(
            of: account,
            transactions: liveTxns,
            openingBalanceMinor: account.openingBalanceMinor
        )
        return HStack(spacing: Theme.Spacing.m) {
            AccountMarkView(account: account, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .lineLimit(1)
                // 名字和类型经常同名（「现金」「信用卡」），副标题只在两者不同时出现；
                // 统一走 Account.typeSubtitle，避免各页面各写一遍判断。
                if let subtitle = account.typeSubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            // 余额一律显示内部符号：负债为负、资产为正，与净资产口径一致。
            Text(Money.format(balance))
                .monospacedDigit()
                .foregroundStyle(balance < 0 ? Theme.danger : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}
