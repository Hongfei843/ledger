import XCTest
import SwiftData
@testable import Ledger

// MARK: - CaptureDraft 契约与队列

final class CaptureDraftContractTests: XCTestCase {

    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = "capture.tests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    func testAutoCommitPolicyOnlyForTrustedSourcesWithHighConfidence() {
        var draft = CaptureDraft(
            amountMinor: 3200,
            source: .voice,
            confidence: FieldConfidences(amount: 0.95, payee: 0.9, date: 0.95, category: 0.86, account: 0.7)
        )
        XCTAssertTrue(draft.canAutoCommit)

        draft.source = .screenshot
        XCTAssertFalse(draft.canAutoCommit, "截图一律需要用户确认")

        draft.source = .importBatch
        XCTAssertFalse(draft.canAutoCommit)

        draft.source = .text
        XCTAssertTrue(draft.canAutoCommit)

        draft.source = .intent
        XCTAssertTrue(draft.canAutoCommit)

        draft.source = .url
        XCTAssertTrue(draft.canAutoCommit)

        draft.source = .clipboard
        XCTAssertTrue(draft.canAutoCommit)

        draft.source = .voice
        draft.confidence.amount = 0.89
        XCTAssertFalse(draft.canAutoCommit, "金额置信度低于 0.9 不能免确认")

        draft.confidence.amount = 0.95
        draft.confidence.category = 0.79
        XCTAssertFalse(draft.canAutoCommit, "分类置信度低于 0.8 不能免确认")

        draft.confidence.category = 0.86
        draft.amountMinor = nil
        XCTAssertFalse(draft.canAutoCommit)
    }

    func testFieldConfidenceLevels() {
        XCTAssertEqual(FieldConfidence.level(for: 1.0), .high)
        XCTAssertEqual(FieldConfidence.level(for: 0.9), .high)
        XCTAssertEqual(FieldConfidence.level(for: 0.899), .medium)
        XCTAssertEqual(FieldConfidence.level(for: 0.6), .medium)
        XCTAssertEqual(FieldConfidence.level(for: 0.599), .low)
        XCTAssertEqual(FieldConfidence.level(for: 0), .low)
    }

    func testFocusFieldAndMarkEdited() {
        var draft = CaptureDraft(
            amountMinor: 3200,
            source: .voice,
            confidence: FieldConfidences(amount: 0.92, payee: 0.1, date: 0.95, category: 0.86, account: 0.5)
        )
        XCTAssertEqual(draft.focusField, .payee)
        draft.markEdited(.payee)
        XCTAssertGreaterThan(draft.confidence.payee, 0.99)
        XCTAssertEqual(draft.focusField, .account)

        let empty = CaptureDraft(amountMinor: nil, source: .voice)
        XCTAssertEqual(empty.focusField, .amount)
    }

    func testDraftStoreRoundTripAndExpiry() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let draft = CaptureDraft(amountMinor: 3200, source: .intent, rawText: "午饭 32", createdAt: now)
        CaptureDraftStore.save(draft, defaults: defaults)

        XCTAssertEqual(CaptureDraftStore.pending(defaults: defaults, now: now.addingTimeInterval(60))?.id, draft.id)
        XCTAssertEqual(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(60))?.id, draft.id)
        XCTAssertNil(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(60)), "取一次即清")

        CaptureDraftStore.save(draft, defaults: defaults)
        XCTAssertNil(
            CaptureDraftStore.pending(defaults: defaults, now: now.addingTimeInterval(CaptureDraftStore.maxAge + 1)),
            "超过 10 分钟的草稿过期"
        )
    }

    func testDraftStoreQueuesDraftsWithoutOverwrite() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let first = CaptureDraft(amountMinor: 3200, source: .intent, rawText: "午饭 32", createdAt: now)
        let second = CaptureDraft(amountMinor: 4500, source: .clipboard, rawText: "晚饭 45", createdAt: now.addingTimeInterval(2))
        CaptureDraftStore.save(first, defaults: defaults)
        CaptureDraftStore.save(second, defaults: defaults)

        XCTAssertEqual(CaptureDraftStore.pending(defaults: defaults, now: now.addingTimeInterval(5))?.id, first.id, "先产出的草稿先确认")
        XCTAssertEqual(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(5))?.id, first.id)
        XCTAssertEqual(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(5))?.id, second.id, "第二条草稿不被覆盖")
        XCTAssertNil(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(5)))
    }

    func testDraftStoreMigratesLegacySingleDraft() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        let legacy = CaptureDraft(amountMinor: 1200, source: .url, rawText: "legacy", createdAt: now)
        // 旧版单槽位直接存单个 CaptureDraft 对象，升级后应能顺势读出并消费。
        defaults.set(try? JSONEncoder().encode(legacy), forKey: CaptureDraftStore.storageKey)
        XCTAssertEqual(CaptureDraftStore.pending(defaults: defaults, now: now.addingTimeInterval(5))?.id, legacy.id)
        XCTAssertEqual(CaptureDraftStore.take(defaults: defaults, now: now.addingTimeInterval(5))?.id, legacy.id)
    }

    func testAutoCommitReceiptWindowAndConsumeOnce() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_200)
        let receipt = AutoCommitReceipt(txnId: UUID(), message: "已记：餐饮 ¥32.00", createdAt: now)
        CaptureDraftStore.saveAutoCommit(receipt, defaults: defaults)
        XCTAssertEqual(CaptureDraftStore.takeAutoCommit(defaults: defaults, now: now.addingTimeInterval(5))?.txnId, receipt.txnId)
        XCTAssertNil(CaptureDraftStore.takeAutoCommit(defaults: defaults, now: now.addingTimeInterval(5)))

        CaptureDraftStore.saveAutoCommit(receipt, defaults: defaults)
        XCTAssertNil(CaptureDraftStore.takeAutoCommit(defaults: defaults, now: now.addingTimeInterval(31)), "回执 30 秒有效")
    }

    func testIdempotencyRejectsDuplicateWithinWindow() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_215)
        let token = CaptureIdempotency.token(source: .intent, text: "午饭 32", now: now)
        XCTAssertTrue(CaptureIdempotency.shouldAccept(token, defaults: defaults, now: now))
        XCTAssertFalse(CaptureIdempotency.shouldAccept(token, defaults: defaults, now: now.addingTimeInterval(5)))

        let other = CaptureIdempotency.token(source: .intent, text: "晚饭 45", now: now)
        XCTAssertTrue(CaptureIdempotency.shouldAccept(other, defaults: defaults, now: now))
    }

    func testIdempotencySlidesAcrossMinuteBoundary() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        // 距整分钟还差 1 秒触发一次，2 秒后跨过分钟边界再来一次，仍应判重。
        let first = Date(timeIntervalSince1970: 1_800_000_059)
        let acrossBoundary = first.addingTimeInterval(2)
        let token = CaptureIdempotency.token(source: .intent, text: "咖啡 18", now: first)
        XCTAssertEqual(token, CaptureIdempotency.token(source: .intent, text: "咖啡 18", now: acrossBoundary))
        XCTAssertTrue(CaptureIdempotency.shouldAccept(token, defaults: defaults, now: first))
        XCTAssertFalse(CaptureIdempotency.shouldAccept(token, defaults: defaults, now: acrossBoundary), "跨分钟边界仍落在 60 秒滑动窗口内")
        XCTAssertTrue(CaptureIdempotency.shouldAccept(token, defaults: defaults, now: first.addingTimeInterval(61)), "窗口过后允许重新记")
    }
}

