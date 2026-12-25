import XCTest
import Foundation
@testable import Ledger

final class AccountOrderingTests: XCTestCase {
    private let bookId = UUID()

    func testForPickerSortsBySortOrderThenNameThenID() {
        let a = Account(bookId: bookId, name: "D", type: .debit, sortOrder: 2)
        let b = Account(bookId: bookId, name: "B", type: .cash, sortOrder: 1)
        let c = Account(bookId: bookId, name: "C", type: .debit, sortOrder: 1)
        let d = Account(bookId: bookId, name: "B", type: .credit, sortOrder: 1)
        b.id = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        c.id = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        d.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let ordered = AccountOrdering.forPicker([a, c, d, b])
        XCTAssertEqual(ordered.map(\.sortOrder), [1, 1, 1, 2])
        XCTAssertEqual(ordered.map(\.name), ["B", "B", "C", "D"])
        XCTAssertEqual(ordered.prefix(3).map(\.id.uuidString), [
            "00000000-0000-0000-0000-000000000001",
            "00000000-0000-0000-0000-000000000003",
            "00000000-0000-0000-0000-000000000002"
        ])
    }

    func testForPickerIsIndependentOfInputOrder() {
        let a = Account(bookId: bookId, name: "现金", type: .cash, sortOrder: 0)
        let b = Account(bookId: bookId, name: "储蓄卡", type: .debit, sortOrder: 1)
        let c = Account(bookId: bookId, name: "信用卡", type: .credit, sortOrder: 2)
        XCTAssertEqual(AccountOrdering.forPicker([a, b, c]).map(\.name), ["现金", "储蓄卡", "信用卡"])
        XCTAssertEqual(AccountOrdering.forPicker([c, b, a]).map(\.name), ["现金", "储蓄卡", "信用卡"])
    }
}
