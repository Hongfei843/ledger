import XCTest
@testable import Ledger

final class XLSXReaderTests: XCTestCase {
    // MARK: - 用「只存储不压缩」的最小 ZIP 造夹具（真实账单是 deflate，但解析路径相同）

    private func makeZip(entries: [(name: String, content: String)]) -> Data {
        var local = Data()
        var central = Data()
        var offsets: [Int] = []

        for entry in entries {
            let nameBytes = Array(entry.name.utf8)
            let contentBytes = Array(entry.content.utf8)
            offsets.append(local.count)
            local.append(contentsOf: le32(0x0403_4b50))
            local.append(contentsOf: le16(20))
            local.append(contentsOf: le16(0x0800))   // UTF-8 flag
            local.append(contentsOf: le16(0))        // stored
            local.append(contentsOf: le16(0))
            local.append(contentsOf: le16(0))
            local.append(contentsOf: le32(0))        // crc（读取器不校验）
            local.append(contentsOf: le32(UInt32(contentBytes.count)))
            local.append(contentsOf: le32(UInt32(contentBytes.count)))
            local.append(contentsOf: le16(UInt16(nameBytes.count)))
            local.append(contentsOf: le16(0))
            local.append(contentsOf: nameBytes)
            local.append(contentsOf: contentBytes)
        }

        for (index, entry) in entries.enumerated() {
            let nameBytes = Array(entry.name.utf8)
            let contentBytes = Array(entry.content.utf8)
            central.append(contentsOf: le32(0x0201_4b50))
            central.append(contentsOf: le16(20))
            central.append(contentsOf: le16(20))
            central.append(contentsOf: le16(0x0800))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le32(0))
            central.append(contentsOf: le32(UInt32(contentBytes.count)))
            central.append(contentsOf: le32(UInt32(contentBytes.count)))
            central.append(contentsOf: le16(UInt16(nameBytes.count)))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0))
            central.append(contentsOf: le32(0))
            central.append(contentsOf: le32(UInt32(offsets[index])))
            central.append(contentsOf: nameBytes)
        }

        var out = local
        let centralOffset = out.count
        out.append(central)
        out.append(contentsOf: le32(0x0605_4b50))
        out.append(contentsOf: le16(0))
        out.append(contentsOf: le16(0))
        out.append(contentsOf: le16(UInt16(entries.count)))
        out.append(contentsOf: le16(UInt16(entries.count)))
        out.append(contentsOf: le32(UInt32(central.count)))
        out.append(contentsOf: le32(UInt32(centralOffset)))
        out.append(contentsOf: le16(0))
        return out
    }

    private func le16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
    }

    private func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
    }

    // MARK: - 测试

    func testReadsSharedStringsAndRows() throws {
        let shared = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <si><t>交易时间</t></si>
          <si><t>交易类型</t></si>
          <si><t>商户消费</t></si>
        </sst>
        """
        let sheet = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>
            <row r="2"><c r="A2"><v>2026-11-03 12:30:45</v></c><c r="C2" t="s"><v>2</v></c></row>
          </sheetData>
        </worksheet>
        """

        let data = makeZip(entries: [
            ("xl/sharedStrings.xml", shared),
            ("xl/worksheets/sheet1.xml", sheet)
        ])

        let rows = try XLSXReader.rows(data: data)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0], ["交易时间", "交易类型"])
        XCTAssertEqual(rows[1], ["2026-11-03 12:30:45", "", "商户消费"], "缺列要补空串，C 列不能挤到 B")
    }

    func testColumnIndex() {
        XCTAssertEqual(SheetParser.columnIndex(from: "A1"), 0)
        XCTAssertEqual(SheetParser.columnIndex(from: "B1"), 1)
        XCTAssertEqual(SheetParser.columnIndex(from: "Z9"), 25)
        XCTAssertEqual(SheetParser.columnIndex(from: "AA1"), 26)
        XCTAssertEqual(SheetParser.columnIndex(from: "AB12"), 27)
    }

    func testRejectsNonZipData() {
        XCTAssertThrowsError(try XLSXReader.rows(data: Data("not a zip".utf8)))
    }
}

final class WeChatXLSXImporterTests: XCTestCase {
    /// 模仿真实文件：17 行说明 + 表头 + 4 条数据（支出 / 收入 / 中性 / 退款）。
    private func grid() -> [[String]] {
        var rows: [[String]] = []
        for index in 0..<10 {
            rows.append(["微信支付账单明细", "", "", "", "", "", "", "", "", "", ""])
            _ = index
        }
        rows.append(["收入：14 笔 709.04 元", "", "", "", "", "", "", "", "", "", ""])
        rows.append(["支出：60 笔 2580.18 元", "", "", "", "", "", "", "", "", "", ""])
        rows.append(["中性交易：4 笔 8062.11 元", "", "", "", "", "", "", "", "", "", ""])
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
            "中信银行信用卡(5173)", "支付成功", "4200000000202611061234568", "1699000002", "/"
        ])
        rows.append([
            "2026-11-09 10:00:00", "零钱提现", "招商银行储蓄卡(4163)", "提现", "/", "¥3000.00",
            "零钱", "提现已到账", "4200000000202611091234569", "/", "/"
        ])
        rows.append([
            "2026-11-12 09:00:00", "微信红包", "张三", "红包", "收入", "¥66.00",
            "零钱", "已存入零钱", "1000050001202611121234570", "100001", "生日红包"
        ])
        return rows
    }

    func testParsesHeaderAndRows() throws {
        let records = try WeChatXLSXImporter.parse(grid: grid())
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records.map { $0.occurredAt }, records.map { $0.occurredAt }.sorted())
    }

    func testDirectionsAmountsAndAccounts() throws {
        let records = try WeChatXLSXImporter.parse(grid: grid())
        XCTAssertEqual(records[0].direction, .expense)
        XCTAssertEqual(records[0].amountMinor, 1200)
        XCTAssertEqual(records[0].tradeType, "商户消费")
        XCTAssertEqual(AccountHint.parse(records[0].accountRaw)?.walletName, "微信零钱")

        XCTAssertEqual(records[1].amountMinor, 12_850)
        XCTAssertEqual(AccountHint.parse(records[1].accountRaw)?.cardKind, "信用卡")

        XCTAssertEqual(records[2].direction, .neutral, "零钱提现不是消费")
        XCTAssertEqual(records[2].amountMinor, 300_000)

        XCTAssertEqual(records[3].direction, .income)
        XCTAssertEqual(records[3].amountMinor, 6_600)
        XCTAssertEqual(records[3].note, "生日红包")
    }

    func testRejectsNonWeChatGrid() {
        XCTAssertThrowsError(try WeChatXLSXImporter.parse(grid: [["日期", "金额"]])) { error in
            XCTAssertEqual(error as? WeChatXLSXImporter.ParseError, .notWeChatFile)
        }
    }
}
