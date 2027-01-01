import SwiftUI
import SwiftData

struct LoanListView: View {
    @Environment(\.modelContext) private var context
    @Query private var loans: [Loan]
    @Query private var items: [LoanScheduleItem]
    @Query private var accounts: [Account]
    @Query private var books: [Book]

    @State private var showNew = false
    @State private var editingLoanID: UUID?

    private var currentBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var activeLoans: [Loan] {
        loans.filter { $0.deletedAt == nil && $0.status != .archived && $0.bookId == currentBookId }
    }

    private var liveItems: [LoanScheduleItem] {
        let loanIds = Set(activeLoans.map(\.id))
        return items.filter { $0.deletedAt == nil && loanIds.contains($0.loanId) }
    }

    private var totalDebtMinor: Int64 {
        activeLoans.filter { $0.status == .active }.reduce(Int64(0)) { $0 + $1.outstandingPrincipalMinor }
    }

    private var monthDueMinor: Int64 {
        let interval = AppCalendar.monthInterval(containing: Date())
        return liveItems
            .filter { !$0.isPaid && interval.contains($0.dueDate) }
            .reduce(Int64(0)) { $0 + $1.totalMinor }
    }

    private var yearInterestMinor: Int64 {
        let year = AppCalendar.gregorian.component(.year, from: Date())
        return liveItems
            .filter { item in
                guard item.isPaid, let paidAt = item.paidAt else { return false }
                return AppCalendar.gregorian.component(.year, from: paidAt) == year
            }
            .reduce(Int64(0)) { $0 + $1.interestMinor + $1.feeMinor }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("负债", mode: .push) {
                LedgerIconButton(systemName: "plus", label: "新建贷款") { showNew = true }
            }
            List {
                Section {
                    summaryCard
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                }

                Section {
                    if activeLoans.isEmpty {
                        Text("还没有贷款记录，点右上角 + 新建贷款")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(activeLoans, id: \.id) { loan in
                        NavigationLink {
                            LoanDetailView(loan: loan)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            loanRow(loan)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                editingLoanID = loan.id
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(Theme.accent)
                        }
                    }
                } header: {
                    Text("贷款")
                } footer: {
                    Text("未还贷款本金已计入资产页总负债；还本金同步减少扣款账户余额与贷款负债，付息减少净资产。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showNew) {
            NewLoanSheet()
                .presentationDetents([.large])
        }
        .sheet(isPresented: editSheetPresented) {
            if let loan = editingLoan {
                LoanEditSheet(loan: loan)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    /// K27：贷款建好之后没有编辑入口。这里只开放「不改动还款计划」的字段——
    /// 本金/期数/利率一改，已生成的 `LoanScheduleItem` 和系统负债账户余额都会失真，
    /// 所以这三项不在编辑页出现，页面上直接写明。
    private var editingLoan: Loan? {
        guard let id = editingLoanID else { return nil }
        return loans.first { $0.id == id }
    }

    private var editSheetPresented: Binding<Bool> {
        Binding(
            get: { editingLoanID != nil },
            set: { if !$0 { editingLoanID = nil } }
        )
    }

    private var summaryCard: some View {
        HStack(spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("总负债").font(.caption2).foregroundStyle(Theme.textSecondary)
                Text(Money.format(totalDebtMinor))
                    .font(Theme.Fonts.amountL)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("本月应还").font(.caption2).foregroundStyle(Theme.textSecondary)
                Text(Money.format(monthDueMinor))
                    .font(Theme.Fonts.amountS)
                    .monospacedDigit()
                Text("今年利息 \(Money.format(yearInterestMinor))")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }

    private func loanRow(_ loan: Loan) -> some View {
        let loanItems = liveItems.filter { $0.loanId == loan.id }
        let paid = loanItems.filter { $0.isPaid }.count
        let total = max(1, loanItems.count)
        let next = loanItems.filter { !$0.isPaid }.sorted { $0.dueDate < $1.dueDate }.first

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loan.name).font(.subheadline.weight(.medium))
                Spacer()
                Text(loan.type.displayName)
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack {
                Text("剩余 \(Money.format(loan.outstandingPrincipalMinor))")
                    .font(.caption)
                    .monospacedDigit()
                Spacer()
                Text("年利率 \(String(format: "%.2f%%", loan.annualRatePercent))")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
            ProgressView(value: Double(paid), total: Double(total))
                .tint(Theme.accent)
            if let next {
                HStack {
                    Text("\(paid)/\(total) 期")
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("下期 \(DateFormatter.ledgerShort.string(from: next.dueDate)) · \(Money.format(next.totalMinor))")
                        .font(.caption2)
                        .foregroundStyle(next.isPaid ? Theme.textSecondary : Theme.warning)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct NewLoanSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Query private var accounts: [Account]
    @Query private var books: [Book]

    @State private var name = ""
    @State private var type: LoanType = .mortgageProvident
    @State private var method: RepaymentMethod = .equalInstallment
    @State private var principalText = ""
    @State private var rateText = "3.1"
    @State private var termText = "360"
    @State private var firstDueDate = Date()
    @State private var paymentAccountId: UUID?
    /// nil 表示不记放款到账（直接形成负债期初）；非 nil 表示放款打入该资产账户。
    @State private var disbursementAccountId: UUID?

    private var paymentAccounts: [Account] {
        let bookId = BookScope.currentId ?? books.first?.id
        return AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && !$0.type.isLiability
                && $0.bookId == bookId
        })
    }

    private var disbursementAccounts: [Account] {
        paymentAccounts
    }

    private var previewItems: [ScheduledPayment] {
        guard let principal = Money.parse(principalText), principal > 0,
              let rate = Double(rateText), rate.isFinite, (0...100).contains(rate),
              let term = Int(termText), (1...1200).contains(term) else {
            return []
        }
        return LoanCalculator.schedule(
            principalMinor: principal,
            annualRateBp: Int((rate * 100).rounded()),
            termMonths: term,
            method: method,
            firstDueDate: firstDueDate
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("新建贷款", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: canSave)
                        .disabled(!canSave)
                }
                    Form {
                        Section("基本信息") {
                            TextField("名称，如 公积金房贷", text: $name)
                            Picker("类型", selection: $type) {
                                ForEach(LoanType.allCases, id: \.self) { item in
                                    Text(item.displayName).tag(item)
                                }
                            }
                            .onChange(of: type) { _, newValue in
                                method = defaultMethod(for: newValue)
                            }
                        }

                        Section("金额与利率") {
                            TextField("本金（元）", text: $principalText)
                                .keyboardType(.decimalPad)
                            TextField("年利率（%）", text: $rateText)
                                .keyboardType(.decimalPad)
                            TextField("期数（月）", text: $termText)
                                .keyboardType(.numberPad)
                        }

                        Section {
                            Picker("放款到账", selection: $disbursementAccountId) {
                                Text("不记放款到账（直接形成负债）").tag(UUID?.none)
                                ForEach(disbursementAccounts, id: \.id) { account in
                                    Text(account.name).tag(UUID?.some(account.id))
                                }
                            }
                        } header: {
                            Text("放款到账")
                        } footer: {
                            if disbursementAccountId == nil {
                                Text("未记录放款到账，贷款本金直接计入总负债；若贷款已打入银行卡，请选择放款到账账户。")
                            } else {
                                Text("将记一笔放款转账：贷款负债账户转出到所选账户，银行卡余额与总负债同时增加本金金额，总资产与总负债等额增加，净资产不变。")
                            }
                        }

                        Section("还款") {
                            Picker("方式", selection: $method) {
                                ForEach(RepaymentMethod.allCases, id: \.self) { item in
                                    Text(item.displayName).tag(item)
                                }
                            }
                            DatePicker("首次还款日", selection: $firstDueDate, displayedComponents: .date)
                            Picker("还款账户", selection: $paymentAccountId) {
                                Text("请选择").tag(UUID?.none)
                                ForEach(paymentAccounts, id: \.id) { account in
                                    Text(account.name).tag(UUID?.some(account.id))
                                }
                            }
                        }

                        if let first = previewItems.first {
                            Section("还款计划预览") {
                                LabeledContent("每期还款", value: Money.format(first.totalMinor))
                                LabeledContent("期数", value: "\(previewItems.count)")
                                LabeledContent("利息合计", value: Money.format(LoanCalculator.totalInterest(previewItems)))
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if paymentAccountId == nil { paymentAccountId = paymentAccounts.first?.id }
            }
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (Money.parse(principalText) ?? 0) > 0
            && paymentAccountId != nil
            && !previewItems.isEmpty
    }

    private func defaultMethod(for type: LoanType) -> RepaymentMethod {
        switch type {
        case .consumerInstallment, .carLoan:
            return .interestOnly
        case .creditCardInstallment:
            return .installmentFee
        default:
            return .equalInstallment
        }
    }

    private func save() {
        guard let principal = Money.parse(principalText), principal > 0,
              let rate = Double(rateText), rate.isFinite, (0...100).contains(rate),
              let term = Int(termText), (1...1200).contains(term),
              let accountId = paymentAccountId,
              let bookId = BookScope.currentId ?? books.first?.id else { return }

        let loan = Loan(
            bookId: bookId,
            name: name.trimmingCharacters(in: .whitespaces),
            type: type,
            principalMinor: principal,
            annualRateBp: Int((rate * 100).rounded()),
            termMonths: term,
            startDate: Date(),
            firstDueDate: firstDueDate,
            dueDay: AppCalendar.gregorian.component(.day, from: firstDueDate),
            repaymentMethod: method,
            paymentAccountId: accountId
        )
        if type == .mortgageProvident {
            loan.providentMode = .monthlyOffset
        }
        context.insert(loan)

        // 系统负债账户：余额为负，随还款逐步回到 0。
        // 记录放款到账时贷款负债账户期初为 0，由放款转账形成 -principal 负债，银行侧 +principal。
        let opening: Int64 = disbursementAccountId == nil ? -principal : 0
        let liability = Account(
            bookId: bookId,
            name: loan.name,
            type: .loan,
            openingBalanceMinor: opening,
            iconEmoji: "🏦",
            colorHex: "C2410C",
            sortOrder: 100
        )
        liability.isSystem = true
        liability.linkedLoanId = loan.id
        context.insert(liability)

        if let fundingId = disbursementAccountId, fundingId != liability.id {
            let disbursement = Txn(
                bookId: bookId,
                type: .transfer,
                amountMinor: principal,
                accountId: liability.id,
                occurredAt: loan.startDate,
                counterAccountId: fundingId,
                note: "放款 · \(loan.name)"
            )
            disbursement.loanId = loan.id
            context.insert(disbursement)
        }

        for item in previewItems {
            let scheduleItem = LoanScheduleItem(
                loanId: loan.id,
                periodIndex: item.periodIndex,
                dueDate: item.dueDate,
                principalMinor: item.principalMinor,
                interestMinor: item.interestMinor,
                feeMinor: item.feeMinor
            )
            context.insert(scheduleItem)
        }

        refreshBalancesIfPossible()
        PersistenceGuard.save(context, "保存贷款")
        NotificationService.reschedule(context: context)
        Haptics.success()
        dismiss()
    }

    private func refreshBalancesIfPossible() {
        guard let allAccounts = BalanceService.fetchAllAccounts(context),
              let allTxns = BalanceService.fetchAllTransactions(context) else { return }
        BalanceService.refreshAll(accounts: allAccounts, transactions: allTxns)
    }
}
/// K27 补齐：贷款编辑页。
///
/// 只改「不影响已生成还款计划」的字段：名称、放款方、还款账户、每月还款日、备注。
/// 本金 / 期数 / 利率 / 还款方式一律只读——改它们等于重做计划，应该结清旧贷款后新建一条。
struct LoanEditSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let loan: Loan

    @Query private var accounts: [Account]
    @Query private var loans: [Loan]

    @State private var name: String
    @State private var lender: String
    @State private var dueDay: Int
    @State private var paymentAccountId: UUID?
    @State private var note: String

    init(loan: Loan) {
        self.loan = loan
        _name = State(initialValue: loan.name)
        _lender = State(initialValue: loan.lender ?? "")
        _dueDay = State(initialValue: loan.dueDay)
        _paymentAccountId = State(initialValue: loan.paymentAccountId)
        _note = State(initialValue: loan.note ?? "")
    }

    private var paymentAccounts: [Account] {
        AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && !$0.type.isLiability
                && $0.bookId == loan.bookId
        })
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && paymentAccountId != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("编辑贷款", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: canSave)
                        .disabled(!canSave)
                }
                    Form {
                        Section("基本信息") {
                            TextField("名称", text: $name)
                            TextField("放款方（可选）", text: $lender)
                            TextField("备注（可选）", text: $note)
                        }

                        Section("还款") {
                            Picker("还款账户", selection: $paymentAccountId) {
                                Text("请选择").tag(UUID?.none)
                                ForEach(paymentAccounts, id: \.id) { account in
                                    Text(account.name).tag(UUID?.some(account.id))
                                }
                            }
                            Stepper("每月还款日：\(dueDay) 日", value: $dueDay, in: 1...31)
                        }

                        Section {
                            LabeledContent("本金", value: Money.format(loan.principalMinor))
                            LabeledContent("剩余本金", value: Money.format(loan.outstandingPrincipalMinor))
                            LabeledContent("年利率", value: String(format: "%.2f%%", Double(loan.annualRateBp) / 100))
                            LabeledContent("期数", value: "\(loan.termMonths) 期")
                        } header: {
                            Text("不可修改")
                        } footer: {
                            Text("这几项决定已经生成的还款计划与负债账户余额；要调整请先把这笔贷款结清，再新建一条。")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func save() {
        guard let accountId = paymentAccountId else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)

        loan.name = trimmed
        loan.lender = lender.trimmingCharacters(in: .whitespaces).isEmpty ? nil : lender.trimmingCharacters(in: .whitespaces)
        loan.paymentAccountId = accountId
        loan.dueDay = max(1, min(31, dueDay))
        loan.note = note.trimmingCharacters(in: .whitespaces).isEmpty ? nil : note
        loan.updatedAt = Date()

        // 系统负债账户跟着贷款名走，否则资产页会出现「两张名字不一样的同一笔贷款」。
        if let liability = accounts.first(where: { $0.linkedLoanId == loan.id && $0.deletedAt == nil }) {
            liability.name = trimmed
            liability.updatedAt = Date()
        }

        PersistenceGuard.save(context, "编辑贷款")
        NotificationService.reschedule(context: context)
        Haptics.success()
        dismiss()
    }
}
