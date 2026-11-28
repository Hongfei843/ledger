import XCTest
import Foundation
@testable import Ledger

/// 还款金额大于未结清合计时的核销边界：
/// 每单封顶、剩余返回 leftover、已结清账单不重复累计、rebuild 幂等。
final class StatementSettlementOverpayTests: XCTestCase {
    private let calendar = AppCalendar.gregorian
    private let accountId = UUID()

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return calendar.date(from: comps)!
    }

    private func makeStatement(due: Date, amount: Int64) -> Statement {
        Statement(
            accountId: accountId,
            periodMonth: "2026-11",
            billAmountMinor: amount,
            minimumPaymentMinor: 100_00,
            dueDate: due
        )
    }

    func testOverpaySettlesAllAndLeavesLeftover() {
        let early = makeStatement(due: date(2026, 3, 10), amount: 30_000)
        let later = makeStatement(due: date(2026, 3, 20), amount: 20_000)
        let statements = [later, early] // 故意乱序：应按到期日排序，不依赖传入顺序

        let leftover = StatementSettlementService.apply(
            paymentMinor: 100_000,
            statements: statements,
            at: date(2026, 3, 15)
        )

        XCTAssertEqual(leftover, 50_000)
        XCTAssertEqual(early.paidAmountMinor, 30_000, "已还金额不得超过账单额")
        XCTAssertEqual(later.paidAmountMinor, 20_000)
        XCTAssertEqual(early.outstandingMinor, 0)
        XCTAssertEqual(later.outstandingMinor, 0)
        XCTAssertEqual(early.status, .paid)
        XCTAssertEqual(later.status, .paid)
    }

    func testOverpayDoesNotAccumulateOnSettledStatements() {
        let statement = makeStatement(due: date(2026, 3, 10), amount: 30_000)
        let statements = [statement]

        let firstLeftover = StatementSettlementService.apply(paymentMinor: 100_000, statements: statements, at: date(2026, 3, 15))
        XCTAssertEqual(firstLeftover, 70_000)
        XCTAssertEqual(statement.paidAmountMinor, 30_000)

        let secondLeftover = StatementSettlementService.apply(paymentMinor: 10_000, statements: statements, at: date(2026, 3, 16))
        XCTAssertEqual(secondLeftover, 10_000, "已结清账单不参与分摊，超额部分原样返回")
        XCTAssertEqual(statement.paidAmountMinor, 30_000, "重复还款不得叠加到已结清账单")
    }

    func testRebuildIdempotentAfterOverpay() {
        let early = makeStatement(due: date(2026, 3, 10), amount: 30_000)
        let later = makeStatement(due: date(2026, 3, 20), amount: 20_000)
        let statements = [early, later]

        let debitId = UUID()
        let payment = Txn(
            bookId: UUID(),
            type: .transfer,
            amountMinor: 100_000,
            accountId: debitId,
            counterAccountId: accountId
        )
        payment.occurredAt = date(2026, 3, 15)

        StatementSettlementService.rebuild(accountId: accountId, transactions: [payment], statements: statements)
        StatementSettlementService.rebuild(accountId: accountId, transactions: [payment], statements: statements)

        XCTAssertEqual(early.paidAmountMinor, 30_000, "rebuild 先清零再分配，连续两次不得翻倍")
        XCTAssertEqual(later.paidAmountMinor, 20_000)
        XCTAssertEqual(early.outstandingMinor, 0)
        XCTAssertEqual(later.outstandingMinor, 0)
    }
}
