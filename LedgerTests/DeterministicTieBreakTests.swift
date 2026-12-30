import XCTest
import Foundation
@testable import Ledger

/// 并列金额/同优先级的确定性排序：不依赖 Swift 字典遍历顺序或 SwiftData fetch 顺序。
final class DeterministicTieBreakTests: XCTestCase {
    private let bookId = UUID()
    private let accountId = UUID()

    private func date(_ day: Int, hour: Int = 12) -> Date {
        AppCalendar.gregorian.date(
            from: DateComponents(year: 2026, month: 11, day: day, hour: hour)
        ) ?? Date()
    }

    private func makeCategory(_ id: String, name: String, kind: CategoryKind) -> Ledger.Category {
        let category = Ledger.Category(bookId: bookId, name: name, kind: kind, iconEmoji: "🍜")
        category.id = UUID(uuidString: id)!
        return category
    }

    private func makeTxn(
        _ id: String,
        type: TxnType,
        categoryId: UUID,
        amount: Int64,
        day: Int,
        payee: String? = nil
    ) -> Txn {
        let txn = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date(day),
            categoryId: categoryId,
            payee: payee
        )
        txn.id = UUID(uuidString: id)!
        return txn
    }

    func testExpenseBreakdownTiesSortByCategoryId() {
        let a = makeCategory("00000000-0000-0000-0000-000000000002", name: "甲", kind: .expense)
        let b = makeCategory("00000000-0000-0000-0000-000000000001", name: "乙", kind: .expense)
        let txnA = makeTxn("10000000-0000-0000-0000-000000000001", type: .expense, categoryId: a.id, amount: 1_000, day: 10)
        let txnB = makeTxn("10000000-0000-0000-0000-000000000002", type: .expense, categoryId: b.id, amount: 1_000, day: 10)
        let range = AppCalendar.monthInterval(containing: date(15))
        let breakdown = StatsEngine.breakdown(range: range, caliber: .cashFlow, txns: [txnA, txnB], claims: [], categories: [a, b])
        XCTAssertEqual(breakdown.slices.map(\.id), [b.id, a.id])
    }

    func testIncomeByCategoryTiesSortByCategoryId() {
        let a = makeCategory("00000000-0000-0000-0000-000000000002", name: "甲", kind: .income)
        let b = makeCategory("00000000-0000-0000-0000-000000000001", name: "乙", kind: .income)
        let txnA = makeTxn("10000000-0000-0000-0000-000000000001", type: .income, categoryId: a.id, amount: 2_000, day: 10)
        let txnB = makeTxn("10000000-0000-0000-0000-000000000002", type: .income, categoryId: b.id, amount: 2_000, day: 10)
        let range = AppCalendar.monthInterval(containing: date(15))
        let slices = StatsEngine.incomeByCategory(range: range, txns: [txnA, txnB], categories: [a, b])
        XCTAssertEqual(slices.map(\.id), [b.id, a.id])
    }

    func testMonthlyReportTiesSortCategoriesByIDAndTopExpensesByTimeThenID() {
        let a = makeCategory("00000000-0000-0000-0000-000000000002", name: "甲", kind: .expense)
        let b = makeCategory("00000000-0000-0000-0000-000000000001", name: "乙", kind: .expense)
        let older = makeTxn("10000000-0000-0000-0000-000000000002", type: .expense, categoryId: a.id, amount: 5_000, day: 10, payee: "较早")
        let newer = makeTxn("10000000-0000-0000-0000-000000000001", type: .expense, categoryId: b.id, amount: 5_000, day: 12, payee: "较晚")
        let report = MonthlyReportBuilder.build(
            monthAnchor: date(15),
            txns: [older, newer],
            categories: [a, b]
        )
        XCTAssertEqual(report.categories.map(\.id), [b.id, a.id])
        XCTAssertEqual(report.topExpenses.map(\.id), [newer.id, older.id])
    }
}
