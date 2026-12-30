import XCTest
import CoreGraphics
@testable import Ledger

/// 截图重复识别候选（DEF-12）：订单号/同图强提示，同商户同金额时间窗软提示，只提示不自动丢。
final class OCRDuplicateGuardTests: XCTestCase {
    private func line(_ text: String, x: Double, y: Double, w: Double = 0.5, h: Double = 0.035, id: Int) -> OCRLine {
        OCRLine(text: text, height: CGFloat(h), x: x, y: y, w: w, h: h, confidence: 0.95, lineID: id)
    }

    func testOrderIDNormalizationRequiresAtLeastTenAlphanumerics() {
        XCTAssertEqual(ScreenshotDuplicateGuard.normalizeOrderID("订单号 ORD-2026-0001"), "ORD20260001")
        XCTAssertNil(ScreenshotDuplicateGuard.normalizeOrderID("12345"))
        XCTAssertEqual(ScreenshotDuplicateGuard.extractOrderID(from: "支付成功\n订单号：ORD202612280001"), "ORD202612280001")
        XCTAssertNil(ScreenshotDuplicateGuard.extractOrderID(from: "支付成功 ¥29.52"))
    }

    func testIdenticalOrderIDWinsOverSoftSignals() {
        let prior = ScreenshotFingerprint(orderID: "ORD202612280001", amountMinor: 2952, payeeKey: "星巴克", minuteBucket: 100, imageSHA256: nil)
        let current = ScreenshotFingerprint(orderID: "ORD202612280001", amountMinor: 9900, payeeKey: "其他店", minuteBucket: 500, imageSHA256: nil)
        let result = ScreenshotDuplicateGuard.check(current, against: [prior])
        XCTAssertEqual(result?.kind, .identicalOrderID)
    }

    func testIdenticalImageHashTriggersStrongHint() {
        let prior = ScreenshotFingerprint(orderID: nil, amountMinor: nil, payeeKey: nil, minuteBucket: nil, imageSHA256: "abc123")
        let current = ScreenshotFingerprint(orderID: nil, amountMinor: nil, payeeKey: nil, minuteBucket: nil, imageSHA256: "abc123")
        XCTAssertEqual(ScreenshotDuplicateGuard.check(current, against: [prior])?.kind, .identicalImage)
    }

    func testSoftHintRequiresPayeeAmountAndTimeWindowTogether() {
        let now = Date(timeIntervalSince1970: 1_800_000)
        let prior = ScreenshotFingerprint(
            orderID: nil, amountMinor: 2952, payeeKey: "星巴克",
            minuteBucket: ScreenshotDuplicateGuard.minuteBucket(now), imageSHA256: nil
        )
        let same = ScreenshotFingerprint(
            orderID: nil, amountMinor: 2952, payeeKey: "星巴克",
            minuteBucket: ScreenshotDuplicateGuard.minuteBucket(now.addingTimeInterval(120)), imageSHA256: nil
        )
        XCTAssertEqual(ScreenshotDuplicateGuard.check(same, against: [prior])?.kind, .samePayeeAmountWindow)

        let later = ScreenshotFingerprint(
            orderID: nil, amountMinor: 2952, payeeKey: "星巴克",
            minuteBucket: ScreenshotDuplicateGuard.minuteBucket(now.addingTimeInterval(3600)), imageSHA256: nil
        )
        XCTAssertNil(ScreenshotDuplicateGuard.check(later, against: [prior]))
        let otherPayee = ScreenshotFingerprint(
            orderID: nil, amountMinor: 2952, payeeKey: "其他店",
            minuteBucket: same.minuteBucket, imageSHA256: nil
        )
        XCTAssertNil(ScreenshotDuplicateGuard.check(otherPayee, against: [prior]))
        let otherAmount = ScreenshotFingerprint(
            orderID: nil, amountMinor: 8800, payeeKey: "星巴克",
            minuteBucket: same.minuteBucket, imageSHA256: nil
        )
        XCTAssertNil(ScreenshotDuplicateGuard.check(otherAmount, against: [prior]))
    }

    func testDraftSurfacesDuplicateWarningWithoutDroppingAmount() {
        let lines = [
            line("支付成功", x: 0.10, y: 0.82, id: 1),
            line("实付款", x: 0.06, y: 0.50, w: 0.2, id: 2),
            line("¥29.52", x: 0.62, y: 0.505, w: 0.25, id: 3),
            line("商户全称：星巴克", x: 0.10, y: 0.30, id: 4),
            line("订单号：ORD202612280001", x: 0.10, y: 0.20, w: 0.7, id: 5)
        ]
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let category = Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense)
        let catalog = CaptureCatalog(
            categories: [CaptureCatalog.CategoryRef(id: category.id, name: category.name, kind: category.kind)],
            accounts: [CaptureCatalog.AccountRef(id: account.id, name: account.name, bankId: nil, cardTail: nil, type: account.type)],
            lastAccountId: account.id, lastCategoryId: category.id
        )
        let prior = ScreenshotFingerprint(orderID: "ORD202612280001", amountMinor: nil, payeeKey: nil, minuteBucket: nil, imageSHA256: nil)
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog, duplicateHistory: [prior])
        XCTAssertEqual(draft.amountMinor, 2952, "只提示不自动丢金额")
        XCTAssertTrue(draft.warnings.contains { $0.contains("订单号相同") })
        XCTAssertTrue(draft.warnings.contains { $0.contains("照常记录") })
    }
}
