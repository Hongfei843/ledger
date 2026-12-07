import XCTest
import SwiftData
@testable import Ledger

/// 收入来源排行：只算收入、退款不算收入、范围外丢弃、未知分类有兜底名字。
final class IncomeBreakdownTests: XCTestCase {
    private let bookId = UUID()
    private let accountId = UUID()
    private var calendar: Calendar { AppCalendar.gregorian }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: Date()) ?? Date()
    }

    private func category(_ name: String) -> Ledger.Category {
        Ledger.Category(bookId: bookId, name: name, kind: .income, colorHex: "4F7C6B")
    }

    private func txn(
        _ type: TxnType,
        _ amount: Int64,
        categoryId: UUID?,
        on date: Date,
        source: TxnSource = .manual
    ) -> Txn {
        Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date,
            categoryId: categoryId,
            payee: "测试",
            source: source
        )
    }

    func testGroupsIncomeByCategoryAndIgnoresExpense() {
        let salary = category("工资")
        let side = category("兼职")
        let range = DateInterval(start: day(-30), end: day(1))
        let txns = [
            txn(.income, 8_000_00, categoryId: salary.id, on: day(-5)),
            txn(.income, 2_000_00, categoryId: salary.id, on: day(-3)),
            txn(.income, 1_500_00, categoryId: side.id, on: day(-2)),
            txn(.expense, 300_00, categoryId: salary.id, on: day(-1))
        ]

        let slices = StatsEngine.incomeByCategory(range: range, txns: txns, categories: [salary, side])

        XCTAssertEqual(slices.map(\.name), ["工资", "兼职"])
        XCTAssertEqual(slices.map(\.amountMinor), [10_000_00, 1_500_00])
        XCTAssertEqual(slices.first?.count, 2)
    }

    func testRefundsAreNotIncomeSources() {
        let salary = category("工资")
        let range = DateInterval(start: day(-30), end: day(1))
        let refund = Txn(
            bookId: bookId,
            type: .income,
            amountMinor: 500_00,
            accountId: accountId,
            occurredAt: day(-1),
            categoryId: salary.id,
            payee: "退款",
            source: .manual
        )
        refund.refundOfTxnId = UUID()
        let txns = [
            txn(.income, 8_000_00, categoryId: salary.id, on: day(-5)),
            refund
        ]

        let slices = StatsEngine.incomeByCategory(range: range, txns: txns, categories: [salary])

        XCTAssertEqual(slices.count, 1)
        XCTAssertEqual(slices.first?.amountMinor, 8_000_00)
    }

    func testUnknownCategoryFallsBackAndRangeIsRespected() {
        let range = DateInterval(start: day(-7), end: day(1))
        let txns = [
            txn(.income, 300_00, categoryId: UUID(), on: day(-2)),
            txn(.income, 900_00, categoryId: UUID(), on: day(-40))
        ]

        let slices = StatsEngine.incomeByCategory(range: range, txns: txns, categories: [])

        XCTAssertEqual(slices.count, 1)
        XCTAssertEqual(slices.first?.name, "未分类收入")
        XCTAssertEqual(slices.first?.emoji, "💰")
        XCTAssertEqual(slices.first?.amountMinor, 300_00)
    }
}
