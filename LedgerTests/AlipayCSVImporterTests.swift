import XCTest
@testable import Ledger

final class AlipayCSVImporterTests: XCTestCase {
    /// 真实文件的关键特征都用上了：前导说明块、GB18030 里能读的中文、`¥` 金额、`收/支` 三值、带逗号的商品说明。
    private let sample = """
    支付宝（中国）网络技术有限公司
    账单流水查询
    账户：account@example.com
    起始时间：[2026-11-01 00:00:00]    终止时间：[2026-12-01 00:00:00]
    导出时间：[2026-12-01 09:00:00]
    共 4 笔记录
    --------------------------------------------------------------------
    交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注
    2026-11-03 12:30:45,餐饮美食,星巴克咖啡,starbucks,"拿铁, 大杯",支出,¥32.00,招商银行储蓄卡(0001),交易成功,2026110322001,TM001,
    2026-11-05 09:12:00,收入,某某公司,,10 月工资,收入,¥10000.00,招商银行储蓄卡(0001),交易成功,2026110522002,,
    2026-11-08 20:00:00,投资理财,余额宝,,余额宝-单次转入,不计收支,¥5000.00,余额宝,交易成功,2026110822003,,
    2026-11-20 18:30:00,日用百货,盒马鲜生,,买菜,支出,¥128.50,账户余额,交易成功,2026112022004,,
    """

    func testParsesAllRecordsInChronologicalOrder() throws {
        let records = try AlipayCSVImporter.parse(text: sample)
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records.map { $0.occurredAt }, records.map { $0.occurredAt }.sorted(), "导入后要按时间正序")
    }

    func testDirectionsAndAmounts() throws {
        let records = try AlipayCSVImporter.parse(text: sample)
        XCTAssertEqual(records[0].direction, .expense)
        XCTAssertEqual(records[0].amountMinor, 3200)
        XCTAssertEqual(records[0].category, "餐饮美食")
        XCTAssertEqual(records[0].counterparty, "星巴克咖啡")
        XCTAssertEqual(records[0].product, "拿铁, 大杯", "商品说明里的逗号必须靠引号保住")
        XCTAssertEqual(records[0].accountRaw, "招商银行储蓄卡(0001)")
        XCTAssertEqual(records[0].externalId, "2026110322001")

        // 解析结果按交易时间正序：11-03 支出 / 11-05 收入 / 11-08 中性 / 11-20 支出
        XCTAssertEqual(records[1].direction, .income)
        XCTAssertEqual(records[1].amountMinor, 1_000_000)

        XCTAssertEqual(records[2].direction, .neutral, "余额宝转入不计收支，不能算消费")
        XCTAssertEqual(records[2].amountMinor, 500_000)

        XCTAssertEqual(records[3].amountMinor, 12_850)
        XCTAssertEqual(records[3].accountRaw, "账户余额")
    }

    func testSkipsRowsWithoutOrderNumber() throws {
        let broken = sample.replacingOccurrences(of: "2026112022004", with: "")
        let records = try AlipayCSVImporter.parse(text: broken)
        XCTAssertEqual(records.count, 3, "没有交易订单号的行无法去重，直接跳过")
    }

    func testRejectsNonAlipayFile() {
        XCTAssertThrowsError(try AlipayCSVImporter.parse(text: "日期,金额\n2026-11-01,10.00")) { error in
            XCTAssertEqual(error as? AlipayCSVImporter.ParseError, .notAlipayFile)
        }
    }

    func testAccountHintIntegration() throws {
        let records = try AlipayCSVImporter.parse(text: sample)
        XCTAssertEqual(AccountHint.parse(records[0].accountRaw)?.displayName, "招商银行储蓄卡(0001)")
        XCTAssertEqual(AccountHint.parse(records[2].accountRaw)?.walletName, "余额宝")
        XCTAssertEqual(AccountHint.parse(records[3].accountRaw)?.walletName, "支付宝余额")
    }
}
