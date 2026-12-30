import XCTest
import Foundation
@testable import Ledger

/// 实际年化（IRR）的边界：高息短分期的月 IRR 可以超过 100%，
/// 不能因为二分上界停在 1.0 就返回 nil。
final class LoanIRREdgeTests: XCTestCase {

    func testMonthlyIRRAboveHundredPercent() {
        // 借 1000，1 期还 2500：月 IRR = 150%
        let irr = LoanCalculator.monthlyIRR(principalMinor: 100_000, payments: [250_000])
        XCTAssertNotNil(irr, "月 IRR 超过 100% 也必须能算出来")
        if let irr {
            XCTAssertEqual(irr, 1.5, accuracy: 0.000_001)
        }
    }

    func testMonthlyIRRNormalRangeStillWorks() {
        // 借 12000、12 期、每期还 1080 → 月 IRR ≈ 1.22% 量级（回归既有区间）
        let irr = LoanCalculator.monthlyIRR(
            principalMinor: 1_200_000,
            payments: Array(repeating: 108_000, count: 12)
        )
        XCTAssertNotNil(irr)
        if let irr {
            XCTAssertGreaterThan(irr, 0)
            XCTAssertLessThan(irr, 0.1)
        }
    }

    func testAnnualizedRateFromHighMonthlyIRR() {
        // 月 150% → 年化 = 2.5^12 − 1，仅要求不产生 NaN/无穷
        let annual = LoanCalculator.annualizedRate(monthlyIRR: 1.5)
        XCTAssertTrue(annual.isFinite)
        XCTAssertGreaterThan(annual, 0)
    }
}
