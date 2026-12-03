import XCTest
@testable import Ledger

/// 银行表格导入（从手机银行复制、粘贴进 App）的解析规则。
final class BankTableImporterTests: XCTestCase {
    /// 建行导出的列顺序：序号 / 摘要 / 币别 / 钞汇 / 交易日期 / 交易金额 / 账户余额 / 交易地点附言 / 对方账号与户名
    private let chineseBank = """
    序号\t摘要\t币别\t钞汇\t交易日期\t交易金额\t账户余额\t交易地点/附言\t对方账号与户名
    1\t消费\t人民币元\t钞\t20261101\t-37.91\t1,276.49\t拼多多支付-拼多多平台商户\t4******9202/***商户
    2\t消费退货\t人民币元\t钞\t20261105\t51.17\t1,327.66\t拼多多支付-旭瑞柠服饰\tZ******0014/***服饰
    3\t还款\t人民币元\t钞\t20261119\t-36.99\t7,322.87\t支付宝-支付宝-还款\t6******0001/***还款
    4\t银联入账\t人民币元\t钞\t20261103\t6,350.00\t7,412.61\t（云闪付APP）\t6214830377744163/陶泓霏
    """

    func testParsesChineseBankColumns() {
        let records = BankTableImporter.records(from: chineseBank)
        XCTAssertEqual(records.count, 4)

        // 按时间正序：11-01 消费、11-03 入账、11-05 退货、11-19 还款
        XCTAssertEqual(records[0].amountMinor, -3_791)
        XCTAssertEqual(records[1].amountMinor, 635_000)
        XCTAssertTrue(records[1].isIncome)
        XCTAssertEqual(records[2].amountMinor, 5_117)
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
        XCTAssertEqual(BankTableImporter.parseAmount("1,276.49"), 127_649)
        XCTAssertEqual(BankTableImporter.parseAmount("-37.91"), -3_791)
        XCTAssertEqual(BankTableImporter.parseAmount("¥6,350.00"), 635_000)
        XCTAssertEqual(BankTableImporter.parseAmount("51.17元"), 5_117)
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
