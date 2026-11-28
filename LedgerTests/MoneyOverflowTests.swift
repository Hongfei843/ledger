import XCTest
import Foundation
@testable import Ledger

/// 金额溢出与极值边界：Money.parse 必须拒绝超出 Int64 范围的输入，
/// Money.minor 对内部计算结果显式饱和，不得依赖平台相关的未定义转换。
final class MoneyOverflowTests: XCTestCase {

    // MARK: - parse 边界

    func testParseAtInt64MaxBoundary() {
        // 92233720368547758.07 元 = Int64.max 分，恰在边界内
        XCTAssertEqual(Money.parse("92233720368547758.07"), Int64.max)
    }

    func testParseOneCentOverInt64MaxReturnsNil() {
        XCTAssertNil(Money.parse("92233720368547758.08"))
    }

    func testParseAtInt64MinBoundary() {
        // -92233720368547758.08 元 = Int64.min 分，恰在边界内
        XCTAssertEqual(Money.parse("-92233720368547758.08"), Int64.min)
    }

    func testParseBelowInt64MinReturnsNil() {
        XCTAssertNil(Money.parse("-92233720368547758.09"))
    }

    func testParseVeryLongInputReturnsNil() {
        // 40 位数字超过 Decimal 有效位，必须返回 nil 而不是垃圾值
        XCTAssertNil(Money.parse("1" + String(repeating: "0", count: 39)))
        XCTAssertNil(Money.parse("9" + String(repeating: "0", count: 49)))
    }

    func testParseWithMixedSeparators() {
        XCTAssertEqual(Money.parse("¥ 1,234，567.89"), 123_456_789)
        XCTAssertEqual(Money.parse("1,234元"), 123_400)
        XCTAssertEqual(Money.parse("1，234.56"), 123_456)
    }

    func testParseEuropeanThousandsFormat() {
        // 点千分位 + 逗号小数：1.234,56 = ¥1,234.56
        XCTAssertEqual(Money.parse("1.234,56"), 123_456)
        XCTAssertEqual(Money.parse("12.345,67"), 1_234_567)
        XCTAssertEqual(Money.parse("1,234.56"), 123_456, "逗号千分位不受影响")
        XCTAssertEqual(Money.parse("1234.56"), 123_456, "无分隔符不受影响")
    }

    // MARK: - format / rawText 极值（只要求不崩溃、行为可回归）

    func testFormatAtInt64Max() {
        XCTAssertEqual(Money.format(Int64.max), "¥92,233,720,368,547,758.07")
    }

    func testFormatAtInt64Min() {
        // Int64.min 无法表示精确相反数，实现特判为 Int64.max 的量级；锁定当前行为防回归
        XCTAssertEqual(Money.format(Int64.min), "-¥92,233,720,368,547,758.07")
    }

    func testRawTextAtInt64MinDoesNotCrash() {
        XCTAssertEqual(Money.rawText(Int64.min), "-92233720368547758.07")
    }

    // MARK: - minor 饱和

    func testMinorSaturatesAboveMax() {
        let huge = Decimal(string: "100000000000000000000")! // 1e20
        XCTAssertEqual(Money.minor(huge), Int64.max)
    }

    func testMinorSaturatesBelowMin() {
        let huge = Decimal(string: "-100000000000000000000")!
        XCTAssertEqual(Money.minor(huge), Int64.min)
    }

    func testMinorRoundTripStillWorks() {
        XCTAssertEqual(Money.minor(Decimal(string: "1234.56")!), 123_456)
        XCTAssertEqual(Money.minor(Decimal(string: "1.005")!), 101, "1.005 四舍五入到分")
    }
}
