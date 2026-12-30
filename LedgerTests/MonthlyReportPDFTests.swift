import XCTest
@testable import Ledger

final class MonthlyReportPDFTests: XCTestCase {
    private func anchor() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar.date(from: DateComponents(year: 2026, month: 3, day: 15))!
    }

    private func makeTxn(_ minor: Int64, day: Int, categoryId: UUID?) -> Txn {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 12))!
        return Txn(
            bookId: UUID(),
            type: .expense,
            amountMinor: minor,
            accountId: UUID(),
            occurredAt: date,
            categoryId: categoryId
        )
    }

    func testPDFStartsWithHeaderAndIsNotEmpty() {
        let food = Category(bookId: UUID(), name: "餐饮", kind: .expense, iconEmoji: "🍜", colorHex: "B4644A")
        let report = MonthlyReportBuilder.build(
            monthAnchor: anchor(),
            txns: [makeTxn(3_500, day: 3, categoryId: food.id), makeTxn(1_200, day: 9, categoryId: food.id)],
            categories: [food]
        )

        let data = MonthlyReportPDF.make(report, monthTitle: "2026年3月")

        XCTAssertFalse(data.isEmpty)
        let head = String(decoding: data.prefix(4), as: UTF8.self)
        XCTAssertEqual(head, "%PDF", "必须是合法 PDF 头")
        XCTAssertEqual(report.expenseMinor, 4_700)
    }

    func testEmptyMonthStillRendersPDF() {
        let report = MonthlyReportBuilder.build(monthAnchor: anchor(), txns: [], categories: [])
        let data = MonthlyReportPDF.make(report, monthTitle: "2026年4月")

        XCTAssertFalse(data.isEmpty)
        XCTAssertFalse(report.hasData)
    }
}
