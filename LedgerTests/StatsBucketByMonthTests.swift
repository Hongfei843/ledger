import XCTest
import SwiftData
@testable import Ledger

/// `StatsEngine.bucketByMonth` 是视图侧趋势条的分桶器：它只负责把
/// 「已经按口径过滤好的流水」按自然月归位，所以这里只钉三件事——
/// 月份对齐、月外流水丢弃、同月多条相加。
final class StatsBucketByMonthTests: XCTestCase {
    private let calendar = AppCalendar.gregorian
    private let accountID = UUID()
    private let categoryID = UUID()

    private func month(_ year: Int, _ month: Int, _ day: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func txn(_ date: Date, _ amount: Int64) -> Txn {
        Txn(
            bookId: UUID(),
            type: .expense,
            amountMinor: amount,
            accountId: accountID,
            occurredAt: date,
            categoryId: categoryID,
            payee: "测试"
        )
    }

    func testBucketsFollowTheGivenMonthOrder() {
        let months = [month(2026, 9), month(2026, 10), month(2026, 11)]
        let txns = [txn(month(2026, 9, 3), 1_000), txn(month(2026, 11, 20), 2_500)]

        let values = StatsEngine.bucketByMonth(txns, months: months)

        XCTAssertEqual(values, [1_000, 0, 2_500])
    }

    func testTransactionsOutsideTheMonthListAreIgnored() {
        let months = [month(2026, 11)]
        let txns = [txn(month(2026, 11, 5), 900), txn(month(2026, 10, 31), 7_000)]

        let values = StatsEngine.bucketByMonth(txns, months: months)

        XCTAssertEqual(values, [900])
    }

    func testSameMonthTransactionsAccumulate() {
        let months = [month(2026, 11)]
        let txns = [
            txn(month(2026, 11, 2), 120),
            txn(month(2026, 11, 9), 380),
            txn(month(2026, 11, 30, 23), 500)
        ]

        let values = StatsEngine.bucketByMonth(txns, months: months)

        XCTAssertEqual(values, [1_000])
    }

    func testEmptyInputsAreSafe() {
        XCTAssertEqual(StatsEngine.bucketByMonth([], months: []), [])
        XCTAssertEqual(
            StatsEngine.bucketByMonth([], months: [month(2026, 11), month(2026, 12)]),
            [0, 0]
        )
    }
}
