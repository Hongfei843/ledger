import XCTest
@testable import Ledger

/// 用真实导出格式的**脱敏样本**钉住三个解析器的列名与边界。
/// 原始文件在 `D:\开发\fixtures\real`（禁止入库），这里只放匿名化后的三五行。
final class RealStatementFixtureTests: XCTestCase {

    // MARK: 支付宝（GB18030 导出的原始表头，脱敏后转 UTF-8）

    private let alipay = """
    交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注,
    2026-11-30 10:55:47,日用百货,u***1,user@example.com,示例充电器两个（30W+20W）,支出,10.00,招商银行储蓄卡(0001),等待确认收货,id-bfbed413,id-64eecef1,,
    2026-11-05 09:12:00,收入,某***司,,1 月工资,收入,10000.00,招商银行储蓄卡(0001),交易成功,id-2026110522002,,,
    2026-11-08 21:14:58,投资理财,网商银行,/,余额宝自动转入,不计收支,100.00,余额宝,交易成功,id-a8e8a5a0,id-eec0e056,,
    """

    func testAlipayRealHeaderParses() throws {
        let records = try AlipayCSVImporter.parse(text: alipay)
        XCTAssertEqual(records.count, 3)
        // 解析器按时间正序返回，这里按订单号取值，不依赖输入顺序。
        let byId = Dictionary(uniqueKeysWithValues: records.map { ($0.externalId, $0) })
        XCTAssertEqual(byId["id-bfbed413"]?.direction, .expense)
        XCTAssertEqual(byId["id-bfbed413"]?.amountMinor, 1_000)
        XCTAssertEqual(byId["id-2026110522002"]?.direction, .income)
        XCTAssertEqual(byId["id-2026110522002"]?.amountMinor, 1_000_000)
        XCTAssertEqual(byId["id-a8e8a5a0"]?.direction, .neutral)
        XCTAssertEqual(byId["id-a8e8a5a0"]?.amountMinor, 10_000)
    }

    /// 真实的「…&网商银行福利金抵扣」写法要先按 `&` 取本体，再交给账户忽略词表。
    func testHelperPaymentSplitsAtAmpersand() {
        let hint = AccountHint.parse("网商银行储蓄卡(0003)&网商银行福利金抵扣")
        XCTAssertEqual(hint?.displayName, "网商银行储蓄卡(0003)")
        XCTAssertEqual(hint?.accountType, .debit)
        XCTAssertEqual(AccountHint.parse("招商银行储蓄卡(0001)")?.displayName, "招商银行储蓄卡(0001)")
    }

    // MARK: 微信（XLSX 表格，已被 XLSXReader 读成二维数组）

    func testWeChatRealHeadersParse() throws {
        let grid: [[String]] = [
            ["微信支付账单明细"],
            [],
            ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式", "当前状态", "交易单号", "商户单号", "备注"],
            ["2026-11-30 21:10:39", "扫二维码付款", "示例用户", "收款方备注:二维码收款", "支出", "10", "零钱", "已转账", "id-f427f906", "id-8d4c8554", "/"],
            ["2026-11-23 12:23:56", "商户消费", "示例猪脚饭（示例路店）", "示例猪脚饭（示例路店）", "支出", "50", "中信银行信用卡(0002)", "支付成功", "id-392937b0", "id-b0387a64", "/"],
        ]
        let records = try WeChatXLSXImporter.parse(grid: grid)
        XCTAssertEqual(records.count, 2)
        let byId = Dictionary(uniqueKeysWithValues: records.map { ($0.externalId, $0) })
        XCTAssertEqual(byId["id-f427f906"]?.direction, .expense)
        XCTAssertEqual(byId["id-f427f906"]?.amountMinor, 1_000)
        XCTAssertEqual(byId["id-392937b0"]?.amountMinor, 5_000)
        XCTAssertEqual(byId["id-392937b0"]?.accountRaw, "中信银行信用卡(0002)")
    }

    // MARK: 建行（手机银行复制的制表符表格）

    private let ccb = """
    序号\t摘要\t币别\t钞汇\t交易日期\t交易金额\t账户余额\t交易地点/附言\t对方账号与户名
    1\t消费\t人民币元\t钞\t20261101\t-30.00\t1,000.00\t示例平台支付-示例平台商户\t0******0000/示例商户
    2\t还款\t人民币元\t钞\t20261103\t-200.00\t800.00\t示例白条还款\t/
    3\t银联入账\t人民币元\t钞\t20261105\t5,000.00\t5,800.00\t工资\t0******0002/示例公司
    """

    func testCCBTableParsesRealColumns() {
        let records = BankTableImporter.records(from: ccb)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records[0].amountMinor, -3_000)
        XCTAssertEqual(records[0].summary, "消费")
        XCTAssertFalse(BankTableImporter.isTransferSummary(records[0].summary))
        XCTAssertTrue(BankTableImporter.isTransferSummary(records[1].summary))
        XCTAssertEqual(records[2].amountMinor, 500_000)
    }

    /// 转账类不进比对（`billRows` 会剔掉），消费类保留。
    func testCCBBillRowsDropTransfers() {
        let rows = BankTableImporter.billRows(from: ccb) ?? []
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].amountMinor, -3_000)   // 保留符号：出账为负，和 App 内口径一致
        XCTAssertTrue(rows[1].isIncome)
    }
}
