import XCTest
@testable import Ledger

/// 记一笔键盘加减运算：普通加减与溢出饱和（不 trap）。
final class EntryInputRulesTests: XCTestCase {

    func testAdditionAndSubtraction() {
        XCTAssertEqual(EntryInputRules.applyOperation("+", acc: 2800, value: 3200), 6000)
        XCTAssertEqual(EntryInputRules.applyOperation("-", acc: 5000, value: 1200), 3800)
        XCTAssertEqual(EntryInputRules.applyOperation("=", acc: 999, value: 1200), 1200)
    }

    func testAdditionSaturatesOnOverflow() {
        XCTAssertEqual(EntryInputRules.applyOperation("+", acc: Int64.max, value: 1), Int64.max)
    }

    func testSubtractionSaturatesOnUnderflow() {
        XCTAssertEqual(EntryInputRules.applyOperation("-", acc: Int64.min, value: 1), Int64.min)
    }
}
