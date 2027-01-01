import XCTest
import Foundation
@testable import Ledger

final class BalanceTests: XCTestCase {
    private func makeAccount(opening: Int64 = 0, type: AccountType = .debit) -> Account {
        Account(bookId: UUID(), name: "测试", type: type, openingBalanceMinor: opening)
    }

    func testExpenseAndIncome() {
        let account = makeAccount(opening: 100000)
        let expense = Txn(bookId: UUID(), type: .expense, amountMinor: 2000, accountId: account.id)
        let income = Txn(bookId: UUID(), type: .income, amountMinor: 5000, accountId: account.id)

        let balance = BalanceService.balance(
            of: account,
            transactions: [expense, income],
            openingBalanceMinor: account.openingBalanceMinor
        )
        XCTAssertEqual(balance, 103000)
    }

    func testTransferMovesMoney() {
        let from = makeAccount(opening: 100000)
        let to = makeAccount(opening: 0)

        let transfer = Txn(
            bookId: UUID(),
            type: .transfer,
            amountMinor: 30000,
            accountId: from.id,
            counterAccountId: to.id
        )

        XCTAssertEqual(
            BalanceService.balance(of: from, transactions: [transfer], openingBalanceMinor: from.openingBalanceMinor),
            70000
        )
        XCTAssertEqual(
            BalanceService.balance(of: to, transactions: [transfer], openingBalanceMinor: to.openingBalanceMinor),
            30000
        )
    }

    /// 信用卡还款：从储蓄卡转账到信用卡，负债减少，不产生支出
    func testCreditCardRepaymentIsNotExpense() {
        let debit = makeAccount(opening: 100000)
        let credit = makeAccount(opening: -50000, type: .credit)

        let repayment = Txn(
            bookId: UUID(),
            type: .transfer,
            amountMinor: 50000,
            accountId: debit.id,
            counterAccountId: credit.id
        )

        XCTAssertEqual(
            BalanceService.balance(of: credit, transactions: [repayment], openingBalanceMinor: credit.openingBalanceMinor),
            0
        )
        XCTAssertEqual(repayment.type, .transfer)
        XCTAssertFalse(repayment.type.countsAsCashFlow)
    }

    func testDeletedTransactionsAreIgnored() {
        let account = makeAccount(opening: 10000)
        let txn = Txn(bookId: UUID(), type: .expense, amountMinor: 1000, accountId: account.id)
        txn.deletedAt = Date()

        let balance = BalanceService.balance(
            of: account,
            transactions: [txn],
            openingBalanceMinor: account.openingBalanceMinor
        )
        XCTAssertEqual(balance, 10000)
    }

    /// 详情页/明细页的「撤销删除」是把 `deletedAt` 置回 nil，不是新建一条。
    /// 这条路径如果漏了，用户会看到余额少了一笔且再也补不回来，所以单独钉死。
    func testRestoringDeletedTransactionBringsBalanceBack() {
        let account = makeAccount(opening: 100000)
        let expense = Txn(bookId: UUID(), type: .expense, amountMinor: 2500, accountId: account.id)

        XCTAssertEqual(balance(of: account, [expense]), 97500)
        expense.deletedAt = Date()
        XCTAssertEqual(balance(of: account, [expense]), 100000)

        expense.deletedAt = nil
        XCTAssertEqual(balance(of: account, [expense]), 97500, "撤销删除后余额必须回到删之前")

        // 转账要两边一起回：转出方减、转入方加
        let other = makeAccount(opening: 0)
        let transfer = Txn(
            bookId: UUID(),
            type: .transfer,
            amountMinor: 8000,
            accountId: account.id,
            counterAccountId: other.id
        )
        transfer.deletedAt = Date()
        XCTAssertEqual(balance(of: account, [transfer]), 100000)
        XCTAssertEqual(balance(of: other, [transfer]), 0)

        transfer.deletedAt = nil
        XCTAssertEqual(balance(of: account, [transfer]), 92000)
        XCTAssertEqual(balance(of: other, [transfer]), 8000)
    }

    /// 账户缓存余额是列表页直接读的字段，撤销删除后必须跟着刷新，
    /// 否则列表还显示旧值，直到下一次全量刷新才纠正。
    func testRefreshWritesCachedBalanceAfterRestore() {
        let account = makeAccount(opening: 50000)
        let expense = Txn(bookId: UUID(), type: .expense, amountMinor: 12000, accountId: account.id)

        expense.deletedAt = Date()
        BalanceService.refresh(account: account, transactions: [expense])
        XCTAssertEqual(account.cachedBalanceMinor, 50000)

        expense.deletedAt = nil
        BalanceService.refresh(account: account, transactions: [expense])
        XCTAssertEqual(account.cachedBalanceMinor, 38000)
    }

    private func balance(of account: Account, _ txns: [Txn]) -> Int64 {
        BalanceService.balance(of: account, transactions: txns, openingBalanceMinor: account.openingBalanceMinor)
    }

    func testTotalsAreConsistentAndScopedToBook() {
        let bookA = UUID()
        let bookB = UUID()
        let cash = Account(bookId: bookA, name: "现金", type: .cash, openingBalanceMinor: 10_000)
        let credit = Account(bookId: bookA, name: "信用卡", type: .credit, openingBalanceMinor: -3_000)
        let excluded = Account(bookId: bookA, name: "专用", type: .cash, openingBalanceMinor: 99_000)
        excluded.includeInNetWorth = false
        let otherBook = Account(bookId: bookB, name: "其他账本", type: .cash, openingBalanceMinor: 50_000)
        let loan = Account(bookId: bookA, name: "房贷", type: .loan, openingBalanceMinor: -500_000)

        let totals = BalanceService.totals(
            accounts: [cash, credit, excluded, otherBook, loan],
            transactions: [],
            bookId: bookA
        )
        // 严格 B：同账本的贷款账户 -500_000 也计入总负债；排除账户与其他账本不计入。
        XCTAssertEqual(totals.assetsMinor, 10_000)
        XCTAssertEqual(totals.liabilitiesMinor, 503_000)
        XCTAssertEqual(totals.netWorthMinor, -493_000)
        XCTAssertEqual(totals.assetsMinor - totals.liabilitiesMinor, totals.netWorthMinor)
    }

    func testCreditOverpaymentCountsAsAssetInsteadOfLiability() {
        let credit = Account(bookId: UUID(), name: "信用卡", type: .credit, openingBalanceMinor: 500)
        let totals = BalanceService.totals(accounts: [credit], transactions: [])
        XCTAssertEqual(totals.assetsMinor, 500)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 500)
    }

    func testLiabilityActualDebtAndSignedBalanceConversion() {
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: 1_200, accountType: .credit), -1_200)
        XCTAssertEqual(BalanceService.signedBalance(fromActualInput: -200, accountType: .credit), 200)
        XCTAssertEqual(BalanceService.inputBalance(-1_200, accountType: .credit), 1_200)
        XCTAssertEqual(BalanceService.inputBalance(1_200, accountType: .cash), 1_200)
    }
}
