import XCTest
import SwiftData
import UIKit
@testable import Ledger

// MARK: - 测试专用字节与 BIFF8 / OLE2 手工构造器（全部合成虚构数据，不读 fixtures/real）

private enum TestByteKit {
    static func u16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    static func u32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    static func doubleBytes(_ value: Double) -> [UInt8] {
        let bits = value.bitPattern
        return (0..<8).map { UInt8((bits >> UInt64($0 * 8)) & 0xFF) }
    }

    static func record(_ id: UInt16, _ body: [UInt8]) -> [UInt8] {
        u16(id) + u16(UInt16(body.count)) + body
    }

    static func bof(_ substream: UInt16) -> [UInt8] {
        record(0x0809, u16(0x0600) + u16(substream) + Array(repeating: 0, count: 12))
    }

    static func eof() -> [UInt8] { record(0x000A, []) }

    static func xlUnicode(_ text: String, compressed: Bool? = nil) -> [UInt8] {
        let cch = UInt16(text.utf16.count)
        let use16 = compressed.map { !$0 } ?? text.unicodeScalars.contains { $0.value > 0xFF }
        if use16 {
            var bytes = u16(cch) + [0x01]
            for unit in text.utf16 { bytes += u16(unit) }
            return bytes
        }
        let bytes = text.unicodeScalars.map { UInt8($0.value & 0xFF) }
        return u16(cch) + [0x00] + bytes
    }

    static func labelSST(row: UInt16, col: UInt16, sstIndex: UInt32) -> [UInt8] {
        record(0x00FD, u16(row) + u16(col) + u16(0) + u32(sstIndex))
    }

    static func labelInline(row: UInt16, col: UInt16, text: String) -> [UInt8] {
        record(0x0204, u16(row) + u16(col) + u16(0) + xlUnicode(text))
    }

    static func number(row: UInt16, col: UInt16, value: Double) -> [UInt8] {
        record(0x0203, u16(row) + u16(col) + u16(0) + doubleBytes(value))
    }

    static func rk(row: UInt16, col: UInt16, raw: UInt32) -> [UInt8] {
        record(0x027E, u16(row) + u16(col) + u16(0) + u32(raw))
    }

    static func rkIntEncoding(_ value: Int32, div100: Bool = false) -> UInt32 {
        var raw = UInt32(bitPattern: (value << 2) | 0x02)
        if div100 { raw |= 0x01 }
        return raw
    }

    static func mulRK(row: UInt16, firstCol: UInt16, rks: [UInt32]) -> [UInt8] {
        var body = u16(row) + u16(firstCol)
        for rkVal in rks {
            body += u16(0) + u32(rkVal)
        }
        let lastCol = UInt16(Int(firstCol) + rks.count - 1)
        body += u16(lastCol)
        return record(0x00BD, body)
    }

    static func formulaDouble(row: UInt16, col: UInt16, value: Double) -> [UInt8] {
        record(0x0006, u16(row) + u16(col) + u16(0) + doubleBytes(value) + u16(0) + u32(0))
    }

    static func formulaString(row: UInt16, col: UInt16, text: String) -> [UInt8] {
        let specialResult: [UInt8] = [0x00, 0, 0, 0, 0, 0, 0xFF, 0xFF]
        let f = record(0x0006, u16(row) + u16(col) + u16(0) + specialResult + u16(0) + u32(0))
        return f + record(0x0207, xlUnicode(text))
    }

    static func boundsheet(offset: Int, name: String) -> [UInt8] {
        let nameBytes = name.utf8.map { UInt8($0) }
        let body = u32(UInt32(offset)) + [0x00, UInt8(nameBytes.count), 0x00] + nameBytes
        return record(0x0085, body)
    }

    static func directoryEntry(name: String, type: UInt8, start: UInt32, size: UInt32) -> [UInt8] {
        var entry = Array(repeating: UInt8(0), count: 128)
        var nameBytes: [UInt8] = []
        for unit in name.utf16 { nameBytes += u16(unit) }
        let nameLen = nameBytes.count + 2
        precondition(nameLen <= 64)
        for (idx, b) in nameBytes.enumerated() { entry[idx] = b }
        let nlBytes = u16(UInt16(nameLen))
        entry[0x40] = nlBytes[0]
        entry[0x41] = nlBytes[1]
        entry[0x42] = type
        let st = u32(start)
        for i in 0..<4 { entry[0x74 + i] = st[i] }
        let sz = u32(size)
        for i in 0..<4 { entry[0x78 + i] = sz[i] }
        return entry
    }

    static func ole2Container(
        workbook: [UInt8],
        useMiniStream: Bool,
        fatSelfLoop: Bool = false,
        difatSelfLoop: Bool = false
    ) -> Data {
        let sectorSize = 512
        if !useMiniStream {
            let streamSize = max(workbook.count, 4096)
            let wbSectorCount = Int(ceil(Double(streamSize) / Double(sectorSize)))
            precondition(wbSectorCount + 2 <= 128, "单 FAT 扇区测试容量上限")
            let paddedCount = wbSectorCount * sectorSize
            let wbData = workbook + Array(repeating: UInt8(0), count: paddedCount - workbook.count)

            var fat = Array(repeating: UInt32(0xFFFF_FFFF), count: 128)
            fat[0] = 0xFFFF_FFFD
            fat[1] = 0xFFFF_FFFE
            for i in 0..<wbSectorCount {
                let sid = 2 + i
                fat[sid] = i == wbSectorCount - 1 ? 0xFFFF_FFFE : UInt32(sid + 1)
            }
            if fatSelfLoop { fat[2] = 2 }
            if difatSelfLoop { fat[127] = 0 }

            var fatSectorBytes: [UInt8] = []
            for entry in fat { fatSectorBytes += u32(entry) }

            var dirSector = Array(repeating: UInt8(0), count: sectorSize)
            dirSector.replaceSubrange(0..<128, with: directoryEntry(name: "Root Entry", type: 5, start: 0xFFFF_FFFE, size: 0))
            dirSector.replaceSubrange(128..<256, with: directoryEntry(name: "Workbook", type: 2, start: 2, size: UInt32(streamSize)))

            return buildOLE2File(
                fatSectorBytes: fatSectorBytes,
                dirSectorBytes: dirSector,
                extraDataSectors: wbData,
                dirStart: 1,
                miniFATStart: 0xFFFF_FFFE,
                difatStart: difatSelfLoop ? 0 : 0xFFFF_FFFE
            )
        } else {
            precondition(workbook.count < 4096)
            let rootSectorCount = max(1, Int(ceil(Double(workbook.count) / Double(sectorSize))))
            let rootStreamSize = rootSectorCount * sectorSize
            let rootStreamData = workbook + Array(repeating: UInt8(0), count: rootStreamSize - workbook.count)

            let miniFatEntryCapacity = sectorSize / 4
            let miniCount = rootStreamSize / 64
            precondition(miniCount <= miniFatEntryCapacity)
            var miniFatEntries = Array(repeating: UInt32(0xFFFF_FFFF), count: miniFatEntryCapacity)
            for i in 0..<miniCount {
                miniFatEntries[i] = i == miniCount - 1 ? 0xFFFF_FFFE : UInt32(i + 1)
            }
            var miniFatSectorBytes: [UInt8] = []
            for entry in miniFatEntries { miniFatSectorBytes += u32(entry) }

            var fat = Array(repeating: UInt32(0xFFFF_FFFF), count: 128)
            fat[0] = 0xFFFF_FFFD
            fat[1] = 0xFFFF_FFFE
            fat[2] = 0xFFFF_FFFE
            for i in 0..<rootSectorCount {
                let sid = 3 + i
                fat[sid] = i == rootSectorCount - 1 ? 0xFFFF_FFFE : UInt32(sid + 1)
            }
            var fatSectorBytes: [UInt8] = []
            for entry in fat { fatSectorBytes += u32(entry) }

            var dirSector = Array(repeating: UInt8(0), count: sectorSize)
            dirSector.replaceSubrange(0..<128, with: directoryEntry(name: "Root Entry", type: 5, start: 3, size: UInt32(rootStreamSize)))
            dirSector.replaceSubrange(128..<256, with: directoryEntry(name: "Workbook", type: 2, start: 0, size: UInt32(workbook.count)))

            return buildOLE2File(
                fatSectorBytes: fatSectorBytes,
                dirSectorBytes: dirSector,
                extraDataSectors: miniFatSectorBytes + rootStreamData,
                dirStart: 1,
                miniFATStart: 2,
                difatStart: 0xFFFF_FFFE
            )
        }
    }

    private static func buildOLE2File(
        fatSectorBytes: [UInt8],
        dirSectorBytes: [UInt8],
        extraDataSectors: [UInt8],
        dirStart: UInt32,
        miniFATStart: UInt32,
        difatStart: UInt32
    ) -> Data {
        var header = Array(repeating: UInt8(0), count: 512)
        let magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        header.replaceSubrange(0..<8, with: magic)

        var mutableHeader = header
        func putU16(_ offset: Int, _ value: UInt16) {
            let b = u16(value)
            mutableHeader[offset] = b[0]
            mutableHeader[offset + 1] = b[1]
        }
        func putU32(_ offset: Int, _ value: UInt32) {
            let b = u32(value)
            for i in 0..<4 { mutableHeader[offset + i] = b[i] }
        }
        putU16(0x18, 0x003E) // minor version
        putU16(0x1A, 0x0003) // major version (v3 = 512 扇区)
        putU16(0x1C, 0xFFFE) // little-endian 字节序标记
        putU16(0x1E, 9)      // 512 扇区位移
        putU16(0x20, 6)      // 64 mini 扇区位
        putU32(0x2C, 1)      // FAT 扇区数
        putU32(0x30, dirStart)
        putU32(0x38, 4096)   // mini 流阈值
        putU32(0x3C, miniFATStart)
        putU32(0x40, miniFATStart < 0xFFFF_FFFE ? 1 : 0)
        putU32(0x44, difatStart)
        for i in 0..<109 {
            putU32(0x4C + i * 4, i == 0 ? 0 : 0xFFFF_FFFF)
        }
        header = mutableHeader
        return Data(header + fatSectorBytes + dirSectorBytes + extraDataSectors)
    }

    static func standardWorkbook(cellRecords: [UInt8], decoyInGlobals: Bool = false, includeBoundsheet: Bool = true) -> [UInt8] {
        let sstStrings = ["序号", "摘要", "消费", "Apple Store"]
        var sstBody = u32(UInt32(sstStrings.count)) + u32(UInt32(sstStrings.count))
        for s in sstStrings { sstBody += xlUnicode(s) }
        let sstRecord = record(0x00FC, sstBody)

        let decoy = decoyInGlobals ? labelInline(row: 0, col: 0, text: "GLOBALS诱饵") : []
        let preBS = bof(0x0005) + decoy + sstRecord
        let bsLen = boundsheet(offset: 0, name: "Sheet1").count
        let globalsEOF = eof()
        let wsOffset = includeBoundsheet ? (preBS.count + bsLen + globalsEOF.count) : 0
        let globals = includeBoundsheet
            ? preBS + boundsheet(offset: wsOffset, name: "Sheet1") + globalsEOF
            : preBS + globalsEOF

        return globals + bof(0x0010) + cellRecords + eof()
    }
}

