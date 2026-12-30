import XCTest
@testable import Ledger

/// 「比去年同月」的纯逻辑：区间平移与变化率。
/// 这部分不碰 UI，也不受时区影响（全部用 `AppCalendar.gregorian` 固定公历）。
final class StatsYearComparisonTests: XCTestCase {

    private let calendar = AppCalendar.gregorian

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? Date()
    }

    func testPreviousYearIntervalShiftsSameMonth() {
        let interval = StatsEngine.previousYearInterval(containing: date(2026, 11, 15), calendar: calendar)
        let start = calendar.dateComponents([.year, .month, .day], from: interval.start)
        XCTAssertEqual(start.year, 2025)
        XCTAssertEqual(start.month, 11)
        XCTAssertEqual(start.day, 1)
        let end = calendar.dateComponents([.year, .month, .day, .hour], from: interval.end)
        XCTAssertEqual(end.year, 2025)
        XCTAssertEqual(end.month, 12)
        XCTAssertEqual(end.day, 1)
        XCTAssertEqual(end.hour, 0, "区间右开在 2025-12-01 00:00，不含整点 12:00 的测试日期")
    }

    func testPreviousYearIntervalKeepsJanuaryBoundary() {
        let interval = StatsEngine.previousYearInterval(containing: date(2026, 1, 3), calendar: calendar)
        let start = calendar.dateComponents([.year, .month], from: interval.start)
        XCTAssertEqual(start.year, 2025)
        XCTAssertEqual(start.month, 1)
    }

    func testPreviousYearIntervalHandlesLeapDay() {
        // 2028-02-29 减一年会落到 2027-02-28，区间应取整个 2027 年 2 月。
        let interval = StatsEngine.previousYearInterval(containing: date(2028, 2, 29), calendar: calendar)
        let start = calendar.dateComponents([.year, .month], from: interval.start)
        XCTAssertEqual(start.year, 2027)
        XCTAssertEqual(start.month, 2)
    }

    func testYearOverYearRatioBasics() {
        XCTAssertEqual(StatsEngine.yearOverYearRatio(current: 1_200, previous: 1_000) ?? 0, 0.2, accuracy: 0.0001)
        XCTAssertEqual(StatsEngine.yearOverYearRatio(current: 750, previous: 1_000) ?? 0, -0.25, accuracy: 0.0001)
        XCTAssertEqual(StatsEngine.yearOverYearRatio(current: 0, previous: 0) ?? 0, 0, accuracy: 0.0001)
    }

    func testYearOverYearRatioReturnsNilWithoutBaseline() {
        XCTAssertNil(StatsEngine.yearOverYearRatio(current: 5_000, previous: 0), "去年为 0 时不该编一个 100% 出来")
    }

    func testYearOverYearRatioUsesAbsoluteBaselineForNegativeNumbers() {
        // 退款把分类冲成负数时，基数取绝对值，避免符号翻转导致「涨/跌」方向相反。
        XCTAssertEqual(StatsEngine.yearOverYearRatio(current: -500, previous: -1_000) ?? 0, 0.5, accuracy: 0.0001)
    }

    func testSummaryOfPreviousYearOnlyCountsThatMonth() {
        // 集成检查：2026-11 的流水不该被 2025-11 的区间算进去。
        let bookId = UUID()
        let category = Category(bookId: bookId, name: "餐饮", kind: .expense)
        let lastYear = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 10_000,
            accountId: UUID(),
            occurredAt: date(2025, 11, 20),
            categoryId: category.id
        )
        let thisYear = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 30_000,
            accountId: UUID(),
            occurredAt: date(2026, 11, 20),
            categoryId: category.id
        )

        let interval = StatsEngine.previousYearInterval(containing: date(2026, 11, 20), calendar: calendar)
        let previous = StatsEngine.summary(range: interval, caliber: .personal, txns: [lastYear, thisYear], claims: [])
        XCTAssertEqual(previous.expenseMinor, 10_000)

        let ratio = StatsEngine.yearOverYearRatio(current: 30_000, previous: previous.expenseMinor)
        XCTAssertEqual(ratio ?? 0, 2.0, accuracy: 0.0001)
    }
}
