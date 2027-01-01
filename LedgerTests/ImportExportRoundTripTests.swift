import XCTest
import Foundation
import SwiftData
@testable import Ledger

/// 「导入 → 导出」闭环契约。
///
/// 单测分别覆盖导入和导出时，两边各自都能过，但合起来仍可能错位：
/// 导出多一列、金额被千分位拆开、分类名在导入时被改写……
/// 这里用同一批 Cookie CSV 走完「解析 → 落库 → 打包导出」，逐字段比对。
final class ImportExportRoundTripTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!

    /// Cookie 导出样本：第 1 行标题、第 2 行表头、之后是数据。
    /// 大额金额故意带千分位（`"¥1,234.56"`），因为真实导出的金额就是带逗号的。
    private let csv = """
    Cookie账单(全部)
    时间,收支,一级分类,二级分类,金额,币种,备注,卡包,账本,标签,其他
    2026-11-24 10:40:22,支出,餐饮,午饭,"¥1,234.56",CNY,和同事吃饭,现金,,,eyJpZCI6InJ0LTEifQ==
    2026-11-23 08:10:00,支出,交通,,¥6.00,CNY,"打车, 加班",现金,,,eyJpZCI6InJ0LTIifQ==
    2026-11-20 09:00:00,收入,工资,,"¥2,000.00",CNY,十一月工资,储蓄卡,,,eyJpZCI6InJ0LTMifQ==
    2026-11-24 10:40:22,支出,餐饮,午饭,"¥1,234.56",CNY,和同事吃饭,现金,,,eyJpZCI6InJ0LTEifQ==
    """

    private var november: DateInterval {
        var start = DateComponents()
        start.year = 2026
        start.month = 11
        start.day = 1
        var end = DateComponents()
        end.year = 2026
        end.month = 12
        end.day = 1
        let calendar = AppCalendar.gregorian
        return DateInterval(
            start: calendar.date(from: start)!,
            end: calendar.date(from: end)!
        )
    }

    @MainActor
    private func importOnce() throws -> (Account, ImportSummary) {
        container = ModelContainerFactory.preview()
        context = container.mainContext

        let book = Book(name: "日常")
        context.insert(book)
        let account = Account(bookId: book.id, name: "现金", type: .cash)
        context.insert(account)
        // v14 口径：预置已有分类池，导入只映射到已有 v14 分类、不新建外部分类
        context.insert(Category(bookId: book.id, name: "餐饮", kind: .expense))
        context.insert(Category(bookId: book.id, name: "交通出行", kind: .expense))
        context.insert(Category(bookId: book.id, name: "工资", kind: .income))
        try context.save()

        let records = try CookieCSVImporter.parse(text: csv)
        let summary = try ImportService.importCookie(
            records: records,
            defaultAccountId: account.id,
            bookId: book.id,
            context: context
        )
        return (account, summary)
    }

    @MainActor
    func testImportSummaryCountsDuplicatesAndCreatedObjects() throws {
        let (_, summary) = try importOnce()

        XCTAssertEqual(summary.inserted, 3, "3 条有效行应全部落库")
        XCTAssertEqual(summary.skippedDuplicate, 1, "重复 externalId 必须跳过而不是重复插入")
        XCTAssertEqual(summary.categoriesCreated, 0, "合流后统一走规则中枢映射已有 v14 分类，不再新建外部分类")
        XCTAssertEqual(summary.accountsCreated, 1, "「储蓄卡」账户按名字新建")
        XCTAssertEqual(summary.skippedInvalid, 0)
    }

    @MainActor
    func testReimportingSameFileInsertsNothing() throws {
        _ = try importOnce()
        let records = try CookieCSVImporter.parse(text: csv)
        let account = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Account>()).first { $0.name == "现金" }
        )
        let bookId = account.bookId

        let second = try ImportService.importCookie(
            records: records,
            defaultAccountId: account.id,
            bookId: bookId,
            context: context
        )

        XCTAssertEqual(second.inserted, 0, "同一份文件再导一次不能产生新流水")
        XCTAssertEqual(second.skippedDuplicate, 4, "文件里 4 行（含 1 行重复）全部已知")
    }

    @MainActor
    func testExportedRowsMatchImportedAmountsAndCategories() throws {
        let (account, _) = try importOnce()
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let txns = try context.fetch(FetchDescriptor<Txn>())

        let input = AIExportBuilder.Input(
            accounts: accounts,
            categories: categories,
            transactions: txns,
            claims: [],
            range: november,
            redacted: false
        )
        let entries = try AIExportBuilder.packageEntries(input: input)
        let csvEntry = try XCTUnwrap(entries.first { $0.name == "03-transactions.csv" })
        let text = String(decoding: csvEntry.data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)

        XCTAssertEqual(lines.count, 4, "表头 + 3 条流水")
        XCTAssertTrue(lines[0].hasPrefix("日期,时间,类型,金额,币种,账户,分类,备注"), lines[0])

        let rows = lines.dropFirst().map { CookieCSVImporter.splitFields($0) }
        XCTAssertEqual(rows.map { $0[3] }, ["1234.56", "6.00", "2000.00"], "金额必须是纯数字，不能带千分位")
        XCTAssertEqual(rows.map { $0[2] }, ["支出", "支出", "收入"])
        XCTAssertEqual(rows.map { $0[6] }, ["餐饮", "交通出行", "工资"], "分类名要落在映射后的 v14 分类")
        XCTAssertEqual(rows[0][0], "2026-11-24")
        XCTAssertEqual(rows[0][1], "10:40")
        XCTAssertEqual(rows[0][7], "和同事吃饭")
        XCTAssertEqual(rows[1][7], "打车, 加班", "备注里的逗号必须靠引号保住，不能被拆列")
        XCTAssertTrue(text.contains("\"打车, 加班\""), "含逗号的备注必须被引号包裹")
        XCTAssertEqual(rows[2][5], "储蓄卡", "导出要显示导入时新建的账户名")
        XCTAssertFalse(text.contains("1,234.56"), "导出金额绝不能带千分位")

        // 金额总和和库里一致，防止「行数对、金额错」
        let exported = rows.compactMap { row -> Int64? in
            guard let cents = Money.parse(row[3]) else { return nil }
            return cents
        }
        XCTAssertEqual(exported.count, 3)
        XCTAssertEqual(exported.reduce(0, +), 123_456 + 600 + 200_000)
    }

    @MainActor
    func testExportedAccountColumnFallbackIsNeverRawInternalID() throws {
        let (account, _) = try importOnce()
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let txns = try context.fetch(FetchDescriptor<Txn>())

        let input = AIExportBuilder.Input(
            accounts: accounts,
            categories: categories,
            transactions: txns,
            claims: [],
            range: november,
            redacted: false
        )
        let entries = try AIExportBuilder.packageEntries(input: input)
        let csvEntry = try XCTUnwrap(entries.first { $0.name == "03-transactions.csv" })
        let text = String(decoding: csvEntry.data, as: UTF8.self)

        XCTAssertFalse(text.contains(account.id.uuidString), "账户列不能退化成 UUID")
        XCTAssertFalse(text.contains("未分类"), "分类在库里存在，导出不该回落成「未分类」")
        XCTAssertTrue(text.contains("现金"), "默认账户名要出现在导出里")
    }
}