// MARK: - 中文一句话解析

final class CaptureTextParserTests: XCTestCase {

    private func makeCatalog(bookId: UUID = UUID()) -> CaptureCatalog {
        let categories: [Ledger.Category] = [
            Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense),
            Ledger.Category(bookId: bookId, name: "日用", kind: .expense),
            Ledger.Category(bookId: bookId, name: "服饰鞋包", kind: .expense),
            Ledger.Category(bookId: bookId, name: "数码", kind: .expense),
            Ledger.Category(bookId: bookId, name: "美妆护肤", kind: .expense),
            Ledger.Category(bookId: bookId, name: "交通出行", kind: .expense),
            Ledger.Category(bookId: bookId, name: "养车用车", kind: .expense),
            Ledger.Category(bookId: bookId, name: "购物", kind: .expense),
            Ledger.Category(bookId: bookId, name: "居住", kind: .expense),
            Ledger.Category(bookId: bookId, name: "水费", kind: .expense),
            Ledger.Category(bookId: bookId, name: "电费", kind: .expense),
            Ledger.Category(bookId: bookId, name: "燃气费", kind: .expense),
            Ledger.Category(bookId: bookId, name: "话费", kind: .expense),
            Ledger.Category(bookId: bookId, name: "宽带网络", kind: .expense),
            Ledger.Category(bookId: bookId, name: "家用电器", kind: .expense),
            Ledger.Category(bookId: bookId, name: "娱乐", kind: .expense),
            Ledger.Category(bookId: bookId, name: "运动", kind: .expense),
            Ledger.Category(bookId: bookId, name: "软件订阅", kind: .expense),
            Ledger.Category(bookId: bookId, name: "人情往来", kind: .expense),
            Ledger.Category(bookId: bookId, name: "其他", kind: .expense),
            Ledger.Category(bookId: bookId, name: "工资", kind: .income),
            Ledger.Category(bookId: bookId, name: "兼职", kind: .income),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        let cash = Account(bookId: bookId, name: "现金", type: .cash)
        let debit = Account(bookId: bookId, name: "招商银行储蓄卡", type: .debit)
        debit.bankId = "cmb"
        debit.cardTail = "1234"
        let credit = Account(bookId: bookId, name: "招行信用卡", type: .credit)
        credit.bankId = "cmb"
        credit.cardTail = "5678"
        return CaptureCatalog.make(
            categories: categories,
            accounts: [cash, debit, credit],
            rules: [],
            bookId: bookId
        )
    }

