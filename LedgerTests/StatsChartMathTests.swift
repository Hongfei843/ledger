import XCTest
@testable import Ledger

/// 环形图点选：把「落在环上的累计金额」换算成第几个分类。
/// 这段逻辑不抽成纯函数就只能靠肉眼点图验证，所以单独钉住。
final class StatsChartMathTests: XCTestCase {

    private let values: [Int64] = [4_000, 3_000, 2_000, 1_000]

    func testNilAngleReturnsNil() {
        XCTAssertNil(StatsChartMath.sliceIndex(at: nil, values: values))
    }

    func testEmptyValuesReturnsNil() {
        XCTAssertNil(StatsChartMath.sliceIndex(at: 100, values: []))
    }

    func testAngleInsideFirstSlice() {
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 1, values: values), 0)
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 4_000, values: values), 0)
    }

    func testAngleOnBoundaryFallsIntoTheSliceItEnds() {
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 4_001, values: values), 1)
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 7_000, values: values), 1)
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 9_000, values: values), 2)
    }

    func testAngleBeyondTotalClampsToLastSlice() {
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 99_999, values: values), values.count - 1)
    }

    func testNonPositiveAngleReturnsNil() {
        XCTAssertNil(StatsChartMath.sliceIndex(at: 0, values: values))
        XCTAssertNil(StatsChartMath.sliceIndex(at: -5, values: values))
    }

    func testNegativeAmountsAreTreatedAsZero() {
        // 理论上分类金额不会为负，但图表库偶尔会给出 0 宽的扇区，别让它把后面的分类挤错位。
        let mixed: [Int64] = [2_000, -100, 1_000]
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 2_100, values: mixed), 1)
        XCTAssertEqual(StatsChartMath.sliceIndex(at: 2_500, values: mixed), 2)
    }
}
