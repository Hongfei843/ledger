import XCTest
@testable import Ledger

/// 金额聚合显式溢出语义：checked 返回 nil，saturating 保留 Money.minor 的极值钳制。
final class MoneyArithmeticTests: XCTestCase {
    func testCheckedAddSubAndSumDetectOverflowWithoutTrapping() {
        XCTAssertEqual(MoneyArithmetic.checkedAdd(Int64.max - 1, 1), Int64.max)
        XCTAssertNil(MoneyArithmetic.checkedAdd(Int64.max, 1))
        XCTAssertNil(MoneyArithmetic.checkedAdd(Int64.min, -1))
        XCTAssertEqual(MoneyArithmetic.checkedSub(Int64.min + 1, 1), Int64.min)
        XCTAssertNil(MoneyArithmetic.checkedSub(Int64.min, 1))
        XCTAssertNil(MoneyArithmetic.checkedSub(Int64.max, -1))
        XCTAssertEqual(MoneyArithmetic.checkedSum([100, 250, -50]), 300)
        XCTAssertNil(MoneyArithmetic.checkedSum([Int64.max, 1, -1]))
        XCTAssertEqual(MoneyArithmetic.checkedSum([] as [Int64]), 0)
        XCTAssertNil(MoneyArithmetic.checkedSum([Int64.max, Int64.max]))
    }

    func testSaturatingAddSubAndSumClampToInt64Bounds() {
        XCTAssertEqual(MoneyArithmetic.saturatingAdd(Int64.max, 1), Int64.max)
        XCTAssertEqual(MoneyArithmetic.saturatingAdd(Int64.min, -1), Int64.min)
        XCTAssertEqual(MoneyArithmetic.saturatingSub(Int64.min, 1), Int64.min)
        XCTAssertEqual(MoneyArithmetic.saturatingSub(Int64.max, -1), Int64.max)
        let positive = MoneyArithmetic.saturatingSum([Int64.max, 100])
        XCTAssertEqual(positive.total, Int64.max)
        XCTAssertTrue(positive.didOverflow)
        let negative = MoneyArithmetic.saturatingSum([Int64.min, -100])
        XCTAssertEqual(negative.total, Int64.min)
        XCTAssertTrue(negative.didOverflow)
        let clean = MoneyArithmetic.saturatingSum([100, 200, -50])
        XCTAssertEqual(clean.total, 250)
        XCTAssertFalse(clean.didOverflow)
    }
}
