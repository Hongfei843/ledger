import SwiftUI
import SwiftData

/// 重复记录复核：同一天、同金额、同账户、同备注的流水，逐组确认或忽略。
///
/// 设计取舍（1.0.301 重写，针对「点进重复记录整机卡死」）：
/// - 分组只在 `task` 里算一次，body 里不重算；
/// - **不再用 `NavigationLink`**：这个页面是被 `DataHealthView` push 进来的，
///   再在页面内注册 `navigationDestination` 并且每行一个 value 链接，
///   在真机上出现过整机卡死（1.0.287 / 1.0.296 两次复现）。改成点行开一个轻量 sheet；
/// - 组数、每组条数都设上限，避免几百组一起渲染。
struct DuplicateReviewView: View {
    @Query(filter: #Predicate<Txn> { $0.deletedAt == nil }, sort: \Txn.occurredAt, order: .reverse)
    private var txns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]

    @AppStorage("health.ignoredDuplicates") private var ignoredRaw: String = ""

    @State private var groups: [Group] = []
    @State private var previewed: Txn?

    struct Group: Identifiable {
        let key: String
        let items: [Txn]
        var id: String { key }
    }

    /// 一组最多列这么多条；重复组可能有几十条，全渲染没有意义。
    private static let itemsPerGroup = 6
    /// 最多列这么多组；剩下的给出总数，避免 List 一次建太多 Section。
    private static let groupsShown = 12

    var body: some View {
        List {
            if groups.isEmpty {
                Section {
                    Label("没有待确认的重复记录", systemImage: "checkmark.seal")
                        .foregroundStyle(Theme.income)
                }
            }

            ForEach(groups.prefix(Self.groupsShown)) { group in
                Section {
                    ForEach(group.items.prefix(Self.itemsPerGroup), id: \.id) { txn in
                        Button {
                            previewed = txn
                        } label: {
                            row(txn)
                        }
                        .buttonStyle(.plain)
                    }

                    if group.items.count > Self.itemsPerGroup {
                        Text("另有 \(group.items.count - Self.itemsPerGroup) 笔同组记录（去明细按日期核对）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        ignore(group.key)
                    } label: {
                        Label("这些不是重复", systemImage: "hand.thumbsup")
                            .font(.subheadline)
                            .foregroundStyle(Theme.accent)
                    }
                } header: {
                    Text("\(group.items.count) 笔金额与日期相同")
                }
            }

            if ignoredCount > 0 {
                Section {
                    Button {
                        ignoredRaw = ""
                        Haptics.success()
                    } label: {
                        Label("恢复全部忽略的 \(ignoredCount) 组", systemImage: "arrow.uturn.backward")
                            .font(.subheadline)
                    }
                } footer: {
                    Text("忽略过的组合不会再出现在这里，恢复后重新按同日期同金额同备注分组。")
                        .font(.caption2)
                }
            }

            if groups.count > Self.groupsShown {
                Section {
                    Text("还有 \(groups.count - Self.groupsShown) 组重复记录，处理后会自动往前排")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .ledgerTabBarClearance()
        .navigationTitle("重复记录")
        .navigationBarTitleDisplayMode(.inline)
        .task { recompute() }
        .onChange(of: ignoredRaw) { _, _ in recompute() }
        .onChange(of: txns.count) { _, _ in recompute() }
        .sheet(item: $previewed) { txn in
            DuplicateRowSheet(
                txn: txn,
                accountName: accountName(txn),
                onDelete: { remove(txn) }
            )
            .tint(Theme.accent)
            .presentationDetents([.medium, .large])
        }
    }

    private func row(_ txn: Txn) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(txn))
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(DateFormatter.ledgerShort.string(from: txn.occurredAt)) · \(accountName(txn))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(Money.format(Money.absMinor(txn.amountMinor)))
                .font(.subheadline)
                .monospacedDigit()
        }
    }

    private func title(_ txn: Txn) -> String {
        if let note = txn.note, !note.isEmpty { return note }
        return categories.first { $0.id == txn.categoryId }?.name ?? "未分类"
    }

    private func accountName(_ txn: Txn) -> String {
        accounts.first { $0.id == txn.accountId }?.displayName ?? "—"
    }

    private var ignoredCount: Int {
        ignoredKeys.count
    }

    private var ignoredKeys: Set<String> {
        DuplicateIgnoreStore.keys(from: ignoredRaw)
    }

    private func recompute() {
        let ignored = DuplicateIgnoreStore.keys(from: ignoredRaw)
        var buckets: [String: [Txn]] = [:]
        for txn in txns {
            let day = AppCalendar.startOfDay(txn.occurredAt).timeIntervalSince1970
            let key = "\(Int(day))|\(txn.typeRaw)|\(txn.amountMinor)|\(txn.accountId.uuidString)|\(txn.counterAccountId?.uuidString ?? "")|\(txn.note ?? "")"
            buckets[key, default: []].append(txn)
        }
        groups = buckets
            .filter { $0.value.count > 1 && !ignored.contains($0.key) }
            .map { Group(key: $0.key, items: $0.value.sorted { $0.occurredAt < $1.occurredAt }) }
            .filter { !$0.items.isEmpty }
            .sorted { ($0.items.first?.occurredAt ?? .distantPast) > ($1.items.first?.occurredAt ?? .distantPast) }
    }

    /// 删除一条后的局部更新：不重算全表，避免几十组重新分组造成卡顿。
    private func remove(_ txn: Txn) {
        var updated: [Group] = []
        for var group in groups {
            group = Group(key: group.key, items: group.items.filter { $0.id != txn.id })
            if group.items.count > 1 { updated.append(group) }
        }
        groups = updated
    }

    private func ignore(_ key: String) {
        ignoredRaw = DuplicateIgnoreStore.adding(key, to: ignoredRaw)
        Haptics.success()
    }
}

/// 单条重复记录的轻量详情：只读 + 删除，不进入完整详情页（避免再次踩到卡死）。
private struct DuplicateRowSheet: View {
    let txn: Txn
    let accountName: String
    /// 删除成功后回调父视图做局部刷新，避免整页重算。
    let onDelete: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var showingDetail = false

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("日期") {
                    Text(DateFormatter.ledgerShort.string(from: txn.occurredAt))
                }
                LabeledContent("金额") {
                    Text(Money.format(txn.amountMinor))
                        .monospacedDigit()
                }
                LabeledContent("账户") { Text(accountName) }
                if let note = txn.note, !note.isEmpty {
                    LabeledContent("备注") { Text(note) }
                }
                Section {
                    Button {
                        showingDetail = true
                    } label: {
                        Label("编辑这条记录", systemImage: "square.and.pencil")
                            .foregroundStyle(Theme.accent)
                    }

                    Button(role: .destructive) {
                        txn.deletedAt = Date()
                        txn.updatedAt = Date()
                        PersistenceGuard.save(context, "删除重复记录")
                        if let accounts = BalanceService.fetchAllAccounts(context),
                           let txns = BalanceService.fetchAllTransactions(context) {
                            BalanceService.refreshAll(accounts: accounts, transactions: txns)
                        }
                        Haptics.success()
                        onDelete()
                        dismiss()
                    } label: {
                        Label("删除这条记录", systemImage: "trash")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .navigationTitle("重复记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
            .tint(Theme.accent)
            .sheet(isPresented: $showingDetail) {
                NavigationStack {
                    TxnDetailView(txn: txn)
                }
                .tint(Theme.accent)
            }
        }
    }
}
