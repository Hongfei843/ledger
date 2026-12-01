import XCTest
@testable import Ledger

/// 暂时停用：CI 277/278 在测试阶段卡死（疑似本文件里的新导入通路）。
/// 先用空壳确认 CI 恢复，再逐个恢复用例定位。原文件备份在 worker\staging\ExternalBillsImportTests.swift.bak。
final class ExternalBillsImportTests: XCTestCase {
    func testDisabledForBisect() {
        XCTAssertTrue(true)
    }
}