    /// 固定时间：2026-12-17 10:00（周四）
    private var fixedNow: Date {
        AppCalendar.gregorian.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10))!
    }

    private func parse(_ text: String, catalog: CaptureCatalog? = nil, source: CaptureSource = .voice) -> CaptureDraft {
        TextDraftParser(catalog: catalog ?? makeCatalog(), source: source, now: fixedNow).parse(text)
    }

    func testLunchSentenceAmountAndCategory() {
        let catalog = makeCatalog()
        let draft = parse("午饭 32", catalog: catalog)
        XCTAssertEqual(draft.amountMinor, 3200)
        XCTAssertEqual(draft.type, .expense)
        XCTAssertEqual(draft.categoryId, catalog.category(named: "餐饮", kind: .expense)?.id)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, FieldConfidence.highThreshold)
        XCTAssertGreaterThanOrEqual(draft.confidence.category, 0.8, "中枢内置明细命中分类置信度应达自动分类门槛 0.8（0.84）")
        XCTAssertTrue(draft.canAutoCommit)
    }

    func testYesterdayTaxiDateAndCategory() {
        let catalog = makeCatalog()
        let draft = parse("昨天打车 23.5", catalog: catalog)
        XCTAssertEqual(draft.amountMinor, 2350)
        XCTAssertEqual(draft.categoryId, catalog.category(named: "交通出行", kind: .expense)?.id)
        let day = draft.occurredAt.map { AppCalendar.gregorian.component(.day, from: $0) }
        XCTAssertEqual(day, 16)
    }

    func testCorrectionKeepsLastAmount() {
        XCTAssertEqual(parse("午饭 38 不对是 32").amountMinor, 3200)
        XCTAssertEqual(parse("午饭 不是 38 是 32").amountMinor, 3200)
        XCTAssertEqual(parse("午饭 38 不是 32").amountMinor, 3800)
    }

    func testDiscountPhrasePicksActualPaidAmountWithWarning() {
        let draft = parse("原价 99 优惠 10 实付 89")
        XCTAssertEqual(draft.amountMinor, 8900)
        XCTAssertFalse(draft.warnings.isEmpty)
    }

    func testChineseNumerals() {
        XCTAssertEqual(parse("早饭 五块").amountMinor, 500)
        XCTAssertEqual(TextDraftParser.chineseNumber("三十五"), 35)
        XCTAssertEqual(TextDraftParser.chineseNumber("一百零五"), 105)
        XCTAssertEqual(parse("午饭 三十五块").amountMinor, 3500)
    }

    func testIncomeSentence() {
        let catalog = makeCatalog()
        let draft = parse("工资到账 8000", catalog: catalog)
        XCTAssertEqual(draft.type, .income)
        XCTAssertEqual(draft.amountMinor, 800000)
        XCTAssertEqual(draft.categoryId, catalog.category(named: "工资", kind: .income)?.id)
    }

    func testTailNumberMatchesAccount() {
        let catalog = makeCatalog()
        let debit = catalog.accounts.first { $0.cardTail == "1234" }
        let draft = parse("用尾号1234的卡 午饭 32", catalog: catalog)
        XCTAssertEqual(draft.accountId, debit?.id)
        XCTAssertGreaterThanOrEqual(draft.confidence.account, 0.9)
    }

    func testLearnedMerchantRuleBeatsKeywords() {
        let bookId = UUID()
        var catalog = makeCatalog(bookId: bookId)
        let shopping = catalog.category(named: "购物", kind: .expense)!
        catalog.merchantRules[MerchantRuleKey.normalize("星巴克")] = shopping.id
        let draft = parse("星巴克 32", catalog: catalog)
        XCTAssertEqual(draft.categoryId, shopping.id, "已学商家规则优先于关键词")
        XCTAssertGreaterThanOrEqual(draft.confidence.category, 0.9)
    }

    func testAbsoluteDateAndMonthDay() {
        let iso = parse("2026-12-01 午饭 32")
        let comps = iso.occurredAt.map { AppCalendar.gregorian.dateComponents([.year, .month, .day], from: $0) }
        XCTAssertEqual(comps?.year, 2026)
        XCTAssertEqual(comps?.month, 12)
        XCTAssertEqual(comps?.day, 1)

        let monthDay = parse("12月3日 买菜 58")
        let md = monthDay.occurredAt.map { AppCalendar.gregorian.dateComponents([.month, .day], from: $0) }
        XCTAssertEqual(md?.month, 12)
        XCTAssertEqual(md?.day, 3)
        XCTAssertEqual(monthDay.amountMinor, 5800)
    }

    func testMissingAmountProducesWarning() {
        let draft = parse("今天很开心")
        XCTAssertNil(draft.amountMinor)
        XCTAssertFalse(draft.canAutoCommit)
        XCTAssertTrue(draft.warnings.contains { $0.contains("没听出金额") })
    }

    func testNoteAndNoiseMasking() {
        let draft = parse("中午 12:30 午饭 32 备注：和同事")
        XCTAssertEqual(draft.amountMinor, 3200, "时间数字不能被当金额")
        XCTAssertEqual(draft.note, "和同事")
    }

    func testTypicalSentenceBatch() throws {
        let catalog = makeCatalog()
        let cases: [(text: String, amount: Int64?, category: String)] = [
            ("午饭 25", 2500, "餐饮"),
            ("晚上吃火锅花了 260", 26000, "餐饮"),
            ("瑞幸咖啡 19.9", 1990, "餐饮"),
            ("地铁 4 块", 400, "交通出行"),
            ("滴滴 36.5", 3650, "交通出行"),
            ("加油 320", 32000, "养车用车"),
            ("房租 3200", 320000, "居住"),
            ("水费 58", 5800, "水费"),
            ("淘宝买鞋 299", 29900, "服饰鞋包"),
            // 中枢明细优先于平台弱兜底：京东买「耳机」归具体品类「数码」而非「购物」
            ("京东 买耳机 499元", 49900, "数码"),
            ("爱奇艺会员 25", 2500, "软件订阅"),
            ("健身房 199", 19900, "运动"),
            ("燃气费 88", 8800, "燃气费"),
            ("看电影 45", 4500, "娱乐"),
            ("兼职收入 800", 80000, "兼职")
        ]
        for item in cases {
            let draft = TextDraftParser(catalog: catalog, source: .text, now: fixedNow).parse(item.text)
            XCTAssertEqual(draft.amountMinor, item.amount, "金额识别错误：\(item.text)")
            let expected = try XCTUnwrap(
                catalog.category(named: item.category, kind: draft.type == .income ? .income : .expense),
                "测试分类池缺少「\(item.category)」"
            )
            XCTAssertEqual(draft.categoryId, expected.id, "分类识别错误：\(item.text)")
        }
    }

    func testTextDraftParserUsesRuleHubUserConfirmedAndLearnedLayers() {
        let bookId = UUID()
        let travel = Ledger.Category(bookId: bookId, name: "旅行", kind: .expense)
        let shop = Ledger.Category(bookId: bookId, name: "购物", kind: .expense)
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let ruleUser = MerchantRule(
            payeeKey: "星环咖啡", categoryId: travel.id, bookId: bookId,
            kindRaw: RuleLayer.userConfirmed.rawValue
        )
        let ruleLearned = MerchantRule(
            payeeKey: "星环咖啡旗舰店", categoryId: shop.id, bookId: bookId,
            kindRaw: RuleLayer.learned.rawValue
        )
        let catalog = CaptureCatalog.make(
            categories: [food, travel, shop], accounts: [],
            rules: [ruleLearned, ruleUser], bookId: bookId
        )
        XCTAssertEqual(catalog.ruleHubEntries.count, 2)
        // 短的用户确认词「星环咖啡」压过更长的学习词「星环咖啡旗舰店」，同时压过内置「咖啡→餐饮」
        let r = TextDraftParser.resolveCategory(
            text: "星环咖啡旗舰店消费", type: .expense, payee: "星环咖啡旗舰店",
            catalog: catalog, fallbackId: nil
        )
        XCTAssertEqual(r.id, travel.id)
        XCTAssertGreaterThanOrEqual(r.confidence, 0.9)
    }
}

