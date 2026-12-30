import XCTest
@testable import Ledger

final class BillIssuedReminderPlannerTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        AppCalendar.gregorian.date(from: DateComponents(year: y, month: m, day: d, hour: h)) ?? Date()
    }

    /// 账单日是 5 号、今天是 5 号早上：提醒应该落在 6 号 9:00。
    func testFiresTheDayAfterBillDate() {
        let fire = BillIssuedReminderPlanner.fireDate(
            billDay: 5, dueDay: 20, now: date(2026, 12, 5, 8)
        )
        XCTAssertEqual(fire, date(2026, 12, 6))
    }

    /// 今天已经过了 6 号早上：下一条提醒顺延到下个月 6 号，而不是立刻弹。
    func testRollsToNextMonthWhenThisMonthAlreadyPassed() {
        let fire = BillIssuedReminderPlanner.fireDate(
            billDay: 5, dueDay: 20, now: date(2026, 12, 6, 10)
        )
        XCTAssertEqual(fire, date(2027, 1, 6))
    }

    /// 账单日是 31 号、2 月没有 31 号：只要给得出未来时间就算通过（不能返回 nil 也不能返回过去）。
    func testHandlesMonthWithoutTheBillDay() {
        let now = date(2026, 2, 27)
        guard let fire = BillIssuedReminderPlanner.fireDate(billDay: 31, dueDay: 20, now: now) else {
            return XCTFail("2 月也要给得出下一次提醒")
        }
        XCTAssertGreaterThan(fire, now)
    }

    func testReturnsNilWhenBillDayIsMissing() {
        XCTAssertNil(BillIssuedReminderPlanner.fireDate(billDay: 0, dueDay: 20, now: date(2026, 12, 5)))
    }

    /// 提醒时刻固定 9:00，不能跟着「现在几点」漂。
    func testFireTimeIsAlwaysNine() {
        let fire = BillIssuedReminderPlanner.fireDate(billDay: 5, dueDay: 20, now: date(2026, 12, 5, 23))
        let comps = AppCalendar.gregorian.dateComponents([.hour, .minute], from: try! XCTUnwrap(fire))
        XCTAssertEqual(comps.hour, 9)
        XCTAssertEqual(comps.minute, 0)
    }
}
