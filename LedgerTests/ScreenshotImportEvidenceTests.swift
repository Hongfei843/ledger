import XCTest
import CoreGraphics
@testable import Ledger

/// 证据化置信度接入截图草稿（docs39 §2.4 / docs43 R5 接线）：OCR 置信度与原文白名单决定金额分。
final class ScreenshotImportEvidenceTests: XCTestCase {
    private func line(
        _ text: String,
        x: Double, y: Double, w: Double = 0.3, h: Double = 0.035,
        confidence: Double, id: Int
    ) -> OCRLine {
        OCRLine(text: text, height: CGFloat(h), x: x, y: y, w: w, h: h, confidence: confidence, lineID: id)
    }

    private func catalog() -> CaptureCatalog {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let category = Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense)
        return CaptureCatalog(
            categories: [CaptureCatalog.CategoryRef(id: category.id, name: category.name, kind: category.kind)],
            accounts: [CaptureCatalog.AccountRef(
                id: account.id, name: account.name, bankId: nil, cardTail: nil, type: account.type
            )],
            lastAccountId: account.id,
            lastCategoryId: category.id
        )
    }

    func testVisionConfidenceCapsDraftAmountConfidence() {
        let lines = [
            line("实付款", x: 0.06, y: 0.50, w: 0.2, confidence: 0.99, id: 1),
            line("¥29.52", x: 0.62, y: 0.505, w: 0.25, confidence: 0.72, id: 2),
            line("支付成功", x: 0.30, y: 0.25, w: 0.3, confidence: 0.98, id: 3)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog())
        XCTAssertEqual(draft.amountMinor, 2952)
        XCTAssertEqual(draft.confidence.amount, 0.72, accuracy: 0.0001)
        XCTAssertEqual(draft.evidenceSummary, "金额与原文数字一致（最低 OCR 72%）")
        XCTAssertFalse(draft.warnings.contains(where: { $0.contains("未命中原文") }))
    }

    func testLegacyFixtureWithoutVisionConfidenceKeepsHeuristicFallback() {
        let lines = [
            OCRLine(text: "实付款 ¥29.52", height: 0.04),
            OCRLine(text: "支付成功", height: 0.03)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog())
        XCTAssertEqual(draft.amountMinor, 2952)
        XCTAssertGreaterThan(draft.confidence.amount, 0.7)
    }

    func testUnprintedAmountDowngradesToLowWithWarning() {
        // 强标签 + 读不出金额 → 硬拒识，草稿不带编造金额并提示手动填写。
        let lines = [
            line("实付款", x: 0.06, y: 0.55, w: 0.2, confidence: 0.95, id: 1),
            line("订单号 0000000000000000", x: 0.10, y: 0.45, w: 0.7, confidence: 0.98, id: 2),
            line("¥199.00", x: 0.35, y: 0.30, w: 0.3, confidence: 0.95, id: 3)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog())
        XCTAssertNil(draft.amountMinor)
        XCTAssertEqual(draft.confidence.amount, 0)
        XCTAssertTrue(draft.warnings.contains(where: { $0.contains("读不清") }))
        XCTAssertTrue(draft.warnings.contains(where: { $0.contains("没识别出金额") }))
    }
}
