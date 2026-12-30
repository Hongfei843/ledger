import XCTest
@testable import Ledger

/// 趋势图「一图一结论」纯函数：确定性最高月、中性措辞、≤24 字、无数据不编造。
final class StatsTrendConclusionTests: XCTestCase {
    private func date(_ month: Int) -> Date {
        var comps = DateComponents()
        comps.year = 2026; comps.month = month; comps.day = 1
        return AppCalendar.gregorian.date(from: comps)!
    }

    func testPicksHighestMonthDeterministicallyOnTies() {
        let buckets = [
            StatsTrendConclusion.Bucket(monthStart: date(3), expenseMinor: 90_000),
            StatsTrendConclusion.Bucket(monthStart: date(1), expenseMinor: 120_000),
            StatsTrendConclusion.Bucket(monthStart: date(2), expenseMinor: 120_000)
        ]
        let text = StatsTrendConclusion.make(buckets: buckets, averageMinor: 110_000)
        XCTAssertEqual(text, "月均 ¥1,100.00，最高 1 月")
        XCTAssertLessThanOrEqual(text.count, 24)
        XCTAssertFalse(text.contains("↑"))
        XCTAssertFalse(text.contains("↓"))
    }

    func testEmptyOrZeroAverageDoesNotInventConclusion() {
        XCTAssertEqual(StatsTrendConclusion.make(buckets: [], averageMinor: 0), "再记几笔就能看出趋势。")
        XCTAssertEqual(
            StatsTrendConclusion.make(buckets: [StatsTrendConclusion.Bucket(monthStart: date(5), expenseMinor: 0)], averageMinor: 0),
            "再记几笔就能看出趋势。"
        )
    }
}
