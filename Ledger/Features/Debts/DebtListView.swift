import SwiftUI
import SwiftData

@MainActor
private func refreshDebtLedgerBalances(_ context: ModelContext) {
    guard let accounts = BalanceService.fetchAllAccounts(context),
          let txns = BalanceService.fetchAllTransactions(context) else { return }
    BalanceService.refreshAll(accounts: accounts, transactions: txns)
}

struct DebtListView: View {
    @Environment(\.modelContext) private var context
    @Query private var debts: [Debt]
    @Query private var books: [Book]
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]

    @State private var showAdd = false
    @State private var editing: Debt?
    @State private var settlementDraft: SettlementDraft?
    @State private var deleteTarget: Debt?
    @State private var showDeleteConfirm = false

    private struct SettlementDraft: Identifiable {
        let id = UUID()
        let debt: Debt
        let partialMode: Bool
    }

    private var currentBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var live: [Debt] {
        debts.filter { $0.deletedAt == nil && $0.bookId == currentBookId }
    }

    private func outstanding(_ debt: Debt) -> Int64 {
        DebtLedger.outstandingMinor(for: debt, in: accounts, transactions: allTxns)
    }

    private func isOpen(_ debt: Debt) -> Bool {
        !debt.isSettled || outstanding(debt) > 0
    }

    private var openLend: [Debt] {
        live.filter { $0.direction == .lend && isOpen($0) }.sorted { $0.occurredAt > $1.occurredAt }
    }

    private var openBorrow: [Debt] {
        live.filter { $0.direction == .borrow && isOpen($0) }.sorted { $0.occurredAt > $1.occurredAt }
    }

    private var settled: [Debt] {
        live.filter { !isOpen($0) }.sorted { ($0.settledAt ?? $0.occurredAt) > ($1.settledAt ?? $1.occurredAt) }
    }

    private var summary: (receivable: Int64, payable: Int64) {
        DebtLedger.summary(debts: live, accounts: accounts, transactions: allTxns)
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("借入借出", mode: .push) {
                LedgerIconButton(systemName: "plus", label: "记一笔借入借出") { showAdd = true }
            }
            List {
                Section {
                    HStack(spacing: Theme.Spacing.l) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("应收").font(.caption2).foregroundStyle(Theme.textSecondary)
                            Text(Money.format(summary.receivable))
                                .font(Theme.Fonts.amountL)
                                .monospacedDigit()
                                .foregroundStyle(Theme.income)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("应付").font(.caption2).foregroundStyle(Theme.textSecondary)
                            Text(Money.format(summary.payable))
                                .font(Theme.Fonts.amountL)
                                .monospacedDigit()
                                .foregroundStyle(Theme.warning)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                    .padding(.vertical, Theme.Spacing.s)
                } footer: {
                    Text("借出应收计入总资产，借入应付计入总负债；收回与归还同步增减资金账户，不计消费收支。")
                }

                if openLend.isEmpty && openBorrow.isEmpty && settled.isEmpty {
                    Section {
                        VStack(spacing: Theme.Spacing.s) {
                            LedgerIconTile(symbol: "arrow.left.arrow.right", size: 40, symbolSize: 16)
                            Text("还没有借入借出")
                                .font(.subheadline.weight(.medium))
                            Text("谁欠你、你欠谁，记一笔就不会忘。")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .multilineTextAlignment(.center)
                            Button {
                                showAdd = true
                            } label: {
                                Text("记一笔借入借出")
                                    .font(Theme.Fonts.bodyStrong)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 44)
                                    .background(Theme.accentSolid, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.xl)
                    }
                } else {
                    section(title: "别人欠我", items: openLend)
                    section(title: "我欠别人", items: openBorrow)
                    section(title: "已结清", items: settled)
                }
            }
            .ledgerTabBarClearance()
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .confirmationDialog(
                "删除这条借入借出？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) { confirmDelete() }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                Text("删除后不计入应收应付，对应往来台账账户及其资金流水也会同步移除并回退账户余额。")
            }
            .task {
                DebtLedger.reconcileAll(context: context)
            }
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showAdd) {
            DebtEditView(debt: nil)
        }
        .sheet(item: $editing) { debt in
            DebtEditView(debt: debt)
        }
        .sheet(item: $settlementDraft) { draft in
            DebtSettlementSheet(debt: draft.debt, partialMode: draft.partialMode)
                .presentationDetents([.medium, .large])
        }
    }

    private func section(title: String, items: [Debt]) -> some View {
        Section {
            if items.isEmpty {
                LedgerEmptyRow(text: title == "已结清" ? "还没有已结清的记录 · 结清后会归档到这里" : "这一栏暂时没有记录 · 点右上角 + 记一笔借入借出", symbol: "checkmark.circle")
            }
            ForEach(items, id: \.id) { debt in
                Button {
                    editing = debt
                } label: {
                    row(debt)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .leading) {
                    if isOpen(debt) {
                        Button {
                            settlementDraft = SettlementDraft(debt: debt, partialMode: true)
                        } label: {
                            Text(debt.direction == .lend ? "收回" : "归还")
                        }
                        .tint(Theme.accent)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        deleteTarget = debt
                        showDeleteConfirm = true
                    } label: {
                        Text("删除")
                    }
                    if isOpen(debt) {
                        Button {
                            settlementDraft = SettlementDraft(debt: debt, partialMode: false)
                        } label: {
                            Text("结清")
                        }
                        .tint(Theme.income)
                    }
                }
            }
        } footer: {
            if title != "已结清", !items.isEmpty {
                Text("右滑可「收回 / 归还」部分金额，左滑可「结清」或「删除」；点记录可修改称呼、日期与备注。")
            }
        }
    }

    private func confirmDelete() {
        guard let debt = deleteTarget else { return }
        deleteTarget = nil
        let removedTxns = DebtLedger.softDeleteDebt(debt, in: context, accounts: accounts, transactions: allTxns)
        Haptics.warning()
        UndoCenter.shared.offer(message: "已删除借入借出") {
            debt.deletedAt = nil
            debt.updatedAt = Date()
            let trackingId = DebtLedger.trackingAccountId(for: debt.id)
            if let allAccounts = BalanceService.fetchAllAccounts(context) {
                for account in allAccounts where account.id == trackingId {
                    account.deletedAt = nil
                    account.updatedAt = Date()
                }
            }
            for txn in removedTxns {
                txn.deletedAt = nil
                txn.updatedAt = Date()
            }
            refreshDebtLedgerBalances(context)
            PersistenceGuard.save(context, "撤销删除借入借出")
        }
    }

    private func row(_ debt: Debt) -> some View {
        let remaining = outstanding(debt)
        let collected = max(0, debt.amountMinor - remaining)
        let verbOriginal = debt.direction == .lend ? "共借出" : "共借入"
        let verbDone = debt.direction == .lend ? "已收" : "已还"

        return HStack(spacing: Theme.Spacing.m) {
            Text(debt.direction == .lend ? "📤" : "📥")
                .font(.system(size: 18))
                .frame(width: 34, height: 34)
                .background(Color(.secondarySystemBackground), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(debt.counterparty)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(debt.direction.displayName)
                    Text(DateFormatter.ledgerShort.string(from: debt.occurredAt))
                    if let due = debt.dueDate {
                        Text(debt.isOverdue() ? "逾期" : "至 \(DateFormatter.ledgerShort.string(from: due))")
                            .foregroundStyle(debt.isOverdue() ? Theme.danger : Theme.textSecondary)
                    }
                }
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                Text(progressText(verbOriginal: verbOriginal, verbDone: verbDone, total: debt.amountMinor, collected: collected, isSettled: debt.isSettled))
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.format(remaining))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(debt.direction == .lend ? Theme.income : Theme.warning)
                Text(debt.isSettled ? "已结清" : "剩余未还")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func progressText(verbOriginal: String, verbDone: String, total: Int64, collected: Int64, isSettled: Bool) -> String {
        if collected > 0 {
            return "\(verbOriginal) \(Money.format(total)) · \(verbDone) \(Money.format(collected))"
        }
        return isSettled ? "\(verbOriginal) \(Money.format(total)) · 已结清" : "\(verbOriginal) \(Money.format(total))"
    }
}

