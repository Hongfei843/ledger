import XCTest
import Foundation
@testable import Ledger

/// 首页最近流水 / 搜索共用的确定性排序测试。
final class TxnOrderingTests: XCTestCase {
    private func txn(_ amount: Int64, occurredAt: Date, createdAt: Date, id: UUID) -> Txn {
        let t = Txn(
            bookId: UUID(),
            type: .expense,
            amountMinor: amount,
            accountId: UUID(),
            occurredAt: occurredAt,
            categoryId: nil
        )
        t.createdAt = createdAt
        t.id = id
        return t
    }

    func testNewestFirstOrdersByOccurredAtDescending() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let older = txn(100, occurredAt: base, createdAt: base, id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let newer = txn(200, occurredAt: base.addingTimeInterval(60), createdAt: base, id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
        XCTAssertEqual(TxnOrdering.newestFirst([older, newer]).map(\.amountMinor), [200, 100])
    }

    func testNewestFirstBreaksSameTimestampByCreatedAtThenID() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let a = txn(100, occurredAt: base, createdAt: base.addingTimeInterval(10), id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)
        let b = txn(200, occurredAt: base, createdAt: base.addingTimeInterval(20), id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
        let c = txn(300, occurredAt: base, createdAt: base.addingTimeInterval(20), id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        XCTAssertEqual(TxnOrdering.newestFirst([a, b, c]).map(\.amountMinor), [300, 200, 100])
        XCTAssertEqual(TxnOrdering.newestFirst([c, a, b]).map(\.amountMinor), [300, 200, 100])
    }

    func testTxnGroupingDayItemsUseDeterministicOrderForSameTimestamp() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let day = AppCalendar.gregorian.startOfDay(for: base)
        let first = txn(100, occurredAt: base, createdAt: base.addingTimeInterval(10), id: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!)
        let second = txn(200, occurredAt: base, createdAt: base.addingTimeInterval(20), id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!)
        let interval = DateInterval(start: day, duration: 86_400)
        let groups = TxnGrouping.groups(txns: [first, second], interval: interval)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.items.map(\.amountMinor), [200, 100])
    }
}
