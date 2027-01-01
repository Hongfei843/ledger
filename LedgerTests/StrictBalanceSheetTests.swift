import XCTest
import Foundation
import SwiftData
@testable import Ledger

/// 严格资产负债表口径 B 守恒测试：
/// 所有未删除、未归档、计入净资产的账户（含贷款、借出应收、借入应付）都按带符号余额计入，
/// 正余额进总资产，负余额绝对值进总负债；任何账户间转账不改变「总资产 − 总负债」。
final class StrictBalanceSheetTests: XCTestCase {
    private let bookId = UUID()

    private func makeAccount(
        _ type: AccountType,
        opening: Int64,
        name: String = "测试账户",
        book: UUID? = nil
    ) -> Account {
        Account(bookId: book ?? bookId, name: name, type: type, openingBalanceMinor: opening)
    }

    private func makeTxn(
        _ type: TxnType,
        _ amount: Int64,
        from accountId: UUID,
        to counterAccountId: UUID? = nil,
        at date: Date = Date(),
        book: UUID? = nil
    ) -> Txn {
        Txn(
            bookId: book ?? bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date,
            counterAccountId: counterAccountId
        )
    }

    private func eligibleAccounts(_ accounts: [Account]) -> [Account] {
        accounts.filter { $0.deletedAt == nil && !$0.isArchived && $0.includeInNetWorth }
    }

    private func signedSum(of accounts: [Account], txns: [Txn]) -> Int64 {
        accounts.reduce(Int64(0)) { partial, account in
            partial + BalanceService.balance(of: account, transactions: txns, openingBalanceMinor: account.openingBalanceMinor)
        }
    }

    // MARK: - 贷款与往来账户计入口径

    func testLoanAccountIsIncludedInLiabilities() {
        let cash = makeAccount(.debit, opening: 1_000_000)
        let loan = makeAccount(.loan, opening: -800_000)
        let totals = BalanceService.totals(accounts: [cash, loan], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 1_000_000)
        XCTAssertEqual(totals.liabilitiesMinor, 800_000)
        XCTAssertEqual(totals.netWorthMinor, 200_000)
    }

    func testTransferFromLoanToBankIsNotSkipped() {
        // 放款转账方向：贷款负债账户转出 → 银行卡转入（模拟选了放款到账账户的新建贷款）
        let bank = makeAccount(.debit, opening: 200_000)
        let loan = makeAccount(.loan, opening: 0)
        let disbursement = makeTxn(.transfer, 500_000, from: loan.id, to: bank.id)

        let totals = BalanceService.totals(accounts: [bank, loan], transactions: [disbursement])
        XCTAssertEqual(totals.assetsMinor, 700_000, "银行资产 +5000 元")
        XCTAssertEqual(totals.liabilitiesMinor, 500_000, "贷款负债账户余额 -5000 元计入总负债")
        XCTAssertEqual(totals.netWorthMinor, 200_000, "放款到账使总资产与总负债等额增加，净资产不变")
    }

    func testTransferIntoLoanAccountIsNotSkipped() {
        // 还本金方向：银行卡转出 → 贷款负债账户转入
        let bank = makeAccount(.debit, opening: 1_000_000)
        let loan = makeAccount(.loan, opening: -600_000)
        let repayPrincipal = makeTxn(.transfer, 50_000, from: bank.id, to: loan.id)

        let totals = BalanceService.totals(accounts: [bank, loan], transactions: [repayPrincipal])
        XCTAssertEqual(totals.assetsMinor, 950_000, "银行卡从 10000 元变为 9500 元")
        XCTAssertEqual(totals.liabilitiesMinor, 550_000, "贷款欠款从 6000 元降为 5500 元")
        XCTAssertEqual(totals.netWorthMinor, 400_000, "还本金不改变净资产")
    }

    func testLoanInterestExpenseReducesNetWorthOnly() {
        let bank = makeAccount(.debit, opening: 1_000_000)
        let loan = makeAccount(.loan, opening: -600_000)
        let interest = makeTxn(.expense, 12_000, from: bank.id)
        XCTAssertTrue(interest.type.countsAsCashFlow)

        let totals = BalanceService.totals(accounts: [bank, loan], transactions: [interest])
        XCTAssertEqual(totals.assetsMinor, 988_000)
        XCTAssertEqual(totals.liabilitiesMinor, 600_000, "付息不减少贷款本金负债")
        XCTAssertEqual(totals.netWorthMinor, 388_000, "付息使净资产等额减少")
    }