/// 统一承载「部分收回 / 归还」与「结清」的底部弹窗（单一 item sheet，避免多布尔弹窗互相覆盖）。
private struct DebtSettlementSheet: View {
    let debt: Debt
    let partialMode: Bool

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]

    @State private var amountText = ""
    @State private var useCashFlow = true
    @State private var fundingAccountId: UUID?
    @State private var localError: String?

    private var trackingAccount: Account? {
        DebtLedger.trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    private var outstanding: Int64 {
        DebtLedger.outstandingMinor(for: debt, trackingAccount: trackingAccount, transactions: allTxns)
    }

    private var fundingAccounts: [Account] {
        AccountOrdering.forPicker(accounts.filter {
            $0.bookId == debt.bookId && $0.deletedAt == nil && !$0.isArchived
                && !$0.isSystem && !$0.type.isLiability
        })
    }

    private var enteredAmount: Int64 {
        Money.parse(amountText) ?? 0
    }

    private var effectiveAmount: Int64 {
        partialMode ? enteredAmount : outstanding
    }

    private var hasValidFunding: Bool {
        guard let id = fundingAccountId else { return false }
        return fundingAccounts.contains { $0.id == id }
    }

    private var canConfirm: Bool {
        if partialMode {
            return DebtLedger.isValidSettlementAmount(enteredAmount, outstandingMinor: outstanding)
                && hasValidFunding
        }
        if outstanding == 0 { return true }
        return useCashFlow ? hasValidFunding : true
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader(navigationTitle, mode: .sheet) {
                    Button(partialMode ? (debt.direction == .lend ? "确认收回" : "确认归还") : "确认结清") { confirm() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: canConfirm)
                        .disabled(!canConfirm)
                }
                    Form {
                        Section("当前台账") {
                            LabeledContent("对方", value: debt.counterparty)
                            LabeledContent("剩余未结清", value: Money.format(outstanding))
                        }

                        if partialMode {
                            Section {
                                TextField("金额（元）", text: $amountText)
                                    .keyboardType(.decimalPad)
                                if enteredAmount != outstanding {
                                    Button("按全部剩余 \(Money.format(outstanding)) 填入") {
                                        amountText = Money.rawText(outstanding)
                                    }
                                    .font(.caption)
                                }
                            } header: {
                                Text(debt.direction == .lend ? "本次收回金额" : "本次归还金额")
                            } footer: {
                                if !DebtLedger.isValidSettlementAmount(enteredAmount, outstandingMinor: outstanding) {
                                    Text("金额须大于 0 且不超过剩余未结清 \(Money.format(outstanding))。")
                                        .foregroundStyle(Theme.danger)
                                } else if effectiveAmount < outstanding {
                                    Text("本次为部分\(debt.direction == .lend ? "收回" : "归还")，结清后剩余 \(Money.format(outstanding - effectiveAmount)) 继续挂账。")
                                }
                            }

                            Section {
                                fundingPicker
                            } header: {
                                Text("资金账户")
                            } footer: {
                                Text(debt.direction == .lend
                                     ? "资金从借出应收账户转入选定账户：应收减少、账户余额增加，总资产与净资产不变。"
                                     : "资金从选定账户转入借入应付账户：账户余额减少、应付减少，净资产不变。")
                            }
                        } else if outstanding == 0 {
                            Section {
                                Text("往来账户剩余余额已为 0，将直接标记为已结清，不重复写入任何调整或资金流水。")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        } else {
                            Section {
                                Picker("结清方式", selection: $useCashFlow) {
                                    Text(debt.direction == .lend ? "收款结清（记资金流水）" : "还款结清（记资金流水）").tag(true)
                                    Text("仅结清台账（无资金往来，差额按调整结清）").tag(false)
                                }
                                if useCashFlow {
                                    fundingPicker
                                }
                            } header: {
                                Text("结清")
                            } footer: {
                                if useCashFlow {
                                    Text(debt.direction == .lend
                                         ? "记一笔全额收回转账：应收账户余额清零、所选资金账户增加相同金额，总资产与净资产不变。"
                                         : "记一笔全额归还转账：所选资金账户减少、应付账户余额归零，净资产不变。")
                                } else {
                                    Text(debt.direction == .lend
                                         ? "不动资金账户，对剩余应收写一笔差额调整清零（视为免债/豁免）：借出应收与净资产相应减少。"
                                         : "不动资金账户，对剩余应付写一笔差额调整清零（视为对方免债）：借入应付减少、净资产相应增加。")
                                }
                            }
                        }

                        if let localError {
                            Section {
                                Text(localError)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear(perform: load)
        }
    }

    private var navigationTitle: String {
        if partialMode { return debt.direction == .lend ? "收回借款" : "归还借款" }
        return "结清借贷"
    }

    private var fundingPicker: some View {
        Picker("资金账户", selection: $fundingAccountId) {
            Text("请选择").tag(UUID?.none)
            ForEach(fundingAccounts, id: \.id) { account in
                Text(account.name).tag(UUID?.some(account.id))
            }
        }
    }

    private func load() {
        amountText = Money.rawText(outstanding)
        if fundingAccountId == nil {
            if let lastId = CaptureDefaults.lastAccountId,
               fundingAccounts.contains(where: { $0.id == lastId }) {
                fundingAccountId = lastId
            } else {
                fundingAccountId = fundingAccounts.first?.id
            }
        }
    }

    private func confirm() {
        localError = nil
        if partialMode {
            guard DebtLedger.isValidSettlementAmount(enteredAmount, outstandingMinor: outstanding),
                  let fundingId = fundingAccountId, hasValidFunding else { return }
            performCashSettlement(amount: enteredAmount, fundingId: fundingId)
            return
        }

        if outstanding == 0 || !useCashFlow {
            performNonCashSettlement()
        } else if let fundingId = fundingAccountId, hasValidFunding {
            performCashSettlement(amount: outstanding, fundingId: fundingId)
        }
    }

    private func performCashSettlement(amount: Int64, fundingId: UUID) {
        let previousSettled = debt.isSettled
        let previousSettledAt = debt.settledAt
        guard let txn = DebtLedger.recordSettlement(
            debt: debt,
            in: context,
            trackingAccount: trackingAccount,
            fundingAccountId: fundingId,
            amountMinor: amount,
            occurredAt: Date()
        ) else {
            localError = "保存失败或金额超出剩余未结清，未写入任何流水。"
            return
        }
        Haptics.success()
        dismiss()
        let message = debt.direction == .lend
            ? "已收回 \(Money.format(amount))"
            : "已归还 \(Money.format(amount))"
        UndoCenter.shared.offer(message: message) {
            txn.deletedAt = Date()
            txn.updatedAt = Date()
            debt.isSettled = previousSettled
            debt.settledAt = previousSettledAt
            debt.updatedAt = Date()
            refreshDebtLedgerBalances(context)
            PersistenceGuard.save(context, "撤销借入借出结算")
        }
    }

    private func performNonCashSettlement() {
        guard let result = DebtLedger.settleWithoutCash(debt: debt, occurredAt: Date(), context: context) else {
            localError = "保存失败，未做任何修改，请重试。"
            return
        }
        Haptics.success()
        dismiss()
        UndoCenter.shared.offer(message: "已结清借入借出") {
            if let adjustment = result.adjustment {
                adjustment.deletedAt = Date()
                adjustment.updatedAt = Date()
            }
            debt.isSettled = result.previousIsSettled
            debt.settledAt = result.previousSettledAt
            debt.updatedAt = Date()
            refreshDebtLedgerBalances(context)
            PersistenceGuard.save(context, "撤销结清借入借出")
        }
    }
}

struct DebtEditView: View {
    let debt: Debt?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]
    @Query private var accounts: [Account]
    @Query private var allTxns: [Txn]

    @State private var direction: DebtDirection = .lend
    @State private var counterparty = ""
    @State private var amountText = ""
    @State private var occurredAt = Date()
    @State private var hasDueDate = false
    @State private var dueDate = Date()
    @State private var note = ""
    @State private var linkFunding = true
    @State private var fundingAccountId: UUID?
    @State private var localError: String?

    private var currentBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var fundingAccounts: [Account] {
        let targetBookId = debt?.bookId ?? currentBookId
        return AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && $0.bookId == targetBookId
        })
    }

    private var existingTracking: Account? {
        guard let debt else { return nil }
        return DebtLedger.trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    private var hasRelatedTxns: Bool {
        guard let tracking = existingTracking else { return false }
        return allTxns.contains {
            $0.deletedAt == nil && ($0.accountId == tracking.id || $0.counterAccountId == tracking.id)
        }
    }

    private var locksDirectionAndAmount: Bool {
        guard let debt else { return false }
        return hasRelatedTxns || debt.isSettled
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader(debt == nil ? "记一笔借贷" : "编辑借贷", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: canSave)
                        .disabled(!canSave)
                }
                    Form {
                        Section {
                            Picker("方向", selection: $direction) {
                                Text("我借出").tag(DebtDirection.lend)
                                Text("我借入").tag(DebtDirection.borrow)
                            }
                            .pickerStyle(.segmented)
                            .disabled(locksDirectionAndAmount)
                        } footer: {
                            if locksDirectionAndAmount {
                                Text(hasRelatedTxns
                                     ? "已有资金往来流水，请用收回/归还调整，或删除后重新记录"
                                     : "这笔借贷已结清，方向与金额已锁定。")
                            }
                        }

                        Section("对方与金额") {
                            TextField("对方，如 张三", text: $counterparty)
                            TextField("金额（元）", text: $amountText)
                                .keyboardType(.decimalPad)
                                .disabled(locksDirectionAndAmount)
                            DatePicker("发生日期", selection: $occurredAt, displayedComponents: .date)
                                .disabled(locksDirectionAndAmount)
                        }

                        if debt == nil {
                            Section {
                                Toggle("记资金往来（严格计入账户余额）", isOn: $linkFunding)
                                if linkFunding {
                                    Picker("资金账户", selection: $fundingAccountId) {
                                        Text("请选择").tag(UUID?.none)
                                        ForEach(fundingAccounts, id: \.id) { account in
                                            Text(account.name).tag(UUID?.some(account.id))
                                        }
                                    }
                                }
                            } header: {
                                Text("资金联动")
                            } footer: {
                                if linkFunding {
                                    Text("开启后借出扣所选付款账户、计入借出应收；借入增加所选收款账户、计入借入应付，不重复计消费收支。")
                                } else {
                                    Text("不记资金流水：按历史台账期初余额直接计入应收/应付（适合补记以前已记过支出的旧账）")
                                }
                            }
                            if linkFunding && fundingAccounts.isEmpty {
                                Section {
                                    Text("当前账本还没有可用的非系统资金账户，请先关闭上方资金联动按期初记录，或到资产页新建账户。")
                                        .font(.caption)
                                        .foregroundStyle(Theme.warning)
                                }
                            }
                        } else {
                            Section {
                                LabeledContent("当前剩余未结清", value: Money.format(currentOutstanding))
                            } header: {
                                Text("往来余额")
                            } footer: {
                                if !locksDirectionAndAmount {
                                    Text("该记录尚无关联资金流水，修改金额或方向会同步调整往来账户的期初余额（应收为正、应付为负）。")
                                } else {
                                    Text("资金与剩余余额以借贷台账账户为准；可在列表滑动记录进行部分收回/归还或结清。")
                                }
                            }
                        }

                        Section("还款日期") {
                            Toggle("设置还款日", isOn: $hasDueDate)
                            if hasDueDate {
                                DatePicker("应还日期", selection: $dueDate, displayedComponents: .date)
                            }
                        }

                        Section("备注") {
                            TextField("可选", text: $note)
                        }

                        if let localError {
                            Section {
                                Text(localError)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear(perform: load)
        }
    }

    private var currentOutstanding: Int64 {
        guard let debt else { return 0 }
        return DebtLedger.outstandingMinor(for: debt, trackingAccount: existingTracking, transactions: allTxns)
    }

    private var canSave: Bool {
        guard !counterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (Money.parse(amountText) ?? 0) > 0 else { return false }
        if debt == nil && linkFunding {
            guard let fundingAccountId else { return false }
            return fundingAccounts.contains { $0.id == fundingAccountId }
        }
        return true
    }

    private func load() {
        if let debt {
            direction = debt.direction
            counterparty = debt.counterparty
            amountText = Money.rawText(debt.amountMinor)
            occurredAt = debt.occurredAt
            hasDueDate = debt.dueDate != nil
            dueDate = debt.dueDate ?? Date()
            note = debt.note ?? ""
        } else if fundingAccountId == nil {
            if let lastId = CaptureDefaults.lastAccountId,
               fundingAccounts.contains(where: { $0.id == lastId }) {
                fundingAccountId = lastId
            } else {
                fundingAccountId = fundingAccounts.first(where: { $0.type == .cash || $0.type == .debit })?.id
                    ?? fundingAccounts.first?.id
            }
        }
    }

    private func save() {
        localError = nil
        guard let amount = Money.parse(amountText), amount > 0 else { return }
        let name = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }

        if let debt {
            debt.counterparty = name
            debt.dueDate = hasDueDate ? dueDate : nil
            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            debt.note = trimmedNote.isEmpty ? nil : trimmedNote
            if !locksDirectionAndAmount {
                debt.direction = direction
                debt.amountMinor = amount
                debt.occurredAt = occurredAt
            }
            debt.updatedAt = Date()

            let tracking = DebtLedger.ensureTrackingAccount(for: debt, in: context, existingAccounts: accounts)
            if !locksDirectionAndAmount, !debt.isSettled {
                let newOpening: Int64 = direction == .lend ? amount : -amount
                if tracking.openingBalanceMinor != newOpening {
                    tracking.openingBalanceMinor = newOpening
                    tracking.updatedAt = Date()
                }
            }

            refreshDebtLedgerBalances(context)
            guard PersistenceGuard.save(context, "保存借入借出") else {
                localError = "保存失败，已撤销本次修改，请重试。"
                return
            }
        } else {
            guard let bookId = currentBookId else {
                localError = "未找到当前账本，请稍后重试。"
                return
            }
            let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if linkFunding {
                guard let fundingAccountId, fundingAccounts.contains(where: { $0.id == fundingAccountId }) else {
                    localError = "请选择资金账户，或关闭资金联动。"
                    return
                }
                let created = DebtLedger.createLinkedDebt(
                    bookId: bookId,
                    direction: direction,
                    counterparty: name,
                    amountMinor: amount,
                    fundingAccountId: fundingAccountId,
                    occurredAt: occurredAt,
                    dueDate: hasDueDate ? dueDate : nil,
                    note: cleanNote.isEmpty ? nil : cleanNote,
                    context: context
                )
                guard created != nil else {
                    localError = "保存失败，请检查金额与资金账户后重试。"
                    return
                }
            } else {
                let created = Debt(
                    bookId: bookId,
                    direction: direction,
                    counterparty: name,
                    amountMinor: amount,
                    occurredAt: occurredAt,
                    dueDate: hasDueDate ? dueDate : nil
                )
                created.note = cleanNote.isEmpty ? nil : cleanNote
                context.insert(created)
                _ = DebtLedger.ensureTrackingAccount(for: created, in: context, existingAccounts: accounts)
                refreshDebtLedgerBalances(context)
                guard PersistenceGuard.save(context, "保存借入借出") else {
                    localError = "保存失败，请重试。"
                    return
                }
            }
        }

        Haptics.success()
        dismiss()
    }
}
