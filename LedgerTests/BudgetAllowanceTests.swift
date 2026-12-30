import XCTest
@testable import Ledger

/// 预算无争议边界（docs43 §4.3）：日均可用、checked 聚合饱和、投影防溢出；不动 spent 口径。
final class BudgetAllowanceTests: XCTestCase {
    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        AppCalendar.gregorian.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testDailyAllowanceDividesRemainingBudgetByRemainingDays() {
        let period = DateInterval(start: date(2026, 12, 1), end: date(2027, 1, 1))
        let daily = BudgetService.dailyAllowance(
            limitMinor: 30_000, spentMinor: 12_000, period: period, now: date(2026, 12, 11)
        )
        // 18000 分 / 21 天 = 857 分（向下取整到分）
        XCTAssertEqual(daily, 857)
    }

    func testDailyAllowanceNeverNegativeAndHandlesLastDay() {
        let period = DateInterval(start: date(2026, 12, 1), end: date(2027, 1, 1))
        XCTAssertEqual(
            BudgetService.dailyAllowance(limitMinor: 10_000, spentMinor: 15_000, period: period, now: date(2026, 12, 11)),
            0
        )
        XCTAssertEqual(
            BudgetService.dailyAllowance(limitMinor: 10_000, spentMinor: 2_000, period: period, now: date(2026, 12, 31)),
            8_000
        )
    }

    func testSpentUsesCheckedAggregateAndDoesNotWrapOnOverflow() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let period = DateInterval(start: date(2026, 12, 1), end: date(2027, 1, 1))
        let a = Txn(bookId: book.id, type: .expense, amountMinor: Int64.max - 100, accountId: account.id, occurredAt: date(2026, 12, 5))
        let b = Txn(bookId: book.id, type: .expense, amountMinor: 1_000, accountId: account.id, occurredAt: date(2026, 12, 6))
        let spent = BudgetService.spent(categoryId: nil, txns: [a, b], period: period, bookId: book.id)
        XCTAssertEqual(spent, Int64.max, "极大金额累加不得回绕成负数")
    }

    func testProjectedClampsInsteadOfTrappingOnHugeSpent() {
        let period = DateInterval(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 1_000))
        let now = Date(timeIntervalSince1970: 500) // pace = 0.5
        XCTAssertEqual(BudgetService.projected(spent: Int64.max, period: period, now: now), Int64.max)
        XCTAssertEqual(BudgetService.projected(spent: 10_000, period: period, now: now), 20_000)
    }
}