    func testLoanOverpaymentCountsAsAssetNotNegativeLiability() {
        let loan = makeAccount(.loan, opening: -10_000)
        let overpay = makeTxn(.transfer, 15_000, from: UUID(), to: loan.id)
        let totals = BalanceService.totals(accounts: [loan], transactions: [overpay])
        XCTAssertEqual(totals.assetsMinor, 5_000, "贷款账户溢缴为正余额时计入总资产")
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 5_000)
    }

    func testLoanPaymentTypeIgnoredByTotals() {
        let bank = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -50_000)
        let payment = makeTxn(.loanPayment, 20_000, from: bank.id)
        let totals = BalanceService.totals(accounts: [bank, loan], transactions: [payment])
        XCTAssertEqual(totals.assetsMinor, 100_000)
        XCTAssertEqual(totals.liabilitiesMinor, 50_000)
    }

    func testLoanToLoanTransferLeavesAggregateLiabilitiesUnchanged() {
        let loanA = makeAccount(.loan, opening: -50_000)
        let loanB = makeAccount(.loan, opening: -30_000)
        let move = makeTxn(.transfer, 10_000, from: loanA.id, to: loanB.id)
        let totals = BalanceService.totals(accounts: [loanA, loanB], transactions: [move])
        XCTAssertEqual(totals.liabilitiesMinor, 80_000, "loanA 变 -60000、loanB 变 -20000，总负债仍 80000")
        XCTAssertEqual(totals.assetsMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, -80_000)
    }

    func testDebtTrackingAccountTypesInTotals() {
        let receivable = makeAccount(.receivable, opening: 80_000, name: "借出 · 同学甲")
        let payable = makeAccount(.payable, opening: -45_000, name: "借入 · 同事乙")
        let totals = BalanceService.totals(accounts: [receivable, payable], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 80_000, "借出应收是正资产")
        XCTAssertEqual(totals.liabilitiesMinor, 45_000, "借入应付是负债")
        XCTAssertEqual(totals.netWorthMinor, 35_000)
    }

    func testNewAccountTypesPropertiesAndRawValues() {
        XCTAssertEqual(AccountType.receivable.rawValue, "receivable")
        XCTAssertEqual(AccountType.payable.rawValue, "payable")
        XCTAssertEqual(AccountType(rawValue: "receivable"), .receivable)
        XCTAssertEqual(AccountType(rawValue: "payable"), .payable)
        XCTAssertEqual(AccountType.receivable.displayName, "借出应收")
        XCTAssertEqual(AccountType.payable.displayName, "借入应付")
        XCTAssertFalse(AccountType.receivable.isLiability)
        XCTAssertTrue(AccountType.payable.isLiability)
        XCTAssertFalse(AccountType.receivable.isCreditLike)
        XCTAssertFalse(AccountType.payable.isCreditLike)
        XCTAssertEqual(AccountType.receivable.iconSymbol, "arrow.up.right.circle")
        XCTAssertEqual(AccountType.payable.iconSymbol, "arrow.down.left.circle")

        let payableAccount = makeAccount(.payable, opening: -12_345)
        XCTAssertEqual(payableAccount.type, .payable)
        XCTAssertEqual(payableAccount.typeRaw, "payable")
        XCTAssertFalse(payableAccount.isSystem, "Account.init 只对 .loan 默认 isSystem，往来账户由 DebtLedger 显式置 true")
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: 12_345, accountType: .payable), -12_345)
        XCTAssertEqual(BalanceService.inputBalance(-12_345, accountType: .payable), 12_345)

        let manualTypes = AccountType.allCases.filter { $0 != .loan && $0 != .receivable && $0 != .payable }
        XCTAssertFalse(manualTypes.contains(.loan))
        XCTAssertFalse(manualTypes.contains(.receivable))
        XCTAssertFalse(manualTypes.contains(.payable))
        XCTAssertTrue(manualTypes.contains(.cash))
        XCTAssertTrue(manualTypes.contains(.debit))
    }

    // MARK: - 恒等式：totals == balance(of:) == refreshAll(cachedBalanceMinor)

    func testTotalsMatchPerAccountBalanceAndRefreshAllAcrossMixedPortfolio() {
        let cash = makeAccount(.cash, opening: 50_000)
        let debitOverdrawn = makeAccount(.debit, opening: -3_000)
        let creditOverpaid = makeAccount(.credit, opening: 1_200)
        let creditDebt = makeAccount(.credit, opening: -20_000)
        let loan = makeAccount(.loan, opening: -300_000)
        let receivable = makeAccount(.receivable, opening: 0)
        receivable.isSystem = true
        let payable = makeAccount(.payable, opening: 0)
        payable.isSystem = true
        let excluded = makeAccount(.debit, opening: 999_999)
        excluded.includeInNetWorth = false
        let archived = makeAccount(.debit, opening: 888_888)
        archived.isArchived = true
        let deleted = makeAccount(.loan, opening: -777_777)
        deleted.deletedAt = Date()

        let accounts = [cash, debitOverdrawn, creditOverpaid, creditDebt, loan, receivable, payable, excluded, archived, deleted]
        let deletedTxn = makeTxn(.expense, 123_456, from: cash.id)
        deletedTxn.deletedAt = Date()

        let txns: [Txn] = [
            makeTxn(.income, 10_000, from: cash.id),
            makeTxn(.expense, 4_000, from: cash.id),
            makeTxn(.transfer, 30_000, from: cash.id, to: loan.id),
            makeTxn(.transfer, 12_000, from: cash.id, to: receivable.id),
            makeTxn(.transfer, 8_000, from: payable.id, to: cash.id),
            makeTxn(.adjustment, 500, from: creditDebt.id),
            makeTxn(.adjustment, -700, from: debitOverdrawn.id),
            makeTxn(.loanPayment, 5_000, from: cash.id),
            deletedTxn
        ]

        BalanceService.refreshAll(accounts: accounts, transactions: txns)
        let eligible = eligibleAccounts(accounts)
        for account in eligible {
            let single = BalanceService.balance(of: account, transactions: txns, openingBalanceMinor: account.openingBalanceMinor)
            XCTAssertEqual(account.cachedBalanceMinor, single, "refreshAll 缓存必须等于 balance(of:)：\(account.name)")
        }

        let totals = BalanceService.totals(accounts: accounts, transactions: txns)
        var expectedAssets: Int64 = 0
        var expectedLiabilities: Int64 = 0
        for account in eligible {
            let balance = BalanceService.balance(of: account, transactions: txns, openingBalanceMinor: account.openingBalanceMinor)
            if balance >= 0 { expectedAssets += balance } else { expectedLiabilities += -balance }
        }
        XCTAssertEqual(totals.assetsMinor, expectedAssets)
        XCTAssertEqual(totals.liabilitiesMinor, expectedLiabilities)
        XCTAssertEqual(totals.assetsMinor - totals.liabilitiesMinor, signedSum(of: eligible, txns: txns))
        XCTAssertEqual(totals.netWorthMinor, BalanceService.netWorth(accounts: accounts, transactions: txns))

        // 任意一笔普通转账前后，净资产不变
        let beforeNetWorth = totals.netWorthMinor
        let extraMove = makeTxn(.transfer, 2_500, from: cash.id, to: loan.id)
        let after = BalanceService.totals(accounts: accounts, transactions: txns + [extraMove])
        XCTAssertEqual(after.netWorthMinor, beforeNetWorth, "任何 eligible 账户间转账净资产恒不变")
        XCTAssertEqual(after.assetsMinor - after.liabilitiesMinor, signedSum(of: eligible, txns: txns + [extraMove]))
    }

    // MARK: - bookId / includeInNetWorth / 归档 / 软删除过滤

    func testBookIdIsolationWithLoansAndTrackingAccounts() {
        let bookA = UUID()
        let bookB = UUID()
        let bankA = makeAccount(.debit, opening: 100_000, book: bookA)
        let loanA = makeAccount(.loan, opening: -40_000, book: bookA)
        let bankB = makeAccount(.debit, opening: 500_000, book: bookB)
        let payableB = makeAccount(.payable, opening: -70_000, book: bookB)

        let txnA = makeTxn(.income, 10_000, from: bankA.id, book: bookA)
        let txnB = makeTxn(.income, 99_000, from: bankB.id, book: bookB)
        // 跨账本流水挂到 bookA 账户但流水本身 bookId 为 B 时，totals(bookId: B) 也不会混入 A 的账户。
        let accounts = [bankA, loanA, bankB, payableB]

        let totalsA = BalanceService.totals(accounts: accounts, transactions: [txnA, txnB], bookId: bookA)
        XCTAssertEqual(totalsA.assetsMinor, 110_000)
        XCTAssertEqual(totalsA.liabilitiesMinor, 40_000)
        XCTAssertEqual(totalsA.netWorthMinor, 70_000)

        let totalsB = BalanceService.totals(accounts: accounts, transactions: [txnA, txnB], bookId: bookB)
        XCTAssertEqual(totalsB.assetsMinor, 599_000)
        XCTAssertEqual(totalsB.liabilitiesMinor, 70_000)
        XCTAssertEqual(totalsB.netWorthMinor, 529_000)

        let totalsAll = BalanceService.totals(accounts: accounts, transactions: [txnA, txnB], bookId: nil)
        XCTAssertEqual(totalsAll.netWorthMinor, totalsA.netWorthMinor + totalsB.netWorthMinor)
    }

    func testIncludeInNetWorthFalseStillExcludesLoanAndTrackingAccounts() {
        let cash = makeAccount(.cash, opening: 10_000)
        let loan = makeAccount(.loan, opening: -500_000)
        loan.includeInNetWorth = false
        let receivable = makeAccount(.receivable, opening: 60_000)
        receivable.includeInNetWorth = false
        let payable = makeAccount(.payable, opening: -40_000)
        payable.includeInNetWorth = false

        let totals = BalanceService.totals(accounts: [cash, loan, receivable, payable], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 10_000)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 10_000)
    }

    func testArchivedAndDeletedLoanAccountsExcluded() {
        let loanArchived = makeAccount(.loan, opening: -200_000)
        loanArchived.isArchived = true
        let loanDeleted = makeAccount(.loan, opening: -300_000)
        loanDeleted.deletedAt = Date()
        let totals = BalanceService.totals(accounts: [loanArchived, loanDeleted], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 0)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 0)
    }

    func testSoftDeletedRepaymentRestoresAndReapplies() {
        let bank = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let repay = makeTxn(.transfer, 10_000, from: bank.id, to: loan.id)
        XCTAssertEqual(BalanceService.totals(accounts: [bank, loan], transactions: [repay]).netWorthMinor, 40_000)

        repay.deletedAt = Date()
        let without = BalanceService.totals(accounts: [bank, loan], transactions: [repay])
        XCTAssertEqual(without.assetsMinor, 100_000)
        XCTAssertEqual(without.liabilitiesMinor, 60_000)

        repay.deletedAt = nil
        let restored = BalanceService.totals(accounts: [bank, loan], transactions: [repay])
        XCTAssertEqual(restored.assetsMinor, 90_000)
        XCTAssertEqual(restored.liabilitiesMinor, 50_000)
        XCTAssertEqual(restored.netWorthMinor, 40_000)
    }

    // MARK: - NetWorthHistory 与 totals 同口径

    func testNetWorthHistoryMatchesTotalsAtEveryMonthCutoff() {
        let calendar = AppCalendar.gregorian
        let currentStart = AppCalendar.startOfMonth(Date())
        let endingAt = calendar.date(byAdding: .day, value: 10, to: currentStart) ?? currentStart
        guard let twoMonthsAgo = calendar.date(byAdding: .month, value: -2, to: currentStart),
              let oneMonthAgo = calendar.date(byAdding: .month, value: -1, to: currentStart) else {
            return XCTFail("日期构造失败")
        }

        let bank = makeAccount(.debit, opening: 1_000_000)
        let loan = makeAccount(.loan, opening: -500_000)
        let receivable = makeAccount(.receivable, opening: 0)
        let excluded = makeAccount(.debit, opening: 50_000)
        excluded.includeInNetWorth = false
        let archived = makeAccount(.debit, opening: 60_000)
        archived.isArchived = true

        let txns = [
            makeTxn(.transfer, 100_000, from: loan.id, to: bank.id, at: twoMonthsAgo.addingTimeInterval(86_400)),
            makeTxn(.expense, 8_000, from: bank.id, at: twoMonthsAgo.addingTimeInterval(2 * 86_400)),
            makeTxn(.transfer, 20_000, from: bank.id, to: loan.id, at: oneMonthAgo.addingTimeInterval(86_400)),
            makeTxn(.transfer, 15_000, from: bank.id, to: receivable.id, at: oneMonthAgo.addingTimeInterval(2 * 86_400)),
            makeTxn(.expense, 3_000, from: bank.id, at: currentStart.addingTimeInterval(2 * 86_400))
        ]
        let accounts = [bank, loan, receivable, excluded, archived]
        let points = NetWorthHistory.monthly(months: 3, endingAt: endingAt, accounts: accounts, transactions: txns)
        XCTAssertEqual(points.count, 3)

        for point in points {
            let txnsBeforeCutoff = txns.filter { $0.occurredAt < point.cutoff }
            let totalsAtCutoff = BalanceService.totals(accounts: accounts, transactions: txnsBeforeCutoff)
            XCTAssertEqual(point.assetsMinor, totalsAtCutoff.assetsMinor, "截止 \(point.cutoff) 总资产口径不一致")
            XCTAssertEqual(point.liabilitiesMinor, totalsAtCutoff.liabilitiesMinor, "截止 \(point.cutoff) 总负债口径不一致")
            XCTAssertEqual(point.netWorthMinor, totalsAtCutoff.netWorthMinor, "截止 \(point.cutoff) 净资产口径不一致")
        }

        // 还本金的月份（上个月）净资产只减了支出利息，不受 20000 还本影响；放款月总资产与总负债同增、净资产减利息。
        XCTAssertEqual(points[0].netWorthMinor, 492_000) // 1000000 - 500000 - 8000 支出
        XCTAssertEqual(points[1].netWorthMinor, 492_000, "借出与还本均为资产内部划转，历史净资产保持平直")
        XCTAssertEqual(points[2].netWorthMinor, 489_000, "本月支出 3000 后净资产减少 3000")
    }

    func testNetWorthHistoryUsesStrictLessThanCutoff() {
        let calendar = AppCalendar.gregorian
        let currentStart = AppCalendar.startOfMonth(Date())
        let previousStart = calendar.date(byAdding: .month, value: -1, to: currentStart) ?? currentStart
        let endingAt = currentStart.addingTimeInterval(3 * 86_400)
        let bank = makeAccount(.debit, opening: 10_000)
        let atCutoff = makeTxn(.expense, 5_000, from: bank.id, at: currentStart)
        let beforeCutoff = makeTxn(.expense, 2_000, from: bank.id, at: currentStart.addingTimeInterval(-1))

        let points = NetWorthHistory.monthly(months: 2, endingAt: endingAt, accounts: [bank], transactions: [atCutoff, beforeCutoff])
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].monthStart, previousStart)
        XCTAssertEqual(points[0].cutoff, currentStart)
        XCTAssertEqual(points[0].netWorthMinor, 8_000, "cutoff 当天 0 点整的流水不计入上月（occurredAt < cutoff）")
        XCTAssertEqual(points[1].netWorthMinor, 3_000, "本月截止 endingAt 前全部生效：10000 - 2000 - 5000")
    }

    func testLoanRepaymentAndInterestHistoryTrajectory() {
        let calendar = AppCalendar.gregorian
        let currentStart = AppCalendar.startOfMonth(Date())
        let endingAt = currentStart.addingTimeInterval(15 * 86_400)
        let bank = makeAccount(.debit, opening: 500_000)
        let loan = makeAccount(.loan, opening: -200_000)

        let repay = makeTxn(.transfer, 20_000, from: bank.id, to: loan.id, at: currentStart.addingTimeInterval(5 * 86_400))
        let interest = makeTxn(.expense, 2_000, from: bank.id, at: currentStart.addingTimeInterval(5 * 86_400 + 60))

        let points = NetWorthHistory.monthly(months: 2, endingAt: endingAt, accounts: [bank, loan], transactions: [repay, interest])
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].netWorthMinor, 300_000, "上月末尚未还款，净资产 3000 元")
        XCTAssertEqual(points[1].netWorthMinor, 298_000, "本月还本 200 元不改净资产，利息 20 元使净资产降至 2980 元")
        XCTAssertEqual(points[1].assetsMinor, 478_000)
        XCTAssertEqual(points[1].liabilitiesMinor, 180_000)
    }

    // MARK: - 内存 SwiftData：贷款全周期双边守恒

    private var containers: [ModelContainer] = []

    override func tearDown() {
        containers = []
        super.tearDown()
    }

    @MainActor
    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        containers.append(container)
        return container.mainContext
    }

    @MainActor
    func testSwiftDataLoanDisbursementRepaymentAndPrepayConservation() throws {
        let context = makeContext()
        let book = Book()
        context.insert(book)
        let bank = Account(bookId: book.id, name: "储蓄卡", type: .debit, openingBalanceMinor: 1_000_000)
        context.insert(bank)
        XCTAssertTrue(PersistenceGuard.save(context, "造贷款测试账户"))

        let loan = Loan(
            bookId: book.id,
            name: "测试消费贷",
            type: .consumerInstallment,
            principalMinor: 600_000,
            annualRateBp: 600,
            termMonths: 12,
            startDate: Date(),
            firstDueDate: Date(),
            dueDay: 1,
            repaymentMethod: .equalInstallment,
            paymentAccountId: bank.id
        )
        context.insert(loan)

        // 与 NewLoanSheet「记录放款到账」完全一致的写入：期初 0 + 负债账户转出到银行 + loanId 锁定。
        let liability = Account(bookId: book.id, name: loan.name, type: .loan, openingBalanceMinor: 0)
        liability.isSystem = true
        liability.linkedLoanId = loan.id
        context.insert(liability)
        let disbursement = Txn(
            bookId: book.id,
            type: .transfer,
            amountMinor: loan.principalMinor,
            accountId: liability.id,
            occurredAt: loan.startDate,
            counterAccountId: bank.id,
            note: "放款 · \(loan.name)"
        )
        disbursement.loanId = loan.id
        context.insert(disbursement)
        XCTAssertTrue(PersistenceGuard.save(context, "落盘贷款与放款流水"))

        guard let txns1 = BalanceService.fetchAllTransactions(context) else {
            return XCTFail("读取流水失败")
        }
        BalanceService.refreshAll(accounts: [bank, liability], transactions: txns1)
        XCTAssertTrue(PersistenceGuard.save(context, "保存放款"))

        let totals1 = BalanceService.totals(accounts: [bank, liability], transactions: txns1, bookId: book.id)
        XCTAssertEqual(bank.cachedBalanceMinor, 1_600_000, "银行卡期初 10000 + 放款 6000 = 16000 元")
        XCTAssertEqual(liability.cachedBalanceMinor, -600_000)
        XCTAssertEqual(totals1.assetsMinor, 1_600_000)
        XCTAssertEqual(totals1.liabilitiesMinor, 600_000)
        XCTAssertEqual(totals1.netWorthMinor, 1_000_000, "放款后净资产仍等于原银行卡余额")
        XCTAssertFalse(disbursement.canEditInEntrySheet)
        XCTAssertFalse(disbursement.canDeleteFromTransactionList)

        // 与 LoanDetailView.repay 完全一致的还款：本金 transfer + 利息 expense
        let principalPart: Int64 = 45_000
        let interestPart: Int64 = 3_000
        let repayTransfer = Txn(
            bookId: book.id,
            type: .transfer,
            amountMinor: principalPart,
            accountId: bank.id,
            counterAccountId: liability.id,
            note: "还款 · 第1期"
        )
        repayTransfer.loanId = loan.id
        context.insert(repayTransfer)
        let interestExpense = Txn(
            bookId: book.id,
            type: .expense,
            amountMinor: interestPart,
            accountId: bank.id,
            note: "利息 · 第1期"
        )
        interestExpense.loanId = loan.id
        context.insert(interestExpense)
        loan.outstandingPrincipalMinor -= principalPart
        XCTAssertTrue(PersistenceGuard.save(context, "落盘首期还款流水"))

        guard let allAccounts = BalanceService.fetchAllAccounts(context),
              let txns2 = BalanceService.fetchAllTransactions(context) else {
            return XCTFail("读取账户或流水失败")
        }
        BalanceService.refreshAll(accounts: allAccounts, transactions: txns2)
        XCTAssertTrue(PersistenceGuard.save(context, "保存首期还款"))

        let totals2 = BalanceService.totals(accounts: allAccounts, transactions: txns2, bookId: book.id)
        XCTAssertEqual(totals2.assetsMinor, 1_552_000, "现金减少本金 450 + 利息 30 元（15520 元）")
        XCTAssertEqual(totals2.liabilitiesMinor, 555_000, "贷款负债从 6000 降到 5550 元")
        XCTAssertEqual(totals2.netWorthMinor, 997_000, "净资产只减少利息 30 元")
        XCTAssertEqual(loan.outstandingPrincipalMinor, 555_000)
        XCTAssertEqual(-liability.cachedBalanceMinor, loan.outstandingPrincipalMinor, "负债账户欠款与计划剩余本金天然一致")
    }
}
