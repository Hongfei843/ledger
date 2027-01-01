import XCTest
import SwiftData
@testable import Ledger

final class ImportDuplicateDetectorTests: XCTestCase {

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = h
        comps.minute = 0
        return AppCalendar.gregorian.date(from: comps) ?? Date()
    }

    private func txn(
        externalId: String? = nil,
        amount: Int64,
        payee: String?,
        at: Date,
        type: TxnType = .expense,
        deleted: Bool = false
    ) -> Txn {
        let t = Txn(
            bookId: UUID(),
            type: type,
            amountMinor: amount,
            accountId: UUID(),
            occurredAt: at,
            payee: payee,
            note: nil
        )
        t.externalId = externalId
        t.deletedAt = deleted ? at : nil
        return t
    }

    private func row(
        externalId: String? = nil,
        amount: Int64,
        payee: String?,
        at: Date,
        kind: CategoryKind? = .expense
    ) -> ImportService.ExternalBillRow {
        ImportService.ExternalBillRow(
            occurredAt: at,
            externalId: externalId,
            amountMinor: amount,
            kind: kind,
            categoryHint: "餐饮美食",
            payee: payee,
            note: nil,
            accountRaw: nil
        )
    }

    func testDuplicateByExternalIdAcrossAndWithinBatch() {
        let day = date(2026, 12, 10)
        let existing = [txn(externalId: "A", amount: 1000, payee: "店", at: day)]
        let rows = [
            row(externalId: "A", amount: 1000, payee: "店", at: day),
            row(externalId: "A", amount: 1000, payee: "店", at: day),
            row(externalId: "B", amount: 2000, payee: "店", at: day)
        ]
        let marks = ImportDuplicateDetector.analyze(rows: rows, existingTxns: existing)
        XCTAssertEqual(marks.map(\.reason), ["订单号已导入", "订单号已导入", nil])
        XCTAssertEqual(ImportDuplicateDetector.duplicateCount(marks), 2)
        XCTAssertEqual(ImportDuplicateDetector.importableCount(rows: rows, marks: marks), 1)
    }

    func testDeletedTxnsDoNotCountAsDuplicate() {
        let day = date(2026, 12, 10)
        let existing = [txn(externalId: "A", amount: 1000, payee: "店", at: day, deleted: true)]
        let rows = [row(externalId: "A", amount: 1000, payee: "店", at: day)]
        let marks = ImportDuplicateDetector.analyze(rows: rows, existingTxns: existing)
        XCTAssertFalse(marks[0].isDuplicate, "回收站里的流水不算重复")
    }

    func testFingerprintFallbackWithoutExternalId() {
        let existing = [txn(amount: 1890, payee: "瑞幸咖啡", at: date(2026, 12, 10, 9))]
        let rows = [
            row(amount: 1890, payee: " 瑞幸咖啡 ", at: date(2026, 12, 10, 15)),
            row(amount: 1900, payee: "瑞幸咖啡", at: date(2026, 12, 10, 9)),
            row(amount: 1890, payee: "瑞幸咖啡", at: date(2026, 12, 11, 9)),
            row(amount: 1890, payee: "瑞幸咖啡", at: date(2026, 12, 10, 9), kind: .income),
            row(amount: 1890, payee: nil, at: date(2026, 12, 10, 9))
        ]
        let marks = ImportDuplicateDetector.analyze(rows: rows, existingTxns: existing)
        XCTAssertEqual(marks[0].reason, "同日同额疑似重复", "同日同额软提示文案")
        XCTAssertTrue(marks[0].isSoftSuggestion)
        XCTAssertFalse(marks[0].isHardDuplicate, "同日同额只是软提示，不做硬去重")
        XCTAssertFalse(marks[0].isDuplicate, "isDuplicate 仅表示硬重复")
        XCTAssertFalse(marks[1].isSoftSuggestion, "金额不同不给疑似提示")
        XCTAssertFalse(marks[2].isSoftSuggestion, "日期不同不给疑似提示")
        XCTAssertFalse(marks[3].isSoftSuggestion, "收支方向不同不给疑似提示")
        XCTAssertTrue(marks[4].isSoftSuggestion, "同日同额软提示不以商户名为前提")
        XCTAssertEqual(ImportDuplicateDetector.importableCount(rows: rows, marks: marks), 5, "软提示行默认全部计入可导入")
        XCTAssertEqual(
            ImportDuplicateDetector.importableCount(rows: rows, marks: marks, skipSoftSuggestions: true),
            3,
            "用户勾选跳过软提示行后才排除 2 条软提示"
        )
    }

    func testExternalIdRowStillBlocksFingerprintDuplicateLaterInBatch() {
        let day = date(2026, 12, 10)
        let rows = [
            row(externalId: "WX-001", amount: 1890, payee: "瑞幸咖啡", at: day),
            row(externalId: nil, amount: 1890, payee: "瑞幸咖啡", at: day)
        ]
        let marks = ImportDuplicateDetector.analyze(rows: rows, existingTxns: [])
        XCTAssertNil(marks[0].reason)
        XCTAssertFalse(marks[0].isHardDuplicate)
        XCTAssertTrue(marks[1].isSoftSuggestion, "批次内同日同额后续行给软提示")
        XCTAssertEqual(marks[1].reason, "同日同额疑似重复")
        XCTAssertFalse(marks[1].isHardDuplicate, "软提示不硬杀，避免同价两杯咖啡被误跳")
        XCTAssertEqual(ImportDuplicateDetector.duplicateCount(marks), 0, "duplicateCount 统计硬重复笔数")
        XCTAssertEqual(ImportDuplicateDetector.importableCount(rows: rows, marks: marks), 2)
    }

    func testNeutralRowsIgnored() {
        let day = date(2026, 12, 10)
        let rows = [
            row(externalId: "A", amount: 1000, payee: "店", at: day, kind: nil),
            row(externalId: "B", amount: 1000, payee: "店", at: day, kind: .expense)
        ]
        let marks = ImportDuplicateDetector.analyze(rows: rows, existingTxns: [])
        XCTAssertEqual(ImportDuplicateDetector.importableCount(rows: rows, marks: marks), 1)
        XCTAssertFalse(marks[0].isDuplicate)
    }

    func testFieldMappingsPerSource() {
        let weChat = ImportFieldMappingCatalog.mappings(for: "微信支付 XLSX")
        XCTAssertTrue(weChat.contains { $0.source == "交易单号" && $0.target == "去重键" })
        XCTAssertTrue(weChat.contains { $0.source == "金额(元)" && $0.target == "金额" })
        let alipay = ImportFieldMappingCatalog.mappings(for: "支付宝 CSV")
        XCTAssertTrue(alipay.contains { $0.source == "交易订单号" && $0.target == "去重键" })
        let bank = ImportFieldMappingCatalog.mappings(for: "银行表格")
        XCTAssertTrue(bank.contains { $0.source == "流水号" && $0.target == "去重键" })
        let cookie = ImportFieldMappingCatalog.mappings(for: "Cookie 记账")
        XCTAssertFalse(cookie.isEmpty)
        XCTAssertEqual(Set(weChat.map(\.id)).count, weChat.count)
    }
}

