import SwiftUI
import SwiftData

struct LoanDetailView: View {
    let loan: Loan

    @Environment(\.modelContext) private var context
    @Query private var allItems: [LoanScheduleItem]
    @Query private var allLoans: [Loan]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var allTxns: [Txn]

    @State private var showPrepay = false
    @State private var prepayText = ""
    @State private var strategy: PrepayStrategy = .shortenTerm
    @State private var actionError: String?

    private var items: [LoanScheduleItem] {
        allItems
            .filter { $0.loanId == loan.id && $0.deletedAt == nil }
            .sorted { $0.periodIndex < $1.periodIndex }
    }

    private var unpaidItems: [LoanScheduleItem] {
        items.filter { !$0.isPaid }
    }

    private var nextItem: LoanScheduleItem? {
        unpaidItems.first
    }

    private var paidCount: Int {
        items.filter { $0.isPaid }.count
    }

    private var liabilityAccount: Account? {
        accounts.first { $0.linkedLoanId == loan.id && $0.deletedAt == nil && !$0.isArchived }
    }

    private var paymentAccount: Account? {
        accounts.first { $0.id == loan.paymentAccountId && $0.deletedAt == nil && !$0.isArchived }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(loan.name, mode: .push)
            List {
                Section {
                    header
                }

                if let next = nextItem {
                    Section("下一期") {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(DateFormatter.ledgerDateTime.string(from: next.dueDate))
                                    .font(.subheadline)
                                Text("本金 \(Money.format(next.principalMinor)) · 利息 \(Money.format(next.interestMinor))")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(Money.format(next.totalMinor))
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                        }
                        Button {
                            repay(next)
                        } label: {
                            Text("记本期还款")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if !items.isEmpty {
                    Section {
                        Text("已全部还清 🎉")
                            .foregroundStyle(Theme.income)
                    }
                }

                Section("还款计划（\(paidCount)/\(items.count) 期）") {
                    ForEach(items.prefix(24), id: \.id) { item in
                        HStack {
                            Text("\(item.periodIndex)")
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(DateFormatter.ledgerShort.string(from: item.dueDate))
                                    .font(.subheadline)
                                Text("本金 \(Money.format(item.principalMinor))  利息 \(Money.format(item.interestMinor))")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            if item.isPaid {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.income)
                            } else {
                                Text(Money.format(item.totalMinor))
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }
                    if items.count > 24 {
                        Text("仅显示前 24 期，共 \(items.count) 期")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }

                Section {
                    Button("提前还款") {
                        prepayText = ""
                        showPrepay = true
                    }
                    .disabled(unpaidItems.isEmpty)
                }

                Section {
                    if let liability = liabilityAccount {
                        LabeledContent("负债账户当前欠款", value: Money.format(max(0, -liabilityBalance(of: liability))))
                        LabeledContent("还款计划未还本金", value: Money.format(loan.outstandingPrincipalMinor))
                        if liabilityBalance(of: liability) != -loan.outstandingPrincipalMinor {
                            Button("按计划校准贷款余额") { calibrateLiabilityBalance() }
                        }
                    } else {
                        Text("贷款关联的负债账户不存在，本金还款暂无法记入负债账户。")
                            .font(.caption)
                            .foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text("资产负债表入账")
                } footer: {
                    Text("未还本金已计入总负债；还本金减少扣款账户余额与贷款负债，净资产只减少利息部分。若外部改动过流水导致负债账户余额与计划偏离，可按还款计划校准。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showPrepay) {
            prepaySheet
                .presentationDetents([.medium, .large])
        }
        .alert("暂时无法记账", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(actionError ?? "请检查账户设置。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("剩余本金")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
            Text(Money.format(loan.outstandingPrincipalMinor))
                .font(Theme.Fonts.amountXL)
                .monospacedDigit()
            HStack(spacing: Theme.Spacing.l) {
                infoItem("年利率", String(format: "%.2f%%", loan.annualRatePercent))
                infoItem("还款方式", loan.repaymentMethod.displayName)
                infoItem("剩余期数", "\(unpaidItems.count)")
            }
        }
        .padding(.vertical, Theme.Spacing.s)
    }

    private func infoItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(Theme.textSecondary)
            Text(value).font(.caption.weight(.medium))
        }
    }

    // MARK: - 记还款

    private func repay(_ item: LoanScheduleItem) {
        guard !item.isPaid else { return }
        guard paymentAccount != nil else {
            actionError = "扣款账户已删除或归档，请先在账户管理中恢复。"
            return
        }
        if item.principalMinor > 0, liabilityAccount == nil {
            actionError = "贷款关联的负债账户不存在，未生成任何流水，请先检查账户数据。"
            return
        }
        let bookId = loan.bookId

        // 本金：转账（扣款账户 → 贷款负债账户），不进支出
        if let liability = liabilityAccount, item.principalMinor > 0 {
            let transfer = Txn(
                bookId: bookId,
                type: .transfer,
                amountMinor: item.principalMinor,
                accountId: loan.paymentAccountId,
                counterAccountId: liability.id,
                note: "还款 · \(loan.name) 第\(item.periodIndex)期"
            )
            transfer.loanId = loan.id
            transfer.loanScheduleItemId = item.id
            context.insert(transfer)
            item.paymentTxnId = transfer.id
        }

        // 利息与手续费：支出
        let cost = item.interestMinor + item.feeMinor
        if cost > 0 {
            // v10 起「利息 / 手续费」统一叫「金融」，这里按新名字找；找不到再退回 v9 与更早的旧名字（兼容未迁移的账本）。
            let interestCategory = categories.first {
            ($0.name == "金融" || $0.name == "金融费用" || $0.name == "利息支出") && $0.kind == .expense
        }
            let expense = Txn(
                bookId: bookId,
                type: .expense,
                amountMinor: cost,
                accountId: loan.paymentAccountId,
                categoryId: interestCategory?.id,
                note: "利息 · \(loan.name) 第\(item.periodIndex)期"
            )
            expense.loanId = loan.id
            expense.loanScheduleItemId = item.id
            expense.interestMinor = cost
            context.insert(expense)
            item.interestTxnId = expense.id
        }

        item.isPaid = true
        item.paidAt = Date()
        item.paidAmountMinor = item.totalMinor
        item.updatedAt = Date()

        loan.outstandingPrincipalMinor = max(0, loan.outstandingPrincipalMinor - item.principalMinor)
        loan.updatedAt = Date()
        if unpaidItems.filter({ !$0.isPaid }).isEmpty {
            loan.status = .paidOff
        }

        PersistenceGuard.save(context, "更新贷款")
        NotificationService.reschedule(context: context)
        refreshBalances()
        Haptics.success()
    }

    private func refreshBalances() {
        let all: [Txn]
        do {
            all = try context.fetch(FetchDescriptor<Txn>())
        } catch {
            // 读不出流水时不能按空库重算，否则余额会被清零后落盘（D19/H11）。
            // 跳过这次重算，下一次打开 App 的启动校准会修正。
            return
        }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        PersistenceGuard.save(context, "更新贷款")
    }

    private func liabilityBalance(of liability: Account) -> Int64 {
        BalanceService.balance(
            of: liability,
            transactions: allTxns.filter { $0.deletedAt == nil },
            openingBalanceMinor: liability.openingBalanceMinor
        )
    }

    private func calibrateLiabilityBalance() {
        guard let liability = liabilityAccount else { return }
        let current = liabilityBalance(of: liability)
        let target = -loan.outstandingPrincipalMinor
        let delta = target - current
        guard delta != 0 else { return }

        let adjustment = Txn(
            bookId: loan.bookId,
            type: .adjustment,
            amountMinor: delta,
            accountId: liability.id,
            note: "贷款余额校准 · \(loan.name)"
        )
        adjustment.loanId = loan.id
        context.insert(adjustment)
        PersistenceGuard.save(context, "更新贷款")
        refreshBalances()
        Haptics.success()
    }

    // MARK: - 提前还款

    private var prepayMinor: Int64 {
        Money.parse(prepayText) ?? 0
    }

    private var prepayPreview: (schedule: [ScheduledPayment], saved: Int64) {
        guard prepayMinor > 0, let next = nextItem else { return ([], 0) }
        let outstandingAfter = max(0, loan.outstandingPrincipalMinor - prepayMinor)
        guard outstandingAfter > 0 else { return ([], 0) }

        let upcoming = unpaidItems.map {
            ScheduledPayment(
                periodIndex: $0.periodIndex,
                dueDate: $0.dueDate,
                principalMinor: $0.principalMinor,
                interestMinor: $0.interestMinor,
                feeMinor: $0.feeMinor
            )
        }

        let updated = LoanCalculator.reschedule(
            outstandingMinor: outstandingAfter,
            annualRateBp: loan.annualRateBp,
            remainingMonths: max(1, upcoming.count),
            originalMonthlyPaymentMinor: next.totalMinor,
            method: loan.repaymentMethod,
            firstDueDate: next.dueDate,
            strategy: strategy
        )
        return (updated, LoanCalculator.savedInterest(original: upcoming, updated: updated))
    }

    private var prepaySheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("提前还款", mode: .sheet, onLeading: { showPrepay = false }) {
                    Button("确认") { prepay() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: prepayMinor > 0 && prepayMinor <= loan.outstandingPrincipalMinor)
                        .disabled(prepayMinor <= 0 || prepayMinor > loan.outstandingPrincipalMinor)
                }
                Form {
                    Section("提前还款金额") {
                        TextField("0.00", text: $prepayText)
                            .keyboardType(.decimalPad)
                        Text("当前剩余本金 \(Money.format(loan.outstandingPrincipalMinor))")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                        if prepayMinor > loan.outstandingPrincipalMinor {
                            Text("还款金额不能超过剩余本金")
                                .font(.caption2)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                    Section("处理方式") {
                        Picker("方式", selection: $strategy) {
                            ForEach(PrepayStrategy.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if prepayMinor > 0, !prepayPreview.schedule.isEmpty {
                        Section("测算结果") {
                            LabeledContent("可省利息", value: Money.format(prepayPreview.saved))
                            LabeledContent("新剩余期数", value: "\(prepayPreview.schedule.count) 期")
                            LabeledContent("新月供", value: Money.format(prepayPreview.schedule.first?.totalMinor ?? 0))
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

    private func prepay() {
        guard prepayMinor > 0, prepayMinor <= loan.outstandingPrincipalMinor, let next = nextItem else { return }
        guard paymentAccount != nil, liabilityAccount != nil else {
            actionError = "扣款账户或贷款负债账户不可用，未生成任何流水。"
            return
        }

        // 先快照未还期次，再删除，否则重排时拿不到原始数据
        let upcomingSnapshot = unpaidItems.map {
            ScheduledPayment(
                periodIndex: $0.periodIndex,
                dueDate: $0.dueDate,
                principalMinor: $0.principalMinor,
                interestMinor: $0.interestMinor,
                feeMinor: $0.feeMinor
            )
        }

        // 本金部分：转账
        if let liability = liabilityAccount {
            let transfer = Txn(
                bookId: loan.bookId,
                type: .transfer,
                amountMinor: prepayMinor,
                accountId: loan.paymentAccountId,
                counterAccountId: liability.id,
                note: "提前还款 · \(loan.name)"
            )
            transfer.loanId = loan.id
            context.insert(transfer)
        }

        loan.outstandingPrincipalMinor = max(0, loan.outstandingPrincipalMinor - prepayMinor)

        // 删掉未还期次，按新本金重排
        for item in unpaidItems {
            context.delete(item)
        }

        if loan.outstandingPrincipalMinor == 0 {
            loan.status = .paidOff
        } else {
            let updated = LoanCalculator.reschedule(
                outstandingMinor: loan.outstandingPrincipalMinor,
                annualRateBp: loan.annualRateBp,
                remainingMonths: max(1, upcomingSnapshot.count),
                originalMonthlyPaymentMinor: next.totalMinor,
                method: loan.repaymentMethod,
                firstDueDate: next.dueDate,
                strategy: strategy
            )
            for (index, scheduled) in updated.enumerated() {
                let item = LoanScheduleItem(
                    loanId: loan.id,
                    periodIndex: index + 1,
                    dueDate: scheduled.dueDate,
                    principalMinor: scheduled.principalMinor,
                    interestMinor: scheduled.interestMinor,
                    feeMinor: scheduled.feeMinor
                )
                context.insert(item)
            }
        }

        PersistenceGuard.save(context, "更新贷款")
        NotificationService.reschedule(context: context)
        refreshBalances()
        Haptics.success()
        showPrepay = false
    }
}
