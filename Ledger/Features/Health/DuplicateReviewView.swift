import SwiftUI
import SwiftData

/// 重复记录复核：同一天、同金额、同账户、同备注的流水，逐组确认或忽略。
///
/// 重新计算分组只在「流水条数变化 / 忽略列表变化」时做一次，不在每次 body 里重算；
/// 跳转用 `NavigationLink(value:)` + `navigationDestination`，不再用闭包式 `NavigationLink`。
/// 1.0.287 用户实测：点进重复条目后整机卡死（要杀掉重开），怀疑就是 body 里反复重算分组 + 闭包式跳转叠加所致。
struct DuplicateReviewView: View {
    @Query(filter: #Predicate<Txn> { $0.deletedAt == nil }, sort: \Txn.occurredAt, order: .reverse)
    private var txns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]

    @AppStorage("health.ignoredDuplicates") private var ignoredRaw: String = ""

    @State private var groups: [Group] = []

    struct Group: Identifiable {
        let key: String
        let items: [Txn]
        var id: String { key }
    }

    /// 每组最多展开这么多条，剩下的只显示数量——重复组可能有几十条，全渲染没有意义。
    private static let itemsPerGroup = 12

    var body: some View {
        List {
            if groups.isEmpty {
                Section {
                    Label("没有待确认的重复记录", systemImage: "checkmark.seal")
                        .foregroundStyle(Theme.income)
                }
            }

            ForEach(groups) { group in
                Section {
                    ForEach(group.items.prefix(Self.itemsPerGroup), id: \.id) { txn in
                        NavigationLink(value: txn.id) {
                            row(txn)
                        }
                    }

                    if group.items.count > Self.itemsPerGroup {
                        Text("另有 \(group.items.count - Self.itemsPerGroup) 笔同组记录")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        ignore(group.key)
                    } label: {
                        Label("这些不是重复", systemImage: "hand.thumbsup")
                            .font(.subheadline)
                    }
                } header: {
                    Text("\(group.items.count) 笔金额与日期相同")
                }
            }
        }
        .ledgerTabBarClearance()
        .navigationTitle("重复记录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: UUID.self) { id in
            if let txn = txns.first(where: { $0.id == id }) {
                TxnDetailView(txn: txn)
            } else {
                ContentUnavailableView("记录已删除", systemImage: "trash")
            }
        }
        .task(id: txns.count) { recompute() }
        .onChange(of: ignoredRaw) { _, _ in recompute() }
    }

    private func row(_ txn: Txn) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(txn.note?.isEmpty == false
                     ? (txn.note ?? "")
                     : (categories.first { $0.id == txn.categoryId }?.name ?? "未分类"))
                    .font(.subheadline)
                    .lineLimit(1)
                Text("\(DateFormatter.ledgerShort.string(from: txn.occurredAt)) · \(accounts.first { $0.id == txn.accountId }?.displayName ?? "—")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Money.format(Money.absMinor(txn.amountMinor)))
                .font(.subheadline)
                .monospacedDigit()
        }
    }

    private func recompute() {
        let ignored = Set(ignoredRaw.split(separator: "|").map(String.init))
        var buckets: [String: [Txn]] = [:]
        for txn in txns {
            let day = AppCalendar.startOfDay(txn.occurredAt).timeIntervalSince1970
            let key = "\(Int(day))|\(txn.typeRaw)|\(txn.amountMinor)|\(txn.accountId.uuidString)|\(txn.counterAccountId?.uuidString ?? "")|\(txn.note ?? "")"
            buckets[key, default: []].append(txn)
        }
        groups = buckets
            .filter { $0.value.count > 1 && !ignored.contains($0.key) }
            .map { Group(key: $0.key, items: $0.value.sorted { $0.occurredAt < $1.occurredAt }) }
            .sorted { $0.items[0].occurredAt > $1.items[0].occurredAt }
    }

    private func ignore(_ key: String) {
        var set = Set(ignoredRaw.split(separator: "|").map(String.init))
        set.insert(key)
        ignoredRaw = set.joined(separator: "|")
        Haptics.success()
    }
}
