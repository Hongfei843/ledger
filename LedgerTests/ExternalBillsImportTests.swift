import XCTest
import SwiftData
@testable import Ledger

/// 支付宝 CSV / 微信 XLSX 两条导入通路：账户自动建立、分类映射、去重、中性行不落账。
@MainActor
final class ExternalBillsImportTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var cashId: UUID!
    private var bookId: UUID!

    override func setUp() async throws {
        container = ModelContainerFactory.preview()
        context = container.mainContext
        SeedData.bootstrapIfNeeded(context: context)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let cash = try XCTUnwrap(accounts.first { $0.name == "现金" })
        cashId = cash.id
        bookId = cash.bookId
    }

    private let alipayCSV = """
    ------------------------------------------------------------------------------------
    导出信息：
    姓名：测试用户
    支付宝账户：test@example.com
    起始时间：[2026-11-01 00:00:00]    终止时间：[2026-12-01 00:00:00]
    导出时间：[2026-12-01 09:00:00]
    共 3 笔记录
    ---------------------------------交易记录明细列表------------------------------------
    交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注
    2026-11-03 08:15:20,餐饮美食,星巴克咖啡,,拿铁,"支出","¥32.00",招商银行储蓄卡(0001),交易成功,2026110322001,1699,
    2026-11-05 09:12:00,收入,某某公司,,10 月工资,"收入","¥10000.00",招商银行储蓄卡(0001),交易成功,2026110522002,,
    2026-11-08 10:00:00,投资理财,余额宝,,余额宝-转入,"不计收支","¥5000.00",余额宝,交易成功,2026110822003,,
    """

    private func weChatGrid() -> [[String]] {
        var rows: [[String]] = []
        for _ in 0..<8 {
            rows.append(["微信支付账单明细", "", "", "", "", "", "", "", "", "", ""])
        }
        rows.append(["收入：1 笔 66.00 元", "", "", "", "", "", "", "", "", "", ""])
        rows.append(["支出：2 笔 140.50 元", "", "", "", "", "", "", "", "", "", ""])
        rows.append(["中性交易：1 笔 3000.00 元", "", "", "", "", "", "", "", "", "", ""])
        rows.append([
            "交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)",
            "支付方式", "当前状态", "交易单号", "商户单号", "备注"
        ])
        rows.append([
            "2026-11-03 08:15:20", "商户消费", "惜食魔法袋", "早餐", "支出", "¥12.00",
            "零钱", "支付成功", "4200000000202611031234567", "1699000001", "/"
        ])
        rows.append([
            "2026-11-06 19:40:00", "商户消费", "盒马鲜生", "买菜", "支出", "¥128.50",
            "中信银行信用卡(0002)", "支付成功", "4200000000202611061234568", "1699000002", "/"
        ])
        rows.append([
            "2026-11-09 10:00:00", "零钱提现", "招商银行储蓄卡(0001)", "提现", "/", "¥3000.00",
            "零钱", "提现已到账", "4200000000202611091234569", "/", "/"
        ])
        rows.append([
            "2026-11-12 09:00:00", "微信红包", "张三", "红包", "收入", "¥66.00",
            "零钱", "已存入零钱", "1000050001202611121234570", "100001", "生日红包"
        ])
        return rows
    }

    // MARK: - 支付宝

    func testAlipayImportSkipsNeutralRowsAndCreatesCardAccount() throws {
        var records = try AlipayCSVImporter.parse(text: alipayCSV)
        // 追加一笔确实无法确认本人互转的中性行（非投资理财/非提现/非余额宝），验证安全跳过口径
        records.append(AlipayCSVImporter.Record(
            occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
            category: "其他", counterparty: "未知对手", product: "/", direction: .neutral,
            amountMinor: 8_800, accountRaw: "余额", status: "交易成功",
            externalId: "2026110899001", merchantId: "", note: ""
        ))
        let converted = ImportService.rows(fromAlipay: records)
        let summary = try ImportService.importExternalRows(
            converted.rows,
            skippedNeutral: converted.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )

        XCTAssertEqual(summary.inserted, 3, "支出 + 收入 + 余额宝转入互转各一条落账")
        XCTAssertEqual(summary.skippedNeutral, 1, "只有无法确认互转的不计收支行才计入 skippedNeutral")
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let card = try XCTUnwrap(accounts.first {
            AccountHint.normalize($0.name) == AccountHint.normalize("招商银行储蓄卡(0001)")
        })
        XCTAssertEqual(card.type, .debit)
        XCTAssertEqual(card.cachedBalanceMinor, 1_000_000 - 3_200, "招商卡余额 = 收入 10000 - 支出 32")

        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(txns.count, 3)
        XCTAssertEqual(txns.filter { $0.type == .transfer }.count, 1, "余额宝转入按双边 .transfer 落账而非 adjustment")
        let transfer = try XCTUnwrap(txns.first { $0.type == .transfer })
        XCTAssertEqual(transfer.amountMinor, 500_000)
        XCTAssertEqual(transfer.amountMinor > 0, true)
        let yeb = try XCTUnwrap(accounts.first { $0.name.contains("余额宝") })
        XCTAssertEqual(transfer.counterAccountId, yeb.id, "余额宝收到转入钱进 counterAccountId")
        XCTAssertNotEqual(transfer.accountId, transfer.counterAccountId, "绝不写同账户自转")
        XCTAssertEqual(yeb.cachedBalanceMinor, 500_000, "余额宝余额增加 5000 元")

        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let coffee = try XCTUnwrap(txns.first { $0.amountMinor == 3200 })
        XCTAssertEqual(categories.first { $0.id == coffee.categoryId }?.name, "餐饮")
        let salary = try XCTUnwrap(txns.first { $0.amountMinor == 1_000_000 })
        XCTAssertEqual(categories.first { $0.id == salary.categoryId }?.name, "工资")
    }

    func testReimportingAlipayFileSkipsEverything() throws {
        let records = try AlipayCSVImporter.parse(text: alipayCSV)
        let converted = ImportService.rows(fromAlipay: records)
        _ = try ImportService.importExternalRows(
            converted.rows,
            skippedNeutral: converted.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )
        let second = try ImportService.importExternalRows(
            converted.rows,
            skippedNeutral: converted.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )

        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.skippedDuplicate, 3, "含互转行在内的 3 笔都带订单号，二次导入全部按 externalId 硬去重")
        XCTAssertEqual(second.accountsCreated, 0, "第二次不能再建同名卡或对侧钱包")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }.count, 3)
    }

    // MARK: - 微信

    func testWeChatImportMapsCategoriesAndReusesAccounts() throws {
        let records = try WeChatXLSXImporter.parse(grid: weChatGrid())
        let converted = ImportService.rows(fromWeChat: records)
        let summary = try ImportService.importExternalRows(
            converted.rows,
            skippedNeutral: converted.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )

        XCTAssertEqual(summary.inserted, 4, "两笔支出 + 一笔红包收入 + 一笔零钱提现互转全部落账")
        XCTAssertEqual(summary.skippedNeutral, 0, "零钱提现默认记双边转账，不再按 skippedNeutral 丢弃")

        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(txns.count, 4)
        XCTAssertFalse(txns.contains { $0.type == .adjustment }, "互转绝不写 adjustment 虚增净资产")
        let breakfast = try XCTUnwrap(txns.first { $0.amountMinor == 1200 })
        XCTAssertEqual(categories.first { $0.id == breakfast.categoryId }?.name, "餐饮")
        XCTAssertTrue(breakfast.note?.contains("早餐") == true, "商品说明写进备注：\(breakfast.note ?? "nil")")
        XCTAssertFalse(breakfast.note?.contains(" · ") == true, "备注不拼二级前缀")
        XCTAssertEqual(breakfast.payee, "惜食魔法袋")

        let redPacket = try XCTUnwrap(txns.first { $0.amountMinor == 6600 })
        XCTAssertEqual(redPacket.type, .income)
        XCTAssertEqual(categories.first { $0.id == redPacket.categoryId }?.name, "红包收入")

        let withdrawal = try XCTUnwrap(txns.first { $0.amountMinor == 300_000 })
        XCTAssertEqual(withdrawal.type, .transfer)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        XCTAssertNotNil(accounts.first { AccountHint.normalize($0.name) == AccountHint.normalize("中信银行信用卡(0002)") })
        let wallet = try XCTUnwrap(accounts.first { AccountHint.canonicalKey($0.name) == AccountHint.canonicalKey("微信零钱") })
        let bankCard = try XCTUnwrap(accounts.first { AccountHint.normalize($0.name) == AccountHint.normalize("招商银行储蓄卡(0001)") })
        XCTAssertEqual(withdrawal.accountId, wallet.id, "零钱提现由零钱钱包转出")
        XCTAssertEqual(withdrawal.counterAccountId, bankCard.id, "零钱提现转入本行卡（counterAccountId 加钱）")
        XCTAssertEqual(bankCard.cachedBalanceMinor, 300_000, "招商卡余额因提现到账增加 3000 元")
    }

    /// 微信导出的「交易时间」是 Excel 序列日期（数值），不是字符串——1.0.281 就是这里读成全 0 条。
    func testWeChatParsesExcelSerialDate() throws {
        let grid: [[String]] = [
            ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式", "当前状态", "交易单号", "商户单号", "备注"],
            ["46356.88601851852", "商户消费", "国家电网", "电费", "支出", "100", "零钱", "支付成功", "4200000000202612011234001", "1699000010", "/"]
        ]
        let records = try WeChatXLSXImporter.parse(grid: grid)
        XCTAssertEqual(records.count, 1)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: records[0].occurredAt)
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 11)
        XCTAssertEqual(parts.day, 30)
        XCTAssertEqual(parts.hour, 21, "46356.886 是 2026-11-30 21:16（上海）")
        XCTAssertEqual(records[0].amountMinor, 10_000)
    }

    /// 支付宝的「网上银行福利金抵扣」「红包」不是账户：不能为它们建卡。
    func testAlipayIgnoresCouponPseudoAccounts() throws {
        let csv = """
        ------------------------------------------------------------------------------------
        支付宝账户：test@example.com
        ---------------------------------交易记录明细列表------------------------------------
        交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注
        2026-11-06 12:00:00,日用百货,天猫超市,,纸巾,"支出","¥39.90",网上银行福利金抵扣,交易成功,2026110622005,,
        2026-11-07 13:00:00,餐饮美食,食堂,,午餐,"支出","¥18.00",红包,交易成功,2026110722006,,
        """
        let records = try AlipayCSVImporter.parse(text: csv)
        let converted = ImportService.rows(fromAlipay: records)
        let before = try context.fetch(FetchDescriptor<Account>()).count
        let summary = try ImportService.importExternalRows(
            converted.rows,
            skippedNeutral: converted.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )
        let after = try context.fetch(FetchDescriptor<Account>()).count
        XCTAssertEqual(summary.inserted, 2)
        XCTAssertEqual(summary.accountsCreated, 0, "抵扣/红包不是账户")
        XCTAssertEqual(after, before, "不能多出账户")
        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertTrue(txns.allSatisfy { $0.accountId == cashId }, "认不出账户时落到默认账户")
    }

    func testAlipayAndWeChatShareTheSameCardAccount() throws {
        let alipay = try AlipayCSVImporter.parse(text: alipayCSV)
        let first = ImportService.rows(fromAlipay: alipay)
        _ = try ImportService.importExternalRows(
            first.rows,
            skippedNeutral: first.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )

        let weChat = try WeChatXLSXImporter.parse(grid: weChatGrid())
        let second = ImportService.rows(fromWeChat: weChat)
        _ = try ImportService.importExternalRows(
            second.rows,
            skippedNeutral: second.skippedNeutral,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )

        let accounts = try context.fetch(FetchDescriptor<Account>())
        let sameCard = accounts.filter { $0.name.contains("招商银行储蓄卡") && $0.name.contains("0001") }
        XCTAssertEqual(sameCard.count, 1, "两份账单里的同一张卡必须是同一个账户")
    }

    /// 同一张花呗在两个平台叫法不同时只能建一个账户（用户实测出现过「花呗 + 蚂蚁花呗」）。
    func testWeChatAndAlipayWalletAliasesShareOneAccount() throws {
        let alipayRows = [
            ImportService.ExternalBillRow(occurredAt: Date(timeIntervalSince1970: 1_800_000_000), externalId: "alias-1",
                             amountMinor: 1_200, kind: .expense, categoryHint: "日用百货",
                             payee: "便利店", note: nil, accountRaw: "蚂蚁花呗"),
            ImportService.ExternalBillRow(occurredAt: Date(timeIntervalSince1970: 1_800_000_600), externalId: "alias-2",
                             amountMinor: 1_500, kind: .expense, categoryHint: "餐饮美食",
                             payee: "面馆", note: nil, accountRaw: "花呗"),
            ImportService.ExternalBillRow(occurredAt: Date(timeIntervalSince1970: 1_800_001_200), externalId: "alias-3",
                             amountMinor: 2_000, kind: .expense, categoryHint: "日用百货",
                             payee: "超市", note: nil, accountRaw: "支付宝余额"),
            ImportService.ExternalBillRow(occurredAt: Date(timeIntervalSince1970: 1_800_001_800), externalId: "alias-4",
                             amountMinor: 2_500, kind: .expense, categoryHint: "日用百货",
                             payee: "小店", note: nil, accountRaw: "账户余额")
        ]
        let summary = try ImportService.importExternalRows(
            alipayRows,
            skippedNeutral: 0,
            defaultAccountId: cashId,
            bookId: bookId,
            context: context
        )
        XCTAssertEqual(summary.inserted, 4)
        XCTAssertEqual(summary.accountsCreated, 2, "花呗 1 个 + 余额 1 个，不能各建两个")
        let names = try context.fetch(FetchDescriptor<Account>()).map(\.name)
        XCTAssertEqual(names.filter { $0 == "花呗" }.count, 1)
        XCTAssertFalse(names.contains("蚂蚁花呗"), "别名不该单独落库")
        XCTAssertEqual(names.filter { $0 == "余额" }.count, 1)
        XCTAssertFalse(names.contains("支付宝余额"))
    }
}
