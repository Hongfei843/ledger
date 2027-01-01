import XCTest
import Foundation
@testable import Ledger

/// 两条核心不变量：
/// ① 余额恒等式 balance = opening + Σincome − Σexpense + ΣtransferIn − ΣtransferOut + Σadjustment
/// ② 净资产恒等式 assets − liabilities = netWorth（严格 B 口径：贷款系统账户计入，排除账户、归档、软删除、跨账本隔离）
final class BalanceInvariantTests: XCTestCase {
    private let bookId = UUID()

    private func makeAccount(opening: Int64 = 0, type: AccountType = .debit, book: UUID? = nil) -> Account {
        Account(bookId: book ?? bookId, name: "测试账户", type: type, openingBalanceMinor: opening)
    }

    private func makeTxn(_ type: TxnType, _ amount: Int64, account: UUID, counter: UUID? = nil, book: UUID? = nil) -> Txn {
        Txn(
            bookId: book ?? bookId,
            type: type,
            amountMinor: amount,
            accountId: account,
            counterAccountId: counter
        )
    }

    // MARK: - 余额恒等式

    func testBalanceIdentityExpenseIncomeAdjustment() {
        let a = makeAccount(opening: 10_000)
        let txns = [
            makeTxn(.expense, 2_000, account: a.id),
            makeTxn(.income, 5_000, account: a.id),
            makeTxn(.adjustment, 300, account: a.id),
        ]
        XCTAssertEqual(BalanceService.balance(of: a, transactions: txns, openingBalanceMinor: a.openingBalanceMinor), 13_300)
        XCTAssertEqual(BalanceService.balance(of: a, transactions: txns, openingBalanceMinor: a.openingBalanceMinor),
                       10_000 - 2_000 + 5_000 + 300)
    }

    func testBalanceIdentityTransferConservesTotal() {
        let from = makeAccount(opening: 100_000)
        let to = makeAccount(opening: 0)
        let transfer = makeTxn(.transfer, 30_000, account: from.id, counter: to.id)
        let fromBalance = BalanceService.balance(of: from, transactions: [transfer], openingBalanceMinor: from.openingBalanceMinor)
        let toBalance = BalanceService.balance(of: to, transactions: [transfer], openingBalanceMinor: to.openingBalanceMinor)
        XCTAssertEqual(fromBalance, 70_000)
        XCTAssertEqual(toBalance, 30_000)
        XCTAssertEqual(fromBalance + toBalance, 100_000, "转账不得凭空生灭金额")
    }

    func testBalanceIdentityRefundCountsAsIncome() {
        let a = makeAccount(opening: 10_000)
        let expense = makeTxn(.expense, 5_000, account: a.id)
        let refund = makeTxn(.income, 2_000, account: a.id)
        refund.refundOfTxnId = expense.id
        XCTAssertEqual(BalanceService.balance(of: a, transactions: [expense, refund], openingBalanceMinor: a.openingBalanceMinor), 7_000)
    }

    func testBalanceIdentityAdjustmentCanBeNegative() {
        let a = makeAccount(opening: 5_000)
        let txns = [
            makeTxn(.adjustment, -3_000, account: a.id),
            makeTxn(.adjustment, 800, account: a.id),
        ]
        XCTAssertEqual(BalanceService.balance(of: a, transactions: txns, openingBalanceMinor: a.openingBalanceMinor), 2_800)
    }

    func testBalanceIdentityCreditCardNegativeBalance() {
        let credit = makeAccount(opening: -50_000, type: .credit)
        let debit = makeAccount(opening: 100_000)
        let txns = [
            makeTxn(.expense, 3_000, account: credit.id),
            makeTxn(.income, 8_000, account: credit.id),
            makeTxn(.transfer, 20_000, account: debit.id, counter: credit.id),
        ]
        XCTAssertEqual(BalanceService.balance(of: credit, transactions: txns, openingBalanceMinor: credit.openingBalanceMinor), -25_000)
    }

    func testBalanceIdentityArchivedAccountStillComputes() {
        let a = makeAccount(opening: 10_000)
        a.isArchived = true
        XCTAssertEqual(
            BalanceService.balance(of: a, transactions: [makeTxn(.income, 1_000, account: a.id)], openingBalanceMinor: a.openingBalanceMinor),
            11_000,
            "余额计算不受归档影响；归档只影响 totals 的口径"
        )
    }

    func testBalanceIdentitySoftDeletedTxnIgnored() {
        let a = makeAccount(opening: 10_000)
        let live = makeTxn(.expense, 1_000, account: a.id)
        let deleted = makeTxn(.expense, 400, account: a.id)
        deleted.deletedAt = Date()
        XCTAssertEqual(
            BalanceService.balance(of: a, transactions: [live, deleted], openingBalanceMinor: a.openingBalanceMinor),
            9_000
        )
    }

