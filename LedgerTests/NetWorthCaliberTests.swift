import XCTest
import Foundation
@testable import Ledger

/// 净资产口径：贷款账户不进净资产（口径 1A），因此「还本金」这笔从现金转给贷款账户的
/// 转账不能让净资产缩水——否则每还一期，净资产就凭空少一笔本金。
final class NetWorthCaliberTests: XCTestCase {
    private let bookId = UUID()

    private func makeAccount(_ type: AccountType, opening: Int64) -> Account {
        Account(bookId: bookId, name: type.displayName, type: type, openingBalanceMinor: opening)
    }

    func testLoanAccountNeverCountsInTotals() {
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let totals = BalanceService.totals(accounts: [cash, loan], transactions: [], bookId: bookId)
        XCTAssertEqual(totals.assetsMinor, 100_000)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
    }

    func testLoanRepaymentKeepsNetWorthFlat() {
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let repayment = Txn(
            bookId: bookId,
            type: .transfer,
            amountMinor: 5_000,
            accountId: cash.id,
            occurredAt: Date(),
            counterAccountId: loan.id
        )
        let totals = BalanceService.totals(accounts: [cash, loan], transactions: [repayment], bookId: bookId)
        XCTAssertEqual(totals.assetsMinor, 100_000, "还本金对净资产应中性")
        XCTAssertEqual(totals.liabilitiesMinor, 0)
    }

    func testLoanRepaymentKeepsHistoryFlat() {
        let cash = makeAccount(.debit, opening: 100_000)
        let loan = makeAccount(.loan, opening: -60_000)
        let repayment = Txn(
            bookId: bookId,
            type: .transfer,
            amountMinor: 5_000,
            accountId: cash.id,
            occurredAt: Date(),
            counterAccountId: loan.id
        )
        let points = NetWorthHistory.monthly(months: 3, accounts: [cash, loan], transactions: [repayment])
        XCTAssertEqual(points.count, 3)
        XCTAssertTrue(points.allSatisfy { $0.netWorthMinor == 100_000 })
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
