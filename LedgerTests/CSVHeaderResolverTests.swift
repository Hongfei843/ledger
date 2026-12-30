import XCTest
@testable import Ledger

/// 两轮精确表头 + usedCols 防复用 + 余额列黑名单（DEF-15）。
final class CSVHeaderResolverTests: XCTestCase {
    func testExactPassWinsAndBalanceCannotStealAmountColumn() {
        let header = ["序号", "摘要", "币别", "钞汇", "交易日期", "交易金额", "账户余额", "交易地点/附言", "对方账号与户名"]
        let map = CSVHeaderResolver.resolve(header)
        XCTAssertEqual(map.date, 4)
        XCTAssertEqual(map.amount, 5)
        XCTAssertEqual(map.balance, 6)
        XCTAssertEqual(map.summary, 1)
        XCTAssertEqual(map.note, 7)
        XCTAssertEqual(map.payee, 8)
        XCTAssertEqual(map.account, -1, "对方账号与户名已被 payee 占用，不复用")
    }

    func testContainsPassResolvesSecondRoundWithoutReusingColumns() {
        let header = ["交易时间(北京时间)", "收入/支出金额(元)", "交易后余额", "对方户名", "备注说明"]
        let map = CSVHeaderResolver.resolve(header)
        XCTAssertEqual(map.date, 0)
        XCTAssertEqual(map.amount, 1)
        XCTAssertEqual(map.balance, 2)
        XCTAssertEqual(map.payee, 3)
        XCTAssertEqual(map.note, 4)
        // 四个字段占用四个不同列，没有复用。
        XCTAssertEqual(Set([map.date, map.amount, map.balance, map.payee, map.note]).count, 5)
    }

    func testAmountBlacklistRejectsBalanceOnlyHeader() {
        let header = ["日期", "账户余额", "可用额度"]
        let map = CSVHeaderResolver.resolve(header)
        XCTAssertEqual(map.date, 0)
        XCTAssertEqual(map.amount, -1)
        XCTAssertTrue(map.balance >= 0)
    }

    func testIgnoresColumnsBeyondLimitAndLongTitles() {
        let header = ["日期", "金额"] + Array(repeating: "超长标题超长标题超长标题超长标题", count: 20)
        let map = CSVHeaderResolver.resolve(header, maxColumns: 12, maxTitleLength: 12)
        XCTAssertEqual(map.date, 0)
        XCTAssertEqual(map.amount, 1)
    }
}