// MARK: - 写入 / 撤销 / 回收站 / 导入批次

final class CaptureWriterTests: XCTestCase {
    private var container: ModelContainer?
    private let bookId = UUID()

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    @MainActor
    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        self.container = container
        return container.mainContext
    }

    @MainActor
    private func makeSeed(_ context: ModelContext) -> (cash: Account, credit: Account, food: Ledger.Category, salary: Ledger.Category) {
        let cash = Account(bookId: bookId, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        let credit = Account(bookId: bookId, name: "信用卡", type: .credit, openingBalanceMinor: 0)
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let salary = Ledger.Category(bookId: bookId, name: "工资", kind: .income)
        cash.sortOrder = 0
        credit.sortOrder = 1
        context.insert(cash)
        context.insert(credit)
        context.insert(food)
        context.insert(salary)
        _ = PersistenceGuard.save(context, "测试种子")
        return (cash, credit, food, salary)
    }

    @MainActor
    func testCommitCreatesTxnLearnsRuleAndRecordsCapture() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let draft = CaptureDraft(
            amountMinor: 3200,
            type: .expense,
            payee: "星巴克",
            occurredAt: Date(),
            categoryId: seed.food.id,
            accountId: seed.cash.id,
            note: "拿铁",
            source: .voice
        )
        let outcome = try CaptureWriter.commit(
            draft,
            context: context,
            bookId: bookId,
            accounts: [seed.cash, seed.credit],
            categories: [seed.food, seed.salary],
            explicitlyConfirmedCategory: true
        )
        let txn = CaptureWriter.fetchTxn(id: outcome.txnId, context: context)
        XCTAssertNotNil(txn)
        XCTAssertEqual(txn?.amountMinor, 3200)
        XCTAssertEqual(txn?.captureId, draft.id)
        XCTAssertEqual(txn?.payee, "星巴克")
        XCTAssertEqual(txn?.categoryId, seed.food.id)
        XCTAssertEqual(txn?.source, .manual)
        XCTAssertEqual(txn?.isCategoryLocked, true, "确认卡显式确认分类后应锁定该笔分类")
        XCTAssertTrue(outcome.message.contains("餐饮"))

        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        XCTAssertEqual(rules.first?.payeeKey, MerchantRuleKey.normalize("星巴克"))
        XCTAssertEqual(rules.first?.categoryId, seed.food.id)

        let records = (try? context.fetch(FetchDescriptor<CaptureRecord>())) ?? []
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.id, draft.id, "CaptureRecord.id 应与草稿/流水 captureId 对齐")
        XCTAssertEqual(records.first?.parsedAmountMinor, 3200)
        XCTAssertEqual(records.first?.sourceType, CaptureSource.voice.rawValue)

        XCTAssertEqual(seed.cash.cachedBalanceMinor, 96_800, "现金余额应扣减 32 元")
    }

    @MainActor
    func testCommitWithoutExplicitConfirmationDoesNotLearnRuleOrLock() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let draft = CaptureDraft(
            amountMinor: 3200, type: .expense, payee: "自动识别咖啡店",
            occurredAt: Date(), categoryId: seed.food.id, accountId: seed.cash.id,
            source: .text
        )
        let outcome = try CaptureWriter.commit(
            draft, context: context, bookId: bookId, accounts: [seed.cash], categories: [seed.food]
        )
        let txn = CaptureWriter.fetchTxn(id: outcome.txnId, context: context)
        XCTAssertNotNil(txn)
        XCTAssertEqual(txn?.isCategoryLocked, false, "未经用户显式确认分类的自动入账不锁定分类")
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        XCTAssertTrue(rules.isEmpty, "未经用户显式确认分类不得自动写学习规则")
    }

    @MainActor
    func testCommitLearnRuleFalseLocksNonNilCategoryOnlyWithoutLearning() throws {
        let context = makeContext()
        let seed = makeSeed(context)

        // 确认卡口径：explicitlyConfirmedCategory: true + learnRule: false → 非空分类上锁但绝不写学习规则
        let confirmed = CaptureDraft(
            amountMinor: 3200, type: .expense, payee: "只锁分类咖啡店",
            occurredAt: Date(), categoryId: seed.food.id, accountId: seed.cash.id, source: .voice
        )
        let first = try CaptureWriter.commit(
            confirmed, context: context, bookId: bookId, accounts: [seed.cash], categories: [seed.food],
            explicitlyConfirmedCategory: true, learnRule: false
        )
        let txn1 = CaptureWriter.fetchTxn(id: first.txnId, context: context)
        XCTAssertEqual(txn1?.isCategoryLocked, true, "显式确认非空分类应锁定该笔")
        XCTAssertEqual(txn1?.categoryId, seed.food.id)
        XCTAssertTrue(((try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []).isEmpty, "learnRule:false 时不得写任何 MerchantRule")

        // 分类为 nil 时即使 explicitlyConfirmedCategory == true 也不上锁
        let noCategory = CaptureDraft(
            amountMinor: 1200, type: .expense, payee: "未分类小店",
            occurredAt: Date(), categoryId: nil, accountId: seed.cash.id, source: .text
        )
        let second = try CaptureWriter.commit(
            noCategory, context: context, bookId: bookId, accounts: [seed.cash], categories: [seed.food],
            explicitlyConfirmedCategory: true, learnRule: false
        )
        let txn2 = CaptureWriter.fetchTxn(id: second.txnId, context: context)
        XCTAssertNil(txn2?.categoryId)
        XCTAssertEqual(txn2?.isCategoryLocked, false, "nil 分类不允许锁定")
        XCTAssertTrue(((try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []).isEmpty, "无分类也不得写规则")
    }

    @MainActor
    func testLearnMerchantRuleRespectsUserConfirmedLayer() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let shop = Ledger.Category(bookId: bookId, name: "购物", kind: .expense)
        context.insert(shop)
        try context.save()

        try RuleHubStore.rememberRule(
            context: context, keyword: "混合咖啡", categoryId: seed.food.id,
            kind: .expense, bookId: bookId, asUserConfirmed: true, save: true
        )
        CaptureWriter.learnMerchantRule(
            context: context, payee: "混合咖啡", categoryId: shop.id, kind: .expense, bookId: bookId
        )
        let rules = try context.fetch(FetchDescriptor<MerchantRule>())
        let rule = try XCTUnwrap(rules.first { $0.payeeKey == "混合咖啡" })
        XCTAssertEqual(rule.categoryId, seed.food.id, "学习层写入绝不覆盖已有用户确认层规则的分类")
        XCTAssertEqual(rule.kindRaw, RuleLayer.userConfirmed.rawValue)
    }

    @MainActor
    func testCommitRejectsInvalidAmountAndMissingAccount() {
        let context = makeContext()
        let seed = makeSeed(context)
        let empty = CaptureDraft(amountMinor: 0, source: .voice)
        XCTAssertThrowsError(try CaptureWriter.commit(empty, context: context, bookId: bookId, accounts: [], categories: []))
        let otherBook = CaptureDraft(amountMinor: 100, source: .voice)
        XCTAssertThrowsError(
            try CaptureWriter.commit(otherBook, context: context, bookId: UUID(), accounts: [seed.cash], categories: [seed.food]),
            "账户不属于当前账本时不能入账"
        )
    }

    @MainActor
    func testCommitIncomeClearsExpenseCategoryAndUsesFallbackAccount() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        var draft = CaptureDraft(amountMinor: 800000, type: .income, source: .text)
        draft.categoryId = seed.food.id // 方向不一致
        let outcome = try CaptureWriter.commit(
            draft,
            context: context,
            bookId: bookId,
            accounts: [seed.cash, seed.credit],
            categories: [seed.food, seed.salary],
            fallbackAccountId: seed.credit.id
        )
        let txn = CaptureWriter.fetchTxn(id: outcome.txnId, context: context)
        XCTAssertEqual(txn?.type, .income)
        XCTAssertNil(txn?.categoryId, "收入不能挂支出分类")
        XCTAssertEqual(txn?.accountId, seed.credit.id)
        XCTAssertTrue(outcome.message.contains("已记收入"))
    }

    @MainActor
    func testSoftDeleteRestoreAndPurge() throws {
        let context = makeContext()
        let seed = makeSeed(context)
        let draft = CaptureDraft(amountMinor: 5000, type: .expense, occurredAt: Date(), source: .voice)
        let outcome = try CaptureWriter.commit(
            draft, context: context, bookId: bookId, accounts: [seed.cash], categories: [seed.food]
        )
        XCTAssertTrue(CaptureWriter.softDelete(txnId: outcome.txnId, context: context, accounts: [seed.cash]))
        let trashed = TrashService.trashed((try? context.fetch(FetchDescriptor<Txn>())) ?? [])
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(seed.cash.cachedBalanceMinor, 100_000, "撤销后余额恢复")

        XCTAssertTrue(CaptureWriter.restore(txnId: outcome.txnId, context: context, accounts: [seed.cash]))
        XCTAssertTrue(TrashService.trashed((try? context.fetch(FetchDescriptor<Txn>())) ?? []).isEmpty)

        // 过期清理：31 天前删除的硬删除，10 天前删除的保留
        let now = Date()
        let txn = CaptureWriter.fetchTxn(id: outcome.txnId, context: context)!
        txn.deletedAt = AppCalendar.gregorian.date(byAdding: .day, value: -31, to: now)
        let fresh = Txn(bookId: bookId, type: .expense, amountMinor: 100, accountId: seed.cash.id, occurredAt: now)
        fresh.deletedAt = AppCalendar.gregorian.date(byAdding: .day, value: -10, to: now)
        context.insert(fresh)
        _ = PersistenceGuard.save(context, "测试回收站")

        let purged = TrashService.purgeExpired(context: context, now: now)
        XCTAssertEqual(purged, 1)
        XCTAssertNil(CaptureWriter.fetchTxn(id: outcome.txnId, context: context))
        XCTAssertNotNil(CaptureWriter.fetchTxn(id: fresh.id, context: context))
    }

    func testTrashDaysRemaining() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deleted = AppCalendar.gregorian.date(byAdding: .day, value: -5, to: now)!
        XCTAssertEqual(TrashService.daysRemaining(deletedAt: deleted, now: now), 25)
        let old = AppCalendar.gregorian.date(byAdding: .day, value: -40, to: now)!
        XCTAssertEqual(TrashService.daysRemaining(deletedAt: old, now: now), 0)
    }

    @MainActor
    func testImportBatchUndoSoftDeletesWholeBatch() {
        let suite = "capture.batch.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = makeContext()
        let seed = makeSeed(context)
        let now = Date()

        var ids: [UUID] = []
        for index in 0..<3 {
            let txn = Txn(
                bookId: bookId,
                type: .expense,
                amountMinor: Int64(1000 + index * 100),
                accountId: seed.cash.id,
                occurredAt: now,
                categoryId: seed.food.id
            )
            context.insert(txn)
            ids.append(txn.id)
        }
        _ = PersistenceGuard.save(context, "测试导入")

        let batch = ImportBatch(createdAt: now, sourceName: "Cookie 记账", txnIds: ids)
        ImportBatchStore.record(batch, defaults: defaults)
        XCTAssertEqual(ImportBatchStore.latest(defaults: defaults, now: now)?.count, 3)

        let undone = ImportBatchStore.undo(
            batchId: batch.id,
            context: context,
            accounts: [seed.cash],
            defaults: defaults,
            now: now
        )
        XCTAssertEqual(undone, 3)
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        XCTAssertEqual(all.filter { $0.deletedAt != nil }.count, 3, "整批进回收站")
        // 阶段 2：撤销后批次保留在历史并标记已撤销（30 天内可核对），不再从列表移除。
        XCTAssertEqual(ImportBatchStore.latest(defaults: defaults, now: now)?.id, batch.id)
        XCTAssertEqual(ImportBatchStore.latest(defaults: defaults, now: now)?.isRevoked, true)

        // 撤销后进入回收站，可单笔恢复
        XCTAssertTrue(CaptureWriter.restore(txnId: ids[0], context: context, accounts: [seed.cash]))
    }

    func testMerchantRuleKeyNormalize() {
        XCTAssertEqual(MerchantRuleKey.normalize(" 星巴克 有限公司 "), "星巴克")
        XCTAssertEqual(MerchantRuleKey.normalize("星巴克股份有限公司"), "星巴克")
    }
}