@MainActor
final class ImportPreviewIntegrationTests: XCTestCase {
    private var container: ModelContainer?
    private let bookId = UUID()

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        self.container = container
        return container.mainContext
    }

    private func makeSeed(_ context: ModelContext) -> (cash: Account, food: Ledger.Category) {
        let cash = Account(bookId: bookId, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        context.insert(cash)
        context.insert(food)
        _ = PersistenceGuard.save(context, "测试种子")
        return (cash, food)
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = h
        comps.minute = 0
        return AppCalendar.gregorian.date(from: comps) ?? Date()
    }

    func testImportExternalRowsSkipsFingerprintDuplicateWithoutExternalId() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let day = date(2026, 12, 10, 9)
        let rows = [
            ImportService.ExternalBillRow(
                occurredAt: day,
                externalId: nil,
                amountMinor: 1890,
                kind: .expense,
                categoryHint: "餐饮美食",
                payee: "瑞幸咖啡",
                note: "拿铁",
                accountRaw: nil
            )
        ]
        let first = try ImportService.importExternalRows(
            rows,
            skippedNeutral: 0,
            defaultAccountId: seed.cash.id,
            bookId: bookId,
            context: context
        )
        XCTAssertEqual(first.inserted, 1)

        let second = try ImportService.importExternalRows(
            rows,
            skippedNeutral: 0,
            defaultAccountId: seed.cash.id,
            bookId: bookId,
            context: context
        )
        XCTAssertEqual(second.inserted, 1, "无订单号的同日同额第二次导入默认允许插入（不自动误杀）")
        XCTAssertEqual(second.skippedDuplicate, 0, "只有 externalId 重复才计入 skippedDuplicate")
        let live = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(live.count, 2)

        // 写库层 explicitSkipExternalIds 与预览勾选过滤对齐：显式跳过的行不插入
        let explicitSkipped = try ImportService.importExternalRows(
            [ImportService.ExternalBillRow(
                occurredAt: day, externalId: "EXPLICIT-SKIP-1", amountMinor: 500,
                kind: .expense, categoryHint: "餐饮", payee: nil, note: nil, accountRaw: nil
            )],
            skippedNeutral: 0,
            defaultAccountId: seed.cash.id,
            bookId: bookId,
            context: context,
            explicitSkipExternalIds: ["EXPLICIT-SKIP-1"]
        )
        XCTAssertEqual(explicitSkipped.inserted, 0)
        XCTAssertEqual(explicitSkipped.skippedDuplicate, 1)
    }

    func testBatchHistoryCanUndoOlderBatchIndependently() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let suite = "import.batch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!

        func makeTxn(_ amount: Int64, day: Int) -> Txn {
            let t = Txn(
                bookId: bookId,
                type: .expense,
                amountMinor: amount,
                accountId: seed.cash.id,
                occurredAt: date(2026, 12, day, 12),
                categoryId: seed.food.id,
                payee: "店\(day)",
                note: nil
            )
            context.insert(t)
            return t
        }

        let t1 = makeTxn(1000, day: 10)
        let t2 = makeTxn(2000, day: 11)
        let t3 = makeTxn(3000, day: 12)
        _ = PersistenceGuard.save(context, "测试流水")

        let older = ImportBatch(sourceName: "微信支付 XLSX", txnIds: [t1.id, t2.id])
        let newer = ImportBatch(sourceName: "支付宝 CSV", txnIds: [t3.id])
        ImportBatchStore.record(older, defaults: defaults)
        ImportBatchStore.record(newer, defaults: defaults)
        XCTAssertEqual(ImportBatchStore.load(defaults: defaults).count, 2)

        let accounts = try context.fetch(FetchDescriptor<Account>())
        let count = ImportBatchStore.undo(batchId: older.id, context: context, accounts: accounts, defaults: defaults)
        XCTAssertEqual(count, 2)
        let live = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(Set(live.map(\.id)), [t3.id], "只撤销旧批次，新批次不动")
        let remaining = ImportBatchStore.load(defaults: defaults)
        XCTAssertEqual(remaining.map(\.id), [newer.id, older.id], "已撤销批次保留在历史中，不销毁记录")
        XCTAssertNotNil(remaining.first { $0.id == older.id }?.revokedAt, "旧批次标记为已撤销")
        XCTAssertNil(remaining.first { $0.id == newer.id }?.revokedAt)
        let again = ImportBatchStore.undo(batchId: older.id, context: context, accounts: accounts, defaults: defaults)
        XCTAssertEqual(again, 0, "已撤销批次不能重复撤销")
        let trashed = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt != nil }
        XCTAssertEqual(trashed.count, 2)
    }

    func testBatchUndoSkipsTxnsEditedAfterImport() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let suite = "import.batch.edit.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let importedAt = date(2026, 12, 10, 9)
        let t1 = Txn(
            bookId: bookId, type: .expense, amountMinor: 1200, accountId: seed.cash.id,
            occurredAt: importedAt, categoryId: seed.food.id, payee: "店A", note: nil
        )
        t1.createdAt = importedAt
        t1.updatedAt = importedAt
        let t2 = Txn(
            bookId: bookId, type: .expense, amountMinor: 1800, accountId: seed.cash.id,
            occurredAt: importedAt, categoryId: seed.food.id, payee: "店B", note: nil
        )
        t2.createdAt = importedAt
        t2.updatedAt = importedAt
        context.insert(t1)
        context.insert(t2)
        _ = PersistenceGuard.save(context, "测试流水")
        // 模拟导入后用户手工改过 t2 的金额
        t2.amountMinor = 2500
        t2.updatedAt = importedAt.addingTimeInterval(3600)
        _ = PersistenceGuard.save(context, "编辑流水")

        let batch = ImportBatch(
            createdAt: importedAt.addingTimeInterval(1),
            sourceName: "微信支付 XLSX",
            txnIds: [t1.id, t2.id]
        )
        ImportBatchStore.record(batch, defaults: defaults)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let count = ImportBatchStore.undo(batchId: batch.id, context: context, accounts: accounts, defaults: defaults)
        XCTAssertEqual(count, 1, "只撤销未被手工编辑的那条")
        XCTAssertNotNil(t1.deletedAt)
        XCTAssertNil(t2.deletedAt, "导入后被手工改过的流水不能被整批撤销误删")
    }

    func testTrashRestoreCascadesLinkedRefund() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let expense = Txn(
            bookId: bookId, type: .expense, amountMinor: 3200, accountId: seed.cash.id,
            occurredAt: date(2026, 12, 10, 12), categoryId: seed.food.id, payee: "咖啡店", note: nil
        )
        let refund = Txn(
            bookId: bookId, type: .income, amountMinor: 3200, accountId: seed.cash.id,
            occurredAt: date(2026, 12, 10, 13), categoryId: seed.food.id, payee: "咖啡店", note: "退款"
        )
        refund.refundOfTxnId = expense.id
        context.insert(expense)
        context.insert(refund)
        _ = PersistenceGuard.save(context, "测试流水")
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let t0 = date(2026, 12, 11, 9)
        expense.deletedAt = t0
        refund.deletedAt = t0
        _ = PersistenceGuard.save(context, "删除支出")
        let ok = CaptureWriter.restore(txnId: expense.id, context: context, accounts: accounts)
        XCTAssertTrue(ok)
        XCTAssertNil(expense.deletedAt)
        XCTAssertNil(refund.deletedAt, "恢复支出时连带恢复退款流水")
    }

    func testRefundDraftLinksOriginalExpenseAndKeepsCategory() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let original = Txn(
            bookId: bookId, type: .expense, amountMinor: 3200, accountId: seed.cash.id,
            occurredAt: date(2026, 12, 16, 10), categoryId: seed.food.id, payee: "瑞幸", note: nil
        )
        context.insert(original)
        _ = PersistenceGuard.save(context, "测试流水")
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let cats = try context.fetch(FetchDescriptor<Ledger.Category>())
        let catalog = CaptureCatalog.make(categories: cats, accounts: accounts, bookId: bookId)
        var draft = TextDraftParser(catalog: catalog, source: .voice, now: date(2026, 12, 17, 12)).parse("昨天瑞幸退款32")
        XCTAssertEqual(draft.type, .income)
        XCTAssertEqual(draft.isRefund, true)
        XCTAssertEqual(draft.amountMinor, 3200)
        let outcome = try CaptureWriter.commit(
            draft, context: context, bookId: bookId, accounts: accounts, categories: cats
        )
        let all = try context.fetch(FetchDescriptor<Txn>())
        guard let refund = all.first(where: { $0.id == outcome.txnId }) else {
            return XCTFail("未写入退款流水")
        }
        XCTAssertEqual(refund.refundOfTxnId, original.id, "退款应挂到原支出")
        XCTAssertEqual(refund.categoryId, seed.food.id, "退款回原支出分类")
        XCTAssertTrue(RefundService.isRefund(refund))
        XCTAssertEqual(RefundService.refundedMinor(of: original, all: all), 3200)
        XCTAssertTrue(outcome.message.contains("退款"))
    }

    func testRefundDraftWithoutOriginalFallsBackToIncome() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let cats = try context.fetch(FetchDescriptor<Ledger.Category>())
        let catalog = CaptureCatalog.make(categories: cats, accounts: accounts, bookId: bookId)
        let draft = TextDraftParser(catalog: catalog, source: .text, now: date(2026, 12, 17, 12)).parse("收到退款32")
        XCTAssertEqual(draft.isRefund, true)
        let outcome = try CaptureWriter.commit(
            draft, context: context, bookId: bookId, accounts: accounts, categories: cats
        )
        let refund = try XCTUnwrap((try context.fetch(FetchDescriptor<Txn>())).first { $0.id == outcome.txnId })
        XCTAssertNil(refund.refundOfTxnId, "找不到原支出时不乱挂")
        XCTAssertEqual(refund.amountMinor, 3200)
    }

    func testPurgeExpiredCascadesLinkedRefund() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let expense = Txn(
            bookId: bookId, type: .expense, amountMinor: 4000, accountId: seed.cash.id,
            occurredAt: date(2026, 11, 1, 10), categoryId: seed.food.id, payee: "测试商户", note: nil
        )
        let refund = Txn(
            bookId: bookId, type: .income, amountMinor: 4000, accountId: seed.cash.id,
            occurredAt: date(2026, 11, 2, 10), categoryId: seed.food.id, payee: "测试商户", note: "退款"
        )
        refund.refundOfTxnId = expense.id
        let old = date(2026, 11, 3, 10)
        expense.deletedAt = old
        refund.deletedAt = old
        context.insert(expense)
        context.insert(refund)
        _ = PersistenceGuard.save(context, "测试流水")
        _ = TrashService.purgeExpired(context: context, now: date(2026, 12, 17, 10))
        let all = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertFalse(all.contains { $0.id == expense.id }, "过期原支出应硬删除")
        XCTAssertFalse(all.contains { $0.id == refund.id }, "挂在过期原支出上的退款应一并清理，避免孤儿")
    }

    func testParserAmountJiaoFenAndChineseBoundaries() {
        let catalog = CaptureCatalog.make(categories: [], accounts: [])
        let parser = TextDraftParser(catalog: catalog, source: .text, now: date(2026, 12, 17, 12))
        XCTAssertEqual(parser.parse("午饭 32块5分").amountMinor, 3205, "「32块5分」是 32.05 不是 32.5")
        XCTAssertEqual(parser.parse("午饭 32块5毛").amountMinor, 3250)
        XCTAssertEqual(parser.parse("午饭 32块5").amountMinor, 3250, "「32块5」口语按 5 角")
        XCTAssertEqual(parser.parse("午饭 一万块").amountMinor, 1_000_000)
        XCTAssertNil(parser.parse("午饭 99999999999999999999块").amountMinor, "超大金额不溢出、直接拒绝")
    }

    func testParserTomorrowAndNextWeek() throws {
        let catalog = CaptureCatalog.make(categories: [], accounts: [])
        let now = date(2026, 12, 17, 12) // 周四
        let parser = TextDraftParser(catalog: catalog, source: .text, now: now)
        let tomorrow = try XCTUnwrap(parser.parse("明天午饭32").occurredAt)
        XCTAssertEqual(AppCalendar.gregorian.component(.day, from: tomorrow), 18)
        let nextMonday = try XCTUnwrap(parser.parse("下周一午饭32").occurredAt)
        XCTAssertEqual(AppCalendar.gregorian.component(.day, from: nextMonday), 21, "周四说下周一 = 12/21")
        let thisFriday = try XCTUnwrap(parser.parse("这周五午饭32").occurredAt)
        XCTAssertEqual(AppCalendar.gregorian.component(.day, from: thisFriday), 18, "「这周五」保留本周五")
    }

    func testURLUsesMoneyParserAndExplicitDate() throws {
        let catalog = CaptureCatalog.make(categories: [], accounts: [])
        let defaults = UserDefaults(suiteName: "url-test-\(UUID().uuidString)")!
        let url = try XCTUnwrap(URL(string: "ledger://add?amount=32.50&payee=%E6%B5%8B%E8%AF%95%E5%BA%97&date=2026-12-16&sentence=%E5%8D%88%E9%A5%AD&type=expense&id=u1"))
        let draft = try XCTUnwrap(CaptureURLParser.handle(url, catalog: catalog, now: date(2026, 12, 17, 12), defaults: defaults))
        XCTAssertEqual(draft.amountMinor, 3250)
        XCTAssertEqual(AppCalendar.gregorian.component(.day, from: draft.occurredAt ?? Date()), 16)
        XCTAssertEqual(draft.payee, "测试店")
        let huge = try XCTUnwrap(URL(string: "ledger://add?amount=999999999999999999999999&sentence=%E5%8D%88%E9%A5%AD&id=u2"))
        let hugeDraft = try XCTUnwrap(CaptureURLParser.handle(huge, catalog: catalog, now: date(2026, 12, 17, 12), defaults: defaults))
        XCTAssertNotEqual(hugeDraft.amountMinor, Int64.max, "超大金额不得饱和成极值入账")
    }

    func testMerchantRuleBookIsolationAndLegacyAdoption() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        CaptureWriter.learnMerchantRule(
            context: context, payee: "测试咖啡", categoryId: seed.food.id, kind: .expense, bookId: bookId
        )
        let rules = try context.fetch(FetchDescriptor<MerchantRule>())
        let learned = try XCTUnwrap(rules.first { $0.payeeKey == "测试咖啡" })
        XCTAssertEqual(learned.bookId, bookId, "新学规则必须写明归属账本")

        let foreign = MerchantRule(payeeKey: "测试咖啡", categoryId: seed.food.id, bookId: UUID())
        let catalog = CaptureCatalog.make(categories: [seed.food], accounts: [], rules: [foreign], bookId: bookId)
        XCTAssertNil(catalog.merchantRules["测试咖啡"], "显式归属其它账本的规则即使分类 id 碰巧存在也不采纳")

        let legacy = MerchantRule(payeeKey: "老店", categoryId: seed.food.id, bookId: nil)
        let legacyCatalog = CaptureCatalog.make(categories: [seed.food], accounts: [], rules: [legacy], bookId: bookId)
        XCTAssertNotNil(legacyCatalog.merchantRules["老店"], "旧版无 bookId 规则按分类归属兼容读取")
    }

    func testDeletePermanentlyCascadesRefundAndRefreshesBalance() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let expense = Txn(
            bookId: bookId, type: .expense, amountMinor: 4000, accountId: seed.cash.id,
            occurredAt: date(2026, 12, 10, 10), categoryId: seed.food.id, payee: "测试商户", note: nil
        )
        let refund = Txn(
            bookId: bookId, type: .income, amountMinor: 4000, accountId: seed.cash.id,
            occurredAt: date(2026, 12, 11, 10), categoryId: seed.food.id, payee: "测试商户", note: "退款"
        )
        refund.refundOfTxnId = expense.id
        expense.deletedAt = date(2026, 12, 12, 10)
        context.insert(expense)
        context.insert(refund)
        _ = PersistenceGuard.save(context, "测试流水")
        let count = TrashService.deletePermanently([expense.id], context: context)
        XCTAssertEqual(count, 1)
        let all = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertTrue(all.isEmpty, "原支出与挂靠的退款应一起彻底删除")
        let cash = try XCTUnwrap((try context.fetch(FetchDescriptor<Account>())).first { $0.id == seed.cash.id })
        XCTAssertEqual(cash.cachedBalanceMinor, 100_000, "清理活跃退款后余额应回到期初")
    }
}

