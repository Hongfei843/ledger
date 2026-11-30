import XCTest
@testable import Ledger

/// Cookie CSV 导入器的脏数据夹具：内容由本机小模型生成，逐字段按任务书断言后才固化在这里。
/// 覆盖六件事：引号里的逗号、引号里的转义引号、同 id 重复、转账跳过、¥ 前缀与角分换算、emoji 码点解码。
/// CSV 原文以 base64 存放，避免 Swift 多行字符串和 CSV 的三引号打架；改夹具请重新生成 base64 而不是手改。
final class CookieCSVEdgeFixtureTests: XCTestCase {
    private var csv: String {
        let base64 = """
Q29va2ll6LSm5Y2VKOWFqOmDqCkK5pe26Ze0LOaUtuaUryzkuIDnuqfliIbnsbss5LqM57qn5YiG57G7LOmHkeminSzluIHn
p40s5aSH5rOoLOWNoeWMhSzotKbmnKws5qCH562+LOWFtuS7lgoyMDI2LTExLTI4IDEwOjAwOjAwLOaUr+WHuizppJDppa4s
5Y2I6aSQLMKlMTIwLjAwLENOWSwi55uS6aWtLOWKoOi+oyIs5L+h55So5Y2hLOaXpeW4uCzliqDnj60sZXlKcFpDSTZJbU10
TVNJc0ltWnBjbk4wVkhsd1pVVnRiMnBwSWpvaWRURkdNelUwSWl3aWJtVmxaRkpsYVcxaWRYSnpaVzFsYm5RaU9tWmhiSE5s
ZlE9PQoyMDI2LTExLTE1IDA5OjAwOjAwLOaUr+WHuizkuqTpgJos5Zyw6ZOBLMKlNi4wMCxDTlksIuS7luivtCIi5aW96LS1
IiIiLOWCqOiThOWNoSzml6XluLgsLGV5SnBaQ0k2SW1NdE1pSXNJbVpwY25OMFZIbHdaVVZ0YjJwcElqb2lkVEZHTmpnMUlp
d2libVZsWkZKbGFXMWlkWEp6WlcxbGJuUWlPbVpoYkhObGZRPT0KMjAyNi0xMS0wMSAxMjowMDowMCzmlLblhaUs6LSt54mp
LOmAgOasvizCpTUwMDAuMDAsQ05ZLCzlgqjok4TljaEs5pel5bi4LCxleUpwWkNJNkltTXRNeUlzSW1acGNuTjBWSGx3WlVW
dGIycHBJam9pZFRGR05FSTFJaXdpYm1WbFpGSmxhVzFpZFhKelpXMWxiblFpT21aaGJITmxmUT09CjIwMjYtMTAtMjAgMTg6
MDA6MDAs5pSv5Ye6LOWxheS9jyzmiL/np58swqUyNTAwLjAwLENOWSwxMOaciOaIv+ennyzkv6HnlKjljaEs5pel5bi4LOaI
v+ennyxleUpwWkNJNkltTXROQ0lzSW1acGNuTjBWSGx3WlVWdGIycHBJam9pZFRGR00wVXdJaXdpYm1WbFpGSmxhVzFpZFhK
elpXMWxiblFpT21aaGJITmxmUT09CjIwMjYtMTAtMTAgMTQ6MDA6MDAs5pSv5Ye6LOmkkOmlrizpm7bpo58swqU4OC41MCxD
TlksLOeOsOmHkSzml6XluLgsLGV5SnBaQ0k2SW1NdFpIVndMVEVpTENKbWFYSnpkRlI1Y0dWRmJXOXFhU0k2SW5VeFJqTTJR
U0lzSW01bFpXUlNaV2x0WW5WeWMyVnRaVzUwSWpwMGNuVmxmUT09CjIwMjYtMDktMjUgMjA6MDA6MDAs6L2s6LSmLOmkkOml
rizovaznu5nlrqTlj4sswqUxMDAwLjAwLENOWSxBQemkkOi0uSzlgqjok4TljaEs5pel5bi4LCxleUpwWkNJNkltTXROaUlz
SW1acGNuTjBWSGx3WlVWdGIycHBJam9pZFRGR05FSXdJaXdpYm1WbFpGSmxhVzFpZFhKelpXMWxiblFpT21aaGJITmxmUT09
CjIwMjYtMDktMTUgMTE6MDA6MDAs5pSv5Ye6LOS6pOmAmizlhazkuqQswqU2LjAwLENOWSws5YKo6JOE5Y2hLOaXpeW4uCws
ZXlKcFpDSTZJbU10WkhWd0xURWlMQ0ptYVhKemRGUjVjR1ZGYlc5cWFTSTZJblV4UmpZNFF5SXNJbTVsWldSU1pXbHRZblZ5
YzJWdFpXNTBJanBtWVd4elpYMD0KMjAyNi0wOS0wMSAwODowMDowMCzmlLblhaUs6LSt54mpLOWFvOiBjCzCpTIwMC4wMCxD
Tlks5ZGo5pyr5YW86IGMLOWCqOiThOWNoSzml6XluLgs5YW86IGMLGV5SnBaQ0k2SW1NdE9DSXNJbVpwY25OMFZIbHdaVVZ0
YjJwcElqb2lkVEZHTkVKRElpd2libVZsWkZKbGFXMWlkWEp6WlcxbGJuUWlPbVpoYkhObGZRPT0=
"""
        return String(data: Data(base64Encoded: base64, options: [.ignoreUnknownCharacters])!, encoding: .utf8)!
    }