// MARK: - 截图 6 字段 + URL / 表单

final class CaptureScreenshotAndIntakeTests: XCTestCase {

    private func line(_ text: String, height: CGFloat = 0.02) -> OCRLine {
        OCRLine(text: text, height: height)
    }

    func testScreenshotParserExtractsDateAndFieldConfidence() {
        let lines = [
            line("付款成功", height: 0.03),
            line("¥32.50", height: 0.08),
            line("收款方：星巴克", height: 0.025),
            line("付款方式 招商银行信用卡(5678)", height: 0.02),
            line("2026-12-17 14:32", height: 0.02)
        ]
        let parsed = ScreenshotParser.parse(lines: lines)
        XCTAssertEqual(parsed.amountMinor, 3250)
        XCTAssertEqual(parsed.payee, "星巴克")
        XCTAssertNotNil(parsed.date)
        let comps = parsed.date.map { AppCalendar.gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
        XCTAssertEqual(comps?.year, 2026)
        XCTAssertEqual(comps?.month, 12)
        XCTAssertEqual(comps?.day, 17)
        XCTAssertEqual(comps?.hour, 14)
        XCTAssertEqual(comps?.minute, 32)
        XCTAssertGreaterThanOrEqual(parsed.amountConfidence, 0.9)
        XCTAssertGreaterThanOrEqual(parsed.payeeConfidence, 0.9)
        XCTAssertGreaterThanOrEqual(parsed.dateConfidence, 0.9)
    }

    func testScreenshotCaptureDraftHasSixFieldsAndAlwaysNeedsConfirm() {
        let bookId = UUID()
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let credit = Account(bookId: bookId, name: "招行信用卡", type: .credit)
        credit.bankId = "cmb"
        credit.cardTail = "5678"
        let catalog = CaptureCatalog.make(categories: [food], accounts: [credit], rules: [], bookId: bookId)

        let lines = [
            line("付款成功", height: 0.03),
            line("¥32.50", height: 0.08),
            line("收款方：星巴克", height: 0.025),
            line("招商银行信用卡(5678)", height: 0.02),
            line("2026-12-17 14:32", height: 0.02)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog)
        XCTAssertEqual(draft.source, .screenshot)
        XCTAssertEqual(draft.amountMinor, 3250)
        XCTAssertEqual(draft.payee, "星巴克")
        XCTAssertNotNil(draft.occurredAt)
        XCTAssertEqual(draft.categoryId, food.id)
        XCTAssertEqual(draft.accountId, credit.id)
        XCTAssertTrue(draft.warnings.contains { $0.contains("请核对") })
        XCTAssertFalse(draft.canAutoCommit, "截图即使字段齐全也必须先确认")
    }

    func testScreenshotCaptureDraftCarriesParsedNote() {
        let bookId = UUID()
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let catalog = CaptureCatalog.make(categories: [food], accounts: [], rules: [], bookId: bookId)
        let lines = [
            line("付款成功", height: 0.03),
            line("¥32.50", height: 0.08),
            line("收款方：星巴克", height: 0.025),
            line("交易说明：和同事午饭", height: 0.02),
            line("2026-12-17 14:32", height: 0.02)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog)
        XCTAssertEqual(draft.note, "和同事午饭")
    }

    func testScreenshotCaptureDraftUsesHubEntriesAndActualDirection() {
        let bookId = UUID()
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let travel = Ledger.Category(bookId: bookId, name: "旅行", kind: .expense)
        let salary = Ledger.Category(bookId: bookId, name: "工资", kind: .income)
        let rule = MerchantRule(
            payeeKey: "星河咖啡", categoryId: travel.id, bookId: bookId,
            kindRaw: RuleLayer.userConfirmed.rawValue
        )
        let catalog = CaptureCatalog.make(
            categories: [food, travel, salary], accounts: [], rules: [rule], bookId: bookId
        )

        // OCR 用户规则命中：即使内置词库把「咖啡」归餐饮，用户确认层仍压过内置层
        let lines = [
            line("付款成功", height: 0.03),
            line("¥32.50", height: 0.08),
            line("收款方：星河咖啡", height: 0.025),
            line("2026-12-17 14:32", height: 0.02)
        ]
        let draft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog)
        XCTAssertEqual(draft.type, .expense, "「收款方」是商户标签不能误判为收入")
        XCTAssertEqual(draft.categoryId, travel.id)

        // 明确工资入账截图：方向判为收入并走收入分类池
        let incomeLines = [
            line("已存入零钱", height: 0.03),
            line("¥5000.00", height: 0.08),
            line("工资到账", height: 0.025),
            line("2026-12-17 09:00", height: 0.02)
        ]
        let incomeDraft = ScreenshotImportService.makeCaptureDraft(from: incomeLines, catalog: catalog)
        XCTAssertEqual(incomeDraft.type, .income)
        XCTAssertEqual(incomeDraft.categoryId, salary.id)
    }

