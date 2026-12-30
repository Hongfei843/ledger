import XCTest
@testable import Ledger

/// 统计首幕一句结论（docs41 §5）：中性、≤24 字、确定性同比，不改口径。
final class StatsHeroConclusionTests: XCTestCase {
    func testNeutralYearOverYearConclusion() {
        let more = StatsHeroConclusion.make(expenseMinor: 150_000, previousMinor: 100_000, hasAnyTxn: true)
        XCTAssertEqual(more, "比去年同月多 ¥500.00。")
        XCTAssertLessThanOrEqual(more.count, 24)
        XCTAssertFalse(more.contains("↑"))
        XCTAssertFalse(more.contains("超"))

        let less = StatsHeroConclusion.make(expenseMinor: 80_000, previousMinor: 100_000, hasAnyTxn: true)
        XCTAssertEqual(less, "比去年同月少 ¥200.00。")
        XCTAssertEqual(StatsHeroConclusion.make(expenseMinor: 100_000, previousMinor: 100_000, hasAnyTxn: true), "与去年同月持平。")
    }

    func testNoBaselineOrNoTxnDoesNotInventComparison() {
        XCTAssertEqual(StatsHeroConclusion.make(expenseMinor: 0, previousMinor: 0, hasAnyTxn: false), "先记一笔，看看这个月的节奏。")
        XCTAssertEqual(StatsHeroConclusion.make(expenseMinor: 50_000, previousMinor: 0, hasAnyTxn: true), "去年同月没有记录。")
    }
}
