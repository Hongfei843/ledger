import XCTest
@testable import Ledger

/// 环形图点按：12 点为 0、顺时针累计。角度错一位就会选中隔壁分类，只能靠测试钉住。
final class StatsChartTapTests: XCTestCase {
    private let even: [Int64] = [1, 1, 1, 1]

    func testTopOfRingSelectsFirstSlice() {
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: 0, values: even), 0)
    }

    func testQuarterTurnsWalkClockwise() {
        let quarter = Double.pi / 2
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: quarter, values: even), 1)
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: quarter * 2, values: even), 2)
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: quarter * 3, values: even), 3)
    }

    func testWeightedSlicesUseAmounts() {
        let values: [Int64] = [1, 3]
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: 0.1, values: values), 0)
        XCTAssertEqual(StatsChartMath.sliceIndex(atClockwise: 2.0, values: values), 1)
    }

    func testScreenPointToClockwiseAngle() {
        XCTAssertEqual(StatsChartMath.clockwiseAngle(dx: 0, dy: -10), 0, accuracy: 0.0001)
        XCTAssertEqual(StatsChartMath.clockwiseAngle(dx: 10, dy: 0), Double.pi / 2, accuracy: 0.0001)
        XCTAssertEqual(StatsChartMath.clockwiseAngle(dx: 0, dy: 10), Double.pi, accuracy: 0.0001)
        XCTAssertEqual(StatsChartMath.clockwiseAngle(dx: -10, dy: 0), Double.pi * 1.5, accuracy: 0.0001)
    }

    func testInvalidAngles() {
        XCTAssertNil(StatsChartMath.sliceIndex(atClockwise: -0.1, values: even))
        XCTAssertNil(StatsChartMath.sliceIndex(atClockwise: 6.3, values: even))
        XCTAssertNil(StatsChartMath.sliceIndex(atClockwise: 0, values: []))
        XCTAssertNil(StatsChartMath.sliceIndex(atClockwise: 0, values: [0, 0]))
    }
}
