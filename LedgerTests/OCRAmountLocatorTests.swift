import XCTest
import CoreGraphics
@testable import Ledger

/// 三阶金额定位 + 硬拒识 + 歧义提示 + 状态词表接线（docs39 §2.1 / docs43 §4.1）。
final class OCRAmountLocatorTests: XCTestCase {
    private func line(
        _ text: String,
        x: Double, y: Double, w: Double = 0.30, h: Double = 0.035,
        confidence: Double = 0.9, id: Int
    ) -> OCRLine {
        OCRLine(text: text, height: CGFloat(h), x: x, y: y, w: w, h: h, confidence: confidence, lineID: id)
    }

    func testNoGeometryReturnsEmptyForLegacyOraclePath() {
        let legacy = [
            OCRLine(text: "实付 ¥29.52", height: 0.03),
            OCRLine(text: "余额 ¥1000.00", height: 0.02)
        ]
        let result = OCRAmountLocator.resolve(lines: legacy)
        XCTAssertNil(result.minor)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertFalse(result.rejected)
        XCTAssertEqual(ScreenshotParser.extractAmount(lines: legacy), 2952)
    }

    func testLabelPriorityBeatsLargerVisualAmountAndNoiseColumns() {
        let lines = [
            line("余额 ¥8888.00", x: 0.55, y: 0.72, h: 0.03, id: 1),
            line("¥199.00", x: 0.35, y: 0.55, h: 0.09, id: 2),       // 大字但非实付
            line("实付款", x: 0.06, y: 0.40, h: 0.035, id: 3),
            line("¥29.52", x: 0.62, y: 0.405, h: 0.035, id: 4),
            line("优惠 -¥10.00", x: 0.62, y: 0.32, h: 0.03, id: 5),
            line("支付成功", x: 0.30, y: 0.20, h: 0.03, id: 6)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 2952)
        XCTAssertEqual(res.candidates.first?.basis, "label")
        XCTAssertFalse(res.rejected)
        XCTAssertTrue(res.warnings.isEmpty)
    }

    func testLabelAndAmountInSameVisionLineAreParsed() {
        let lines = [
            line("实付款 ¥21.62 ②", x: 0.05, y: 0.50, w: 0.75, h: 0.04, id: 1),
            line("支付成功", x: 0.20, y: 0.30, h: 0.03, id: 2)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 2162)
        XCTAssertEqual(res.candidates.first?.basis, "label")
    }

    func testSingleLineLabelFallsBackToNearestCertainAmountBelow() {
        let lines = [
            line("实付款", x: 0.06, y: 0.60, h: 0.03, id: 1),
            line("¥38.00", x: 0.40, y: 0.54, h: 0.07, id: 2),
            line("手续费 ¥1.00", x: 0.10, y: 0.40, h: 0.03, id: 3)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 3800)
        XCTAssertEqual(res.candidates.first?.basis, "label")
    }