final class HumanFactorsPhase2Tests: XCTestCase {

    func testMotionResolvedHonorsReduceMotion() {
        XCTAssertNil(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: true), "减弱动态效果时不返回动画")
        XCTAssertNotNil(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: false))
        XCTAssertNil(Theme.Motion.resolved(nil, reduceMotion: false))
    }

    func testPendingBrainCardsUseNeutralTint() {
        let bookId = UUID()
        let account = Account(bookId: bookId, name: "现金", type: .cash, openingBalanceMinor: 0)
        let claim = Claim(bookId: bookId, title: "报销", periodMonth: AppCalendar.monthKey(Date()))
        let txn = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 1000,
            accountId: account.id,
            occurredAt: Date(),
            categoryId: nil
        )
        txn.claimId = claim.id
        let cards = BrainCardEngine.make(
            txns: [txn],
            accounts: [account],
            categories: [],
            claims: [claim],
            bookId: bookId,
            now: Date(),
            limit: 5
        )
        let claimCard = cards.first { $0.id.hasPrefix("pending.claims") }
        XCTAssertEqual(claimCard?.tintKey, "neutral", "待核（待报销）走灰档")
        let uncategorized = cards.first { $0.id.hasPrefix("pending.uncategorized") }
        XCTAssertEqual(uncategorized?.tintKey, "neutral", "待核（未分类）走灰档")
    }

    func testMerchantRulesDoNotLeakAcrossBooks() {
        let bookA = UUID()
        let bookB = UUID()
        let catA = Ledger.Category(bookId: bookA, name: "餐饮", kind: .expense)
        let catB = Ledger.Category(bookId: bookB, name: "餐饮", kind: .expense)
        let ruleB = MerchantRule(payeeKey: "星巴克", categoryId: catB.id)
        let ruleA = MerchantRule(payeeKey: "瑞幸", categoryId: catA.id)
        let catalog = CaptureCatalog.make(
            categories: [catA, catB],
            accounts: [],
            rules: [ruleA, ruleB],
            bookId: bookA
        )
        XCTAssertNotNil(catalog.merchantRules["瑞幸"])
        XCTAssertNil(catalog.merchantRules["星巴克"], "别的账本学到的商家规则不能串到当前账本")
    }
}

