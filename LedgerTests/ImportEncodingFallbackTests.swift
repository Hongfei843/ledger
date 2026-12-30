import XCTest
@testable import Ledger

/// 编码降级链（DEF-15）：UTF-8 / UTF-16 BOM / GB18030 / Big5 常量可用且旧路径不回退。
final class ImportEncodingFallbackTests: XCTestCase {
    func testUtf8AndUtf16BomStillDecode() {
        let text = "交易日期,金额\n2026-12-01,29.52"
        XCTAssertEqual(ImportTextDecoder.decode(Data(text.utf8)), text)
        XCTAssertEqual(ImportTextDecoder.decode("﻿".data(using: .utf8)! + Data(text.utf8)), text)
        XCTAssertEqual(ImportTextDecoder.decode(Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!), text)
        XCTAssertNil(ImportTextDecoder.decode(Data()))
    }

    func testBig5EncodingConstantIsReachableAsLastFallback() {
        // Big5 字节序列（「交易日期,金額」）；kCFStringEncodingBig5 = 0x0A03。
        let bytes: [UInt8] = [165, 230, 169, 246, 164, 233, 180, 193, 44, 170, 247, 195, 66]
        let big5 = String.Encoding(rawValue: 0x80000A03)
        XCTAssertEqual(String(data: Data(bytes), encoding: big5), "交易日期,金額")
        // 兜底链对这些字节必须返回非空文本（GB18030 或 Big5 命中），不返回 nil。
        XCTAssertNotNil(ImportTextDecoder.decode(Data(bytes)))
    }
}