    func testURLAddProducesDraftAndIsIdempotent() {
        let bookId = UUID()
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let catalog = CaptureCatalog.make(categories: [food], accounts: [], rules: [], bookId: bookId)
        let suite = "capture.url.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_215)

        let url = URL(string: "ledger://add?sentence=%E5%8D%88%E9%A5%AD%2032&category=%E9%A4%90%E9%A5%AE&id=order-001")!
        let first = CaptureURLParser.handle(url, catalog: catalog, now: now, defaults: defaults)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.source, .url)
        XCTAssertEqual(first?.amountMinor, 3200)
        XCTAssertEqual(first?.categoryId, food.id)

        let duplicate = CaptureURLParser.handle(url, catalog: catalog, now: now.addingTimeInterval(3), defaults: defaults)
        XCTAssertNil(duplicate, "同一 id 在分钟窗口内重复触发只记一次")

        XCTAssertNil(CaptureURLParser.handle(URL(string: "ledger://import-screenshot")!, catalog: catalog, now: now, defaults: defaults))
    }

    func testCaptureFormOverridesAmountCategoryPayeeAndIncome() {
        let bookId = UUID()
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let salary = Ledger.Category(bookId: bookId, name: "工资", kind: .income)
        let catalog = CaptureCatalog.make(categories: [food, salary], accounts: [], rules: [], bookId: bookId)

        let form = CaptureForm(
            sentence: "发工资",
            amountYuan: 8000,
            categoryName: "工资",
            date: nil,
            dateString: "2026-12-01",
            note: "十二月",
            payee: nil,
            isIncome: true,
            sourceText: nil
        )
        let draft = form.makeDraft(catalog: catalog, source: .intent)
        XCTAssertEqual(draft.amountMinor, 800000)
        XCTAssertEqual(draft.type, .income)
        XCTAssertEqual(draft.categoryId, salary.id)
        XCTAssertEqual(draft.note, "十二月")
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, 0.99)
        XCTAssertGreaterThanOrEqual(draft.confidence.category, 0.99)
        XCTAssertTrue(draft.canAutoCommit)
        let comps = draft.occurredAt.map { AppCalendar.gregorian.dateComponents([.month, .day], from: $0) }
        XCTAssertEqual(comps?.month, 12)
        XCTAssertEqual(comps?.day, 1)
    }
}

