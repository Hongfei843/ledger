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
    @State private var hardDeleteId: UUID?
    @State private var showHardDeleteConfirm = false
    @State private var message: String?

    private var trashed: [Txn] {
        TrashService.trashed(allTxns.filter { BookScope.matches($0.bookId, raw: currentBookRaw) })
    }

    private var categoriesById: [UUID: Category] {
        Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("回收站", mode: .push)
            ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(Theme.accent)
                    Text("删除的流水会在这里保留 30 天，随时可以恢复；超过 30 天自动清理。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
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
                                LedgerHairline().padding(.leading, Theme.Spacing.m)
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
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(Theme.pageBackground)
            .contentMargins(.bottom, Theme.Layout.tabBarClearance, for: .scrollContent)
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .alert("清空回收站？", isPresented: $showEmptyConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { emptyTrash() }
        } message: {
            Text("会永久删除这 \(trashed.count) 笔流水，无法恢复。")
        }
        .alert("彻底删除这笔流水？", isPresented: $showHardDeleteConfirm) {
            Button("取消", role: .cancel) { hardDeleteId = nil }
            Button("彻底删除", role: .destructive) {
                if let id = hardDeleteId { deletePermanently([id]) }
                hardDeleteId = nil
            }
        } message: {
            Text("删除后无法恢复；挂在它上面的退款流水会一并清理。")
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
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Text("删除于 \(BrainCardEngine.dayText(deletedAt)) · 还剩 \(days) 天")
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text((isIncome ? "+" : "−") + Money.format(txn.amountMinor))
                    .font(Theme.Fonts.amountM)
                    .monospacedDigit()
                    .foregroundStyle(isIncome ? Theme.income : Color.primary)
                HStack(spacing: 0) {
                    Button {
                        Haptics.tap()
                        if CaptureWriter.restore(txnId: txn.id, context: context, accounts: accounts) {
                            message = "已恢复：\(category?.name ?? "流水") \(Money.format(txn.amountMinor))"
                        } else {
                            Haptics.warning()
                            message = "恢复没有成功，请稍后重试。"
                        }
                    } label: {
                        Text("恢复")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        Haptics.tap()
                        hardDeleteId = txn.id
                        showHardDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("彻底删除")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func emptyTrash() {
        let ids = Set(trashed.map(\.id))
        let count = TrashService.deletePermanently(ids, context: context)
        if count > 0 || ids.isEmpty {
            Haptics.success()
            message = "回收站已清空。"
        } else {
            Haptics.warning()
            message = "清空没有成功，请稍后重试。"
        }
    }

    private func deletePermanently(_ ids: Set<UUID>) {
        if TrashService.deletePermanently(ids, context: context) > 0 {
            Haptics.success()
            message = "已彻底删除。"
        } else {
            Haptics.warning()
            message = "删除没有成功，请稍后重试。"
        }
    }
}