    func testBalanceIdentityLoanPaymentIgnored() {
        let a = makeAccount(opening: 50_000)
        let payment = makeTxn(.loanPayment, 5_000, account: a.id)
        payment.loanId = UUID()
        XCTAssertEqual(BalanceService.balance(of: a, transactions: [payment], openingBalanceMinor: a.openingBalanceMinor), 50_000)
    }

    // MARK: - 净资产恒等式

    func testNetWorthIncludesLoanSystemAccount() {
        let debit = makeAccount(opening: 100_000, type: .debit)
        let credit = makeAccount(opening: -30_000, type: .credit)
        let loan = makeAccount(opening: -500_000, type: .loan)
        let txns = [makeTxn(.expense, 5_000, account: credit.id)]
        let totals = BalanceService.totals(accounts: [debit, credit, loan], transactions: txns)
        XCTAssertEqual(totals.assetsMinor, 100_000)
        XCTAssertEqual(totals.liabilitiesMinor, 535_000)
        XCTAssertEqual(totals.assetsMinor - totals.liabilitiesMinor, totals.netWorthMinor)
        XCTAssertEqual(totals.netWorthMinor, -435_000, "严格 B：贷款系统账户余额计入总负债与净资产")
    }

    func testNetWorthExcludesFlaggedAccount() {
        let cash = makeAccount(opening: 10_000, type: .cash)
        let excluded = makeAccount(opening: 99_000)
        excluded.includeInNetWorth = false
        let totals = BalanceService.totals(accounts: [cash, excluded], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 10_000)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.assetsMinor - totals.liabilitiesMinor, totals.netWorthMinor)
    }

    func testNetWorthExcludesArchivedAndDeletedAccounts() {
        let cash = makeAccount(opening: 10_000, type: .cash)
        let archived = makeAccount(opening: 50_000)
        archived.isArchived = true
        let deleted = makeAccount(opening: 60_000)
        deleted.deletedAt = Date()
        let totals = BalanceService.totals(accounts: [cash, archived, deleted], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 10_000)
        XCTAssertEqual(totals.netWorthMinor, 10_000)
    }

    func testNetWorthCreditOverpaymentBecomesAsset() {
        let credit = makeAccount(opening: 500, type: .credit) // 溢缴款：正余额
        let totals = BalanceService.totals(accounts: [credit], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 500)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 500, "信用卡溢缴款计资产而不是负债")
    }

    func testNetWorthInvestmentAccountAndTxns() {
        let investment = makeAccount(opening: 100_000, type: .investment)
        let credit = makeAccount(opening: -30_000, type: .credit)
        let txns = [
            makeTxn(.income, 20_000, account: investment.id),
            makeTxn(.expense, 5_000, account: investment.id),
        ]
        let totals = BalanceService.totals(accounts: [investment, credit], transactions: txns)
        XCTAssertEqual(totals.assetsMinor, 115_000)
        XCTAssertEqual(totals.liabilitiesMinor, 30_000)
        XCTAssertEqual(totals.assetsMinor - totals.liabilitiesMinor, totals.netWorthMinor)
        XCTAssertEqual(totals.netWorthMinor, 85_000)
    }

    func testNetWorthScopedToBook() {
        let bookA = UUID()
        let bookB = UUID()
        let cashA = makeAccount(opening: 10_000, type: .cash, book: bookA)
        let cashB = makeAccount(opening: 50_000, type: .cash, book: bookB)
        let txnB = makeTxn(.income, 1_000, account: cashB.id, book: bookB)
        let totalsA = BalanceService.totals(accounts: [cashA, cashB], transactions: [txnB], bookId: bookA)
        XCTAssertEqual(totalsA.assetsMinor, 10_000)
        XCTAssertEqual(totalsA.netWorthMinor, 10_000, "账户与流水双重按账本隔离")
        let totalsB = BalanceService.totals(accounts: [cashA, cashB], transactions: [txnB], bookId: bookB)
        XCTAssertEqual(totalsB.assetsMinor, 51_000)
        XCTAssertEqual(totalsB.assetsMinor - totalsB.liabilitiesMinor, totalsB.netWorthMinor)
    }

    // MARK: - 负债符号契约（编辑页与引导/对账保持一致）

    func testLiabilitySignRoundTrip() {
        // 输入「实际欠款」正数 → 内部负余额 → 录入框回显仍是正数（余额展示不走这里）
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: 5_000, accountType: .credit), -5_000)
        XCTAssertEqual(BalanceService.inputBalance(-5_000, accountType: .credit), 5_000)
        XCTAssertEqual(
            BalanceService.inputBalance(
                BalanceService.signedBalance(fromActualInput: 12_345, accountType: .bnpl),
                accountType: .bnpl
            ),
            12_345
        )
    }

    func testAssetSignIsIdentity() {
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: 8_000, accountType: .debit), 8_000)
        XCTAssertEqual(BalanceService.inputBalance(8_000, accountType: .debit), 8_000)
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: 0, accountType: .credit), 0, "溢缴输入 0 仍为 0")
    }
}