// MARK: - 1. BIFF8 + 建行网格测试

@MainActor
final class M3BIFF8AndCCBTests: XCTestCase {

    func testFATChainWorkbookParsesAllCellTypesAndIgnoresGlobalsDecoy() throws {
        let cells =
            TestByteKit.labelSST(row: 0, col: 0, sstIndex: 0)
            + TestByteKit.labelSST(row: 0, col: 1, sstIndex: 2)
            + TestByteKit.labelSST(row: 1, col: 1, sstIndex: 3)
            + TestByteKit.labelInline(row: 2, col: 1, text: "内联标签测试")
            + TestByteKit.number(row: 2, col: 2, value: 1234.56)
            + TestByteKit.rk(row: 3, col: 2, raw: TestByteKit.rkIntEncoding(-1250))
            + TestByteKit.rk(row: 4, col: 2, raw: TestByteKit.rkIntEncoding(-12345, div100: true))
            + TestByteKit.mulRK(row: 5, firstCol: 1, rks: [
                TestByteKit.rkIntEncoding(100),
                TestByteKit.rkIntEncoding(-250),
                TestByteKit.rkIntEncoding(750, div100: true)
            ])
            + TestByteKit.formulaDouble(row: 6, col: 2, value: 888.25)
            + TestByteKit.formulaString(row: 7, col: 1, text: "公式字符串结果")
        let wb = TestByteKit.standardWorkbook(cellRecords: cells, decoyInGlobals: true)
        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: false)
        let grid = try BIFF8XLSReader.rows(data: ole)

        XCTAssertEqual(grid.count, 8)
        XCTAssertEqual(grid[0][0], "序号", "worksheet 的 LABELSST 不能被 globals 的诱饵 LABEL 覆盖")
        XCTAssertEqual(grid[0][1], "消费")
        XCTAssertEqual(grid[1][1], "Apple Store")
        XCTAssertEqual(grid[2][1], "内联标签测试")
        XCTAssertEqual(grid[2][2], "1234.56")
        XCTAssertEqual(grid[3][2], "-1250", "负整数 RK 必须算术右移")
        XCTAssertEqual(grid[4][2], "-123.45", "带除 100 位的负 RK 解析精确")
        XCTAssertEqual(grid[5][1], "100")
        XCTAssertEqual(grid[5][2], "-250")
        XCTAssertEqual(grid[5][3], "7.5")
        XCTAssertEqual(grid[6][2], "888.25")
        XCTAssertEqual(grid[7][1], "公式字符串结果")
    }

    func testWorksheetLocatedByBOFTypeWhenBoundsheetAbsent() throws {
        let cells = TestByteKit.labelInline(row: 0, col: 0, text: "回落定位")
        let wb = TestByteKit.standardWorkbook(cellRecords: cells, includeBoundsheet: false)
        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: false)
        let grid = try BIFF8XLSReader.rows(data: ole)
        XCTAssertEqual(grid.first?.first, "回落定位")
    }

    func testMiniFATChainSmallWorkbookStreamParses() throws {
        let cells = TestByteKit.labelInline(row: 0, col: 0, text: "小流测试")
            + TestByteKit.number(row: 0, col: 1, value: 42)
        let wb = TestByteKit.standardWorkbook(cellRecords: cells)
        XCTAssertLessThan(wb.count, 4096, "测试工作簿小于 4096 才走 miniFAT 链")
        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: true)
        let grid = try BIFF8XLSReader.rows(data: ole)
        XCTAssertEqual(grid.count, 1)
        XCTAssertEqual(grid[0][0], "小流测试")
        XCTAssertEqual(grid[0][1], "42")
    }

    func testSSTCrossContinueFlagSwitchAndRichExtSkipAcrossSegments() throws {
        // String 0：cch=5，内容 "A餐BCD"，flags=0x0C（压缩 + rich(1*4B) + ext(3B)）
        var seg0 = TestByteKit.u32(2) + TestByteKit.u32(2)
        seg0 += TestByteKit.u16(5) + [0x0C] + TestByteKit.u16(1) + TestByteKit.u32(3)
        seg0.append(UInt8(ascii: "A"))

        // CONTINUE1：新 flag 0x01 切 UTF-16 → 写「餐」与 'B'
        var cont1: [UInt8] = [0x01]
        cont1 += TestByteKit.u16(0x9910) + TestByteKit.u16(0x0042)

        // CONTINUE2：新 flag 0x00 切回压缩 → 'C','D' 完成 String 0；随后写 rich+ext 共 7 字节的前 5 字节
        var cont2: [UInt8] = [0x00, UInt8(ascii: "C"), UInt8(ascii: "D")]
        cont2 += [0xDE, 0xAD, 0xBE, 0xEF, 0x99]

        // CONTINUE3：前 2 字节是剩余 ext 尾巴（跳过时不读 flag），随后紧跟 String 1（验证索引不串位）
        var cont3: [UInt8] = [0x77, 0x66]
        cont3 += TestByteKit.xlUnicode("第二条", compressed: false)

        let sstBytes = TestByteKit.record(0x00FC, seg0)
            + TestByteKit.record(0x003C, cont1)
            + TestByteKit.record(0x003C, cont2)
            + TestByteKit.record(0x003C, cont3)

        let preBS = TestByteKit.bof(0x0005) + sstBytes
        let bsLen = TestByteKit.boundsheet(offset: 0, name: "S1").count
        let wsOffset = preBS.count + bsLen + TestByteKit.eof().count
        let globals = preBS + TestByteKit.boundsheet(offset: wsOffset, name: "S1") + TestByteKit.eof()
        let cells = TestByteKit.labelSST(row: 0, col: 0, sstIndex: 0)
            + TestByteKit.labelSST(row: 1, col: 0, sstIndex: 1)
        let wb = globals + TestByteKit.bof(0x0010) + cells + TestByteKit.eof()

        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: true)
        let grid = try BIFF8XLSReader.rows(data: ole)
        XCTAssertEqual(grid[0][0], "A餐BCD", "跨 3 段压缩→UTF16→压缩 flag 切换字字正确")
        XCTAssertEqual(grid[1][0], "第二条", "rich+ext 跨段跳过后下一条 SST 索引不串位")
    }

    func testSSTContinueWithOneByteRemainingInUTF16Segment() throws {
        var seg0 = TestByteKit.u32(1) + TestByteKit.u32(1)
        seg0 += TestByteKit.u16(4) + [0x01]
        seg0 += TestByteKit.u16(0x6D4B) + TestByteKit.u16(0x8BD5) // "测试"
        seg0.append(0x00) // 段尾只剩 1 字节不足一个 UTF-16 字符

        var cont1: [UInt8] = [0x01] // 新 flag 仍 UTF-16
        cont1 += TestByteKit.u16(0x6210) + TestByteKit.u16(0x0041) // "成" + 'A'

        let customSST = TestByteKit.record(0x00FC, seg0) + TestByteKit.record(0x003C, cont1)
        let preBS = TestByteKit.bof(0x0005) + customSST
        let bsLen = TestByteKit.boundsheet(offset: 0, name: "S").count
        let wsOffset = preBS.count + bsLen + TestByteKit.eof().count
        let globals = preBS + TestByteKit.boundsheet(offset: wsOffset, name: "S") + TestByteKit.eof()
        let wb = globals + TestByteKit.bof(0x0010) + TestByteKit.labelSST(row: 0, col: 0, sstIndex: 0) + TestByteKit.eof()

        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: true)
        let grid = try BIFF8XLSReader.rows(data: ole)
        XCTAssertEqual(grid[0][0], "测试成A")
    }

    func testNumberFormattingNeverUsesScientificNotation() {
        XCTAssertFalse(BIFF8XLSReader.formatNumber(0.00001).lowercased().contains("e"))
        XCTAssertEqual(BIFF8XLSReader.formatNumber(1000), "1000")
        XCTAssertEqual(BIFF8XLSReader.formatNumber(-12.5), "-12.5")
        XCTAssertEqual(BIFF8XLSReader.formatNumber(3.14), "3.14")
        XCTAssertEqual(BIFF8XLSReader.formatNumber(0), "0")
    }

    func testNonOLE2MagicThrowsWithoutCrash() {
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: Data("%PDF-1.4 fake".utf8)))
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: Data([0x50, 0x4B, 0x03, 0x04] + Array(repeating: 0, count: 600))))
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: Data()))
    }

    func testTruncatedOLE2BytesNeverTrap() {
        let wb = TestByteKit.standardWorkbook(cellRecords: TestByteKit.number(row: 0, col: 0, value: 1))
        let full = TestByteKit.ole2Container(workbook: wb, useMiniStream: false)
        XCTAssertNotNil(try? BIFF8XLSReader.rows(data: full))
        for cut in [64, 200, 512, 600, 1024, 2048, full.count - 600] where cut > 0 && cut < full.count {
            _ = try? BIFF8XLSReader.rows(data: Data(full.prefix(cut)))
        }
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: Data(full.prefix(600))))
    }

    func testFATSelfCycleThrowsInsteadOfInfiniteLoop() {
        let wb = TestByteKit.standardWorkbook(cellRecords: TestByteKit.number(row: 0, col: 0, value: 1))
        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: false, fatSelfLoop: true)
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: ole))
    }

    func testDIFATSelfCycleThrowsInsteadOfInfiniteLoop() {
        let wb = TestByteKit.standardWorkbook(cellRecords: TestByteKit.number(row: 0, col: 0, value: 1))
        let ole = TestByteKit.ole2Container(workbook: wb, useMiniStream: false, difatSelfLoop: true)
        XCTAssertThrowsError(try BIFF8XLSReader.rows(data: ole))
    }

    private func makeCCBGrid() -> [[String]] {
        let headers = ["序号", "摘要", "币别", "钞汇", "交易日期", "交易金额", "账户余额", "交易地点/附言", "对方账号与户名"]
        var grid = Array(repeating: Array(repeating: "", count: 9), count: 78)
        grid[0][4] = "中国建设银行个人活期账户全部交易明细（虚构）"
        grid[1][1] = "卡号/账号：0000 0000 1234"
        grid[1][3] = "币别：人民币"
        grid[2][0] = "当前时间段收支金额合计：测试跳过行"
        grid[3] = headers

        let summaries = ["消费", "消费", "手续费", "银联入账", "消费"]
        let amounts = ["-30.50", "-1,280.00", "-5.00", "5,000.00", "-74.25"]
        let payees = ["111122223333444/示例便利店甲", "555566667777888/示例服饰店", "999900001111222/某收单机构", "333344445555666/示例公司", "777788889999000/示例咖啡铺"]
        let notes = ["快捷支付", "示例附言", "跨行转账手续费", "工资代发", "早餐消费"]
        var bal: Int64 = 10_000_00
        for i in 0..<74 {
            let slot = i % 5
            let idx = 4 + i
            let signed = Int64((Double(amounts[slot].replacingOccurrences(of: ",", with: "")) ?? 0) * 100)
            bal += signed
            let day = [5, 2, 3, 6, 1][slot]
            grid[idx][0] = "\(i + 1)"
            grid[idx][1] = summaries[slot]
            grid[idx][2] = "人民币"
            grid[idx][3] = "钞"
            grid[idx][4] = String(format: "202611%02d", day)
            grid[idx][5] = amounts[slot]
            grid[idx][6] = Money.formatPlain(bal)
            grid[idx][7] = notes[slot]
            grid[idx][8] = payees[slot]
        }
        return grid
    }

    func testCCBGridPreservesOriginalRowOrderAndPositiveAbsConversion() {
        let records = BankTableImporter.records(grid: makeCCBGrid())
        XCTAssertEqual(records.count, 74)
        XCTAssertEqual(Array(records.prefix(5).map(\.amountMinor)), [-3050, -128_000, -500, 500_000, -7425], "保持原文件行序不打乱")

        let converted = ImportService.rows(fromBankTable: records)
        XCTAssertEqual(converted.rows.count, 74)
        XCTAssertTrue(converted.rows.allSatisfy { $0.amountMinor > 0 }, "转 ExternalBillRow 一律取 abs 恒正")
        XCTAssertEqual(converted.rows[0].kind, .expense)
        XCTAssertEqual(converted.rows[3].kind, .income)
        XCTAssertEqual(converted.rows[3].amountMinor, 500_000)
    }

    func testCCBGridAccountRawUsesOwnCardTailNotCounterpartyAccount() {
        let records = BankTableImporter.records(grid: makeCCBGrid())
        XCTAssertFalse(records.isEmpty)
        for rec in records {
            XCTAssertTrue(rec.accountRaw.contains("1234"), "本行 accountRaw 必须来自行 1 卡尾 1234")
            XCTAssertFalse(rec.accountRaw.contains("111122223333444"), "绝不把对方账号当本行账号")
            XCTAssertFalse(rec.payee.contains("111122223333444"), "payee 不含账号段")
        }
        XCTAssertEqual(records[0].payee, "示例便利店甲")
        XCTAssertEqual(records[2].payee, "某收单机构")
        XCTAssertEqual(AccountHint.parse(records[0].accountRaw)?.tail, "1234")
    }

    func testCCBGridFeeIsExpenseNotTransferAndSeparateLabelCellSupported() {
        let records = BankTableImporter.records(grid: makeCCBGrid())
        let fee = records.first { $0.summary == "手续费" }
        XCTAssertNotNil(fee)
        XCTAssertFalse(BankTableImporter.isTransferSummary("手续费"))
        if let fee {
            let converted = ImportService.rows(fromBankTable: [fee])
            XCTAssertEqual(converted.rows[0].kind, .expense)
            XCTAssertFalse(converted.rows[0].isTransferLike)
        }

        var grid = makeCCBGrid()
        grid[1][1] = "卡号/账号"
        grid[1][2] = "0000 0000 5678"
        let separated = BankTableImporter.records(grid: grid)
        XCTAssertEqual(separated.first?.accountRaw, "中国建设银行储蓄卡(5678)")
    }

    func testTSVBanKTextPreambleCardTailExtracted() {
        let text = """
        某银行账单明细
        卡号/账号：0000 0000 4321
        序号\t摘要\t交易日期\t交易金额\t账户余额
        1\t消费\t20261105\t-20.00\t980.00
        2\t消费\t20261103\t-10.00\t970.00
        """
        let records = BankTableImporter.records(from: text)
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.allSatisfy { $0.accountRaw.contains("4321") }, "TSV 表前卡号尾号也能作为本行账户提示")
    }

    func testCleanCounterpartyPayeeHandlesMaskDigitsAndEmptySegments() {
        XCTAssertEqual(BankTableImporter.cleanCounterpartyPayee("88888888/某某公司"), "某某公司")
        XCTAssertEqual(BankTableImporter.cleanCounterpartyPayee("88888888/"), "")
        XCTAssertEqual(BankTableImporter.cleanCounterpartyPayee("123456789012345"), "", "纯数字对方账号段不当作户名")
        XCTAssertEqual(BankTableImporter.cleanCounterpartyPayee("张**三"), "张*三")
        XCTAssertEqual(BankTableImporter.cleanCounterpartyPayee("***"), "")
    }
}

