import XCTest
import SwiftData
@testable import Ledger

@MainActor
final class DataRevisionTests: XCTestCase {

    func testPersistenceGuardSaveBumpsRevision() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let before = LedgerDataRevision.shared.value
        context.insert(Book(name: "修订测试账本"))
        XCTAssertTrue(PersistenceGuard.save(context, "修订号测试"))
        XCTAssertGreaterThan(LedgerDataRevision.shared.value, before,
                       "成功保存必须递增快照修订号，让 O(1) 缓存键失效")
    }

    func testBumpIsMonotonicEvenAfterEditWithoutCountChange() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "修订测试账本")
        context.insert(book)
        XCTAssertTrue(PersistenceGuard.save(context, "修订号测试建账"))
        let afterCreate = LedgerDataRevision.shared.value
        book.name = "修订测试账本改名"
        XCTAssertTrue(PersistenceGuard.save(context, "修订号测试改名"))
        XCTAssertGreaterThan(LedgerDataRevision.shared.value, afterCreate,
                       "条数不变但字段变化也要让快照失效")
    }
}

