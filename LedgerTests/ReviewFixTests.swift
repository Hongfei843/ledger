import XCTest
import SwiftUI
import SwiftData
@testable import Ledger

/// 1.1 收口回归测试：把本轮修过的口径/数据/设计系统关键不变量钉住。
@MainActor
final class ReviewFixTests: XCTestCase {

    private let bookId = UUID()

    private func resolved(_ color: Color, style: UIUserInterfaceStyle = .light) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private func assertColor(_ actual: Color, _ expected: Color, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            resolved(actual).isEqual(resolved(expected)),
            "颜色不一致",
            file: file,
            line: line
        )
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = h
        comps.minute = 0
        return AppCalendar.gregorian.date(from: comps) ?? Date()
    }

    // MARK: - 月报环比颜色语义（P1-05）

    func testMonthlyChangeStyleExpenseUpIsBadRed() {
        let style = MonthlyReportView.changeStyle(change: 12, isExpense: true)
        XCTAssertFalse(style.isGood, "支出上涨不是好事")
        assertColor(style.tint, Theme.danger)
    }

    func testMonthlyChangeStyleExpenseDownIsGoodGreen() {
        let style = MonthlyReportView.changeStyle(change: -8, isExpense: true)
        XCTAssertTrue(style.isGood, "支出下降是好事")
        assertColor(style.tint, Theme.income)
    }

    func testMonthlyChangeStyleIncomeUpIsGoodGreen() {
        let style = MonthlyReportView.changeStyle(change: 9, isExpense: false)
        XCTAssertTrue(style.isGood, "收入上涨是好事")
        assertColor(style.tint, Theme.income)
    }

    func testMonthlyChangeStyleIncomeDownIsBadRed() {
        let style = MonthlyReportView.changeStyle(change: -4, isExpense: false)
        XCTAssertFalse(style.isGood, "收入下降不是好事")
        assertColor(style.tint, Theme.danger)
    }

    func testMonthlyChangeStyleZeroIsNeutral() {
        for isExpense in [true, false] {
            let style = MonthlyReportView.changeStyle(change: 0, isExpense: isExpense)
            XCTAssertTrue(style.isGood)
            assertColor(style.tint, Theme.textSecondary)
        }
    }

    // MARK: - 导入批次字段快照撤销（P2-15）

    func testTxnSnapshotMatchesIdenticalFields() {
        let txn = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 1200,
            accountId: UUID(),
            occurredAt: date(2026, 12, 10, 9),
            categoryId: UUID(),
            payee: "店A",
            note: "午饭"
        )
        let snapshot = ImportBatch.TxnSnapshot(txn: txn)
        XCTAssertTrue(snapshot.matches(txn))
        txn.amountMinor = 1250
        XCTAssertFalse(snapshot.matches(txn), "金额改动后不应再匹配快照")
    }

    func testImportBatchUndoDetailedSkipsEditedEvenWithinTwoSeconds() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let account = Account(bookId: bookId, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        let category = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        context.insert(account)
        context.insert(category)

        let importedAt = date(2026, 12, 10, 9)
        let t1 = Txn(
            bookId: bookId, type: .expense, amountMinor: 1200, accountId: account.id,
            occurredAt: importedAt, categoryId: category.id, payee: "店A", note: nil
        )
        let t2 = Txn(
            bookId: bookId, type: .expense, amountMinor: 1800, accountId: account.id,
            occurredAt: importedAt, categoryId: category.id, payee: "店B", note: nil
        )
        t1.createdAt = importedAt
        t1.updatedAt = importedAt
        t2.createdAt = importedAt
        t2.updatedAt = importedAt
        context.insert(t1)
        context.insert(t2)
        XCTAssertTrue(PersistenceGuard.save(context, "测试流水"))

        let snapshots = [ImportBatch.TxnSnapshot(txn: t1), ImportBatch.TxnSnapshot(txn: t2)]
        // 关键：在导入后 2 秒内改一笔、且不改 updatedAt——旧的时间戳代理会误删，字段快照必须拦住。
        t2.amountMinor = 2500
        XCTAssertTrue(PersistenceGuard.save(context, "编辑流水"))

        let suite = "review.fix.batch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let batch = ImportBatch(
            createdAt: importedAt,
            sourceName: "测试导入",
            txnIds: [t1.id, t2.id],
            snapshots: snapshots
        )
        ImportBatchStore.record(batch, defaults: defaults)

        let accounts = try context.fetch(FetchDescriptor<Account>())
        let outcome = ImportBatchStore.undoDetailed(
            batchId: batch.id,
            context: context,
            accounts: accounts,
            defaults: defaults,
            now: importedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(outcome.revoked, 1, "只撤销未被改动的 t1")
        XCTAssertEqual(outcome.skippedEdited, 1, "被手工改过金额的 t2 必须保留并计数")
        XCTAssertNotNil(t1.deletedAt)
        XCTAssertNil(t2.deletedAt)
        XCTAssertEqual(t2.amountMinor, 2500)
        XCTAssertNotNil(
            ImportBatchStore.load(defaults: defaults, now: importedAt.addingTimeInterval(60))
                .first { $0.id == batch.id }?.revokedAt
        )
    }

    func testImportBatchUndoLegacyWithoutSnapshotStillUsesTimeWindow() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let account = Account(bookId: bookId, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        context.insert(account)
        let importedAt = date(2026, 12, 10, 9)
        let t1 = Txn(
            bookId: bookId, type: .expense, amountMinor: 1200, accountId: account.id,
            occurredAt: importedAt, payee: "店A", note: nil
        )
        t1.updatedAt = importedAt
        context.insert(t1)
        XCTAssertTrue(PersistenceGuard.save(context, "测试流水"))

        let suite = "review.fix.legacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let batch = ImportBatch(
            createdAt: importedAt.addingTimeInterval(1),
            sourceName: "旧批次",
            txnIds: [t1.id]
        )
        ImportBatchStore.record(batch, defaults: defaults)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let outcome = ImportBatchStore.undoDetailed(
            batchId: batch.id, context: context, accounts: accounts, defaults: defaults,
            now: importedAt.addingTimeInterval(30)
        )
        XCTAssertEqual(outcome.revoked, 1)
        XCTAssertEqual(outcome.skippedEdited, 0)
        XCTAssertNotNil(t1.deletedAt)
    }

    // MARK: - 主题色板与回退（P2-04 / P3-02）

    func testChartPaletteAdjacentBrightnessSeparatedInBothModes() {
        let palette = Theme.chartPalette(8)
        XCTAssertEqual(palette.count, 8)
        for style in [UIUserInterfaceStyle.light, .dark] {
            var brightness: [CGFloat] = []
            for color in palette {
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if resolved(color, style: style).getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
                    brightness.append(b)
                }
            }
            XCTAssertEqual(brightness.count, 8)
            for index in 1..<brightness.count {
                let hi = max(brightness[index], brightness[index - 1])
                let lo = min(brightness[index], brightness[index - 1])
                XCTAssertGreaterThanOrEqual(lo, 0.01)
                XCTAssertGreaterThanOrEqual(hi / lo, 1.15, "相邻色片亮度差不足 15%")
            }
        }
    }

    func testInvalidHexFallsBackToDefaultAccent() {
        let fallback = UIColor(hexString: Theme.defaultAccentHex)
        let invalid = UIColor(hexString: "不是十六进制")
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        fallback.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        invalid.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        XCTAssertEqual(r1, r2, accuracy: 0.001)
        XCTAssertEqual(g1, g2, accuracy: 0.001)
        XCTAssertEqual(b1, b2, accuracy: 0.001)
    }
}