// MARK: - 2. 招行 PDF 纯函数与坐标分桶 + PDFKit 链路测试

@MainActor
final class M3CMBPDFParserTests: XCTestCase {
    private func syntheticPages(tamperFirstAmount: Bool = false) -> (pages: [[String]], incomeCount: Int, expenseCount: Int) {
        var running: Int64 = 1_000_000
        var signedAmounts: [Int64] = []
        func fmt(_ minor: Int64) -> String {
            let neg = minor < 0
            let mag = neg ? -minor : minor
            let yuan = mag / 100
            let cents = mag % 100
            var grouped = ""
            var c = 0
            for ch in String(yuan).reversed() {
                if c == 3 { grouped = "," + grouped; c = 0 }
                grouped = String(ch) + grouped
                c += 1
            }
            let centsStr = cents < 10 ? "0\(cents)" : "\(cents)"
            return (neg ? "-" : "") + grouped + "." + centsStr
        }

        let amounts1: [Int64] = [-19942, 50000, -8800, -120050, 30000, -4560, -78900, 120000, -6666, -10000]
        let amounts2: [Int64] = [-1500, -32000, 88000, -23456, -500, -7800, 150000, -22100]

        var page1: [String] = [
            "1/2",
            "招商银行交易流水（虚构测试）",
            "TRANSACTION HISTORY",
            "2026-11-01 -- 2026-11-30",
            "户名：测试用户",
            "账号：622588000000123",
            "申请日期 2026-12-01 10:00:00",
            "币种：人民币",
            "页说明：本文件全部为单元测试虚构数据"
        ]
        while page1.count < 18 { page1.append("说明文字第\(page1.count)行") }
        page1.append("记账日期 货币 交易金额 联机余额 交易摘要 对手信息")
        page1.append("Date Currency Transaction Amount Balance Transaction Summary Counterparty Information")

        let dateFor: (Int) -> String = { idx in
            let day = idx < 10 ? (idx + 1) : (idx - 9)
            return String(format: "2026-11-%02d", day)
        }

        for (i, amt) in amounts1.enumerated() {
            // 只在展示金额上篡改中间第 2 笔，后续余额与汇总仍用原始金额累加 → 必然触发勾稽与合计失败
            let displayAmount = (tamperFirstAmount && i == 1) ? amt + 100 : amt
            signedAmounts.append(amt)
            running += amt
            if i == 2 {
                page1.append("\(dateFor(i)) CNY \(fmt(displayAmount)) \(fmt(running)) 生活缴费")
                page1.append("示例电力有限公司（华东分部）")
                page1.append("运维服务分公司")
                page1.append("987654321098765")
            } else {
                let summary = amt < 0 ? "快捷支付" : "转账汇入"
                page1.append("\(dateFor(i)) CNY \(fmt(displayAmount)) \(fmt(running)) \(summary) 虚构对手商户\(i + 1)号")
            }
            if i == 4 { page1.append("1/2") }
        }

        var page2: [String] = [
            String(repeating: "—", count: 53),
            "温馨提示：",
            "请登录 www.cmbchina.com 查询电子回单",
            "本流水内容仅供参考。",
            "2/2",
            "记账日期 货币 交易金额 联机余额 交易摘要 对手信息",
            "Date Currency TransactionAmount Balance Transaction Summary Counterparty"
        ]

        for (j, amt) in amounts2.enumerated() {
            let i = 10 + j
            signedAmounts.append(amt)
            running += amt
            let summary = amt < 0 ? "消费" : "工资"
            if j == 0 {
                page2.append("\(dateFor(i))\u{3000}CNY\u{00a0}\(fmt(amt)) \(fmt(running)) \(summary) 跨页首笔对手(分部)")
            } else {
                page2.append("\(dateFor(i)) CNY \(fmt(amt)) \(fmt(running)) \(summary) 虚构对手商户\(i + 1)号")
            }
        }

        let incomeTotal = signedAmounts.filter { $0 > 0 }.reduce(Int64(0), +)
        let expenseTotal = signedAmounts.filter { $0 < 0 }.reduce(Int64(0), +)
        page2.append("合并收入(+) 合并支出(-)")
        page2.append("币种")
        page2.append("CNY \(fmt(incomeTotal)) \(fmt(expenseTotal))")

        return ([page1, page2], signedAmounts.filter { $0 > 0 }.count, signedAmounts.filter { $0 < 0 }.count)
    }

    func testCMBTwoPageWrappedLinesCrossPageChainAndTotals() throws {
        let (pages, incomeCount, expenseCount) = syntheticPages()
        let out = try CMBPDFImporter.parseLines(pages: pages)

        XCTAssertEqual(out.rows.count, 18, "2 页 10 + 8 共 18 笔，账期行/页码/页脚/表头全部排除")
        XCTAssertEqual(out.rows.filter { $0.amountMinor > 0 }.count, incomeCount)
        XCTAssertEqual(out.rows.filter { $0.amountMinor < 0 }.count, expenseCount)
        XCTAssertEqual(out.checkedPairCount, 17)
        XCTAssertEqual(out.balanceChainMismatchCount, 0, "Int64 分逐笔勾稽 0 错配")
        XCTAssertEqual(out.totalsMatched, true, "汇总收入与支出合计精确匹配")

        XCTAssertEqual(out.accountTail, "0123")
        XCTAssertEqual(out.accountRaw, "招商银行储蓄卡(0123)")
        XCTAssertEqual(AccountHint.parse(out.accountRaw ?? "")?.tail, "0123")

        let wrapped = out.rows[2]
        XCTAssertEqual(wrapped.summary, "生活缴费")
        let payee = try XCTUnwrap(wrapped.payee)
        XCTAssertTrue(payee.contains("示例电力有限公司（华东分部）"), "括号内汉字保留：\(payee)")
        XCTAssertTrue(payee.contains("运维服务分公司"))
        XCTAssertFalse(payee.contains("987654321098765"), "长数字对手账号已剥掉")
        XCTAssertEqual(wrapped.amountMinor, -8800)
        XCTAssertEqual(wrapped.balanceMinor, (out.rows[1].balanceMinor ?? 0) + wrapped.amountMinor)

        XCTAssertFalse(try XCTUnwrap(out.rows[1].payee).contains("电力"), "续行没有串到上一笔")
        XCTAssertFalse(try XCTUnwrap(out.rows[3].payee).contains("电力"), "续行没有串到下一笔")
        XCTAssertFalse(out.rows.contains { $0.payee?.contains("1/2") == true }, "页码没并入任何 payee")

        let ext = out.externalRows
        XCTAssertEqual(ext.count, 18)
        XCTAssertTrue(ext.allSatisfy { $0.amountMinor > 0 })
        XCTAssertEqual(ext.filter { $0.kind == .expense }.count, expenseCount)
        XCTAssertEqual(ext.filter { $0.kind == .income }.count, incomeCount)
        XCTAssertEqual(ext.first?.accountRaw, "招商银行储蓄卡(0123)")
    }