    func testStrongLabelWithUnreadableAmountHardRejectsWithoutVisualGuess() {
        let lines = [
            line("实付款", x: 0.06, y: 0.60, h: 0.03, id: 1),
            line("订单号 0000000000000000", x: 0.10, y: 0.50, h: 0.03, id: 2),
            line("¥199.00", x: 0.35, y: 0.35, h: 0.09, id: 3)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertNil(res.minor)
        XCTAssertTrue(res.rejected)
        XCTAssertTrue(res.warnings.contains(where: { $0.contains("读不清") }))
    }

    func testVisualScoringPicksMainAmountAndRejectsStatusBarDigitAndNoise() {
        let lines = [
            line("4", x: 0.90, y: 0.97, w: 0.04, h: 0.02, id: 1),      // 状态栏电量
            line("余额 ¥9999.00", x: 0.60, y: 0.70, h: 0.09, id: 2),   // 噪声行
            line("¥50.00", x: 0.40, y: 0.50, w: 0.35, h: 0.08, id: 3), // 主金额
            line("备注 午饭", x: 0.10, y: 0.30, h: 0.03, id: 4)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 5000)
        XCTAssertEqual(res.candidates.first?.basis, "visual")
        XCTAssertFalse(res.warnings.contains(where: { $0.contains("接近的金额") }))
    }

    func testVisualScoringHardRejectsWhenNoCandidatePassesThreshold() {
        let lines = [
            line("4", x: 0.90, y: 0.97, w: 0.04, h: 0.02, id: 1),
            line("支付成功", x: 0.30, y: 0.50, h: 0.03, id: 2),
            line("余额 ¥8888.00", x: 0.30, y: 0.30, h: 0.03, id: 3)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertNil(res.minor)
        XCTAssertTrue(res.rejected)
        XCTAssertTrue(res.warnings.contains(where: { $0.contains("可信") }))
    }

    func testAmbiguousCloseScoresProduceWarning() {
        let lines = [
            line("-¥18.00", x: 0.40, y: 0.60, w: 0.35, h: 0.06, id: 1),
            line("-¥18.50", x: 0.40, y: 0.40, w: 0.35, h: 0.06, id: 2),
            line("支付成功", x: 0.30, y: 0.20, h: 0.03, id: 3)
        ]
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 1800) // 同分按 lineID 稳定取先者
        XCTAssertTrue(res.warnings.contains(where: { $0.contains("接近的金额") }))
    }

    func testAmountsInTextHandlesFullwidthCommaAndRejectsOverflow() {
        XCTAssertEqual(OCRAmountLocator.amounts(in: "￥１,２３４.５０"), [123_450])
        XCTAssertEqual(OCRAmountLocator.amounts(in: "实付 ¥21.62 ②"), [2162])
        XCTAssertEqual(OCRAmountLocator.amounts(in: "2026-12-17 14:32"), [])
        XCTAssertEqual(OCRAmountLocator.amounts(in: "订单号 0000000000000000"), [])
        XCTAssertEqual(OCRAmountLocator.amounts(in: "¥99999999999999999999.00"), [])
    }

    func testParserIntegrationUsesGeometryAndSurfacesStatusWarnings() {
        let lines = [
            line("交易关闭", x: 0.10, y: 0.82, h: 0.03, id: 1),
            line("实付款", x: 0.06, y: 0.50, h: 0.035, id: 2),
            line("¥29.52", x: 0.62, y: 0.505, h: 0.035, id: 3),
            line("商户全称：星巴克", x: 0.10, y: 0.30, h: 0.03, id: 4)
        ]
        let parsed = ScreenshotParser.parse(lines: lines)
        XCTAssertEqual(parsed.amountMinor, 2952)
        XCTAssertEqual(parsed.transactionStatus, .failedOrClosed)
        XCTAssertTrue(parsed.amountWarnings.contains(where: { $0.contains("关闭或失败") }))
        XCTAssertGreaterThan(parsed.amountConfidence, 0.9)

        let refundLines = [
            line("退款成功", x: 0.10, y: 0.80, h: 0.03, id: 1),
            line("实付 ¥12.00", x: 0.05, y: 0.50, w: 0.70, h: 0.04, id: 2)
        ]
        let refund = ScreenshotParser.parse(lines: refundLines)
        XCTAssertEqual(refund.amountMinor, 1200)
        XCTAssertEqual(refund.transactionStatus, .refund)
        XCTAssertTrue(refund.amountWarnings.contains(where: { $0.contains("已退款") }))
    }

    func testNoiseRangesMaskDatesStarsLongIDsAndQuantities() {
        let raw = "2026-12-17 14:32 订单号 0000000000000000 **** 150g ¥29.52"
        XCTAssertFalse(OCRAmountLocator.noiseRanges(in: raw).isEmpty)
        XCTAssertEqual(OCRAmountLocator.amounts(in: raw), [2952], "噪声屏蔽后只留真实金额")
        XCTAssertEqual(OCRAmountLocator.amounts(in: "重量 150g 数量 2件"), [])
    }

    func testSplitBlocksWarningOnMultiplePaidLabels() {
        let lines = [
            line("实付款 ¥29.52", x: 0.05, y: 0.70, w: 0.7, id: 1),
            line("实付款 ¥18.00", x: 0.05, y: 0.40, w: 0.7, id: 2),
            line("支付成功", x: 0.30, y: 0.20, w: 0.3, id: 3)
        ]
        XCTAssertEqual(OCRAmountLocator.splitBlocksWarning(lines: lines), "截图里有多笔金额，已按最上面一笔解析，请核对。")
        XCTAssertNil(OCRAmountLocator.splitBlocksWarning(lines: [lines[0]]))
        let res = OCRAmountLocator.resolve(lines: lines)
        XCTAssertEqual(res.minor, 2952)
        XCTAssertTrue(res.warnings.contains(where: { $0.contains("多笔金额") }))
    }
}
