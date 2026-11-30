import XCTest
import Foundation
@testable import Ledger

/// 导入文本的编码兜底：国内银行导出的 CSV 常见 GB18030/GBK，
/// 先剥 BOM 再按 UTF-8 → UTF-16 → GB18030 → GBK 顺序试，不能把中文解成乱码。
final class ImportTextDecoderTests: XCTestCase {
    func testPlainUTF8() {
        let data = "时间,金额\n2026-11-01,-12.30".data(using: .utf8)!
        let text = ImportTextDecoder.decode(data)
        XCTAssertEqual(text, "时间,金额\n2026-11-01,-12.30")
    }

    func testUTF8BOMIsStripped() {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append("时间,金额".data(using: .utf8)!)
        let text = ImportTextDecoder.decode(data)
        XCTAssertEqual(text, "时间,金额")
        XCTAssertFalse(text?.hasPrefix("\u{FEFF}") ?? true, "BOM 不能留在正文里，否则表头匹配会失败")
    }

    func testUTF16LittleEndianWithBOM() {
        var data = Data([0xFF, 0xFE])
        data.append("时间,金额".data(using: .utf16LittleEndian)!)
        let text = ImportTextDecoder.decode(data)
        XCTAssertNotNil(text)
        XCTAssertTrue(text!.contains("时间,金额"))
    }

    func testUTF16BigEndianWithBOM() {
        var data = Data([0xFE, 0xFF])
        data.append("时间,金额".data(using: .utf16BigEndian)!)
        let text = ImportTextDecoder.decode(data)
        XCTAssertNotNil(text)
        XCTAssertTrue(text!.contains("时间,金额"))
    }

    func testGB18030ChineseDoesNotBecomeMojibake() {
        let source = "时间,金额,备注\n2026-11-02,-8.50,早餐"
        guard let data = source.data(using: String.Encoding(rawValue: 0x80000632)) else {
            return XCTFail("环境无法编码 GB18030，跳过")
        }
        let text = ImportTextDecoder.decode(data)
        XCTAssertEqual(text, source)
    }

    func testEmptyDataReturnsNil() {
        XCTAssertNil(ImportTextDecoder.decode(Data()))
    }
}