    func testCMBOrderIsNonDecreasingAndNoPreambleOrFooterContamination() throws {
        let (pages, _, _) = syntheticPages()
        let out = try CMBPDFImporter.parseLines(pages: pages)
        let dates = out.rows.map(\.occurredAt)
        for i in 1..<dates.count {
            XCTAssertLessThanOrEqual(dates[i - 1], dates[i], "日期非递减")
        }
        for row in out.rows {
            XCTAssertFalse(row.summary.contains("--"))
            XCTAssertFalse(row.payee?.contains("cmbchina") ?? false)
            XCTAssertFalse(row.payee?.contains("温馨提示") ?? false)
            XCTAssertFalse(row.payee?.contains("记账日期") ?? false)
        }
    }

    func testCMBDetectsBalanceChainMismatchAndTotalsMismatchWithoutSilentPass() throws {
        let (pages, _, _) = syntheticPages(tamperFirstAmount: true)
        let out = try CMBPDFImporter.parseLines(pages: pages)
        XCTAssertEqual(out.rows.count, 18)
        XCTAssertGreaterThan(out.balanceChainMismatchCount, 0)
        XCTAssertEqual(out.totalsMatched, false)
    }

    func testCMBSummaryLessPDFReturnsNilTotalsMatched() throws {
        let (pages, _, _) = syntheticPages()
        var trimmed = pages
        trimmed[1] = Array(trimmed[1].dropLast(3))
        let out = try CMBPDFImporter.parseLines(pages: trimmed)
        XCTAssertEqual(out.rows.count, 18)
        XCTAssertNil(out.totalsMatched)
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCMBEmptyAndTextlessInputsThrowExpectedErrors() {
        XCTAssertThrowsError(try CMBPDFImporter.parseLines(pages: [])) { error in
            XCTAssertEqual(error as? CMBPDFError, .noTextLayer)
        }
        XCTAssertThrowsError(try CMBPDFImporter.parseLines(pages: [["   ", ""]])) { error in
            XCTAssertEqual(error as? CMBPDFError, .noTextLayer)
        }
        let prose = Array(repeating: "这是一段不含招行交易表格的普通说明文字", count: 12)
        XCTAssertThrowsError(try CMBPDFImporter.parseLines(pages: [prose])) { error in
            XCTAssertEqual(error as? CMBPDFError, .noTransactions)
        }
        XCTAssertNotNil(CMBPDFError.encryptedPDF.errorDescription)
        XCTAssertNotNil(CMBPDFError.noTextLayer.errorDescription)
        XCTAssertThrowsError(try CMBPDFImporter.extractRows(from: Data("not a pdf at all".utf8)))
    }

    func testCMBTextLineWrappedCounterpartyCleanedAndOwnTailRight() throws {
        let text = """
        账号：123456789012345
        记账日期 货币 交易金额 联机余额 交易摘要 对手信息
        Date Currency Transaction Amount Balance Summary Counterparty
        2026-11-01 CNY -100.00 900.00 消费 示例商户首段
        示例商户次段（深圳）
        123456789012345
        2026-11-02 CNY -50.00 850.00 消费 另一家店
        """
        let out = try CMBPDFImporter.parseLines(pages: [text.components(separatedBy: "\n")])
        XCTAssertEqual(out.rows.count, 2)
        XCTAssertEqual(out.rows[0].payee, "示例商户首段 示例商户次段（深圳）")
        XCTAssertEqual(out.rows[0].balanceMinor, 90_000)
        XCTAssertEqual(out.rows[1].balanceMinor, 85_000)
        XCTAssertEqual(out.accountTail, "2345")
    }

    private func fragmentsPage(dates: [String], amounts: [String], balances: [String], payees: [[String]]) -> [CMBPDFImporter.TextFragment] {
        let xs: [Double] = [36.0, 98.7, 156.3, 234.7, 307.9, 417.6]
        var out: [CMBPDFImporter.TextFragment] = [
            CMBPDFImporter.TextFragment(text: "记账日期 货币 交易金额 联机余额 交易摘要 对手信息", minX: 36, midY: 770),
            CMBPDFImporter.TextFragment(text: "Date Currency TransactionAmount Balance", minX: 36, midY: 754)
        ]
        for i in 0..<dates.count {
            let baseY = 700 - Double(i) * 26.0
            out.append(CMBPDFImporter.TextFragment(text: dates[i], minX: xs[0], midY: baseY))
            out.append(CMBPDFImporter.TextFragment(text: "CNY", minX: xs[1], midY: baseY))
            out.append(CMBPDFImporter.TextFragment(text: amounts[i], minX: xs[2], midY: baseY))
            out.append(CMBPDFImporter.TextFragment(text: balances[i], minX: xs[3], midY: baseY))
            out.append(CMBPDFImporter.TextFragment(text: "消费", minX: xs[4], midY: baseY))
            for (lineIdx, piece) in payees[i].enumerated() {
                let fragY = baseY + 8.0 - Double(lineIdx) * 9.0
                out.append(CMBPDFImporter.TextFragment(text: piece, minX: xs[5], midY: fragY))
            }
        }
        return out
    }

    func testCoordinateBucketingAssignsHigherCounterpartyFirstLineToRightRow() throws {
        let xs: [Double] = [36.0, 98.7, 156.3, 234.7, 307.9, 417.6]
        var frags: [CMBPDFImporter.TextFragment] = [
            CMBPDFImporter.TextFragment(text: "记账日期 货币 交易金额 联机余额 交易摘要 对手信息", minX: 36, midY: 800)
        ]
        func appendRow(_ idx: Int, _ date: String, _ amt: String, _ bal: String, cpPieces: [String]) {
            let y = 720.0 - Double(idx) * 32.0
            frags.append(CMBPDFImporter.TextFragment(text: date, minX: xs[0], midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: "CNY", minX: xs[1], midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: amt, minX: xs[2], midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: bal, minX: xs[3], midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: "消费", minX: xs[4], midY: y))
            for (k, piece) in cpPieces.enumerated() {
                let fy = y + 12.0 - Double(k) * 11.0
                frags.append(CMBPDFImporter.TextFragment(text: piece, minX: xs[5], midY: fy))
            }
        }
        appendRow(0, "2026-11-01", "-100.00", "900.00", cpPieces: ["第一笔商户（总店）", "12楼柜台", "123456789012345"])
        appendRow(1, "2026-11-02", "-50.25", "849.75", cpPieces: ["第二笔商户"])
        appendRow(2, "2026-11-03", "200.00", "1049.75", cpPieces: ["第三笔工资发放单位"])

        let out = try CMBPDFImporter.parseFragments(pages: [frags])
        XCTAssertEqual(out.rows.count, 3)
        XCTAssertEqual(out.rows.map(\.amountMinor), [-10000, -5025, 20000])
        XCTAssertEqual(out.rows[0].payee, "第一笔商户（总店） 12楼柜台")
        XCTAssertEqual(out.rows[1].payee, "第二笔商户")
        XCTAssertEqual(out.rows[2].payee, "第三笔工资发放单位")
        XCTAssertEqual(out.checkedPairCount, 2)
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCoordinateBucketingIgnoresFooterDashPageNumberAndEnglishHeaderFragments() throws {
        var frags = fragmentsPage(
            dates: ["2026-11-01", "2026-11-02"],
            amounts: ["-20.00", "-30.00"],
            balances: ["980.00", "950.00"],
            payees: [["示例早餐店"], ["示例地铁站"]]
        )
        frags.append(CMBPDFImporter.TextFragment(text: "1/2", minX: 280, midY: 700 - 13))
        frags.append(CMBPDFImporter.TextFragment(text: String(repeating: "—", count: 53), minX: 36, midY: 700 - 39))
        frags.append(CMBPDFImporter.TextFragment(text: "Date Currency TransactionAmount", minX: 36, midY: 700 - 13))
        frags.append(CMBPDFImporter.TextFragment(text: "对手信息", minX: 417.6, midY: 700 - 13))

        let out = try CMBPDFImporter.parseFragments(pages: [frags])
        XCTAssertEqual(out.rows.count, 2)
        XCTAssertEqual(out.rows[0].payee, "示例早餐店")
        XCTAssertEqual(out.rows[1].payee, "示例地铁站")
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCoordinateBucketingExcludesDateRangePreambleAndMatchesSummaryTotals() throws {
        var frags = fragmentsPage(
            dates: ["2026-11-01", "2026-11-02", "2026-11-03"],
            amounts: ["-100.00", "50.00", "-25.00"],
            balances: ["900.00", "950.00", "925.00"],
            payees: [["甲店"], ["退款方"], ["乙店"]]
        )
        frags.insert(CMBPDFImporter.TextFragment(text: "2026-11-01 -- 2026-11-30", minX: 36, midY: 820), at: 0)
        frags.append(CMBPDFImporter.TextFragment(text: "合并收入(+) 合并支出(-)", minX: 307.9, midY: 500))
        frags.append(CMBPDFImporter.TextFragment(text: "CNY 50.00 -125.00", minX: 98.7, midY: 486))

        let out = try CMBPDFImporter.parseFragments(pages: [frags])
        XCTAssertEqual(out.rows.count, 3)
        XCTAssertEqual(out.rows.first?.occurredAt, BankTableImporter.parseDate("2026-11-01"))
        XCTAssertEqual(out.totalsMatched, true)
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCoordinateBucketingDetectsReversedYDirectionByDateOrder() throws {
        var frags: [CMBPDFImporter.TextFragment] = []
        let dates = ["2026-11-01", "2026-11-02", "2026-11-03"]
        let amts = ["-10.00", "-20.00", "100.00"]
        let bals = ["990.00", "970.00", "1070.00"]
        for i in 0..<3 {
            let y = 100.0 + Double(i) * 30.0
            frags.append(CMBPDFImporter.TextFragment(text: dates[i], minX: 36, midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: "CNY", minX: 98.7, midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: amts[i], minX: 156.3, midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: bals[i], minX: 234.7, midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: "消费", minX: 307.9, midY: y))
            frags.append(CMBPDFImporter.TextFragment(text: "商户\(i + 1)", minX: 417.6, midY: y + 6))
        }
        let out = try CMBPDFImporter.parseFragments(pages: [frags])
        XCTAssertEqual(out.rows.count, 3)
        let expectedDates = ["2026-11-01", "2026-11-02", "2026-11-03"].compactMap { BankTableImporter.parseDate($0) }
        XCTAssertEqual(out.rows.map(\.occurredAt), expectedDates)
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCoordinateBucketingMultiPageAndAccountTailFromLeftPreamble() throws {
        let p1 = fragmentsPage(
            dates: ["2026-11-01", "2026-11-02"],
            amounts: ["-100.00", "300.00"],
            balances: ["900.00", "1200.00"],
            payees: [["虚构店A"], ["虚构来源B"]]
        ) + [CMBPDFImporter.TextFragment(text: "账号：622588000000987", minX: 36, midY: 830)]
        let p2 = fragmentsPage(
            dates: ["2026-11-03"],
            amounts: ["-200.00"],
            balances: ["1000.00"],
            payees: [["虚构店C"]]
        )
        let out = try CMBPDFImporter.parseFragments(pages: [p1, p2])
        XCTAssertEqual(out.rows.count, 3)
        XCTAssertEqual(out.accountTail, "0987")
        XCTAssertEqual(out.accountRaw, "招商银行储蓄卡(0987)")
        XCTAssertEqual(out.checkedPairCount, 2)
        XCTAssertEqual(out.balanceChainMismatchCount, 0)
    }

    func testCoordinateBucketingRejectsEmptyFragments() {
        XCTAssertThrowsError(try CMBPDFImporter.parseFragments(pages: [[]])) { error in
            XCTAssertEqual(error as? CMBPDFError, .noTextLayer)
        }
    }

    func testPDFKitEndToEndSyntheticPDFExtractAndReconcile() throws {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let xs: [CGFloat] = [36.0, 98.7, 156.3, 234.7, 307.9, 417.6]
        let font = UIFont.systemFont(ofSize: 10)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]

        let allAmounts: [[String]] = [
            ["-100.00", "200.00", "-30.50", "-19.90", "500.00"],
            ["-45.60", "-88.00", "120.00"]
        ]
        let flatAmounts = allAmounts.flatMap { $0 }.compactMap { Money.parse($0) }
        let incomeSum = flatAmounts.filter { $0 > 0 }.reduce(Int64(0), +)
        let expenseAbsSum = Money.absMinor(flatAmounts.filter { $0 < 0 }.reduce(Int64(0), +))
        var running: Int64 = 1_000_00

        let data = renderer.pdfData { context in
            for pageIndex in 0..<2 {
                context.beginPage()
                var y: CGFloat = 60
                if pageIndex == 0 {
                    ("账号：622588000004321" as NSString).draw(at: CGPoint(x: 36, y: y), withAttributes: attrs)
                    y += 24
                    ("2026-11-01 -- 2026-11-30" as NSString).draw(at: CGPoint(x: 36, y: y), withAttributes: attrs)
                    y += 24
                }
                ("记账日期 货币 交易金额 联机余额 交易摘要 对手信息" as NSString).draw(at: CGPoint(x: 36, y: y), withAttributes: attrs)
                y += 22
                ("Date Currency TransactionAmount Balance Summary Counterparty" as NSString).draw(at: CGPoint(x: 36, y: y), withAttributes: attrs)
                y += 24

                for j in 0..<allAmounts[pageIndex].count {
                    let amtStr = allAmounts[pageIndex][j]
                    running += Money.parse(amtStr) ?? 0
                    let balStr = Money.rawText(running)
                    let day = pageIndex == 0 ? (j + 1) : (j + 10)
                    let cols = [
                        String(format: "2026-11-%02d", day),
                        "CNY",
                        amtStr,
                        balStr,
                        "消费",
                        "虚构商户\(pageIndex * 5 + j + 1)"
                    ]
                    for (colIdx, text) in cols.enumerated() {
                        (text as NSString).draw(at: CGPoint(x: xs[colIdx], y: y), withAttributes: attrs)
                    }
                    y += 28
                }

                if pageIndex == 1 {
                    y += 10
                    ("合并收入(+) 合并支出(-)" as NSString).draw(at: CGPoint(x: 307.9, y: y), withAttributes: attrs)
                    y += 22
                    let summaryText = "CNY \(Money.rawText(incomeSum)) -\(Money.rawText(expenseAbsSum))"
                    (summaryText as NSString).draw(at: CGPoint(x: 98.7, y: y), withAttributes: attrs)
                }
            }
        }

        let out = try CMBPDFImporter.extractRows(from: data)
        XCTAssertEqual(out.rows.count, 8, "PDFKit 内存画 2 页 5+3 笔合成 PDF 应读回 8 笔")
        XCTAssertEqual(out.balanceChainMismatchCount, 0, "PDFKit 提取结果相邻余额链 0 错配")
        XCTAssertTrue(out.externalRows.allSatisfy { $0.amountMinor > 0 })
        XCTAssertEqual(out.externalRows.filter { $0.kind == .expense }.count, 6)
        XCTAssertEqual(out.externalRows.filter { $0.kind == .income }.count, 2)
        XCTAssertEqual(out.accountTail, "4321")
        XCTAssertEqual(out.totalsMatched, true)
    }

    func testCoordinateColumnBoundariesSeparateSummaryAndCounterparty() throws {
        // 列 4 右边界 = (307.9 + 417.6)/2 = 362.75：362.6 属于摘要列，417.6 属于对手列
        let baseY = 500.0
        let frags: [CMBPDFImporter.TextFragment] = [
            CMBPDFImporter.TextFragment(text: "2026-11-01", minX: 36, midY: baseY),
            CMBPDFImporter.TextFragment(text: "CNY", minX: 98.7, midY: baseY),
            CMBPDFImporter.TextFragment(text: "-66.00", minX: 156.3, midY: baseY),
            CMBPDFImporter.TextFragment(text: "934.00", minX: 234.7, midY: baseY),
            CMBPDFImporter.TextFragment(text: "快捷", minX: 307.9, midY: baseY),
            CMBPDFImporter.TextFragment(text: "支付", minX: 362.6, midY: baseY),
            CMBPDFImporter.TextFragment(text: "边界测试商户", minX: 417.6, midY: baseY + 8)
        ]
        let out = try CMBPDFImporter.parseFragments(pages: [frags])
        XCTAssertEqual(out.rows.count, 1)
        XCTAssertEqual(Set(out.rows[0].summary.split(separator: " ").map(String.init)), Set(["快捷", "支付"]), "362.6 落在摘要列桶内")
        XCTAssertFalse(out.rows[0].summary.contains("边界测试商户"))
        XCTAssertEqual(out.rows[0].payee, "边界测试商户", "417.6 落在对手列桶内且不混入摘要片段")
        XCTAssertEqual(out.rows[0].amountMinor, -6600)
    }
}

// MARK: - 3. 统一写库原子、互转守恒、去重与规则测试

@MainActor
final class M3ImportPipelinePersistenceTests: XCTestCase {
    private var retainedContainers: [ModelContainer] = []

    private struct SeedFixture {
        let context: ModelContext
        let bookId: UUID
        let cash: Account
    }

    private func makeSeed() throws -> SeedFixture {
        let container = ModelContainerFactory.preview()
        retainedContainers.append(container)
        let context = container.mainContext

        let book = Book(name: "M3测试账本")
        context.insert(book)
        let cash = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        context.insert(cash)

        var seen = Set<String>()
        for seed in SeedData.expenseCategories {
            let key = "e|\(seed.name)"
            if seen.insert(key).inserted {
                context.insert(Ledger.Category(bookId: book.id, name: seed.name, kind: .expense, iconEmoji: seed.emoji, colorHex: seed.colorHex))
            }
        }
        for seed in SeedData.incomeCategories {
            let key = "i|\(seed.name)"
            if seen.insert(key).inserted {
                context.insert(Ledger.Category(bookId: book.id, name: seed.name, kind: .income, iconEmoji: seed.emoji, colorHex: seed.colorHex))
            }
        }
        // 确保 v14 关键目标名存在（不依赖当前磁盘 SeedData 版本）
        let required: [(String, CategoryKind)] = [
            ("其他", .expense), ("其他收入", .income), ("人情往来", .expense), ("金融", .expense),
            ("餐饮", .expense), ("日用", .expense), ("交通出行", .expense), ("工资", .income),
            ("转账收入", .income), ("红包收入", .income)
        ]
        for (name, kind) in required {
            let key = "\(kind.rawValue)|\(name)"
            if seen.insert(key).inserted {
                context.insert(Ledger.Category(bookId: book.id, name: name, kind: kind))
            }
        }
        try context.save()
        return SeedFixture(context: context, bookId: book.id, cash: cash)
    }

    private func date(_ day: Int, hour: Int = 12) -> Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 11
        comps.day = day
        comps.hour = hour
        return AppCalendar.gregorian.date(from: comps) ?? Date()
    }

    private func categoryName(_ id: UUID?, in context: ModelContext) throws -> String? {
        let cats = try context.fetch(FetchDescriptor<Ledger.Category>())
        return cats.first { $0.id == id }?.name
    }

    func testExternalRowsAtomicPreflightZeroAmountLeavesZeroWrites() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let accountsBefore = try ctx.fetch(FetchDescriptor<Account>()).count
        let categoriesBefore = try ctx.fetch(FetchDescriptor<Ledger.Category>()).count

        let rows = [
            ImportService.ExternalBillRow(occurredAt: date(1), externalId: "OK-1", amountMinor: 1200, kind: .expense, categoryHint: "餐饮", payee: nil, note: nil, accountRaw: nil),
            ImportService.ExternalBillRow(occurredAt: date(1), externalId: "BAD-1", amountMinor: 0, kind: .expense, categoryHint: "餐饮", payee: nil, note: nil, accountRaw: "招商银行储蓄卡(0001)")
        ]
        XCTAssertThrowsError(try ImportService.importExternalRows(
            rows, skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx
        )) { error in
            guard case ImportError.invalidBatch(let issues) = error else {
                return XCTFail("应抛 invalidBatch，实际：\(error)")
            }
            XCTAssertTrue(issues.contains { $0.code == "NON_POSITIVE_AMOUNT" })
        }
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Txn>()).count, 0)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Account>()).count, accountsBefore, "预检失败 0 新建账户")
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Ledger.Category>()).count, categoriesBefore)
    }

    func testExternalRowsNegativeAmountNormalizedToAbsAndReducesBankBalance() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let bank = Account(bookId: seed.bookId, name: "招商银行储蓄卡(0001)", type: .debit, openingBalanceMinor: 1_000_000)
        ctx.insert(bank)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(1), externalId: "BANK-NEG-1", amountMinor: -35_600, kind: .expense,
            categoryHint: "餐饮美食", payee: "示例面馆", note: "午餐", accountRaw: "招商银行储蓄卡(0001)"
        )
        let summary = try ImportService.importExternalRows([row], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.accountsCreated, 0, "已有同名卡直接复用不新建")

        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        XCTAssertEqual(txn.amountMinor, 35_600)
        XCTAssertGreaterThan(txn.amountMinor, 0)
        XCTAssertEqual(txn.type, .expense)
        let allTxns = try ctx.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(BalanceService.balance(of: bank, transactions: allTxns, openingBalanceMinor: bank.openingBalanceMinor), 1_000_000 - 35_600)
        XCTAssertEqual(bank.cachedBalanceMinor, 1_000_000 - 35_600, "refreshAll 缓存余额同步刷新")
    }

    func testBankOutgoingTransferWithNilCounterOnlyDeductsPrimaryCard() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let bank = Account(bookId: seed.bookId, name: "本行卡A", type: .debit, openingBalanceMinor: 1_000_000)
        ctx.insert(bank)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(2), externalId: "TR-OUT-1", amountMinor: 80_000, kind: nil, categoryHint: "跨行转出",
            payee: nil, note: "跨行转出", accountRaw: "本行卡A",
            isBankTransfer: true, bankTransferIncoming: false, isTransferLike: true, transferCounterpartyHint: nil
        )
        let summary = try ImportService.importExternalRows([row], skippedNeutral: 0, defaultAccountId: bank.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.skippedNeutral, 0)

        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        XCTAssertEqual(txn.type, .transfer)
        XCTAssertEqual(txn.accountId, bank.id)
        XCTAssertNil(txn.counterAccountId, "找不到对侧时 counterAccountId 为 nil，不凭空加钱")
        XCTAssertEqual(bank.cachedBalanceMinor, 1_000_000 - 80_000)
        XCTAssertEqual(txn.categoryId, nil)
    }

    func testBankIncomingTransferFindsOrCreatesWalletSourceAndCreditsBankCard() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let bank = Account(bookId: seed.bookId, name: "中国建设银行储蓄卡(1234)", type: .debit, openingBalanceMinor: 500_000)
        ctx.insert(bank)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(3), externalId: "WX-IN-1", amountMinor: 30_000, kind: nil, categoryHint: "零钱提现",
            payee: nil, note: "零钱提现", accountRaw: "中国建设银行储蓄卡(1234)",
            isBankTransfer: true, bankTransferIncoming: true, isTransferLike: true, transferCounterpartyHint: "零钱"
        )
        let summary = try ImportService.importExternalRows([row], skippedNeutral: 0, defaultAccountId: bank.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.accountsCreated, 1, "新建 1 个对侧钱包账户")

        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        XCTAssertEqual(txn.type, .transfer)
        XCTAssertNotEqual(txn.type, .adjustment, "绝不写 adjustment 虚增净资产")
        XCTAssertEqual(txn.counterAccountId, bank.id, "钱进本行卡 → counterAccountId = 本行卡")
        XCTAssertNotEqual(txn.accountId, bank.id, "accountId 绝不等于本行卡（不自转自平衡为 0）")

        let wallet = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Account>()).first { $0.id == txn.accountId })
        XCTAssertTrue(wallet.name.contains("零钱"), "新建的是对侧零钱钱包账户：\(wallet.name)")
        XCTAssertEqual(wallet.openingBalanceMinor, 0)
        XCTAssertEqual(wallet.cachedBalanceMinor, -30_000, "对侧钱包账户扣减提现金额")
        XCTAssertEqual(bank.cachedBalanceMinor, 500_000 + 30_000, "本行卡余额增加提现金额")
    }

    func testTransferSwitchOffSkipsAllTransferRowsAndCountsSkippedNeutral() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let accountsBefore = try ctx.fetch(FetchDescriptor<Account>()).count
        let rows = [
            ImportService.ExternalBillRow(
                occurredAt: date(1), externalId: "T1", amountMinor: 1000, kind: nil, categoryHint: "提现",
                payee: nil, note: nil, accountRaw: "零钱",
                isBankTransfer: true, bankTransferIncoming: true, isTransferLike: true, transferCounterpartyHint: "零钱"
            ),
            ImportService.ExternalBillRow(
                occurredAt: date(1), externalId: "T2", amountMinor: 2000, kind: nil, categoryHint: "还款",
                payee: nil, note: nil, accountRaw: "现金",
                isBankTransfer: true, bankTransferIncoming: false, isTransferLike: true
            ),
            ImportService.ExternalBillRow(
                occurredAt: date(1), externalId: "N1", amountMinor: 888, kind: .expense, categoryHint: "餐饮",
                payee: "面馆", note: nil, accountRaw: "现金"
            )
        ]
        let summary = try ImportService.importExternalRows(
            rows, skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx,
            importTransfersAsTransfer: false
        )
        XCTAssertEqual(summary.inserted, 1, "只落普通消费 1 笔")
        XCTAssertEqual(summary.skippedNeutral, 2, "开关切到不导入后互转行计入 skippedNeutral")
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Account>()).count, accountsBefore, "跳过的互转不新建任何对侧账户")
    }

    func testWeChatPersonalTransferExpenseLandsInRenqingAndIncomeInTransferIncome() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        func wx(_ type: String, _ dir: WeChatXLSXImporter.Direction, _ id: String, _ payee: String) -> WeChatXLSXImporter.Record {
            WeChatXLSXImporter.Record(
                occurredAt: date(5), tradeType: type, counterparty: payee, product: "转账",
                direction: dir, amountMinor: 12_800, accountRaw: "零钱", status: "对方已收钱",
                externalId: id, merchantId: "", note: "/"
            )
        }
        let records = [
            wx("转账", .expense, "WX-P-T1", "张三虚构"),
            wx("转账", .income, "WX-P-T2", "李四虚构")
        ]
        let converted = ImportService.rows(fromWeChat: records)
        XCTAssertEqual(converted.skippedNeutral, 0)
        XCTAssertEqual(converted.rows[0].kind, .expense)
        XCTAssertEqual(converted.rows[0].categoryHint, "人情往来")
        XCTAssertFalse(converted.rows[0].isTransferLike)

        let summary = try ImportService.importExternalRows(converted.rows, skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 2)
        let txns = try ctx.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        let outTxn = try XCTUnwrap(txns.first { $0.type == .expense })
        let inTxn = try XCTUnwrap(txns.first { $0.type == .income })
        XCTAssertEqual(try categoryName(outTxn.categoryId, in: ctx), "人情往来")
        XCTAssertEqual(try categoryName(inTxn.categoryId, in: ctx), "转账收入")
        XCTAssertTrue(outTxn.amountMinor > 0 && inTxn.amountMinor > 0)
    }

    func testWeChatTopUpWalletFromBankCardAndWithdrawToBankCardBothTransfer() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let bankCard = Account(bookId: seed.bookId, name: "招商银行储蓄卡(0001)", type: .debit, openingBalanceMinor: 1_000_000)
        let wallet = Account(bookId: seed.bookId, name: "零钱", type: .ewallet, openingBalanceMinor: 50_000)
        ctx.insert(bankCard)
        ctx.insert(wallet)
        try ctx.save()

        // 零钱充值：支付方式银行卡出钱 → 零钱钱包进钱；零钱提现：零钱出钱 → 交易对方银行卡进钱
        let records = [
            WeChatXLSXImporter.Record(
                occurredAt: date(6, hour: 9), tradeType: "零钱充值", counterparty: "零钱", product: "充值",
                direction: .neutral, amountMinor: 20_000, accountRaw: "招商银行储蓄卡(0001)", status: "充值成功",
                externalId: "WX-CZ-1", merchantId: "", note: "/"
            ),
            WeChatXLSXImporter.Record(
                occurredAt: date(6, hour: 10), tradeType: "零钱提现", counterparty: "招商银行储蓄卡(0001)", product: "提现",
                direction: .neutral, amountMinor: 5_000, accountRaw: "零钱", status: "提现已到账",
                externalId: "WX-TX-1", merchantId: "", note: "/"
            )
        ]
        let converted = ImportService.rows(fromWeChat: records)
        XCTAssertEqual(converted.skippedNeutral, 0)
        let summary = try ImportService.importExternalRows(converted.rows, skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 2)
        XCTAssertEqual(summary.accountsCreated, 0, "银行卡与零钱钱包已存在，全部复用")

        // 银行卡净变动 = -20000（充值出）+ 5000（提现回） = -15000
        XCTAssertEqual(bankCard.cachedBalanceMinor, 1_000_000 - 15_000)
        // 零钱钱包净变动 = +20000（充值入）- 5000（提现出） = +15000
        XCTAssertEqual(wallet.cachedBalanceMinor, 50_000 + 15_000)
        let txns = try ctx.fetch(FetchDescriptor<Txn>())
        XCTAssertTrue(txns.allSatisfy { $0.type == .transfer && $0.counterAccountId != nil })
    }

    func testExternalIdHardDedupAndSoftSameDaySameAmountDefaultAllow() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let withId = ImportService.ExternalBillRow(
            occurredAt: date(7), externalId: "ORDER-ONLY-1", amountMinor: 3200, kind: .expense,
            categoryHint: "餐饮", payee: "测试咖啡", note: "拿铁", accountRaw: nil
        )
        _ = try ImportService.importExternalRows([withId], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        let secondWithId = try ImportService.importExternalRows([withId], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(secondWithId.inserted, 0)
        XCTAssertEqual(secondWithId.skippedDuplicate, 1)

        let noId = ImportService.ExternalBillRow(
            occurredAt: date(7, hour: 15), externalId: nil, amountMinor: 3200, kind: .expense,
            categoryHint: "餐饮", payee: "测试咖啡", note: "拿铁", accountRaw: nil
        )
        _ = try ImportService.importExternalRows([noId], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        let secondNoId = try ImportService.importExternalRows([noId], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(secondNoId.inserted, 1, "无 externalId 同日同额默认允许再次入库")
        XCTAssertEqual(secondNoId.skippedDuplicate, 0)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Txn>()).count, 3)
    }

    func testCookieUnifiedKeepsReimbursableCleanNoteAndCountsUnmatched() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let catsBefore = try ctx.fetch(FetchDescriptor<Ledger.Category>()).count

        let records = [
            CookieRecord(
                externalId: "CK-REIMB-1", occurredAt: date(8), isIncome: false,
                primaryCategory: "神秘外部分类XYZ", secondaryCategory: "二级未知",
                amountMinor: 4_500, note: "干净出差备注", accountName: nil, bookName: nil,
                tags: [], emoji: nil, needReimbursement: true
            ),
            CookieRecord(
                externalId: "CK-FOOD-1", occurredAt: date(8, hour: 13), isIncome: false,
                primaryCategory: "餐饮美食", secondaryCategory: "咖啡奶茶",
                amountMinor: 1_900, note: "生椰拿铁", accountName: nil, bookName: nil,
                tags: [], emoji: nil, needReimbursement: false
            )
        ]
        let summary = try ImportService.importCookie(
            records: records, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx
        )
        XCTAssertEqual(summary.inserted, 2)
        XCTAssertEqual(summary.categoriesCreated, 0)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Ledger.Category>()).count, catsBefore, "不新建外部乱名分类")
        XCTAssertGreaterThan(summary.unmatchedCategory, 0, "落「其他」笔数真实统计 > 0")

        let txns = try ctx.fetch(FetchDescriptor<Txn>())
        let reimb = try XCTUnwrap(txns.first { $0.externalId == "CK-REIMB-1" })
        XCTAssertTrue(reimb.isReimbursable, "Cookie needReimbursement 合流后必须保留")
        XCTAssertEqual(reimb.note, "干净出差备注", "不拼二级分类前缀")
        XCTAssertEqual(try categoryName(reimb.categoryId, in: ctx), "其他")

        let food = try XCTUnwrap(txns.first { $0.externalId == "CK-FOOD-1" })
        XCTAssertEqual(try categoryName(food.categoryId, in: ctx), "餐饮")
    }

    func testCategoryAndAccountOverrideFromPreviewWinOnWrite() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let daily = try XCTUnwrap((try ctx.fetch(FetchDescriptor<Ledger.Category>())).first { $0.name == "日用" })
        let otherAccount = Account(bookId: seed.bookId, name: "备用现金账户", type: .cash)
        ctx.insert(otherAccount)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(9), externalId: "OVR-1", amountMinor: 5_000, kind: .expense,
            categoryHint: "餐饮美食", payee: "瑞幸咖啡", note: "咖啡",
            accountRaw: nil, categoryIdOverride: daily.id, accountIdOverride: otherAccount.id
        )
        let summary = try ImportService.importExternalRows([row], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 1)
        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        XCTAssertEqual(txn.categoryId, daily.id, "预览手改分类优先于规则中枢预测")
        XCTAssertEqual(txn.accountId, otherAccount.id, "预览账户覆盖优先于默认账户")
        XCTAssertTrue(txn.isCategoryLocked)
    }

    func testUserConfirmedRuleFromRuleHubStoreAffectsImport() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let daily = try XCTUnwrap((try ctx.fetch(FetchDescriptor<Ledger.Category>())).first { $0.name == "日用" })
        _ = try RuleHubStore.rememberRule(
            context: ctx, keyword: "虚构特调铺", categoryId: daily.id, kind: .expense,
            bookId: seed.bookId, asUserConfirmed: true, save: true
        )

        let row = ImportService.ExternalBillRow(
            occurredAt: date(9), externalId: "RULE-HUB-1", amountMinor: 2_500, kind: .expense,
            categoryHint: "餐饮美食", payee: "虚构特调铺", note: "特调饮品", accountRaw: nil
        )
        let summary = try ImportService.importExternalRows([row], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx)
        XCTAssertEqual(summary.inserted, 1)
        XCTAssertEqual(summary.categoriesMatched, 1)
        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        XCTAssertEqual(txn.categoryId, daily.id, "导入必须吃 RuleHubStore 里的用户确认规则（覆盖内置餐饮词库）")
    }

    func testImportRowsDetailedAndUndoDetailedSkipsManuallyEdited() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let rows = (0..<3).map { idx in
            ImportService.ExternalBillRow(
                occurredAt: date(10 + idx), externalId: "UNDO-\(idx)", amountMinor: Int64(1000 + idx * 100),
                kind: .expense, categoryHint: "餐饮", payee: "店\(idx)", note: nil, accountRaw: nil
            )
        }
        let detailed = try ImportService.importRowsDetailed(
            rows, skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx
        )
        XCTAssertEqual(detailed.summary.inserted, 3)
        XCTAssertEqual(detailed.insertedTxns.count, 3)

        let defaults = UserDefaults(suiteName: "m3.import.undo.\(UUID().uuidString)")!
        let batch = ImportBatch(
            sourceName: "M3测试导入",
            txnIds: detailed.insertedTxns.map(\.id),
            snapshots: detailed.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) }
        )
        ImportBatchStore.record(batch, defaults: defaults)

        // 手工改其中一笔金额 → 撤销时这一笔应保留
        let editedId = detailed.insertedTxns[0].id
        if let target = detailed.insertedTxns.first(where: { $0.id == editedId }) {
            target.amountMinor = 9_999
            try ctx.save()
        }
        let accounts = try ctx.fetch(FetchDescriptor<Account>())
        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: ctx, accounts: accounts, defaults: defaults)
        XCTAssertEqual(outcome.revoked, 2, "快照未变的 2 笔被撤销进回收站")
        XCTAssertEqual(outcome.skippedEdited, 1, "手工改过的 1 笔被保留")
        let allTxns = try ctx.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(allTxns.filter { $0.deletedAt == nil }.count, 1)
        XCTAssertEqual(allTxns.filter { $0.deletedAt != nil }.count, 2, "撤销是软删进回收站可恢复")
    }

    func testCrossBookDefaultAccountRejectedForExternalRows() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let otherBook = Book(name: "别的账本")
        ctx.insert(otherBook)
        let foreignAccount = Account(bookId: otherBook.id, name: "外账本卡", type: .debit)
        ctx.insert(foreignAccount)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(1), externalId: "XBOOK-1", amountMinor: 1000, kind: .expense,
            categoryHint: "餐饮", payee: nil, note: nil, accountRaw: nil
        )
        XCTAssertThrowsError(try ImportService.importExternalRows(
            [row], skippedNeutral: 0, defaultAccountId: foreignAccount.id, bookId: seed.bookId, context: ctx
        )) { error in
            guard case ImportError.invalidDefaultAccount = error else {
                return XCTFail("应抛 invalidDefaultAccount，实际：\(error)")
            }
        }
        XCTAssertTrue(try ctx.fetch(FetchDescriptor<Txn>()).isEmpty)
    }

    func testStandardTemplateCSVGenerationAndParsing() throws {
        let csv = StandardTemplateCSVImporter.makeTemplateCSV()
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"), "模板带 UTF-8 BOM")
        XCTAssertTrue(csv.contains("时间,收支,一级分类,金额,备注,账户,交易单号"))
        let rows = try StandardTemplateCSVImporter.parse(text: csv)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].amountMinor, 3_550)
        XCTAssertEqual(rows[0].kind, .expense)
        XCTAssertEqual(rows[2].kind, .income)
        XCTAssertTrue(rows.allSatisfy { $0.amountMinor > 0 })

        // 带引号逗号备注与 CRLF 解析
        let custom = "\u{FEFF}时间,收支,一级分类,金额,备注,账户,交易单号\r\n2027-01-02 08:30:00,支出,餐饮,12.50,\"豆浆, 油条\",现金,\r\n"
        let customRows = try StandardTemplateCSVImporter.parse(text: custom)
        XCTAssertEqual(customRows.count, 1)
        XCTAssertEqual(customRows[0].note, "豆浆, 油条")
        XCTAssertNil(customRows[0].externalId)
    }

    func testCSVExportEscaperBlocksFormulasAndKeepsNegativeNumbers() {
        XCTAssertEqual(CSVExportEscaper.escapeField("=cmd"), "'=cmd")
        XCTAssertEqual(CSVExportEscaper.escapeField("+1+2"), "'+1+2")
        XCTAssertEqual(CSVExportEscaper.escapeField("@SUM(A1:A3)"), "'@SUM(A1:A3)")
        XCTAssertEqual(CSVExportEscaper.escapeField("-2+3"), "'-2+3")
        XCTAssertEqual(CSVExportEscaper.escapeField("  =1+1"), "'  =1+1")
        XCTAssertEqual(CSVExportEscaper.escapeField("-100.00"), "-100.00", "正常负数不加 ' 前缀")
        XCTAssertEqual(CSVExportEscaper.escapeField("-42"), "-42")
        XCTAssertEqual(CSVExportEscaper.escapeField("普通备注"), "普通备注")
        XCTAssertEqual(CSVExportEscaper.escapeField("打车, \"加班\""), "\"打车, \"\"加班\"\"\"")

        let formulaWithComma = CSVExportEscaper.escapeField("=HYPERLINK(\"http://example.com\",\"点我\")")
        XCTAssertTrue(formulaWithComma.hasPrefix("\"'"), "含逗号公式先加 ' 再包双引号")
    }

    func testClaimReportCSVEscapesFormulaTitles() throws {
        // 构造带公式开头标题的 ClaimMonthlyReport 直接验证 csv 字段转义
        let claimSummary = ClaimReportClaim(
            id: UUID(),
            title: "=1+1",
            count: 1,
            totalMinor: 1000,
            status: .submitted,
            submittedAt: date(1),
            reimbursedAt: nil
        )
        let report = ClaimMonthlyReport(
            monthKey: "2026-11",
            advanceCount: 1,
            advanceMinor: 1000,
            submittedMinor: 1000,
            receivedMinor: 0,
            outstandingMinor: 1000,
            categoryTotals: [],
            claims: [claimSummary],
            overdueItems: [],
            averageDays: nil
        )
        let csv = ClaimReportBuilder.csv(report)
        XCTAssertTrue(csv.contains("'=1+1"), "报销月报标题公式注入被拦截")
    }

    func testCrossBookCategoryOverrideIgnoredInUnifiedWrite() throws {
        let seed = try makeSeed()
        let ctx = seed.context
        let otherBook = Book(name: "外部隔离账本")
        ctx.insert(otherBook)
        let foreignCat = Ledger.Ledger.Category(bookId: otherBook.id, name: "外部专属分类", kind: .expense)
        ctx.insert(foreignCat)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: date(4), externalId: "CAT-X-1", amountMinor: 3_300, kind: .expense,
            categoryHint: "餐饮", payee: "面馆", note: nil, accountRaw: nil,
            categoryIdOverride: foreignCat.id
        )
        let summary = try ImportService.importExternalRows(
            [row], skippedNeutral: 0, defaultAccountId: seed.cash.id, bookId: seed.bookId, context: ctx
        )
        XCTAssertEqual(summary.inserted, 1)
        let txn = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Txn>()).first)
        let catId = try XCTUnwrap(txn.categoryId)
        let cat = try XCTUnwrap((try ctx.fetch(FetchDescriptor<Ledger.Category>())).first { $0.id == catId })
        XCTAssertEqual(cat.bookId, seed.bookId, "跨账本分类 override 被拦截，绝不挂其他账本分类")
        XCTAssertNotEqual(cat.id, foreignCat.id)
    }

    func testCookieExternalRowsHelperAbsAndReimbursableMapping() {
        let rec = CookieRecord(
            externalId: "CK-NEG", occurredAt: date(1), isIncome: false,
            primaryCategory: "餐饮", secondaryCategory: "午餐", amountMinor: -25_50,
            note: "工作餐", accountName: "现金", bookName: nil, tags: [], emoji: nil, needReimbursement: true
        )
        let rows = ImportService.externalRows(fromCookie: [rec])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].amountMinor, 2_550)
        XCTAssertEqual(rows[0].kind, .expense)
        XCTAssertTrue(rows[0].isReimbursable)
        XCTAssertEqual(rows[0].sourceCategoryDetail, "午餐")
    }

    func testAIExportBuilderCSVUsesFormulaEscaperOnNote() throws {
        let bookId = UUID()
        let account = Account(bookId: bookId, name: "测试现金", type: .cash)
        let cat = Ledger.Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let txn = Txn(
            bookId: bookId, type: .expense, amountMinor: 1_000, accountId: account.id,
            occurredAt: date(5), categoryId: cat.id, payee: "公式测试", note: "=SUM(1,2)", source: .imported
        )
        let input = AIExportBuilder.Input(
            accounts: [account], categories: [cat], transactions: [txn], claims: [],
            range: DateInterval(start: date(1), end: date(10)), redacted: false
        )
        let entries = try AIExportBuilder.packageEntries(input: input)
        let csvEntry = try XCTUnwrap(entries.first { $0.name == "03-transactions.csv" })
        let text = String(decoding: csvEntry.data, as: UTF8.self)
        XCTAssertTrue(text.contains("'=SUM"), "AIExportBuilder CSV 备注公式前缀已加 ' 防注入")
    }
}

