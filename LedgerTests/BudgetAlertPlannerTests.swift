import XCTest
@testable import Ledger

final class BudgetAlertPlannerTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func row(
        id: UUID = UUID(),
        categoryId: UUID? = UUID(),
        limit: Int64,
        spent: Int64
    ) -> BudgetProgress {
        let budget = Budget(bookId: UUID(), categoryId: categoryId, limitMinor: limit)
        let txn = Txn(
            bookId: budget.bookId,
            type: .expense,
            amountMinor: spent,
            accountId: UUID(),
            occurredAt: date(2026, 3, 10, 12),
            categoryId: categoryId
        )
        let period = BudgetService.monthRange(for: date(2026, 3, 10, 12), calendar: calendar)
        return BudgetService.progress(budgets: [budget], txns: [txn], period: period).first!
    }

    func testNoAlertBelowThreshold() {
        let food = UUID()
        let rows = [row(categoryId: food, limit: 10_000, spent: 7_900)]
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 9), calendar: calendar)
        XCTAssertTrue(alerts.isEmpty, "79% 不该提醒")
    }

    func testWarnAtEightyPercentFiresTodayAtEight() {
        let food = UUID()
        let rows = [row(categoryId: food, limit: 10_000, spent: 8_000)]
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 9), calendar: calendar)

        XCTAssertEqual(alerts.count, 1)
        let alert = alerts[0]
        XCTAssertEqual(calendar.component(.hour, from: alert.fireDate), 20)
        XCTAssertEqual(calendar.component(.day, from: alert.fireDate), 10)
        XCTAssertTrue(alert.title.contains("餐饮"))
        XCTAssertTrue(alert.title.contains("80%"))
        XCTAssertTrue(alert.body.contains("还剩"))
    }

    func testAfterEightPushesToTomorrow() {
        let food = UUID()
        let rows = [row(categoryId: food, limit: 10_000, spent: 9_000)]
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 21), calendar: calendar)

        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(calendar.component(.day, from: alerts[0].fireDate), 11)
    }

    func testOverBudgetUsesOverWording() {
        let food = UUID()
        let rows = [row(categoryId: food, limit: 10_000, spent: 12_000)]
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 9), calendar: calendar)

        XCTAssertEqual(alerts.count, 1)
        XCTAssertTrue(alerts[0].title.contains("已用完"))
        XCTAssertFalse(alerts[0].body.contains("还剩"))
    }

    func testTotalBudgetFallsBackToSharedName() {
        let rows = [row(categoryId: nil, limit: 50_000, spent: 45_000)]
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: [:], now: date(2026, 3, 10, 9), calendar: calendar)

        XCTAssertEqual(alerts.count, 1)
        XCTAssertTrue(alerts[0].title.contains("全部支出"))
    }

    func testIdentifierIsStablePerDayAndBudget() {
        let food = UUID()
        let rows = [row(categoryId: food, limit: 10_000, spent: 8_000)]
        let first = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 9), calendar: calendar)
        let second = BudgetAlertPlanner.plan(rows: rows, names: [food: "餐饮"], now: date(2026, 3, 10, 10), calendar: calendar)

        XCTAssertEqual(first.first?.identifier, second.first?.identifier)
        XCTAssertTrue(first[0].identifier.hasPrefix("budget-"))
        XCTAssertTrue(first[0].identifier.hasSuffix("20260310"))
    }

    func testOverBudgetSortedFirst() {
        let food = UUID()
        let transport = UUID()
        let rows = [
            row(categoryId: food, limit: 10_000, spent: 8_500),
            row(categoryId: transport, limit: 10_000, spent: 11_000)
        ]
        let alerts = BudgetAlertPlanner.plan(
            rows: rows,
            names: [food: "餐饮", transport: "交通"],
            now: date(2026, 3, 10, 9),
            calendar: calendar
        )

        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(alerts[0].title.contains("交通"), "超支的排前面")
    }
}
