import XCTest
@testable import Ledger

final class RecurringReminderPlannerTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func testPlanProducesLeadAndSameDayReminders() {
        let now = date(2026, 3, 1)
        let next = date(2026, 3, 20)
        let reminders = RecurringReminderPlanner.plan(
            ruleId: UUID(),
            title: "房租",
            amountText: "¥3,500.00",
            nextDate: next,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(reminders.count, 2)
        XCTAssertEqual(reminders.map(\.fireDate), [date(2026, 3, 17, 9), date(2026, 3, 20, 9)])
        XCTAssertEqual(reminders.first?.title, "还有 3 天：房租")
        XCTAssertEqual(reminders.last?.title, "今天该记：房租")
        XCTAssertEqual(reminders.last?.body, "¥3,500.00。记完顺手核一下账户余额。")
    }

    func testPastFireDatesAreDropped() {
        let now = date(2026, 3, 18)
        let next = date(2026, 3, 20)
        let reminders = RecurringReminderPlanner.plan(
            ruleId: UUID(),
            title: "房租",
            amountText: "¥3,500.00",
            nextDate: next,
            now: now,
            calendar: calendar
        )

        // 提前 3 天那次（3/17 09:00）已经过去了，只剩下当天那条。
        XCTAssertEqual(reminders.count, 1)
        XCTAssertEqual(reminders.first?.fireDate, date(2026, 3, 20, 9))
    }

    func testSameDayButBeforeNineStillSchedulesTodayReminder() {
        let now = date(2026, 3, 20, 8)
        let next = date(2026, 3, 20)
        let reminders = RecurringReminderPlanner.plan(
            ruleId: UUID(),
            title: "订阅",
            amountText: "¥18.00",
            nextDate: next,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(reminders.count, 1)
        XCTAssertEqual(reminders.first?.title, "今天该记：订阅")
    }

    func testIdentifiersAreStablePerRule() {
        let id = UUID()
        let a = RecurringReminderPlanner.plan(
            ruleId: id, title: "房租", amountText: "¥1.00",
            nextDate: date(2026, 3, 20), now: date(2026, 3, 1), calendar: calendar
        )
        let b = RecurringReminderPlanner.plan(
            ruleId: id, title: "房租", amountText: "¥1.00",
            nextDate: date(2026, 3, 20), now: date(2026, 3, 1), calendar: calendar
        )

        XCTAssertEqual(a.map(\.identifier), b.map(\.identifier))
        XCTAssertTrue(a.map(\.identifier).allSatisfy { $0.hasPrefix("recur-\(id.uuidString)") })
    }
}