// MARK: - 4. 预览纯函数模型测试

@MainActor
final class M3ImportPreviewModelTests: XCTestCase {

    private func makeCategories(bookId: UUID) -> [Ledger.Category] {
        [
            Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense, iconEmoji: "🍜", colorHex: "B4644A"),
            Ledger.Category(bookId: bookId, name: "日用", kind: .expense, iconEmoji: "🧻", colorHex: "7E8B54"),
            Ledger.Category(bookId: bookId, name: "其他", kind: .expense),
            Ledger.Category(bookId: bookId, name: "工资", kind: .income),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
    }

    private func row(
        id: String? = nil, amount: Int64, kind: CategoryKind?, hint: String,
        payee: String? = nil, note: String? = nil, dayOffset: Int = 0
    ) -> ImportService.ExternalBillRow {
        ImportService.ExternalBillRow(
            occurredAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(dayOffset) * 86_400),
            externalId: id, amountMinor: amount, kind: kind, categoryHint: hint,
            payee: payee, note: note, accountRaw: nil
        )
    }

    func testBuildItemsFlagsHardVsSoftDuplicatesAndFallbackOther() {
        let bookId = UUID()
        let cats = makeCategories(bookId: bookId)
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let existing = Txn(
            bookId: bookId, type: .expense, amountMinor: 2_000, accountId: UUID(),
            occurredAt: baseDate, payee: "已有店", note: nil
        )
        existing.externalId = "DUP-ID"

        let rows = [
            row(id: "DUP-ID", amount: 2000, kind: .expense, hint: "餐饮", payee: "已有店"),
            row(id: "NEW-1", amount: 2_000, kind: .expense, hint: "餐饮", payee: "同价另一杯"), // 同日同额跨源不同单号 → 软提示
            row(id: "NEW-2", amount: 3_500, kind: .expense, hint: "餐饮美食", payee: "瑞幸咖啡"), // 咖啡 → 餐饮
            row(id: "NEW-3", amount: 4_500, kind: .expense, hint: "神秘未知类", payee: "神秘物品XYZ") // 兜底其他
        ]
        let built = ImportPreviewItem.buildItems(
            from: rows, skippedNeutral: 2, source: "微信",
            accounts: [], categories: cats, existingTxns: [existing], ruleEntries: [],
            bookId: bookId, defaultAccountId: UUID(), matchByCardTail: true
        )
        XCTAssertEqual(built.items.count, 4)
        XCTAssertEqual(built.skippedNeutralCount, 2)

        XCTAssertTrue(built.items[0].isHardDuplicate)
        XCTAssertTrue(built.items[0].isSkipped, "硬重复默认跳过")
        XCTAssertFalse(built.items[0].isSoftDuplicate)

        XCTAssertTrue(built.items[1].isSoftDuplicate, "同日同额跨源给软提示")
        XCTAssertFalse(built.items[1].isHardDuplicate)
        XCTAssertFalse(built.items[1].isSkipped, "软提示默认不勾选跳过")

        XCTAssertEqual(built.items[2].predictedCategoryName, "餐饮")
        XCTAssertFalse(built.items[2].isFallbackOther)

        XCTAssertTrue(built.items[3].isFallbackOther, "规则中枢兜底其他如实标记 isFallbackOther")
        XCTAssertEqual(built.items[3].predictedCategoryName, "其他")
    }

    func testBuildItemsMatchByCardTailFalseForcesDefaultAccountOverride() {
        let bookId = UUID()
        let cats = makeCategories(bookId: bookId)
        let defaultId = UUID()
        let rows = [row(id: "A1", amount: 1000, kind: .expense, hint: "餐饮")]

        let off = ImportPreviewItem.buildItems(
            from: rows, skippedNeutral: 0, source: "银行",
            accounts: [], categories: cats, existingTxns: [], ruleEntries: [],
            bookId: bookId, defaultAccountId: defaultId, matchByCardTail: false
        )
        XCTAssertEqual(off.items[0].accountIdOverride, defaultId, "未开启尾号识别时所有行用默认账户")
        XCTAssertEqual(off.items[0].toExternalBillRow().accountIdOverride, defaultId)

        let on = ImportPreviewItem.buildItems(
            from: rows, skippedNeutral: 0, source: "银行",
            accounts: [], categories: cats, existingTxns: [], ruleEntries: [],
            bookId: bookId, defaultAccountId: defaultId, matchByCardTail: true
        )
        XCTAssertNil(on.items[0].accountIdOverride, "开启尾号识别时由写库层按卡提示/尾号匹配账户")
    }

    func testPreviewItemCategoryOverrideOnlyAppliedAfterManualEdit() {
        let bookId = UUID()
        let cats = makeCategories(bookId: bookId)
        let daily = cats.first { $0.name == "日用" }!
        let rows = [row(id: "P-1", amount: 2000, kind: .expense, hint: "餐饮", payee: "某店")]
        var item = ImportPreviewItem.buildItems(
            from: rows, skippedNeutral: 0, source: "微信",
            accounts: [], categories: cats, existingTxns: [], ruleEntries: [],
            bookId: bookId, defaultAccountId: UUID(), matchByCardTail: true
        ).items[0]

        XCTAssertNil(item.toExternalBillRow().categoryIdOverride, "未手改时不传 override，写库走规则中枢")
        item.predictedCategoryId = daily.id
        item.predictedCategoryName = daily.name
        item.isFallbackOther = false
        item.didEditCategory = true
        XCTAssertEqual(item.toExternalBillRow().categoryIdOverride, daily.id, "手改分类后 override 传给写库")
    }

    func testPreviewAndImportCountsStrictlyMatchAfterFilteringSkipsAndTransfers() throws {
        let container = ModelContainerFactory.preview()
        let ctx = container.mainContext
        let book = Book(name: "预览一致性账本")
        ctx.insert(book)
        let cash = Account(bookId: book.id, name: "现金", type: .cash)
        ctx.insert(cash)
        for cat in makeCategories(bookId: book.id) { ctx.insert(cat) }
        ctx.insert(Ledger.Category(bookId: book.id, name: "人情往来", kind: .expense))
        try ctx.save()

        let rows = [
            row(id: "PAY-1", amount: 1500, kind: .expense, hint: "餐饮"),
            row(id: "PAY-2", amount: 2500, kind: .expense, hint: "餐饮"),
            ImportService.ExternalBillRow(
                occurredAt: Date(timeIntervalSince1970: 1_800_000_000), externalId: "TRF-1", amountMinor: 8000,
                kind: nil, categoryHint: "零钱提现", payee: nil, note: nil, accountRaw: "零钱",
                bankTransferIncoming: true, isTransferLike: true, transferCounterpartyHint: "现金"
            )
        ]
        var built = ImportPreviewItem.buildItems(
            from: rows, skippedNeutral: 0, source: "微信",
            accounts: [], categories: (try ctx.fetch(FetchDescriptor<Ledger.Category>())),
            existingTxns: [], ruleEntries: [], bookId: book.id, defaultAccountId: cash.id, matchByCardTail: true
        )
        XCTAssertEqual(built.items.count, 3)
        // 用户勾选跳过第 2 笔消费；互转开关保持 true 记为转账
        built.items[1].isSkipped = true
        let selectedRows = built.items.filter { !$0.isSkipped && !$0.isHardDuplicate }.map { $0.toExternalBillRow() }
        XCTAssertEqual(selectedRows.count, 2)

        let summary = try ImportService.importExternalRows(
            selectedRows, skippedNeutral: 0, defaultAccountId: cash.id, bookId: book.id, context: ctx
        )
        XCTAssertEqual(summary.inserted, selectedRows.count, "预览勾选笔数与实际落库笔数严格一致")
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }.count, 2)
    }

    func testBuildItemsRespectsPreexistingCategoryIdOverride() {
        let bookId = UUID()
        let cats = makeCategories(bookId: bookId)
        let daily = cats.first { $0.name == "日用" }!
        let preRow = ImportService.ExternalBillRow(
            occurredAt: Date(timeIntervalSince1970: 1_800_000_000), externalId: "PRE-OVR",
            amountMinor: 1_800, kind: .expense, categoryHint: "餐饮美食", payee: "咖啡馆",
            note: nil, accountRaw: nil, categoryIdOverride: daily.id
        )
        let built = ImportPreviewItem.buildItems(
            from: [preRow], skippedNeutral: 0, source: "测试",
            accounts: [], categories: cats, existingTxns: [], ruleEntries: [],
            bookId: bookId, defaultAccountId: UUID(), matchByCardTail: true
        )
        XCTAssertEqual(built.items.first?.predictedCategoryId, daily.id)
        XCTAssertEqual(built.items.first?.predictedCategoryName, "日用")
        XCTAssertEqual(built.items.first?.toExternalBillRow().categoryIdOverride, daily.id)
    }

    func testImportPreviewSeedDefaultsLandOnStep2ForLegacy4ArgInit() {
        let seed = ImportPreviewSeed(rows: [], sourceName: "微信", batches: [], fileName: "demo.xlsx")
        XCTAssertEqual(seed.initialStep, 2, "旧 4 参构造默认落在第 2 步预览页")
        XCTAssertFalse(seed.previewSelectionMode)
        XCTAssertEqual(seed.previewSourceRaw, "wechat")
        XCTAssertEqual(ImportSourceChoice.from(name: seed.previewSourceRaw), .wechat)
        XCTAssertEqual(ImportSourceChoice.from(name: "建设银行"), .ccb)
        XCTAssertEqual(ImportSourceChoice.from(name: "招商银行 PDF"), .cmb)
        XCTAssertEqual(ImportSourceChoice.from(name: "Cookie 记账"), .cookie)
        XCTAssertEqual(ImportSourceChoice.allCases.count, 6)
    }
}
