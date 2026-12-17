import SwiftUI
import SwiftData

/// 回收站：删除的流水保留 30 天，可逐笔恢复；超期在启动时自动清理。
struct TrashView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var showEmptyConfirm = false
    @State private var message: String?

    private var trashed: [Txn] {
        TrashService.trashed(allTxns.filter { BookScope.matches($0.bookId, raw: currentBookRaw) })
    }

    private var categoriesById: [UUID: Category] {
        Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(Theme.accent)
                    Text("删除的流水会在这里保留 30 天，随时可以恢复；超过 30 天自动清理。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(.secondary)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

                if trashed.isEmpty {
                    PremiumEmptyState(
                        systemImage: "trash",
                        title: "回收站是空的",
                        message: "误删的流水会先来到这里，30 天内都能一键恢复。",
                        actionTitle: "返回上一页",
                        action: { dismiss() }
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(trashed.enumerated()), id: \.element.id) { index, txn in
                            trashRow(txn)
                            if index < trashed.count - 1 {
                                Divider().padding(.leading, Theme.Spacing.m)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.m)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))

                    Button {
                        showEmptyConfirm = true
                    } label: {
                        Text("清空回收站（\(trashed.count) 笔）")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.danger)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 48)
                    }
                    .buttonStyle(.plain)
                }

                if let message {
                    Text(message)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, Theme.Spacing.xxl)
        }
        .background(Theme.pageBackground)
        .navigationTitle("回收站")
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.bottom, Theme.Layout.tabBarClearance, for: .scrollContent)
        .alert("清空回收站？", isPresented: $showEmptyConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { emptyTrash() }
        } message: {
            Text("会永久删除这 \(trashed.count) 笔流水，无法恢复。")
        }
    }

    private func trashRow(_ txn: Txn) -> some View {
        let category = txn.categoryId.flatMap { categoriesById[$0] }
        let deletedAt = txn.deletedAt ?? Date()
        let days = TrashService.daysRemaining(deletedAt: deletedAt)
        let isIncome = txn.type == .income
        return HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(category?.name ?? (isIncome ? "收入" : "未分类"))
                    .font(.system(size: 14, weight: .medium))
                Text([txn.payee, txn.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Theme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("删除于 \(BrainCardEngine.dayText(deletedAt)) · 还剩 \(days) 天")
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text((isIncome ? "+" : "−") + Money.format(txn.amountMinor))
                    .font(Theme.Fonts.amountM)
                    .monospacedDigit()
                    .foregroundStyle(isIncome ? Theme.income : Color.primary)
                Button {
                    Haptics.tap()
                    if CaptureWriter.restore(txnId: txn.id, context: context, accounts: accounts) {
                        message = "已恢复：\(category?.name ?? "流水") \(Money.format(txn.amountMinor))"
                    }
                } label: {
                    Text("恢复")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    private func emptyTrash() {
        for txn in trashed {
            context.delete(txn)
        }
        _ = PersistenceGuard.save(context, "清空回收站")
        Haptics.success()
        message = "回收站已清空。"
    }
}