import XCTest
import SwiftData
@testable import Ledger

final class BudgetServiceTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private let bookId = UUID()
    private var accountId = UUID()
    private var foodId = UUID()
    private var transportId = UUID()

    private func makeTxn(
        _ type: TxnType,
        minor: Int64,
        day: Date,
        categoryId: UUID? = nil,
        book: UUID? = nil,
        refundOf: UUID? = nil
    ) -> Txn {
        let txn = Txn(
            bookId: book ?? bookId,
            type: type,
            amountMinor: minor,
            accountId: accountId,
            occurredAt: day,
            categoryId: categoryId
        )
        txn.refundOfTxnId = refundOf
        return txn
    }

    func testMonthRangeCoversWholeNaturalMonth() {
        let range = BudgetService.monthRange(for: date(2026, 2, 15), calendar: calendar)
        XCTAssertEqual(range.start, date(2026, 2, 1, 0))
        XCTAssertEqual(range.end, date(2026, 3, 1, 0))
        XCTAssertEqual(range.duration, 28 * 86_400)
    }

    func testSpentOnlyCountsMatchingCategoryInPeriod() {
        let txns = [
            makeTxn(.expense, minor: 3_500, day: date(2026, 3, 2), categoryId: foodId),
            makeTxn(.expense, minor: 1_200, day: date(2026, 3, 20), categoryId: foodId),
            makeTxn(.expense, minor: 800, day: date(2026, 3, 25), categoryId: transportId),
            makeTxn(.expense, minor: 9_900, day: date(2026, 4, 1), categoryId: foodId),
            makeTxn(.income, minor: 20_000, day: date(2026, 3, 5), categoryId: nil)
        ]
        let period = BudgetService.monthRange(for: date(2026, 3, 10), calendar: calendar)

        XCTAssertEqual(BudgetService.spent(categoryId: foodId, txns: txns, period: period), 4_700)
        XCTAssertEqual(BudgetService.spent(categoryId: nil, txns: txns, period: period), 5_500)
    }

    func testRefundReducesSpending() {
        let foodTxn = makeTxn(.expense, minor: 6_000, day: date(2026, 3, 3), categoryId: foodId)
        let refund = makeTxn(.income, minor: 2_000, day: date(2026, 3, 8), categoryId: foodId, refundOf: foodTxn.id)
        let period = BudgetService.monthRange(for: date(2026, 3, 10), calendar: calendar)

        XCTAssertEqual(BudgetService.spent(categoryId: foodId, txns: [foodTxn, refund], period: period), 4_000)
        XCTAssertEqual(BudgetService.spent(categoryId: nil, txns: [foodTxn, refund], period: period), 4_000)
    }

    func testDeletedAndOtherBookTxnsAreIgnored() {
        let deleted = makeTxn(.expense, minor: 5_000, day: date(2026, 3, 4), categoryId: foodId)
        deleted.deletedAt = Date()
        let otherBook = makeTxn(.expense, minor: 7_000, day: date(2026, 3, 4), categoryId: foodId, book: UUID())
        let period = BudgetService.monthRange(for: date(2026, 3, 10), calendar: calendar)

        XCTAssertEqual(
            BudgetService.spent(categoryId: foodId, txns: [deleted, otherBook], period: period, bookId: bookId),
            0
        )
    }

    func testProgressSortsTotalFirstThenByUsage() {
        let txns = [
            makeTxn(.expense, minor: 8_000, day: date(2026, 3, 6), categoryId: foodId),
            makeTxn(.expense, minor: 1_000, day: date(2026, 3, 7), categoryId: transportId)
        ]
        let period = BudgetService.monthRange(for: date(2026, 3, 10), calendar: calendar)
        let totalBudget = Budget(bookId: bookId, categoryId: nil, limitMinor: 50_000)
        let foodBudget = Budget(bookId: bookId, categoryId: foodId, limitMinor: 10_000)
        let transportBudget = Budget(bookId: bookId, categoryId: transportId, limitMinor: 10_000)

        let rows = BudgetService.progress(
            budgets: [transportBudget, foodBudget, totalBudget],
            txns: txns,
            period: period
        )

        XCTAssertEqual(rows.count, 3)
        XCTAssertNil(rows.first?.categoryId, "总预算必须排第一")
        XCTAssertEqual(rows[1].categoryId, foodId)
        XCTAssertEqual(rows[2].categoryId, transportId)

        let food = rows[1]
        XCTAssertEqual(food.spentMinor, 8_000)
        XCTAssertEqual(food.remainingMinor, 2_000)
        XCTAssertFalse(food.isOverBudget)
        XCTAssertEqual(food.usedRatio, 0.8, accuracy: 0.0001)
    }

    func testOverBudgetFlag() {
        let txns = [makeTxn(.expense, minor: 12_000, day: date(2026, 3, 9), categoryId: foodId)]
        let period = BudgetService.monthRange(for: date(2026, 3, 10), calendar: calendar)
        let budget = Budget(bookId: bookId, categoryId: foodId, limitMinor: 10_000)

        let row = BudgetService.progress(budgets: [budget], txns: txns, period: period).first
        XCTAssertEqual(row?.isOverBudget, true)
        XCTAssertEqual(row?.remainingMinor, -2_000)
        XCTAssertEqual(row?.usedRatio ?? 0, 1.2, accuracy: 0.0001)
    }

    func testPaceRatioAndProjection() {
        let calendar = AppCalendar.gregorian
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let end = calendar.date(byAdding: .month, value: 1, to: start)!
        let period = DateInterval(start: start, end: end)
        let mid = calendar.date(from: DateComponents(year: 2026, month: 3, day: 16, hour: 12))!

        XCTAssertEqual(BudgetService.paceRatio(period: period, now: mid), 0.5, accuracy: 0.03)
        XCTAssertEqual(BudgetService.projected(spent: 150_000, period: period, now: mid), 300_000, accuracy: 6_000)
        XCTAssertEqual(BudgetService.projected(spent: 1_000, period: period, now: start), 1_000)
        XCTAssertEqual(BudgetService.projected(spent: 9_000, period: period, now: end), 9_000)
    }
}