// MARK: - 财务大脑卡

final class BrainCardEngineTests: XCTestCase {
    private let bookId = UUID()
    private let now = AppCalendar.gregorian.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!

    private func day(_ offset: Int) -> Date {
        AppCalendar.gregorian.date(byAdding: .day, value: offset, to: now)!
    }

    func testStatementDueAndOverdue() {
        let account = Account(bookId: bookId, name: "招行信用卡", type: .credit)
        let dueSoon = Statement(accountId: account.id, periodMonth: "2026-12", billAmountMinor: 50000, minimumPaymentMinor: 5000, dueDate: day(2))
        let overdue = Statement(accountId: account.id, periodMonth: "2026-11", billAmountMinor: 30000, minimumPaymentMinor: 3000, dueDate: day(-1))
        let far = Statement(accountId: account.id, periodMonth: "2027-01", billAmountMinor: 10000, minimumPaymentMinor: 1000, dueDate: day(20))
        let cards = BrainCardEngine.make(
            txns: [], accounts: [account], categories: [], statements: [dueSoon, overdue, far], now: now
        )
        XCTAssertEqual(cards.filter { $0.kind == .due }.count, 2)
        XCTAssertEqual(cards.first?.kind, .due)
        XCTAssertEqual(cards.first?.tintKey, "danger", "逾期优先且用 danger")
        XCTAssertTrue(cards.contains { $0.title.contains("已逾期") })
        XCTAssertTrue(cards.contains { $0.title.contains("2 天后到期") })
        XCTAssertEqual(cards.first?.action, .openAssets)
    }

