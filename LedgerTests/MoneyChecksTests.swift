import XCTest
@testable import Ledger

/// 聚合溢出安全：裸 `+` 回绕必须被 Optional nil 拦下，不能把负数结果当合法金额继续用。
final class MoneyChecksTests: XCTestCase {
    func testCheckedAddReturnsExactValueAndNilOnOverflow() {
        XCTAssertEqual(Money.checkedAdd(1_200, 350), 1_550)
        XCTAssertEqual(Money.checkedAdd(0, 0), 0)
        XCTAssertEqual(Money.checkedAdd(Int64.max, 1), nil)
        XCTAssertEqual(Money.checkedAdd(Int64.max, 0), Int64.max)
        XCTAssertEqual(Money.checkedAdd(Int64.min, -1), nil)
    }

    func testCheckedSubReturnsExactValueAndNilOnOverflow() {
        XCTAssertEqual(Money.checkedSub(1_200, 350), 850)
        XCTAssertEqual(Money.checkedSub(0, 500), -500)
        XCTAssertEqual(Money.checkedSub(Int64.min, 1), nil)
        XCTAssertEqual(Money.checkedSub(Int64.min, 0), Int64.min)
        XCTAssertEqual(Money.checkedSub(0, Int64.min), nil)
    }

    func testCheckedSumHandlesEmptyNormalAndBoundaryValues() {
        XCTAssertEqual(Money.checkedSum([Int64]()), 0)
        XCTAssertEqual(Money.checkedSum([1_200, 350, -100]), 1_450)
        XCTAssertEqual(Money.checkedSum([Int64.max, 0]), Int64.max)
        XCTAssertEqual(Money.checkedSum([Int64.max, 0, 0]), Int64.max)
        XCTAssertNil(Money.checkedSum([Int64.max, 1]))
        XCTAssertNil(Money.checkedSum([Int64.max, 0, 1]))
        XCTAssertNil(Money.checkedSum([Int64.min, -1]))
        XCTAssertEqual(Money.checkedSum([Int64.min, Int64.max]), -1)
    }

    func testCheckedSumOverflowsEvenIfLaterValuesWouldCancelOut() {
        // 100 笔 × 1e17 分早已超过 Int64.max（≈9.22e18）；即使后续有负数也不能回绕后再抵消。
        let large: Int64 = 100_000_000_000_000_000
        XCTAssertNil(Money.checkedSum(Array(repeating: large, count: 100) + [-large]))
    }
}
