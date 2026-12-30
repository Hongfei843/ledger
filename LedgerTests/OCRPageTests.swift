import XCTest
import CoreGraphics
@testable import Ledger

/// 版面感知 OCR 纯逻辑：坐标归一化、同行/右侧取值、金额 token 归一化、状态词表。
/// 不依赖 Vision / UIKit；CI 可直接跑。
final class OCRPageTests: XCTestCase {
    private func line(
        _ text: String,
        x: Double, y: Double, w: Double = 0.2, h: Double = 0.04,
        confidence: Double = 0.9, id: Int
    ) -> OCRLine {
        OCRLine(text: text, height: CGFloat(h), x: x, y: y, w: w, h: h, confidence: confidence, lineID: id)
    }

    func testTopDownSortsHighToLowThenLeftToRightAndKeepsTiesByLineID() {
        let left = line("左", x: 0.1, y: 0.50, w: 0.1, id: 1)
        let right = line("右", x: 0.4, y: 0.50, w: 0.1, id: 2)
        let top = line("上", x: 0.2, y: 0.80, w: 0.1, id: 3)
        let bottom = line("下", x: 0.2, y: 0.20, w: 0.1, id: 4)
        let page = OCRPage(lines: [bottom, right, left, top])
        XCTAssertEqual(page.topDown.map(\.lineID), [3, 1, 2, 4])
    }

    func testValueBesideLabelPicksNearestRightOnSameRow() {
        let label = line("实付款", x: 0.05, y: 0.40, w: 0.20, h: 0.04, id: 1)
        let amount = line("¥29.52", x: 0.55, y: 0.405, w: 0.18, h: 0.04, id: 2)
        let middle = line("优惠", x: 0.30, y: 0.40, w: 0.1, h: 0.04, id: 3)
        let leftValue = line("¥9.90", x: 0.0, y: 0.40, w: 0.04, id: 4)
        let otherRow = line("¥88.00", x: 0.55, y: 0.60, w: 0.18, id: 5)
        let page = OCRPage(lines: [otherRow, leftValue, amount, middle, label])

        let found = page.value(beside: label)
        XCTAssertEqual(found?.lineID, 3)
        XCTAssertEqual(page.value(beside: middle)?.lineID, 2)
        let rightEdge = line("没有右侧", x: 0.85, y: 0.40, w: 0.14, id: 9)
        XCTAssertNil(OCRPage(lines: [rightEdge]).value(beside: rightEdge))
    }

