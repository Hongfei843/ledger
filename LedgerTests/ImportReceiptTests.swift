import XCTest
@testable import Ledger

/// 导入回执：关掉预览之后，导入页顶部这一条就是「上次导了多少」的唯一凭证，
/// 所以笔数与合计必须对得上，不能因为格式化把千分位带进来。
final class ImportReceiptTests: XCTestCase {

    func testTextSummarizesCountsAndTotals() {
        let receipt = ImportReceipt(
            importedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceName: "支付宝",
            inserted: 35,
            skippedDuplicate: 0,
            skippedNeutral: 22,
            expenseCount: 29,
            expenseMinor: 293_004,
            incomeCount: 6,
            incomeMinor: 2_407_800,
            accountsCreated: 3
        )
        let text = receipt.text
        XCTAssertTrue(text.contains("支付宝"))
        XCTAssertTrue(text.contains("支出 29 笔"))
        XCTAssertTrue(text.contains("收入 6 笔"))
        XCTAssertTrue(text.contains("转账 22 条未计入"))
        XCTAssertFalse(text.contains("重复"), "没有重复时不提这一项")
        XCTAssertTrue(text.contains(Money.format(293_004)), "支出合计要精确到分")
        XCTAssertTrue(text.contains(Money.format(2_407_800)), "收入合计要精确到分")
    }

    func testTextMentionsDuplicatesWhenPresent() {
        let receipt = ImportReceipt(
            importedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceName: "微信支付",
            inserted: 0,
            skippedDuplicate: 78,
            skippedNeutral: 4,
            expenseCount: 0,
            expenseMinor: 0,
            incomeCount: 0,
            incomeMinor: 0,
            accountsCreated: 0
        )
        XCTAssertTrue(receipt.text.contains("重复 78 条"))
    }

    func testRoundTripThroughJSON() throws {
        let receipt = ImportReceipt(
            importedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceName: "建设银行",
            inserted: 50,
            skippedDuplicate: 2,
            skippedNeutral: 24,
            expenseCount: 40,
            expenseMinor: 624_398,
            incomeCount: 10,
            incomeMinor: 1_923_342,
            accountsCreated: 1
        )
        let data = try JSONEncoder().encode(receipt)
        let decoded = try JSONDecoder().decode(ImportReceipt.self, from: data)
        XCTAssertEqual(decoded, receipt)
    }
}
