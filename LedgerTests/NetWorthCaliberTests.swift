import XCTest
import Foundation
@testable import Ledger

/// 严格资产负债表口径 B：贷款账户计入净资产（负余额计入总负债），
/// 「还本金」从现金转给贷款账户时现金资产减少、贷款负债同步减少，净资产保持不变；
/// 付息才是支出，使净资产减少。
final class NetWorthCaliberTests: XCTestCase {
    private let bookId = UUID()

    private func makeAccount(_ type: AccountType, opening: Int64) -> Account {
        Account(bookId: bookId, name: type.displayName, type: type, openingBalanceMinor: opening)
    }

    func testLoanAccountCountsInStrictBalanceSheet() {
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let totals = BalanceService.totals(accounts: [cash, loan], transactions: [], bookId: bookId)
        XCTAssertEqual(totals.assetsMinor, 100_000)
        XCTAssertEqual(totals.liabilitiesMinor, 60_000)
        XCTAssertEqual(totals.netWorthMinor, 40_000)
    }

    func testLoanRepaymentKeepsNetWorthFlat() {
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let before = BalanceService.totals(accounts: [cash, loan], transactions: [], bookId: bookId)
        XCTAssertEqual(before.assetsMinor, 100_000)
        XCTAssertEqual(before.liabilitiesMinor, 60_000)
        XCTAssertEqual(before.netWorthMinor, 40_000)

        let repayment = Txn(
            bookId: bookId,
            type: .transfer,
            amountMinor: 5_000,
            accountId: cash.id,
            occurredAt: Date(),
            counterAccountId: loan.id
        )
        let totals = BalanceService.totals(accounts: [cash, loan], transactions: [repayment], bookId: bookId)
        XCTAssertEqual(totals.assetsMinor, 95_000, "还本金 50 元后现金从 1000 元变 950 元")
        XCTAssertEqual(totals.liabilitiesMinor, 55_000, "还本金后贷款负债从 600 元变 550 元")
        XCTAssertEqual(totals.netWorthMinor, before.netWorthMinor, "还本金只减少资产与负债，不改变净资产")
    }

    func testLoanRepaymentKeepsHistoryFlat() {
        let now = Date()
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let repayment = Txn(
            bookId: bookId,
            type: .transfer,
            amountMinor: 5_000,
            accountId: cash.id,
            occurredAt: now.addingTimeInterval(-60),
            counterAccountId: loan.id
        )
        let points = NetWorthHistory.monthly(months: 3, endingAt: now, accounts: [cash, loan], transactions: [repayment])
        XCTAssertEqual(points.count, 3)
        XCTAssertTrue(points.allSatisfy { $0.netWorthMinor == 40_000 }, "含贷款后历史净资产初始为 4 万，还本后仍平直为 4 万")
        XCTAssertEqual(points.last?.assetsMinor, 95_000)
        XCTAssertEqual(points.last?.liabilitiesMinor, 55_000)
    }

    func testTransferToSpendingAccountStillMovesMoney() {
        let cash = makeAccount(.debit, opening: 100_000)
        let wallet = makeAccount(.ewallet, opening: 0)
        let move = Txn(
            bookId: bookId,
            type: .transfer,
            amountMinor: 20_000,
            accountId: cash.id,
            occurredAt: Date(),
            counterAccountId: wallet.id
        )
        let totals = BalanceService.totals(accounts: [cash, wallet], transactions: [move], bookId: bookId)
        XCTAssertEqual(totals.assetsMinor, 100_000, "账户之间挪钱不改变净资产")
    }
}
