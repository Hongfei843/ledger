import XCTest
@testable import Ledger

/// 跨页撤销中心（1.0.511）：保证动作只执行一次、新动作替换旧动作、清除后不再返回。
final class UndoCenterActionTests: XCTestCase {
    @MainActor
    func testOfferConsumeExecutesOnceAndNewestWins() {
        let center = UndoCenter()
        var total = 0
        center.offer(message: "已删除预算") { total += 1 }
        XCTAssertEqual(center.action?.message, "已删除预算")

        let first = center.consumeAction()
        first?.action()
        XCTAssertEqual(total, 1)
        XCTAssertNil(center.action)
        XCTAssertNil(center.consumeAction(), "同一个动作只能取走一次")

        center.offer(message: "旧动作") { total += 10 }
        center.offer(message: "新动作") { total += 100 }
        XCTAssertEqual(center.action?.message, "新动作", "新动作应替换旧动作")
        let newest = center.consumeAction()
        newest?.action()
        XCTAssertEqual(total, 101)

        center.offer(message: "将被清除") { total += 1000 }
        center.clearAction()
        XCTAssertNil(center.action)
        XCTAssertEqual(total, 101, "清除不应执行动作")
    }
}