    func testClusteredRowsGroupsSameVisualRowAndSortsWithinRow() {
        let a = line("A", x: 0.50, y: 0.40, w: 0.1, id: 1)
        let b = line("B", x: 0.10, y: 0.405, w: 0.1, id: 2)
        let c = line("C", x: 0.10, y: 0.60, w: 0.1, id: 3)
        let rows = OCRPage(lines: [a, c, b]).clusteredRows(tolerance: 0.016)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].map(\.lineID), [3])
        XCTAssertEqual(rows[1].map(\.lineID), [2, 1])
    }

    func testWithoutChromeDropsStatusBarAndHomeIndicator() {
        let status = line("9:41", x: 0.05, y: 0.94, h: 0.05, id: 1) // centerY 0.965 > 0.945
        let body = line("实付", x: 0.05, y: 0.50, h: 0.04, id: 2)
        let home = line("home", x: 0.4, y: 0.0, h: 0.02, id: 3) // centerY 0.01
        let bottom = line("合计", x: 0.05, y: 0.10, h: 0.04, id: 4)
        let page = OCRPage(lines: [status, body, home, bottom])
        XCTAssertEqual(page.withoutChrome.lines.map(\.lineID), [2, 4])
    }

    func testRowTolerancePrefersWiderForMoneyHints() {
        XCTAssertEqual(OCRPage.rowTolerance(containsMoneyHint: true, maxHeight: 0.05, minHeight: 0.02), 0.024, accuracy: 0.0001)
        XCTAssertEqual(OCRPage.rowTolerance(containsMoneyHint: false, maxHeight: 0.05, minHeight: 0.02), 0.012, accuracy: 0.0001)
        XCTAssertEqual(OCRPage.rowTolerance(containsMoneyHint: true, maxHeight: 0.01, minHeight: 0.01), 0.016, accuracy: 0.0001)
        XCTAssertEqual(OCRPage.rowTolerance(containsMoneyHint: false, maxHeight: 0.05, minHeight: 0.01), 0.012, accuracy: 0.0001)
    }

    // MARK: - 金额 token 归一化

    func testCanonicalMoneyTokenNormalizesCurrencySeparatorsAndSigns() {
        let cases: [(String, String?)] = [
            ("￥1,234.50", "1234.50"),
            ("¥ 29.52", "29.52"),
            ("-¥0.35", "-0.35"),
            ("− ￥ 0.35", "-0.35"),       // U+2212 负号
            ("–￥0.35", "-0.35"),          // U+2013 负号
            ("0·500", "0.500"),
            ("+¥050", "+50"),
            ("+Y 0.50", "+0.50"),
            ("9,42", "9.42"),
            ("1,234", "1234"),
            ("1.234,56", "1234.56"),
            ("实付 ¥21.62 ②", "21.62"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(OCRMoneyNormalizer.canonicalToken(raw), expected, "input=\(raw)")
        }
    }

    func testCanonicalMoneyTokenFixesCommonVisionLetterMisreadsOnlyWithDigits() {
        XCTAssertEqual(OCRMoneyNormalizer.canonicalToken("1O.5O"), "10.50")
        XCTAssertEqual(OCRMoneyNormalizer.canonicalToken("l2.34"), "12.34")
        XCTAssertNil(OCRMoneyNormalizer.canonicalToken("Hello"))
        XCTAssertNil(OCRMoneyNormalizer.canonicalToken("支付成功"))
        XCTAssertNil(OCRMoneyNormalizer.canonicalToken(""))
    }

    func testMoneyMinorUsesSingleMoneyParseOutletAndRounds() {
        XCTAssertEqual(OCRMoneyNormalizer.minor(from: "￥1,234.50"), 123_450)
        XCTAssertEqual(OCRMoneyNormalizer.minor(from: "−￥0.35"), -35)
        XCTAssertEqual(OCRMoneyNormalizer.minor(from: "0·500"), 50)
        XCTAssertNil(OCRMoneyNormalizer.minor(from: "不是金额"))
    }

    func testIsCertainWholeLineRejectsBareDigitsLikeStatusBarBattery() {
        XCTAssertFalse(OCRMoneyNormalizer.isCertainWholeLine("4"))
        XCTAssertFalse(OCRMoneyNormalizer.isCertainWholeLine("50"))
        XCTAssertTrue(OCRMoneyNormalizer.isCertainWholeLine("¥50"))
        XCTAssertTrue(OCRMoneyNormalizer.isCertainWholeLine("50.00"))
        XCTAssertTrue(OCRMoneyNormalizer.isCertainWholeLine("￥ 1,234.50"))
        XCTAssertFalse(OCRMoneyNormalizer.isCertainWholeLine("实付 50.00"))
        XCTAssertFalse(OCRMoneyNormalizer.isCertainWholeLine("合计"))
    }

    // MARK: - 交易状态词表

    func testTransactionStatusKeepsRefundsSkipsDeadStatusesAndTreatsNeutralSeparately() {
        XCTAssertEqual(OCRTransactionStatus.classify("交易关闭"), .failedOrClosed)
        XCTAssertEqual(OCRTransactionStatus.classify("支付失败 请重试"), .failedOrClosed)
        XCTAssertEqual(OCRTransactionStatus.classify("已取消"), .failedOrClosed)
        XCTAssertEqual(OCRTransactionStatus.classify("已退款"), .refund)
        XCTAssertEqual(OCRTransactionStatus.classify("退款成功 ¥29.52"), .refund)
        XCTAssertEqual(OCRTransactionStatus.classify("支付成功"), .success)
        XCTAssertEqual(OCRTransactionStatus.classify("已存入零钱"), .success)
        XCTAssertEqual(OCRTransactionStatus.classify("收/支 /"), .neutral)
        XCTAssertEqual(OCRTransactionStatus.classify("普通说明"), .neutral)
    }
}
