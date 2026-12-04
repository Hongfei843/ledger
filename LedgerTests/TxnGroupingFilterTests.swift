import XCTest
import SwiftData
@testable import Ledger

/// 明细页「只看某张卡」的过滤：转账的两条腿都算这张卡的流水。
/// 这里最容易漏的是 `counterAccountId`（转出方 / 转入方），所以单独钉住。
final class TxnGroupingFilterTests: XCTestCase {

    func testNilFilterKeepsEverything() {
        let txns = [makeTxn(account: UUID()), makeTxn(account: UUID())]
        XCTAssertEqual(TxnGrouping.filter(txns, accountId: nil).count, 2)
    }

    func testMatchesOutgoingAccount() {
        let card = UUID()
        let txns = [makeTxn(account: card), makeTxn(account: UUID())]
        let filtered = TxnGrouping.filter(txns, accountId: card)
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.accountId, card)
    }

    func testMatchesCounterAccountForTransfers() {
        let card = UUID()
        let other = UUID()
        let transfer = makeTxn(account: other, counter: card, type: .transfer)
        let filtered = TxnGrouping.filter([transfer], accountId: card)
        XCTAssertEqual(filtered.count, 1, "转入这张卡的转账也要出现")
    }

    func testUnrelatedTransactionsAreDropped() {
        let card = UUID()
        let unrelated = makeTxn(account: UUID(), counter: UUID())
        XCTAssertTrue(TxnGrouping.filter([unrelated], accountId: card).isEmpty)
    }

    // MARK: - Helpers

    private func makeTxn(account: UUID, counter: UUID? = nil, type: TxnType = .expense) -> Txn {
        Txn(
            bookId: UUID(),
            type: type,
            amountMinor: 1_000,
            accountId: account,
            occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
            categoryId: nil,
            counterAccountId: counter,
            payee: "测试"
        )
    }
}
