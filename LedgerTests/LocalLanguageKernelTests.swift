import XCTest
import Foundation
@testable import Ledger

/// 切句、三种入口模式严格隔离、流水草稿与 TextDraftParser 金额接入测试（数据全部自编）。
final class LocalLanguageKernelTests: XCTestCase {
    private var testCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone.current
        return cal
    }

    /// 固定时间：2026-12-17 10:00（周四，Asia/Shanghai）
    private var fixedNow: Date {
        testCalendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 0))!
    }

    private func context(
        categoryNames: [String] = [],
        accountNames: [String] = []
    ) -> LocalParseContext {
        LocalParseContext(
            categoryNames: categoryNames,
            accountNames: accountNames,
            now: fixedNow,
            calendar: testCalendar
        )
    }

    // MARK: - 切句 splitUtterances（11 个）

    func testSplitClassicCommaThenSentence() {
        let parts = LocalLanguageKernel.splitUtterances("午饭32.5，打车18块5，然后超市买了200")
        XCTAssertEqual(parts, ["午饭32.5", "打车18块5", "超市买了200"])
    }

    func testSplitProtectsThousandsComma() {
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("花了1,234元，又花了56元"), ["花了1,234元", "又花了56元"])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("花了1,234.56元,又花了56元"), ["花了1,234.56元", "又花了56元"])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("收入1,234,567元，支出2,000元"), ["收入1,234,567元", "支出2,000元"])
    }

    func testSplitDoesNotCutDecimalPointOrSpokenAmount() {
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("32.5"), ["32.5"])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("三百块五毛"), ["三百块五毛"])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("一万二"), ["一万二"])
    }

    func testSplitHaiYouBeforeChineseAmountStaysTogether() {
        let parts = LocalLanguageKernel.splitUtterances("微信零钱还有八百五，支付宝余额一千二")
        XCTAssertEqual(parts, ["微信零钱还有八百五", "支付宝余额一千二"])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("卡里还有五百"), ["卡里还有五百"])
    }

    func testSplitHaiYouBeforeNewItemSplits() {
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("买菜花了50还有打车花了20"), ["买菜花了50", "打车花了20"])
    }

    func testSplitAllPunctuationDelimitersAndEmptyRemoval() {
        XCTAssertEqual(
            LocalLanguageKernel.splitUtterances("午饭32块。\n超市花50；买书20、本子5元"),
            ["午饭32块", "超市花50", "买书20", "本子5元"]
        )
        XCTAssertEqual(LocalLanguageKernel.splitUtterances(""), [])
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("，。；\n、"), [])
    }

    func testSplitDelimitersThenNextAlsoThenExtraBuy() {
        let parts = LocalLanguageKernel.splitUtterances("买鞋花300接着买书50另外买笔20再买本子5元又买了橡皮2块")
        XCTAssertEqual(parts, ["买鞋花300", "买书50", "买笔20", "本子5元", "橡皮2块"])
    }

    func testSecondarySplitSpokenWithoutComma() {
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("午饭32块打车18块"), ["午饭32块", "打车18块"])
    }

    func testSecondarySplitDoesNotBreakCorrectionSentence() {
        XCTAssertEqual(LocalLanguageKernel.splitUtterances("花了32块不对是30块"), ["花了32块不对是30块"])
    }

    func testSplitNormalizesFullWidthDigitsInsideSegments() {
        let parts = LocalLanguageKernel.splitUtterances("午饭３２块，打车１８．５元")
        XCTAssertEqual(parts, ["午饭32块", "打车18.5元"])
    }

    func testSplitCardAndLimitContinuationKeepsPureSplitSyntactic() {
        // splitUtterances 只做纯句法切分；账户续句合并由账户解析负责
        let parts = LocalLanguageKernel.splitUtterances("中行信用卡尾号0000额度五万，已用额度八千")
        XCTAssertEqual(parts, ["中行信用卡尾号0000额度五万", "已用额度八千"])
    }

    // MARK: - 统一入口与三种模式严格隔离（9 个）

    func testUnifiedParseReturnsMatchingCaseForEachMode() {
        let r1 = LocalLanguageKernel.parse("午饭32块", mode: .ledgerEntry, context: context())
        guard case .ledgerItems(let items1) = r1 else { return XCTFail("期望 ledgerItems") }
        XCTAssertEqual(items1.first?.amountMinor, 3200)

        let r2 = LocalLanguageKernel.parse("招行卡余额五千", mode: .accountSetup, context: context())
        guard case .accountSetup(let items2) = r2 else { return XCTFail("期望 accountSetup") }
        XCTAssertEqual(items2.first?.balanceMinor, 500000)
        XCTAssertEqual(items2.first?.openingBalanceMinor, 500000)

        let r3 = LocalLanguageKernel.parse("招行卡余额五千", mode: .accountCalibration, context: context())
        guard case .accountCalibration(let items3) = r3 else { return XCTFail("期望 accountCalibration") }
        XCTAssertEqual(items3.first?.targetSignedBalanceMinor, 500000)
    }

    func testLedgerModeOnBalanceStatementDoesNotBookBalanceAsExpense() throws {
        let result = LocalLanguageKernel.parse("招行卡余额五千", mode: .ledgerEntry, context: context())
        guard case .ledgerItems(let items) = result else { return XCTFail("期望 .ledgerItems case") }
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertNil(item.amountMinor, "账户余额陈述不应把余额硬填成消费金额")
        XCTAssertTrue(item.warnings.contains(where: { $0.contains("这像是在说账户余额，不是一笔消费") }))
    }

    func testAccountSetupModeOnExpenseSentenceReturnsEmptyNotLedgerItems() {
        let result = LocalLanguageKernel.parse("午饭花了32块", mode: .accountSetup, context: context())
        guard case .accountSetup(let drafts) = result else { return XCTFail("绝不跨模式返回 ledgerItems") }
        XCTAssertTrue(drafts.isEmpty)
        XCTAssertEqual(result.ledgerItems, nil)
        XCTAssertEqual(LocalLanguageKernel.parseAccountSetups("午饭花了32块"), [])
    }

    func testAccountCalibrationModeOnExpenseSentenceReturnsEmptyNotLedgerItems() {
        let result = LocalLanguageKernel.parse("午饭花了32块", mode: .accountCalibration, context: context())
        guard case .accountCalibration(let drafts) = result else { return XCTFail("绝不跨模式返回 ledgerItems") }
        XCTAssertTrue(drafts.isEmpty)
        XCTAssertNil(result.ledgerItems)
    }

    func testLedgerModeMultiUtteranceProducesOnlyLedgerDrafts() {
        let result = LocalLanguageKernel.parse(
            "午饭32.5，打车18块5，然后超市买了200",
            mode: .ledgerEntry,
            context: context(categoryNames: ["餐饮", "交通", "日用"])
        )
        guard case .ledgerItems(let items) = result else { return XCTFail("期望 .ledgerItems") }
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.map(\.amountMinor), [3250, 1850, 20000])
        XCTAssertEqual(items.map(\.categoryNameHint), ["餐饮", "交通", "日用"])
        XCTAssertEqual(result.accountSetups, nil)
        XCTAssertNil(result.accountCalibrations)
    }

    func testExplicitEntryMethodsNeverMixDraftTypes() {
        let ledgers = LocalLanguageKernel.parseLedgerEntries("微信零钱还有八百五，支付宝余额一千二", context: context())
        // 在 ledgerEntry 模式下只产 LedgerItemDraft（结构体类型保证无账户期初字段）
        XCTAssertEqual(ledgers.count, 2)

        let setups = LocalLanguageKernel.parseAccountSetups("午饭32，微信零钱还有八百五", context: context())
        XCTAssertEqual(setups.count, 1, "午饭32 不是账户建账句，只保留微信零钱建账草稿")
        XCTAssertEqual(setups.first?.balanceMinor, 85000)
    }

    func testResultConvenienceAccessorsMatchCases() {
        let lr = LocalLanguageKernel.parse("午饭32块", mode: .ledgerEntry, context: context())
        XCTAssertNotNil(lr.ledgerItems)
        XCTAssertNil(lr.accountSetups)
        XCTAssertNil(lr.accountCalibrations)

        let sr = LocalLanguageKernel.parse("现金有一千五", mode: .accountSetup, context: context())
        XCTAssertNotNil(sr.accountSetups)
        XCTAssertNil(sr.ledgerItems)
    }

    func testDeterministicWithSameInjectedNowAndCalendar() {
        let c = context(categoryNames: ["餐饮", "交通"])
        let a = LocalLanguageKernel.parse("昨天午饭32块，今天打车18块5", mode: .ledgerEntry, context: c)
        let b = LocalLanguageKernel.parse("昨天午饭32块，今天打车18块5", mode: .ledgerEntry, context: c)
        XCTAssertEqual(a, b, "纯函数在相同输入与注入时间下结果完全一致")
    }

    // MARK: - LedgerItemDraft 字段抽取（12 个）

    func testLedgerDirectionExpenseIncomeRefundTransfer() throws {
        let c = context()
        let expense = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("午饭花了32块", context: c).first)
        XCTAssertEqual(expense.direction, .expense)
        XCTAssertEqual(expense.typeRaw, "expense")

        let income = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("工资到账一万二", context: c).first)
        XCTAssertEqual(income.direction, .income)
        XCTAssertEqual(income.amountMinor, 1_200_000)

        let refund = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("昨天瑞幸退款32", context: c).first)
        XCTAssertEqual(refund.direction, .refund)
        XCTAssertEqual(refund.amountMinor, 3200)
        XCTAssertEqual(refund.payee, "瑞幸")

        let transfer = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("给张三转账500", context: c).first)
        XCTAssertEqual(transfer.direction, .transfer)
        XCTAssertEqual(transfer.payee, "张三")
        XCTAssertEqual(transfer.amountMinor, 50000)
    }

    func testLedgerCategoryHintUsesPassedCandidatesAndBuiltInFallback() throws {
        let cWithCandidates = context(categoryNames: ["交通", "餐饮", "日用", "工资"])
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("午饭32块", context: cWithCandidates).first?.categoryNameHint, "餐饮")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("打车23块", context: cWithCandidates).first?.categoryNameHint, "交通")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("工资到账8000", context: cWithCandidates).first?.categoryNameHint, "工资")

        let cEmpty = context(categoryNames: [])
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("瑞幸咖啡19.9", context: cEmpty).first?.categoryNameHint, "餐饮")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("充话费50元", context: cEmpty).first?.categoryNameHint, "话费")
    }

    func testLedgerCategoryHintRespectsCategoryContainmentMatching() throws {
        let customNames = ["餐饮美食", "出行交通"]
        let c = context(categoryNames: customNames)
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("午饭32块", context: c).first?.categoryNameHint, "餐饮美食")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("地铁5元", context: c).first?.categoryNameHint, "出行交通")
    }

    func testV14CategoryTargetsAndAliasGroups() throws {
        // 空候选直接给 v14 内置 target（不再出现「通讯」「交通」等旧一级名）
        let empty = context(categoryNames: [])
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("加油200元", context: empty).first?.categoryNameHint, "养车用车")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("装宽带300元", context: empty).first?.categoryNameHint, "宽带网络")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("买面膜88元", context: empty).first?.categoryNameHint, "美妆护肤")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("换冰箱2000元", context: empty).first?.categoryNameHint, "家用电器")

        // 候选池仍是旧分类名时按别名组返回候选原字符串
        let legacy = context(categoryNames: ["通讯", "交通"])
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("充话费50元", context: legacy).first?.categoryNameHint, "通讯")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("地铁5元", context: legacy).first?.categoryNameHint, "交通")
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("加油200元", context: legacy).first?.categoryNameHint, "交通")

        let broadband = context(categoryNames: ["宽带"])
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("装宽带300元", context: broadband).first?.categoryNameHint, "宽带")
    }

    func testLedgerAccountNameHintPrefersExistingAccountNames() throws {
        let c = context(accountNames: ["招行储蓄卡", "招行信用卡", "微信零钱"])
        let item = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("用招行信用卡午饭32块", context: c).first)
        XCTAssertEqual(item.accountNameHint, "招行信用卡")

        let item2 = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("招行储蓄卡消费50元", context: c).first)
        XCTAssertEqual(item2.accountNameHint, "招行储蓄卡")
    }

    func testLedgerAccountNameHintFallsBackToBankKeyword() throws {
        let item = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("用微信扫码买水5元", context: context()).first)
        XCTAssertEqual(item.accountNameHint, "微信")
    }

    func testLedgerDatesRelativeWordsWithInjectedNow() throws {
        let c = context()
        let today = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("今天午饭32块", context: c).first)
        XCTAssertEqual(today.daysAgoHint, 0)
        XCTAssertEqual(today.dateHint, testCalendar.startOfDay(for: fixedNow))

        let yesterday = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("昨天打车18块", context: c).first)
        XCTAssertEqual(yesterday.daysAgoHint, 1)
        XCTAssertEqual(yesterday.dateHint, testCalendar.date(byAdding: .day, value: -1, to: testCalendar.startOfDay(for: fixedNow)))

        let dayBefore = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("前天买书50元", context: c).first)
        XCTAssertEqual(dayBefore.daysAgoHint, 2)

        let threeDays = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("大前天吃饭60元", context: c).first)
        XCTAssertEqual(threeDays.daysAgoHint, 3)
    }

    func testLedgerDatesNDaysAgoAndMonthDay() throws {
        let c = context()
        let fiveDays = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("5天前加油200元", context: c).first)
        XCTAssertEqual(fiveDays.daysAgoHint, 5)
        XCTAssertEqual(fiveDays.dateHint, testCalendar.date(byAdding: .day, value: -5, to: testCalendar.startOfDay(for: fixedNow)))

        let cnDays = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("三天前停车10元", context: c).first)
        XCTAssertEqual(cnDays.daysAgoHint, 3)

        let md = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("12月5日买衣服299元", context: c).first)
        let comps = try XCTUnwrap(md.dateHint.map { testCalendar.dateComponents([.year, .month, .day], from: $0) })
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 5)
        XCTAssertEqual(md.daysAgoHint, 12)
        XCTAssertEqual(md.amountMinor, 29900)
    }

    func testLedgerFullDateAndNoDateNil() throws {
        let c = context()
        let full = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("2026-12-01 午饭 32", context: c).first)
        let comps = try XCTUnwrap(full.dateHint.map { testCalendar.dateComponents([.year, .month, .day], from: $0) })
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)
        XCTAssertEqual(full.amountMinor, 3200)

        let noDate = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("午饭32块", context: c).first)
        XCTAssertNil(noDate.dateHint)
        XCTAssertNil(noDate.daysAgoHint)
    }

    func testLedgerCorrectionPicksCorrectedAmount() throws {
        let c = context()
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("午饭 38 不对是 32", context: c).first?.amountMinor, 3200)
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("午饭 不是 38 是 32", context: c).first?.amountMinor, 3200)
        XCTAssertEqual(LocalLanguageKernel.parseLedgerEntries("午饭 38 不是 32", context: c).first?.amountMinor, 3800)
    }

    func testLedgerNoteExtraction() throws {
        let item = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("午饭32块备注：和同事", context: context()).first)
        XCTAssertEqual(item.note, "和同事")
        XCTAssertEqual(item.amountMinor, 3200)
    }

    func testLedgerMultipleAmountsAddsVerificationWarning() throws {
        let item = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("原价99优惠10实付89", context: context()).first)
        XCTAssertEqual(item.amountMinor, 8900)
        XCTAssertFalse(item.warnings.isEmpty)
    }

    func testLedgerMissingAmountProducesNilAndWarning() throws {
        let item = try XCTUnwrap(LocalLanguageKernel.parseLedgerEntries("今天很开心", context: context()).first)
        XCTAssertNil(item.amountMinor)
        XCTAssertFalse(item.warnings.isEmpty)
        XCTAssertGreaterThanOrEqual(item.confidence, 0.0)
        XCTAssertLessThanOrEqual(item.confidence, 1.0)
    }

    // MARK: - 交付 3：TextDraftParser 金额接入零回归与新能力（6 个）

    func testTextDraftParserChineseNumberDelegatesWithoutBreakingStandard() {
        XCTAssertEqual(TextDraftParser.chineseNumber("三十五"), 35)
        XCTAssertEqual(TextDraftParser.chineseNumber("一百零五"), 105)
        XCTAssertEqual(TextDraftParser.chineseNumber("三千二"), 3200)
        XCTAssertEqual(TextDraftParser.chineseNumber("一万二"), 12000)
        XCTAssertEqual(TextDraftParser.chineseNumber("三百五"), 350)
    }

    func testTextDraftParserColloquialBareAmountInSentence() {
        let parser = TextDraftParser(source: .text, now: fixedNow, calendar: testCalendar)
        XCTAssertEqual(parser.parse("午饭三千二").amountMinor, 320000)
        XCTAssertEqual(parser.parse("工资一万二").amountMinor, 1_200_000)
        XCTAssertEqual(parser.parse("花了三百五").amountMinor, 35000)
    }

    func testTextDraftParserChineseKuaiBareJiaoAndZeroFen() {
        let parser = TextDraftParser(source: .text, now: fixedNow, calendar: testCalendar)
        XCTAssertEqual(parser.parse("午饭三块五").amountMinor, 350)
        XCTAssertEqual(parser.parse("三十块零五").amountMinor, 3005)
        XCTAssertEqual(parser.parse("午饭两块五毛八").amountMinor, 258)
    }

    func testTextDraftParserExistingArabicAndJiaoFenUnchanged() {
        let parser = TextDraftParser(source: .text, now: fixedNow, calendar: testCalendar)
        XCTAssertEqual(parser.parse("午饭 32块5分").amountMinor, 3205)
        XCTAssertEqual(parser.parse("午饭 32块5毛").amountMinor, 3250)
        XCTAssertEqual(parser.parse("午饭 32块5").amountMinor, 3250)
        XCTAssertEqual(parser.parse("午饭 一万块").amountMinor, 1_000_000)
        XCTAssertNil(parser.parse("午饭 99999999999999999999块").amountMinor)
    }

    func testTextDraftParserExistingDiscountAndCorrectionUnchanged() {
        let parser = TextDraftParser(source: .text, now: fixedNow, calendar: testCalendar)
        XCTAssertEqual(parser.parse("午饭 38 不对是 32").amountMinor, 3200)
        XCTAssertEqual(parser.parse("午饭 38 不是 32").amountMinor, 3800)
        let discount = parser.parse("原价 99 优惠 10 实付 89")
        XCTAssertEqual(discount.amountMinor, 8900)
        XCTAssertFalse(discount.warnings.isEmpty)
    }

    func testTextDraftParserNoiseMaskingUnchanged() {
        let parser = TextDraftParser(source: .text, now: fixedNow, calendar: testCalendar)
        XCTAssertEqual(parser.parse("中午 12:30 午饭 32 备注：和同事").amountMinor, 3200)
        XCTAssertEqual(parser.parse("用尾号1234的卡 午饭 32").amountMinor, 3200)
        XCTAssertEqual(parser.parse("12月3日 买菜 58").amountMinor, 5800)
    }
}
