import SwiftUI
import SwiftData

struct AccountDetailView: View {
    let account: Account

    @Environment(\.modelContext) private var context
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var categories: [Category]

    @State private var actualBalanceText = ""
    @State private var showCreditEditor = false
    @State private var showEdit = false
    @State private var showStatementEntry = false
    @State private var repayingStatement: Statement?
    @State private var reconcileMessage: String?
    @State private var reconcileFailed = false

    @Query private var statements: [Statement]

    /// 未结清的账单：跨月也算，否则上月没还的账单在详情里会「消失」
    private var activeStatement: Statement? {
        statements
            .filter { $0.accountId == account.id && $0.deletedAt == nil && !$0.isSettled }
            .sorted { lhs, rhs in
                if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .first
    }

    private var liveTxns: [Txn] {
        allTxns.filter { $0.deletedAt == nil && ($0.accountId == account.id || $0.counterAccountId == account.id) }
    }

    private var balance: Int64 {
        BalanceService.balance(
            of: account,
            transactions: allTxns.filter { $0.deletedAt == nil },
            openingBalanceMinor: account.openingBalanceMinor
        )
    }

    private var billInfo: CreditCardBillInfo? {
        CreditCardBillService.info(
            for: account,
            txns: allTxns.filter { $0.deletedAt == nil },
            statements: statements
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(account.name, mode: .push) {
                Button("编辑") { showEdit = true }
                    .buttonStyle(.plain)
                    .ledgerHeaderCapsule()
                if account.type.isCreditLike {
                    Button("账单设置") { showCreditEditor = true }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
            }
            List {
                Section {
                    header
                }

                if account.type.isCreditLike {
                    creditSection
                }

                if account.type == .investment {
                    investmentSection
                }

                if account.type != .receivable && account.type != .payable {
                    Section {
                        HStack {
                            TextField(account.type.isLiability ? "输入实际欠款" : "输入实际余额", text: $actualBalanceText)
                                .keyboardType(.numbersAndPunctuation)
                            Button("校准") { reconcile() }
                                .disabled(Money.parse(actualBalanceText) == nil)
                        }
                        if let reconcileMessage {
                            Text(reconcileMessage)
                                .font(.caption)
                                .foregroundStyle(reconcileFailed ? Theme.danger : Theme.income)
                        }
                    } header: {
                        Text("余额校准")
                    } footer: {
                        Text(account.type.isLiability
                             ? "填写全部欠款（溢缴填负数），差额记为不计收支的校准。"
                             : "输入实际余额，差额记为不计收支的校准。")
                    }
                } else {
                    Section {
                        Text("该账户由借入借出台账自动维护，剩余金额以「借入借出」中的收回/归还记录为准。")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    } header: {
                        Text("往来台账账户")
                    }
                }

                Section("最近流水") {
                    if liveTxns.isEmpty {
                        LedgerEmptyRow(text: "这个账户还没有流水", symbol: "tray")
                    }
                    ForEach(liveTxns.prefix(20), id: \.id) { txn in
                        NavigationLink {
                            TxnDetailView(txn: txn)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            HStack {
                                CategoryIconView(category: categories.first { $0.id == txn.categoryId }, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(txn.note?.isEmpty == false ? (txn.note ?? "") : (categories.first { $0.id == txn.categoryId }?.name ?? txn.type.displayName))
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(subtitleText(for: txn))
                                        .font(.caption2)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                Text(amountText(for: txn))
                                    .font(Theme.Fonts.amountM)
                                    .monospacedDigit()
                                    .foregroundStyle(amountColor(for: txn))
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showEdit) {
            AccountEditView(account: account)
        }
        .sheet(isPresented: $showCreditEditor) {
            CreditCardSettingsSheet(account: account)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showStatementEntry) {
            StatementEntrySheet(
                account: account,
                suggestedAmount: billInfo?.estimatedAmountMinor ?? 0,
                suggestedPeriodMonth: billInfo?.periodMonth,
                suggestedDueDate: billInfo?.dueDate
            )
                .presentationDetents([.medium])
        }
        .sheet(item: $repayingStatement) { statement in
            StatementRepaySheet(account: account, statement: statement)
                .presentationDetents([.medium])
        }
    }

    /// 账户详情头部与主页面共用 HeroCard：浅灰绿平面卡、主文字色大金额、品牌浅底药丸。
    private var header: some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(
                    eyebrow: account.displayName,
                    trailing: headerTrailingLabel.isEmpty ? "账户" : headerTrailingLabel
                )

                HeroAmountText(text: Money.format(balance))

                HStack(alignment: .top, spacing: Theme.Spacing.l) {
                    if account.type.isCreditLike, let limit = account.creditLimitMinor {
                        HeroMetric(title: "可用额度", value: Money.format(limit + balance))
                        HeroMetric(title: "额度", value: Money.format(limit))
                    } else {
                        HeroMetric(title: "期初", value: Money.format(account.openingBalanceMinor))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: Theme.Spacing.s, leading: Theme.Spacing.l, bottom: Theme.Spacing.s, trailing: Theme.Spacing.l))
        .listRowBackground(Color.clear)
    }

    private var headerTrailingLabel: String {
        if let subtitle = account.typeSubtitle { return subtitle }
        return account.type.isLiability ? "负债" : ""
    }

    private var investmentSection: some View {
        let position = InvestmentService.position(for: account, txns: allTxns)
        let cost = position?.costMinor ?? 0
        return Section("投资持仓") {
            LabeledContent("市值", value: Money.format(balance))
            if cost > 0, let position {
                LabeledContent("持仓成本", value: Money.format(cost))
                LabeledContent("浮动盈亏") {
                    Text(Money.format(position.profitMinor ?? 0, showSign: true))
                        .foregroundStyle((position.profitMinor ?? 0) >= 0 ? Theme.income : Theme.danger)
                }
                if let rate = position.ratePercent {
                    LabeledContent("收益率", value: String(format: "%+.2f%%", rate))
                }
            } else {
                Text("去「编辑」填写持仓成本，就能看到浮动盈亏和收益率。")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text("转入/转出该账户（转账）会自动同步持仓成本。")
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var creditSection: some View {
        Section("本期账单") {
            if let info = billInfo {
                LabeledContent("账单周期", value: periodText(info.statementPeriod))
                LabeledContent("出账日", value: DateFormatter.ledgerShort.string(from: info.billDate))
                LabeledContent("App 估算", value: Money.format(info.estimatedAmountMinor))

                if let statement = info.registered {
                    LabeledContent("已登记账单", value: Money.format(statement.billAmountMinor))
                    if statement.billAmountMinor != info.estimatedAmountMinor {
                        LabeledContent("与估算相差", value: signedDelta(statement.billAmountMinor - info.estimatedAmountMinor))
                            .foregroundStyle(Theme.warning)
                    }
                    LabeledContent("已还", value: Money.format(statement.paidAmountMinor))
                    LabeledContent("状态", value: statement.status.displayName)
                    if statement.minimumPaymentMinor > 0 {
                        LabeledContent(
                            "最低还款未还",
                            value: Money.format(max(0, statement.minimumPaymentMinor - statement.paidAmountMinor))
                        )
                        .foregroundStyle(statement.minimumPaymentMinor > statement.paidAmountMinor ? Theme.warning : .primary)
                    }
                } else {
                    LabeledContent("已出账账单", value: "未登记")
                    Button("按估算登记本期账单") { showStatementEntry = true }
                }

                LabeledContent("最后还款日", value: DateFormatter.ledgerShort.string(from: info.dueDate))
                let days = AppCalendar.gregorian.dateComponents(
                    [.day],
                    from: AppCalendar.startOfDay(Date()),
                    to: AppCalendar.startOfDay(info.dueDate)
                ).day ?? 0
                LabeledContent("剩余天数", value: days >= 0 ? "\(days) 天" : "已逾期 \(-days) 天")
                    .foregroundStyle(days < 0 ? Theme.danger : .primary)
                // 「记还款」放在账单块末尾：夹在「最低还款未还」与「最后还款日」中间会打断阅读顺序。
                if let statement = info.registered, statement.outstandingMinor > 0 {
                    Button("记还款") { repayingStatement = statement }
                }
            } else if let dueDay = account.dueDay,
                      let nextDue = CreditCardBillService.nextStandaloneDueDate(dueDay: dueDay, reference: Date()) {
                Text("未设账单日：按每月 \(dueDay) 日还款提醒（在账单设置补充账单日后显示完整账单周期）")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("最后还款日", value: DateFormatter.ledgerShort.string(from: nextDue))
                let days = AppCalendar.gregorian.dateComponents(
                    [.day],
                    from: AppCalendar.startOfDay(Date()),
                    to: AppCalendar.startOfDay(nextDue)
                ).day ?? 0
                LabeledContent("剩余天数", value: days >= 0 ? "\(days) 天" : "已逾期 \(-days) 天")
                    .foregroundStyle(days < 0 ? Theme.danger : .primary)
            } else {
                Text("设置账单日与还款日后显示")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }

            // 还款超出未结清账单时，多余部分留在卡上（正余额）而不是丢进账单核销。
            // 这里显式提示「溢缴」，避免用户按「仍需还全额」重复还款。
            if balance > 0 {
                LabeledContent("当前溢缴") {
                    Text(Money.format(balance))
                        .monospacedDigit()
                        .foregroundStyle(Theme.income)
                }
            }
        }
    }

    private func periodText(_ period: DateInterval) -> String {
        let end = period.end.addingTimeInterval(-1)
        return "\(DateFormatter.ledgerShort.string(from: period.start)) – \(DateFormatter.ledgerShort.string(from: end))"
    }

    private func signedDelta(_ delta: Int64) -> String {
        let prefix = delta >= 0 ? "+" : "-"
        return prefix + Money.format(Money.absMinor(delta))
    }

    private func subtitleText(for txn: Txn) -> String {
        let dateStr = DateFormatter.ledgerShort.string(from: txn.occurredAt)
        switch txn.type {
        case .transfer:
            return txn.counterAccountId == account.id ? "\(dateStr) · 转入" : "\(dateStr) · 转出"
        case .adjustment:
            return "\(dateStr) · 校准差额 · 不计收支"
        default:
            return dateStr
        }
    }

    private func amountText(for txn: Txn) -> String {
        switch txn.type {
        case .income:
            return Money.format(Money.absMinor(txn.amountMinor), showSign: true)
        case .expense:
            return Money.format(-Money.absMinor(txn.amountMinor), showSign: true)
        case .transfer:
            let mag = Money.absMinor(txn.amountMinor)
            return txn.counterAccountId == account.id ? Money.format(mag, showSign: true) : Money.format(-mag, showSign: true)
        case .adjustment:
            return Money.format(txn.amountMinor, showSign: true)
        case .loanPayment:
            return Money.format(Money.absMinor(txn.amountMinor))
        }
    }

    private func amountColor(for txn: Txn) -> Color {
        switch txn.type {
        case .income:
            return Theme.income
        case .transfer:
            return txn.counterAccountId == account.id ? Theme.income : Color.primary
        case .adjustment:
            return Theme.textTertiary
        case .expense, .loanPayment:
            return Color.primary
        }
    }

    private func reconcile() {
        guard account.type != .receivable && account.type != .payable else { return }
        guard let actualInput = Money.parse(actualBalanceText) else { return }
        let actual = BalanceService.signedBalance(fromActualInput: actualInput, accountType: account.type)
        let delta = actual - balance
        let now = Date()
        account.lastReconciledAt = now
        account.updatedAt = now

        if delta != 0 {
            let txn = Txn(
                bookId: account.bookId,
                type: .adjustment,
                amountMinor: delta,
                accountId: account.id,
                occurredAt: now,
                note: "余额校准"
            )
            context.insert(txn)
        }

        guard PersistenceGuard.save(context, "保存对账调整") else {
            reconcileMessage = "保存失败，已撤销本次改动"
            reconcileFailed = true
            Haptics.warning()
            return
        }
        guard let all = BalanceService.fetchAllTransactions(context),
              let accounts = BalanceService.fetchAllAccounts(context) else { return }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        guard PersistenceGuard.save(context, "保存对账调整") else {
            reconcileMessage = "保存失败，已撤销本次改动"
            reconcileFailed = true
            Haptics.warning()
            return
        }
        reconcileFailed = false
        actualBalanceText = ""
        reconcileMessage = delta == 0
            ? "账面与实际一致，已更新对账时间"
            : "已调整 \(Money.format(delta, showSign: true))"
        Haptics.success()
    }
}

struct CreditCardSettingsSheet: View {
    let account: Account

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Query private var loans: [Loan]
    @Query private var loanItems: [LoanScheduleItem]
    @Query private var accounts: [Account]

    @State private var limitText = ""
    @State private var billDay = 1
    @State private var dueDay = 20

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("账单设置", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                Form {
                    Section("额度") {
                        TextField("信用额度（元）", text: $limitText)
                            .keyboardType(.decimalPad)
                    }
                    Section("账单周期") {
                        Stepper("账单日：每月 \(billDay) 日", value: $billDay, in: 1...28)
                        Stepper("还款日：每月 \(dueDay) 日", value: $dueDay, in: 1...28)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if let limit = account.creditLimitMinor {
                    limitText = Money.rawText(limit)
                }
                billDay = account.billDay ?? 1
                dueDay = account.dueDay ?? 20
            }
        }
    }

    private func save() {
        account.creditLimitMinor = Money.parse(limitText)
        account.billDay = billDay
        account.dueDay = dueDay
        account.updatedAt = Date()
        PersistenceGuard.save(context, "账户操作")
        // 账单日/还款日直接影响还款提醒与账单已出提醒。
        NotificationService.reschedule(context: context)
        Haptics.success()
        dismiss()
    }
}

// MARK: - 登记账单

struct StatementEntrySheet: View {
    let account: Account
    let suggestedAmount: Int64
    let suggestedPeriodMonth: String?
    let suggestedDueDate: Date?

    init(account: Account, suggestedAmount: Int64, suggestedPeriodMonth: String? = nil, suggestedDueDate: Date? = nil) {
        self.account = account
        self.suggestedAmount = suggestedAmount
        self.suggestedPeriodMonth = suggestedPeriodMonth
        self.suggestedDueDate = suggestedDueDate
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var amountText = ""
    @State private var minimumText = ""
    @State private var dueDate = Date()
    @Query private var allTxns: [Txn]
    @Query private var statements: [Statement]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("登记本期账单", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: (Money.parse(amountText) ?? 0) > 0)
                        .disabled((Money.parse(amountText) ?? 0) <= 0)
                }
                Form {
                    Section {
                        TextField("账单金额（元）", text: $amountText)
                            .keyboardType(.decimalPad)
                        TextField("最低还款（元，可留空）", text: $minimumText)
                            .keyboardType(.decimalPad)
                        DatePicker("最后还款日", selection: $dueDate, displayedComponents: .date)
                    } footer: {
                        Text("填银行 App 里显示的「本期应还」。App 自己算的金额仅供参考，两者不一致时以银行为准。")
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if amountText.isEmpty, suggestedAmount > 0 {
                    amountText = Money.rawText(suggestedAmount)
                }
                if let suggestedDueDate {
                    dueDate = suggestedDueDate
                } else if let billDay = account.billDay, let dueDay = account.dueDay {
                    let cycle = CreditCardCycle(billDay: billDay, dueDay: dueDay)
                    dueDate = cycle.dueDate(reference: Date()) ?? Date()
                }
            }
        }
    }

    private func save() {
        guard let amount = Money.parse(amountText) else { return }
        let statement = Statement(
            accountId: account.id,
            periodMonth: suggestedPeriodMonth ?? AppCalendar.monthKey(Date()),
            billAmountMinor: amount,
            minimumPaymentMinor: Money.parse(minimumText) ?? 0,
            dueDate: dueDate
        )
        statement.refreshStatus()
        context.insert(statement)
        StatementSettlementService.rebuild(
            accountId: account.id,
            transactions: allTxns,
            statements: statements.filter { $0.id != statement.id } + [statement]
        )
        PersistenceGuard.save(context, "账户操作")
        Haptics.success()
        dismiss()
    }
}

// MARK: - 还款核销

struct StatementRepaySheet: View {
    let account: Account
    let statement: Statement

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var statements: [Statement]
    @Query private var allTxns: [Txn]

    @State private var amountText = ""
    @State private var paymentAccountId: UUID?

    private var paymentAccounts: [Account] {
        accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && !$0.type.isLiability
                && $0.bookId == account.bookId && $0.id != account.id
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("记还款", mode: .sheet) {
                    Button("确认") { repay() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: paymentAccountId != nil && (Money.parse(amountText) ?? 0) > 0)
                        .disabled(paymentAccountId == nil || (Money.parse(amountText) ?? 0) <= 0)
                }
                Form {
                    Section("还款金额") {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                        Text("本期待还 \(Money.format(statement.outstandingMinor))")
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Section {
                        Picker("付款账户", selection: $paymentAccountId) {
                            Text("请选择").tag(UUID?.none)
                            ForEach(paymentAccounts, id: \.id) { item in
                                Text(item.name).tag(UUID?.some(item.id))
                            }
                        }
                    } header: {
                        Text("从哪个账户还款")
                    } footer: {
                        Text("会生成一笔「转账」：付款账户 → 信用卡。信用卡还款不算支出，不会影响你的消费统计。")
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if amountText.isEmpty {
                    amountText = Money.rawText(statement.outstandingMinor)
                }
                if paymentAccountId == nil {
                    paymentAccountId = paymentAccounts.first?.id
                }
            }
        }
    }

    private func repay() {
        guard let accountId = paymentAccountId, let amount = Money.parse(amountText), amount > 0 else { return }

        let transfer = Txn(
            bookId: account.bookId,
            type: .transfer,
            amountMinor: amount,
            accountId: accountId,
            counterAccountId: account.id,
            note: "信用卡还款 · \(account.name)"
        )
        context.insert(transfer)

        // 还款可能覆盖多期账单；统一按全部有效还款重建，后补账单与后续编辑也一致。
        StatementSettlementService.rebuild(
            accountId: account.id,
            transactions: allTxns.filter { $0.id != transfer.id } + [transfer],
            statements: statements
        )
        PersistenceGuard.save(context, "账户操作")

        guard let all = BalanceService.fetchAllTransactions(context),
              let allAccounts = BalanceService.fetchAllAccounts(context) else { return }
        BalanceService.refreshAll(accounts: allAccounts, transactions: all)
        PersistenceGuard.save(context, "账户操作")

        Haptics.success()
        dismiss()
    }
}
