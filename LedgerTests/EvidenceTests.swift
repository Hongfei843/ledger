import XCTest
import CoreGraphics
@testable import Ledger

/// 证据化置信度与金额原文白名单（docs39 §2.4）：无证据 score=nil、金额不编造不加总。
final class EvidenceTests: XCTestCase {
    func testWhitelistAcceptsPrintedAmountVariantsAndRejectsFabricatedOrSummed() {
        XCTAssertTrue(AmountPrintWhitelist.contains(amountMinor: 2952, in: "实付 ¥29.52"))
        XCTAssertTrue(AmountPrintWhitelist.contains(amountMinor: 2952, in: "￥２９.５２"))
        XCTAssertTrue(AmountPrintWhitelist.contains(amountMinor: 2952, in: "29.520"))
        XCTAssertTrue(AmountPrintWhitelist.contains(amountMinor: 295200, in: "实付 ¥2,952.00"))
        XCTAssertTrue(AmountPrintWhitelist.contains(amountMinor: 295200, in: "￥2952"))
        // 29.52 + 9.90 = 39.42 未印出；30.00 近似值也不许通过；2952 分 ≠ 2952 元。
        XCTAssertFalse(AmountPrintWhitelist.contains(amountMinor: 3942, in: "实付 ¥29.52 优惠 ¥9.90"))
        XCTAssertFalse(AmountPrintWhitelist.contains(amountMinor: 3000, in: "实付 ¥29.52"))
        XCTAssertFalse(AmountPrintWhitelist.contains(amountMinor: 2952, in: "实付 ¥2952"))
        XCTAssertFalse(AmountPrintWhitelist.contains(amountMinor: 0, in: "¥0.00"))
    }

    func testNoEvidenceNeverFabricatesConfidenceScore() {
        let none = EvidenceConfidence.none
        XCTAssertNil(none.score)
        XCTAssertEqual(none.level, .low)
        XCTAssertEqual(EvidenceConfidence.level(for: nil), .low)

        let calculated = EvidenceConfidenceCalculator.amount(amountMinor: 2952, rawText: "实付 ¥29.52", evidences: [])
        XCTAssertNil(calculated.score)
        XCTAssertEqual(calculated.basis, .none)
        XCTAssertEqual(calculated.level, .low)
    }

    func testAmountConfidenceUsesMinimumOCRConfidenceOfMatchingEvidence() {
        let high = FieldEvidence.from(OCRLine(
            text: "实付 ¥29.52", height: 0.04, x: 0.05, y: 0.5, w: 0.6, h: 0.04, confidence: 0.98, lineID: 1
        ))
        let low = FieldEvidence.from(OCRLine(
            text: "¥29.52", height: 0.06, x: 0.4, y: 0.5, w: 0.3, h: 0.06, confidence: 0.72, lineID: 2
        ))
        let other = FieldEvidence.from(OCRLine(
            text: "余额 ¥88.00", height: 0.03, x: 0.4, y: 0.7, w: 0.3, h: 0.03, confidence: 0.99, lineID: 3
        ))
        let result = EvidenceConfidenceCalculator.amount(
            amountMinor: 2952, rawText: "实付 ¥29.52\n¥29.52\n余额 ¥88.00", evidences: [high, low, other]
        )
        XCTAssertNotNil(result.score)
        XCTAssertEqual(result.score ?? -1, 0.72, accuracy: 0.0001)
        XCTAssertEqual(result.level, .medium)
        XCTAssertEqual(result.basis, .printedNumberMatch)
        XCTAssertEqual(result.evidence.count, 2)
    }

    func testAmountConfidenceRejectsUnprintedValueEvenWithHighOCREvidence() {
        let evidence = FieldEvidence.from(OCRLine(
            text: "实付 ¥29.52", height: 0.04, confidence: 0.99, lineID: 1
        ))
        let result = EvidenceConfidenceCalculator.amount(
            amountMinor: 3942, rawText: "实付 ¥29.52 优惠 ¥9.90", evidences: [evidence]
        )
        XCTAssertNil(result.score)
        XCTAssertEqual(result.level, .low)
        XCTAssertEqual(result.basis, .none)
        XCTAssertEqual(result.explanation, "金额未命中原文印出的数字")
    }
}