    private func records() throws -> [CookieRecord] {
        try CookieCSVImporter.parse(text: csv)
    }

    /// 转账行不能静默变成支出：8 行里 1 行转账被跳过，剩 7 条。
    func testSkipsTransferRow() throws {
        let parsed = try records()
        XCTAssertEqual(parsed.count, 7)
        XCTAssertFalse(parsed.contains { $0.secondaryCategory == "转给室友" })
        XCTAssertEqual(parsed.filter { $0.isIncome }.count, 2)
    }

    /// 引号包住的备注里的逗号必须留着，不能被 CSV 切分吃掉。
    func testQuotedCommaInsideNote() throws {
        let parsed = try records()
        let lunch = try XCTUnwrap(parsed.first { $0.note == "盒饭,加辣" })
        XCTAssertEqual(lunch.amountMinor, 12000)
        XCTAssertEqual(lunch.primaryCategory, "餐饮")
        XCTAssertEqual(lunch.secondaryCategory, "午餐")
        XCTAssertEqual(lunch.accountName, "信用卡")
        XCTAssertEqual(lunch.bookName, "日常")
        XCTAssertEqual(lunch.tags, ["加班"])
    }

    /// 备注里的英文双引号是写成 "" 转义的，解析回来要还原成一个引号。
    func testEscapedQuoteInsideNote() throws {
        let parsed = try records()
        let record = try XCTUnwrap(parsed.first { $0.externalId == "c-2" })
        XCTAssertEqual(record.note, "他说\"好贵\"")
        XCTAssertEqual(record.amountMinor, 600)
    }

    /// 去重是导入层的事，解析层必须把重复 id 原样交上去，不能自己吞掉。
    func testDuplicateExternalIdSurvivesParsing() throws {
        let parsed = try records()
        let ids = parsed.compactMap(\.externalId)
        XCTAssertEqual(ids.count, 7)
        XCTAssertEqual(ids.filter { $0 == "c-dup-1" }.count, 2)
        XCTAssertEqual(Set(ids).count, 6)
    }

    /// ¥ 前缀要剥掉换成 Int64 分；金额不能出现负数或 Double。
    func testCurrencyPrefixAndMinorUnits() throws {
        let parsed = try records()
        let amounts = Set(parsed.map { $0.amountMinor })
        XCTAssertTrue(amounts.contains(12000))
        XCTAssertTrue(amounts.contains(600))
        XCTAssertTrue(amounts.contains(250_000))
        XCTAssertEqual(parsed.first { $0.amountMinor == 250_000 }?.secondaryCategory, "房租")
        XCTAssertTrue(parsed.allSatisfy { $0.amountMinor > 0 })
    }

    /// base64 里的 needReimbursement 只该命中一条，别把整列都标成待报销。
    func testReimbursementFlag() throws {
        let parsed = try records()
        let flagged = parsed.filter { $0.needReimbursement }
        XCTAssertEqual(flagged.count, 1)
        XCTAssertEqual(flagged.first?.externalId, "c-dup-1")
    }

    /// emoji 存的是 u1F354 这种码点，解码后应还原成单个 emoji 字符。
    func testEmojiCodePointDecoding() throws {
        let parsed = try records()
        let lunch = try XCTUnwrap(parsed.first { $0.amountMinor == 12000 })
        XCTAssertEqual(lunch.emoji, "🍔")
    }

    /// 时间带秒，按本地时区解析，且整体降序（夹具就是这么排的）。
    func testTimestampsParseAndStayDescending() throws {
        let parsed = try records()
        let dates = parsed.map { $0.occurredAt }
        XCTAssertEqual(dates, dates.sorted(by: >))
    }
}
