import XCTest
@testable import Ledger

/// 月报里「日均 ¥X」的分母。
///
/// 这里钉的是语义，不是实现：日均要按「本月已经过去的天数」算，
/// 不是按「有记账的天数」——一个月只记了 3 天时，除以 3 得到的不是日均，而是「记账日均」，
/// 会让人误以为自己每天都在花那么多钱。
final class DailyAverageTests: XCTestCase {

    private var calendar: Calendar { AppCalendar.gregorian }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testCurrentMonthUsesElapsedDays() {
        let start = date(2026, 12, 1)
        // 12 月 1 日中午到 12 月 11 日中午 = 10 天
        let average = StatsEngine.dailyAverage(
            expenseMinor: 100_000,
            monthStart: start,
            now: date(2026, 12, 11),
            calendar: calendar
        )
        XCTAssertEqual(average / 100, 1_000, accuracy: 0.01)
    }

    func testPastMonthUsesWholeMonth() {
        let start = date(2026, 11, 1)
        let average = StatsEngine.dailyAverage(
            expenseMinor: 300_000,
            monthStart: start,
            now: date(2026, 12, 5),
            calendar: calendar
        )
        // 11 月 30 天
        XCTAssertEqual(average / 100, 1_000, accuracy: 0.01)
    }

    func testFirstDayNeverDividesByZero() {
        let start = date(2026, 12, 1)
        let average = StatsEngine.dailyAverage(
            expenseMinor: 4_550,
            monthStart: start,
            now: start,
            calendar: calendar
        )
        XCTAssertEqual(average, 4_550, accuracy: 0.01)
        XCTAssertTrue(average.isFinite)
    }

    func testIsNotDividedByRecordedDays() {
        let start = date(2026, 12, 1)
        // 只记了两天，但已经过去 10 天：日均应该只有总额的 1/10
        let average = StatsEngine.dailyAverage(
            expenseMinor: 10_000,
            monthStart: start,
            now: date(2026, 12, 11),
            calendar: calendar
        )
        XCTAssertEqual(average, 1_000, accuracy: 0.01)
        XCTAssertLessThan(average, 5_000)
    }
}
