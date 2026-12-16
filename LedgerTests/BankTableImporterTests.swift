import XCTest
@testable import Ledger

/// 银行表格导入（从手机银行复制、粘贴进 App）的解析规则。
final class BankTableImporterTests: XCTestCase {
    /// 建行导出的列顺序：序号 / 摘要 / 币别 / 钞汇 / 交易日期 / 交易金额 / 账户余额 / 交易地点附言 / 对方账号与户名
    private let chineseBank = """
    序号\t摘要\t币别\t钞汇\t交易日期\t交易金额\t账户余额\t交易地点/附言\t对方账号与户名
    1\t消费\t人民币元\t钞\t20261101\t-30.00\t1,000.00\t示例平台支付-示例平台商户\t0******0000/示例商户
    2\t消费退货\t人民币元\t钞\t20261105\t50.00\t1,050.00\t示例平台支付-示例服饰\t0******0001/示例服饰
    3\t还款\t人民币元\t钞\t20261119\t-35.00\t2,000.00\t示例支付-示例支付-还款\t0******0002/示例还款
    4\t银联入账\t人民币元\t钞\t20261103\t5,000.00\t7,000.00\t（示例APP）\t0000000000000000/示例户名
    """

    func testParsesChineseBankColumns() {
        let records = BankTableImporter.records(from: chineseBank)
        XCTAssertEqual(records.count, 4)

        // 按时间正序：11-01 消费、11-03 入账、11-05 退货、11-19 还款
        XCTAssertEqual(records[0].amountMinor, -3_000)
        XCTAssertEqual(records[1].amountMinor, 500_000)
        XCTAssertTrue(records[1].isIncome)
        XCTAssertEqual(records[2].amountMinor, 5_000)
    }

    func testRepaymentAndTopUpAreTransfers() {
        let records = BankTableImporter.records(from: chineseBank)
        // 还款不是消费：记转账，不进统计，否则和「花呗还款」重复计一次。
        XCTAssertTrue(BankTableImporter.isTransferSummary("还款"))
        XCTAssertTrue(BankTableImporter.isTransferSummary("跨行转出"))
        XCTAssertTrue(BankTableImporter.isTransferSummary("支付机构提现"))
        XCTAssertFalse(BankTableImporter.isTransferSummary("消费"))
        XCTAssertFalse(BankTableImporter.isTransferSummary("银联入账"))

        let repayment = records.first { $0.summary == "还款" }
        XCTAssertNotNil(repayment)
        XCTAssertTrue(BankTableImporter.isTransferSummary(repayment?.summary ?? ""))
    }

    func testExternalIdIsStableAndDistinct() {
        let first = BankTableImporter.records(from: chineseBank)
        let second = BankTableImporter.records(from: chineseBank)
        XCTAssertEqual(first.map(\.externalId), second.map(\.externalId), "同一段文本两次解析必须生成同样的去重键")
        XCTAssertEqual(Set(first.map(\.externalId)).count, first.count, "四笔流水不能撞键")
    }

    func testAmountAndDateParsingToleratesFormats() {
        XCTAssertEqual(BankTableImporter.parseAmount("1,000.00"), 100_000)
        XCTAssertEqual(BankTableImporter.parseAmount("-30.00"), -3_000)
        XCTAssertEqual(BankTableImporter.parseAmount("¥5,000.00"), 500_000)
        XCTAssertEqual(BankTableImporter.parseAmount("50.00元"), 5_000)
        XCTAssertNil(BankTableImporter.parseAmount("—"))

        XCTAssertNotNil(BankTableImporter.parseDate("20261101"))
        XCTAssertNotNil(BankTableImporter.parseDate("2026-11-01 12:30:00"))
        XCTAssertNotNil(BankTableImporter.parseDate("2026/11/01"))
        XCTAssertNil(BankTableImporter.parseDate("随便写的"))
    }

    /// 账单比对的复用入口：银行表格能转成 BillRow，转账类要被剔掉。
    func testBillRowsConvertTableAndDropTransfers() throws {
        let text = [
            "摘要\t交易金额\t交易日期\t对方账号与户名",
            "消费\t-12.50\t20261102\t某某便利店",
            "充值\t500.00\t20261103\t支付宝",
            "缴费\t-88.00\t20261104\t国家电网",
            "消费退货\t12.50\t20261105\t某某便利店"
        ].joined(separator: "\n")

        let rows = try XCTUnwrap(BankTableImporter.billRows(from: text))
        XCTAssertEqual(rows.count, 3)
        // 银行流水的金额是带符号的：出账为负、入账为正，和 App 内部的 txn 口径一致。
        XCTAssertEqual(rows.map { $0.amountMinor }, [-1_250, -8_800, 1_250])
        XCTAssertTrue(rows[2].isRefund)
        XCTAssertEqual(rows[0].counterparty, "某某便利店")
        XCTAssertNil(BankTableImporter.billRows(from: "交易时间,金额\n2026-11-02,-12.50"))
    }

    func testRejectsTextWithoutHeader() {
        XCTAssertTrue(BankTableImporter.records(from: "这只是一段普通的话，没有表格").isEmpty)
    }
}
