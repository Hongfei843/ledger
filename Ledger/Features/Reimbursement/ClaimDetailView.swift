import SwiftUI
import SwiftData

struct ClaimDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let claim: Claim

    @Environment(\.modelContext) private var context
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var categories: [Category]
    @Query private var accounts: [Account]

    @State private var showReceive = false
    @State private var receiveText = ""
    @State private var receiveAccountId: UUID?
    @State private var saveError: String?
    @State private var showSubmitConfirm = false
    @State private var showCloseConfirm = false
    @State private var reminderScheduled = false
    @State private var showReminderHint = false

    private var items: [Txn] {
        allTxns.filter { $0.deletedAt == nil && $0.claimId == claim.id && $0.type == .expense && $0.isReimbursable }
    }

    private var totalMinor: Int64 {
        items.reduce(Int64(0)) { $0 + $1.amountMinor }
    }

    private struct CategoryTotal: Identifiable {
        let id: UUID
        let name: String
        let emoji: String
        let amountMinor: Int64
    }

    private var byCategory: [CategoryTotal] {
        var totals: [UUID: Int64] = [:]
        var unknown: Int64 = 0
        for item in items {
            if let categoryId = item.categoryId {
                totals[categoryId, default: 0] += item.amountMinor
            } else {
                unknown += item.amountMinor
            }
        }
        var result: [CategoryTotal] = totals.map { pair in
            let category = categories.first { $0.id == pair.key }
            return CategoryTotal(
                id: pair.key,
                name: category?.name ?? "未分类",
                emoji: category?.iconEmoji ?? "❓",
                amountMinor: pair.value
            )
        }
        if unknown > 0 {
            result.append(
                CategoryTotal(id: StatsEngine.uncategorizedId, name: "未分类", emoji: "❓", amountMinor: unknown)
            )
        }
        return result.sorted { $0.amountMinor > $1.amountMinor }
    }

    private var receivableAccounts: [Account] {
        AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                && !$0.type.isLiability && $0.bookId == claim.bookId
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(claim.title, mode: .push)
            List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("合计")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                    Text(Money.format(totalMinor))
                        .font(Theme.Fonts.amountXL)
                        .monospacedDigit()
                    Text("\(items.count) 笔 · \(claim.periodMonth) · \(claim.status.displayName)")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.vertical, Theme.Spacing.s)
            }

            Section("按分类小计") {
                if byCategory.isEmpty {
                    Text("暂无条目").foregroundStyle(Theme.textSecondary)
                }
                ForEach(byCategory) { item in
                    HStack {
                        CategoryIconView(emoji: item.emoji, name: item.name, colorHex: "5B7C99", size: 24)
                        Text(item.name)
                        Spacer()
                        Text(Money.format(item.amountMinor)).monospacedDigit()
                    }
                    .font(Theme.Fonts.body)
                }
            }

            Section("条目") {
                if items.isEmpty {
                    LedgerEmptyRow(text: "还没有关联的支出 · 记一笔时勾选「可报销」，会自动挂到当月草稿单", symbol: "tray")
                }
                ForEach(items, id: \.id) { item in
                    NavigationLink {
                        TxnDetailView(txn: item)
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.note?.isEmpty == false ? (item.note ?? "") : (categories.first { $0.id == item.categoryId }?.name ?? "未分类"))
                                    .font(Theme.Fonts.rowTitle)
                                Text(DateFormatter.ledgerShort.string(from: item.occurredAt))
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(Money.format(item.amountMinor)).monospacedDigit()
                        }
                    }
                }
            }

            Section {
                if claim.status == .draft {
                    Button("提交报销") { showSubmitConfirm = true }
                }
                if claim.status == .submitted {
                    Button("登记到账") {
                        receiveText = Money.rawText(totalMinor)
                        receiveAccountId = receivableAccounts.first?.id
                        showReceive = true
                    }
                    Button {
                        guard NotificationService.isEnabled else {
                            showReminderHint = true
                            return
                        }
                        reminderScheduled = ClaimReminderStore.toggle(claimId: claim.id) != nil
                        NotificationService.reschedule(context: context)
                        Haptics.selection()
                    } label: {
                        Label(
                            reminderScheduled ? "取消 3 天后跟进提醒" : "3 天后提醒我跟进",
                            systemImage: reminderScheduled ? "bell.badge.fill" : "bell"
                        )
                    }
                }
                if claim.status == .draft || claim.status == .submitted {
                    Button(role: .destructive) { showCloseConfirm = true } label: {
                        Text("报不掉，关闭该报销单")
                    }
                }
                if claim.status == .reimbursed {
                    LabeledContent("实际到账", value: Money.format(claim.receivedAmountMinor ?? 0))
                    if claim.shortfallMinor > 0 {
                        LabeledContent("差额", value: Money.format(claim.shortfallMinor))
                    }
                }
            }
            }
            .ledgerTabBarClearance()
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog(
            "提交这张报销单？",
            isPresented: $showSubmitConfirm,
            titleVisibility: .visible
        ) {
            Button("提交报销") { submit() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("提交后标记为等待到账，金额与条目仍可核对。")
        }
        .confirmationDialog(
            "关闭这张报销单？",
            isPresented: $showCloseConfirm,
            titleVisibility: .visible
        ) {
            Button("关闭报销单", role: .destructive) { close() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关闭后不再计入待报销；垫付流水仍会保留。")
        }
        .sheet(isPresented: $showReceive) {
            receiveSheet
                .presentationDetents([.medium])
        }
        .alert("保存失败", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(saveError ?? "请稍后重试。")
        }
        .alert("提醒未开启", isPresented: $showReminderHint) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请先到 设置 → 提醒 打开提醒开关，再设置报销跟进。")
        }
        .onAppear {
            reminderScheduled = ClaimReminderStore.isScheduled(claim.id)
        }
    }

    private var receiveSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("登记到账", mode: .sheet, onLeading: { showReceive = false }) {
                    Button("确认") { receive() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(
                            enabled: !(receiveAccountId == nil || (Money.parse(receiveText) ?? 0) <= 0)
                        )
                        .disabled(receiveAccountId == nil || (Money.parse(receiveText) ?? 0) <= 0)
                }
                Form {
                    Section("到账金额") {
                        TextField("0.00", text: $receiveText)
                            .keyboardType(.decimalPad)
                    }
                    Section("到账账户") {
                        Picker("账户", selection: $receiveAccountId) {
                            Text("请选择").tag(UUID?.none)
                            ForEach(receivableAccounts, id: \.id) { account in
                                Text(account.name).tag(UUID?.some(account.id))
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func submit() {
        let previousStatus = claim.status
        let previousSubmittedAt = claim.submittedAt
        withAnimation(Theme.Motion.resolved(Theme.Motion.standard, reduceMotion: reduceMotion)) { claim.status = .submitted }
        claim.submittedAt = Date()
        claim.updatedAt = Date()
        guard PersistenceGuard.save(context, "报销单操作") else { return }
        Haptics.success()
        UndoCenter.shared.offer(message: "已提交报销单") {
            claim.status = previousStatus
            claim.submittedAt = previousSubmittedAt
            claim.updatedAt = Date()
            guard PersistenceGuard.save(context, "撤销提交报销单") else { return }
            NotificationService.reschedule(context: context)
        }
    }

    private func close() {
        let previousStatus = claim.status
        let previousUpdatedAt = claim.updatedAt
        withAnimation(Theme.Motion.resolved(Theme.Motion.standard, reduceMotion: reduceMotion)) { claim.status = .closed }
        claim.updatedAt = Date()
        guard PersistenceGuard.save(context, "报销单操作") else { return }
        NotificationService.reschedule(context: context)
        Haptics.warning()
        UndoCenter.shared.offer(message: "已关闭报销单") {
            claim.status = previousStatus
            claim.updatedAt = previousUpdatedAt
            guard PersistenceGuard.save(context, "撤销关闭报销单") else { return }
            NotificationService.reschedule(context: context)
        }
    }

    private func receive() {
        guard let accountId = receiveAccountId,
              let amount = Money.parse(receiveText), amount > 0 else { return }

        let income = ReimbursementSettlementService.receive(
            claim: claim,
            totalMinor: totalMinor,
            amountMinor: amount,
            accountId: accountId,
            shortfallCategoryId: (categories.first {
                $0.bookId == claim.bookId && $0.name == "其他" && $0.kind == .expense
                    && $0.deletedAt == nil && !$0.isArchived
            } ?? categories.first {
                $0.bookId == claim.bookId && $0.name == "报销差额" && $0.kind == .expense
                    && $0.deletedAt == nil && !$0.isArchived
            } ?? categories.first {
                $0.bookId == claim.bookId && $0.kind == .expense
                    && $0.deletedAt == nil && !$0.isArchived
            })?.id,
            context: context
        )
        income?.categoryId = categories.first {
            $0.bookId == claim.bookId && $0.name == "报销收入" && $0.kind == .income
                && $0.deletedAt == nil && !$0.isArchived
        }?.id
        guard income != nil else {
            saveError = "到账金额需大于 0 且不超过本单垫付总额；也请确认账户与差额分类属于当前账本。"
            return
        }

        guard PersistenceGuard.save(context, "报销到账") else {
            saveError = "保存失败，已撤销本次改动"
            return
        }
        guard let all = BalanceService.fetchAllTransactions(context) else { return }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        guard PersistenceGuard.save(context, "报销到账") else {
            saveError = "保存失败，已撤销本次改动"
            return
        }
        ClaimReminderStore.cancel(claimId: claim.id)
        NotificationService.reschedule(context: context)
        Haptics.success()
        showReceive = false
    }
}