    func testDuplicateExpenseAnomaly() {
        let account = Account(bookId: bookId, name: "现金", type: .cash)
        let morning = day(0).addingTimeInterval(-3600)
        let first = Txn(bookId: bookId, type: .expense, amountMinor: 3200, accountId: account.id, occurredAt: morning, payee: "星巴克", note: "拿铁")
        let second = Txn(bookId: bookId, type: .expense, amountMinor: 3200, accountId: account.id, occurredAt: morning.addingTimeInterval(60), payee: "星巴克", note: "拿铁")
        let cards = BrainCardEngine.make(txns: [first, second], accounts: [account], categories: [], now: now)
        let dup = cards.first { $0.kind == .anomaly }
        XCTAssertNotNil(dup)
        XCTAssertTrue(dup?.title.contains("可能重复记账") ?? false)
        XCTAssertEqual(dup?.action, .openTransactions)
    }

    func testBudgetOverrunAnomaly() {
        let account = Account(bookId: bookId, name: "现金", type: .cash)
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let budget = Budget(bookId: bookId, categoryId: food.id, limitMinor: 10000)
        let txns = [
            Txn(bookId: bookId, type: .expense, amountMinor: 8000, accountId: account.id, occurredAt: day(-2), categoryId: food.id),
            Txn(bookId: bookId, type: .expense, amountMinor: 5000, accountId: account.id, occurredAt: day(-1), categoryId: food.id)
        ]
        let cards = BrainCardEngine.make(
            txns: txns, accounts: [account], categories: [food], budgets: [budget], now: now
        )
        let card = cards.first { $0.id.hasPrefix("anomaly.budget") }
        XCTAssertNotNil(card)
        XCTAssertEqual(card?.tintKey, "danger")
        XCTAssertTrue(card?.title.contains("餐饮") ?? false)
        XCTAssertTrue(card?.title.contains("已超出") ?? false)
    }

    func testPriceJumpAnomaly() {
        let account = Account(bookId: bookId, name: "现金", type: .cash)
        let txns = [
            Txn(bookId: bookId, type: .expense, amountMinor: 3000, accountId: account.id, occurredAt: day(-10), payee: "星巴克"),
            Txn(bookId: bookId, type: .expense, amountMinor: 3000, accountId: account.id, occurredAt: day(-5), payee: "星巴克"),
            Txn(bookId: bookId, type: .expense, amountMinor: 4000, accountId: account.id, occurredAt: day(-1), payee: "星巴克")
        ]
        let cards = BrainCardEngine.make(txns: txns, accounts: [account], categories: [], now: now)
        let card = cards.first { $0.id.hasPrefix("anomaly.price") }
        XCTAssertNotNil(card)
        XCTAssertEqual(card?.title, "一笔消费比平时高")
        XCTAssertTrue(card?.detail.contains("星巴克") ?? false)
    }

    func testPendingClaimsAndUncategorized() {
        let account = Account(bookId: bookId, name: "现金", type: .cash)
        let claim = Claim(bookId: bookId, title: "十二月报销", periodMonth: "2026-12")
        let txn = Txn(bookId: bookId, type: .expense, amountMinor: 12000, accountId: account.id, occurredAt: day(-1))
        txn.isReimbursable = true
        txn.claimId = claim.id
        let cards = BrainCardEngine.make(txns: [txn], accounts: [account], categories: [], claims: [claim], now: now)
        XCTAssertTrue(cards.contains { $0.id.hasPrefix("pending.claims") && $0.action == .openClaims })
        XCTAssertTrue(cards.contains { $0.id.hasPrefix("pending.uncategorized") })
    }

    func testRecurringDueCardAndLimitAndIgnore() {
        let account = Account(bookId: bookId, name: "现金", type: .cash)
        let rule = RecurringRule(bookId: bookId, title: "房租", templateType: .expense, amountMinor: 320000, accountId: account.id, frequency: .monthly, startDate: day(1))
        let cards = BrainCardEngine.make(txns: [], accounts: [account], categories: [], recurring: [rule], now: now)
        XCTAssertTrue(cards.contains { $0.id.hasPrefix("due.recurring") && $0.action == .openRecurring })

        // 多个来源同时存在时最多 3 张
        let statement = Statement(accountId: account.id, periodMonth: "2026-12", billAmountMinor: 10000, minimumPaymentMinor: 1000, dueDate: day(0))
        let many = BrainCardEngine.make(
            txns: [], accounts: [account], categories: [], statements: [statement], recurring: [rule], now: now, limit: 1
        )
        XCTAssertEqual(many.count, 1)

        let all = BrainCardEngine.make(
            txns: [], accounts: [account], categories: [], statements: [statement], recurring: [rule], now: now
        )
        XCTAssertLessThanOrEqual(all.count, 3)
        if let first = all.first {
            let filtered = BrainCardEngine.make(
                txns: [], accounts: [account], categories: [], statements: [statement], recurring: [rule], now: now, ignored: [first.id]
            )
            XCTAssertFalse(filtered.contains { $0.id == first.id })
        }
    }

    func testBrainCardIgnoreStoreExpires() {
        let suite = "capture.brain.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        BrainCardIgnoreStore.ignore("card.a", days: 7, defaults: defaults, now: now)
        XCTAssertTrue(BrainCardIgnoreStore.ignoredKeys(defaults: defaults, now: now.addingTimeInterval(60)).contains("card.a"))
        XCTAssertFalse(BrainCardIgnoreStore.ignoredKeys(defaults: defaults, now: now.addingTimeInterval(8 * 86400)).contains("card.a"))
    }
}
