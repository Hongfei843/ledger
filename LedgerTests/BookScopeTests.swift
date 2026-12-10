import XCTest
import SwiftData
@testable import Ledger

/// 账本作用域：1.1 起「没有当前账本」不再等于「看全部」。
/// 这组测试锁住三件事：
/// 1) raw 有效时以 raw 为准；
/// 2) raw 无效时回落到 currentId；
/// 3) 两者都无效时不匹配任何账本（宁可空白，也不把两个账本混在一屏）。
@MainActor
final class BookScopeTests: XCTestCase {
    private var original: UUID?

    override func setUp() async throws {
        original = BookScope.currentId
        BookScope.setCurrent(nil)
    }

    override func tearDown() async throws {
        BookScope.setCurrent(original)
    }

    func testRawDecidesWhenValid() {
        let a = UUID()
        let b = UUID()
        BookScope.setCurrent(a)

        XCTAssertTrue(BookScope.matches(b, raw: b.uuidString))
        XCTAssertFalse(BookScope.matches(a, raw: b.uuidString))
    }

    func testInvalidRawFallsBackToCurrentId() {
        let a = UUID()
        let b = UUID()
        BookScope.setCurrent(a)

        XCTAssertTrue(BookScope.matches(a, raw: ""))
        XCTAssertTrue(BookScope.matches(a, raw: "not-a-uuid"))
        XCTAssertFalse(BookScope.matches(b, raw: ""))
    }

    func testNoCurrentIdMatchesNothing() {
        let a = UUID()
        XCTAssertFalse(BookScope.matches(a, raw: ""))
        XCTAssertFalse(BookScope.matches(a, raw: "garbage"))
    }

    func testBootstrapGuaranteesACurrentBook() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext

        SeedData.bootstrapIfNeeded(context: context)

        let current = try XCTUnwrap(BookScope.currentId, "启动后必须有一个当前账本")
        let books = try context.fetch(FetchDescriptor<Book>())
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?.id, current)
        XCTAssertGreaterThan(
            try context.fetch(FetchDescriptor<Ledger.Category>()).count,
            0,
            "默认账本要带默认分类"
        )
    }
}
