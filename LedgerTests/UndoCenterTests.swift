import XCTest
@testable import Ledger

@MainActor
final class UndoCenterTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UndoCenter.shared.clear()
    }

    func testRegisterThenConsumeOnlyOnce() {
        let center = UndoCenter.shared
        let ids = [UUID(), UUID()]
        center.registerSoftDeletedTxns(ids, message: "已删除 2 条")

        let first = center.consume()
        XCTAssertEqual(first?.txnIds.count, 2)
        XCTAssertEqual(first?.message, "已删除 2 条")

        // 撤销只能弹一次：第二次必须拿不到，否则列表页会反复弹同一个提示
        XCTAssertNil(center.consume())
    }

    func testEmptyIdsDoNotRegisterAPendingEntry() {
        let center = UndoCenter.shared
        center.registerSoftDeletedTxns([], message: "已删除 0 条")
        XCTAssertNil(center.pending)
        XCTAssertNil(center.consume())
    }

    func testRegisterOverwritesPreviousPending() {
        let center = UndoCenter.shared
        let older = UUID()
        let newer = UUID()
        center.registerSoftDeletedTxns([older], message: "已删除 1 条")
        center.registerSoftDeletedTxns([newer], message: "已删除 3 条")

        XCTAssertEqual(center.consume()?.txnIds, [newer], "后一次删除应覆盖前一次，避免撤销到已过期的批次")
    }
}
