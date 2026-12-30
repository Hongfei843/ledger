import XCTest
import SwiftData
@testable import Ledger

/// 导入两遍式整批原子预检接线（DEF-15）：任一非法行整批不写，不留下半截分类/账户/流水。
final class ImportAtomicPreflightTests: XCTestCase {
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    private func record(externalId: String, amountMinor: Int64, name: String) -> CookieRecord {
        CookieRecord(
            externalId: externalId, occurredAt: Date(), isIncome: false,
            primaryCategory: name, secondaryCategory: nil, amountMinor: amountMinor,
            note: nil, accountName: nil, bookName: nil, tags: [], emoji: nil,
            needReimbursement: false
        )
    }

    @MainActor
    func testOneMalformedRowRejectsWholeBatchWithoutPartialWrites() throws {
        let c = ModelContainerFactory.preview()
        container = c
        let ctx = c.mainContext
        let book = Book(name: "日常")
        let account = Account(bookId: book.id, name: "现金", type: .cash)
        ctx.insert(book); ctx.insert(account)
        try ctx.save()

        let rows = [
            record(externalId: "IMP-OK-1", amountMinor: 1200, name: "新分类甲"),
            record(externalId: "IMP-BAD-1", amountMinor: 0, name: "新分类乙")
        ]
        XCTAssertThrowsError(try ImportService.importCookie(
            records: rows, defaultAccountId: account.id, bookId: book.id, context: ctx
        )) { error in
            guard case ImportError.invalidBatch(let issues) = error else {
                return XCTFail("应整批拒绝，实际：\(error)")
            }
            XCTAssertTrue(issues.contains { $0.code == "NON_POSITIVE_AMOUNT" })
        }
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Txn>()).count, 0)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Ledger.Category>()).count, 0)
    }

    @MainActor
    func testDuplicateExternalIdInSameBatchStillSkipsInsteadOfRejecting() throws {
        let c = ModelContainerFactory.preview()
        container = c
        let ctx = c.mainContext
        let book = Book(name: "日常")
        let account = Account(bookId: book.id, name: "现金", type: .cash)
        ctx.insert(book); ctx.insert(account)
        try ctx.save()

        let rows = [
            record(externalId: "IMP-DUP-1", amountMinor: 1200, name: "餐饮"),
            record(externalId: "IMP-DUP-1", amountMinor: 1200, name: "餐饮")
        ]
        let summary = try ImportService.importCookie(
            records: rows, defaultAccountId: account.id, bookId: book.id, context: ctx
        )
        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.skippedDuplicate, 1)
    }
}
