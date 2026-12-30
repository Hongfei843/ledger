import XCTest
import Foundation
@testable import Ledger

/// 月度/年度周期规则的日期锚定：
/// 「每月 31 号」不得漂移成 2/28 → 3/28 → 4/28（应回到 3/31、4/30）。
final class RecurringEngineAnchorTests: XCTestCase {
    private let calendar = AppCalendar.gregorian

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return calendar.date(from: comps)!
    }

    private func makeRule(start: Date, frequency: RecurrenceFrequency = .monthly, interval: Int = 1) -> RecurringRule {
        RecurringRule(
            bookId: UUID(),
            title: "房租",
            templateType: .expense,
            amountMinor: 300_000,
            accountId: UUID(),
            frequency: frequency,
            startDate: start
        )
    }

    func testMonthlyAnchorDoesNotDrift() throws {
        let anchor = date(2026, 1, 31)
        let feb = try XCTUnwrap(
            RecurringEngine.nextDate(after: anchor, frequency: .monthly, interval: 1, anchor: anchor)
        )
        var comps = calendar.dateComponents([.month, .day], from: feb)
        XCTAssertEqual(comps.month, 2)
        XCTAssertEqual(comps.day, 28)

        // 关键断言：2/28 之后必须回到 3/31，而不是继续漂移到 3/28
        let mar = try XCTUnwrap(
            RecurringEngine.nextDate(after: feb, frequency: .monthly, interval: 1, anchor: anchor)
        )
        comps = calendar.dateComponents([.month, .day], from: mar)
        XCTAssertEqual(comps.month, 3)
        XCTAssertEqual(comps.day, 31)

        let apr = try XCTUnwrap(
            RecurringEngine.nextDate(after: mar, frequency: .monthly, interval: 1, anchor: anchor)
        )
        comps = calendar.dateComponents([.month, .day], from: apr)
        XCTAssertEqual(comps.month, 4)
        XCTAssertEqual(comps.day, 30)
    }

    func testDueDatesRespectAnchor() {
        let rule = makeRule(start: date(2026, 1, 31))
        let dates = RecurringEngine.dueDates(rule: rule, upTo: date(2026, 3, 31))
        XCTAssertEqual(dates.count, 3)
        XCTAssertEqual(calendar.dateComponents([.month, .day], from: dates[1]).day, 28)
        XCTAssertEqual(calendar.dateComponents([.month, .day], from: dates[2]).day, 31)
    }

    func testYearlyLeapDayAnchor() throws {
        let anchor = date(2024, 2, 29)
        let y1 = try XCTUnwrap(
            RecurringEngine.nextDate(after: anchor, frequency: .yearly, interval: 1, anchor: anchor)
        )
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: y1).day, 28, "2025 年 2 月只有 28 天")

        let y2 = try XCTUnwrap(
            RecurringEngine.nextDate(after: y1, frequency: .yearly, interval: 1, anchor: anchor)
        )
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: y2).day, 28, "2026 年不是闰年")

        let y4 = try XCTUnwrap(
            RecurringEngine.nextDate(after: date(2027, 2, 28), frequency: .yearly, interval: 1, anchor: anchor)
        )
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: y4).day, 29, "2028 年回到 2/29")
    }

    func testMonthlyWithoutAnchorKeepsLegacyClamp() throws {
        // 不传 anchor 时保持旧行为：单步钳位（1/31 → 2/28）
        let start = date(2026, 1, 31)
        let next = try XCTUnwrap(RecurringEngine.nextDate(after: start, frequency: .monthly, interval: 1))
        XCTAssertEqual(calendar.dateComponents([.month, .day], from: next).day, 28)
    }

    func testIntervalTwoMonthsAnchored() throws {
        let anchor = date(2026, 1, 31)
        let next = try XCTUnwrap(
            RecurringEngine.nextDate(after: anchor, frequency: .monthly, interval: 2, anchor: anchor)
        )
        let comps = calendar.dateComponents([.month, .day], from: next)
        XCTAssertEqual(comps.month, 3)
        XCTAssertEqual(comps.day, 31)
    }
}
