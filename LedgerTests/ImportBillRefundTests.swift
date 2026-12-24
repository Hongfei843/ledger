import XCTest
import SwiftData
@testable import Ledger

/// K26：银行/支付宝账单里的退款，不能当成一笔普通收入导进来，也不能静默丢弃。
@MainActor
final class ImportBillRefundTests: XCTestCase {
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    private func makeContext() -> (ModelContext, Book, Account, Ledger.Category) {
        let container = ModelContainerFactory.preview()
        self.container = container
        let context = container.mainContext
        let book = Book(name: "日常")
        context.insert(book)
        let account = Account(bookId: book.id, name: "支付宝", type: .ewallet, openingBalanceMinor: 0)
        context.insert(account)
        let category = Ledger.Category(bookId: book.id, name: "购物", kind: .expense)
        context.insert(category)
        try? context.save()
        return (context, book, account, category)
    }

    private func date(_ day: Int, _ hour: Int = 12) -> Date {
        AppCalendar.gregorian.date(
            from: DateComponents(year: 2026, month: 11, day: day, hour: hour)
        ) ?? Date()
    }

    private func row(
        _ day: Int,
        _ amountMinor: Int64,
        isIncome: Bool,
        payee: String?,
        isRefund: Bool = false,
        externalId: String? = nil
    ) -> BillRow {
        BillRow(
            occurredAt: date(day),
            amountMinor: amountMinor,
            isIncome: isIncome,
            counterparty: payee,
            subject: nil,
            externalId: externalId,
            rawLine: "",
            isRefund: isRefund
        )
    }

    func testRefundRowLinksToOriginalExpense() throws {
        let (context, book, account, category) = makeContext()
        let original = Txn(
            bookId: book.id,
            type: .expense,
            amountMinor: 19_900,
            accountId: account.id,
            occurredAt: date(20),
            categoryId: category.id,
            payee: "某商城"
        )
        context.insert(original)
        try context.save()

        let summary = try ImportService.importBillRows(
            [row(23, 19_900, isIncome: true, payee: "某商城", isRefund: true, externalId: "R1")],
            accountId: account.id,
            bookId: book.id,
            categoryId: nil,
            context: context
        )

        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.unmatchedRefunds, 0)

        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(txns.count, 2)
        let refund = try XCTUnwrap(txns.first { $0.id != original.id })
        XCTAssertEqual(refund.type, .income)
        XCTAssertEqual(refund.refundOfTxnId, original.id, "退款必须挂回原支出，否则支出统计不会抵扣")
        XCTAssertEqual(refund.categoryId, category.id, "退款继承原支出分类，预算按原分类冲减")
        XCTAssertTrue(RefundService.isRefund(refund))
    }

    func testRefundWithoutMatchingExpenseIsReportedNotImported() throws {
        let (context, book, account, _) = makeContext()

        let summary = try ImportService.importBillRows(
            [row(23, 5_000, isIncome: true, payee: "某商城", isRefund: true, externalId: "R2")],
            accountId: account.id,
            bookId: book.id,
            categoryId: nil,
            context: context
        )

        XCTAssertEqual(summary.inserted, 0)
        XCTAssertEqual(summary.unmatchedRefunds, 1)
        XCTAssertTrue(summary.message.contains("未匹配"))
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, 0, "未匹配的退款不能硬塞成收入")
    }

    func testSameAmountSamePayeeWithinADayIsTreatedAsAmbiguous() throws {
        let (context, book, account, category) = makeContext()
        for hour in [9, 18] {
            let txn = Txn(
                bookId: book.id,
                type: .expense,
                amountMinor: 3_800,
                accountId: account.id,
                occurredAt: AppCalendar.gregorian.date(
                    from: DateComponents(year: 2026, month: 11, day: 20, hour: hour)
                ) ?? date(20),
                categoryId: category.id,
                payee: "便利店"
            )
            context.insert(txn)
        }
        try context.save()

        let summary = try ImportService.importBillRows(
            [row(22, 3_800, isIncome: true, payee: "便利店", isRefund: true, externalId: "R3")],
            accountId: account.id,
            bookId: book.id,
            categoryId: nil,
            context: context
        )

        XCTAssertEqual(summary.inserted, 0)
        XCTAssertEqual(summary.unmatchedRefunds, 1, "同天同金额同对方的两笔支出无法判断退的是哪一笔，应交给人工")
    }

    func testReimportingSameRowsSkipsDuplicates() throws {
        let (context, book, account, category) = makeContext()
        let rows = [
            row(21, 3_800, isIncome: false, payee: "面馆"),
            row(22, 12_900, isIncome: false, payee: "超市")
        ]

        let first = try ImportService.importBillRows(
            rows, accountId: account.id, bookId: book.id, categoryId: category.id, context: context
        )
        XCTAssertEqual(first.inserted, 2)
        XCTAssertEqual(first.duplicates, 0)

        let second = try ImportService.importBillRows(
            rows, accountId: account.id, bookId: book.id, categoryId: category.id, context: context
        )
        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.duplicates, 2, "没有订单号的流水靠指纹去重，重复导入不能翻倍")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }.count, 2)
    }
}