/// 审查 P0-1：应用锁开启时，本地通知锁屏/通知中心不得出现金额、账户名、贷款名、分类名。
final class NotificationPrivacyTests: XCTestCase {

    private func assertNoSensitive(_ text: String, _ forbidden: [String], file: StaticString = #filePath, line: UInt = #line) {
        for item in forbidden {
            XCTAssertFalse(text.contains(item), "锁开通知文案不应包含「\(item)」：\(text)", file: file, line: line)
        }
        XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "锁开通知文案不应出现数字：\(text)", file: file, line: line)
    }

    func testLoanNotificationRedactedWhenLocked() {
        let lockedCopy = NotificationCopy.loan(name: "招商车贷", totalMinor: 123456, principalMinor: 100000, interestMinor: 23456, locked: true)
        assertNoSensitive(lockedCopy.title, ["招商", "车贷"])
        assertNoSensitive(lockedCopy.body, ["招商", "车贷", "¥", "1,234", "1234"])
        let openCopy = NotificationCopy.loan(name: "招商车贷", totalMinor: 123456, principalMinor: 100000, interestMinor: 23456, locked: false)
        XCTAssertTrue(openCopy.title.contains("招商车贷"))
        XCTAssertTrue(openCopy.body.contains("1,234"))
    }

    func testCardAndBillNotificationsRedactedWhenLocked() {
        let cardLocked = NotificationCopy.card(accountName: "招行信用卡", dueText: "2026-12-25", locked: true)
        assertNoSensitive(cardLocked.title, ["招行", "信用卡："])
        assertNoSensitive(cardLocked.body, ["招行", "2026", "12-25"])
        let cardOpen = NotificationCopy.card(accountName: "招行信用卡", dueText: "2026-12-25", locked: false)
        XCTAssertTrue(cardOpen.title.contains("招行信用卡"))
        XCTAssertTrue(cardOpen.body.contains("2026-12-25"))

        let billLocked = NotificationCopy.billIssued(accountName: "招行信用卡", locked: true)
        assertNoSensitive(billLocked.title, ["招行"])
        assertNoSensitive(billLocked.body, ["招行"])
        let billOpen = NotificationCopy.billIssued(accountName: "招行信用卡", locked: false)
        XCTAssertTrue(billOpen.title.contains("招行信用卡"))
    }

    func testRecurringAndBudgetRedactedWhenLocked() {
        let recLocked = NotificationCopy.recurring(plannedTitle: "房租明天扣款", plannedBody: "房租 ¥3,200.00 将于明天自动记账", locked: true)
        assertNoSensitive(recLocked.title, ["房租"])
        assertNoSensitive(recLocked.body, ["房租", "3,200"])
        let recOpen = NotificationCopy.recurring(plannedTitle: "房租明天扣款", plannedBody: "房租 ¥3,200.00", locked: false)
        XCTAssertTrue(recOpen.body.contains("3,200"))

        let budgetLocked = NotificationCopy.budget(plannedTitle: "餐饮预算已用 80%", plannedBody: "已花 ¥800.00，预算 ¥1,000.00", locked: true)
        assertNoSensitive(budgetLocked.title, ["餐饮", "80"])
        assertNoSensitive(budgetLocked.body, ["¥", "800", "1,000"])
        let budgetOpen = NotificationCopy.budget(plannedTitle: "餐饮预算已用 80%", plannedBody: "已花 ¥800.00", locked: false)
        XCTAssertTrue(budgetOpen.title.contains("餐饮"))
    }
}