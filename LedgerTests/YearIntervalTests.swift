import XCTest
@testable import Ledger

/// 年度区间的边界：
/// 这类错在界面上只表现为「年报比统计页少一笔」「跨年那笔账不知道算哪年」，肉眼很难发现，
/// 所以用单测钉死。年份一律走 AppCalendar.gregorian（周一为首日、Asia/Shanghai）。
final class YearIntervalTests: XCTestCase {
    private let calendar = AppCalendar.gregorian

    func testIntervalSpansJanToJan() {
        let range = StatsEngine.yearInterval(2026, calendar: calendar)
        let startParts = calendar.dateComponents([.year, .month, .day], from: range.start)
        let endParts = calendar.dateComponents([.year, .month, .day], from: range.end)
        XCTAssertEqual(startParts.year, 2026)
        XCTAssertEqual(startParts.month, 1)
        XCTAssertEqual(startParts.day, 1)
        XCTAssertEqual(endParts.year, 2027)
        XCTAssertEqual(endParts.month, 1)
        XCTAssertEqual(endParts.day, 1)
    }

    func testStartIsMidnight() {
        let range = StatsEngine.yearInterval(2026, calendar: calendar)
        let parts = calendar.dateComponents([.hour, .minute, .second], from: range.start)
        XCTAssertEqual(parts.hour, 0)
        XCTAssertEqual(parts.minute, 0)
        XCTAssertEqual(parts.second, 0)
    }

    func testCommonYearHas365Days() {
        let range = StatsEngine.yearInterval(2026, calendar: calendar)
        XCTAssertEqual(calendar.dateComponents([.day], from: range.start, to: range.end).day, 365)
    }

    func testLeapYearHas366Days() {
        let range = StatsEngine.yearInterval(2028, calendar: calendar)
        XCTAssertEqual(calendar.dateComponents([.day], from: range.start, to: range.end).day, 366)
    }

    func testAdjacentYearsTouchWithoutGap() {
        let thisYear = StatsEngine.yearInterval(2026, calendar: calendar)
        let nextYear = StatsEngine.yearInterval(2027, calendar: calendar)
        XCTAssertEqual(thisYear.end, nextYear.start)
    }
}
