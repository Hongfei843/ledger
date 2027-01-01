import XCTest
@testable import Ledger

/// 统一记账入口解析桥 `UnifiedEntryParser` 与语音/文字入口接入测试。
/// 数据全部合成虚构：固定 `now`（2026-12-17 10:00 周四）与 `AppCalendar.gregorian`，卡尾全用 `"1234"`。
final class UnifiedEntryParserTests: XCTestCase {

    private let calendar = AppCalendar.gregorian

    /// 固定时间：2026-12-17 10:00（周四）
    private var fixedNow: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 0))!
    }

    private var foodId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000001")! }
    private var transitId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000002")! }
    private var shoppingId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000003")! }
    private var clothingId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000004")! }
    private var dailyId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000005")! }
    private var salaryId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000101")! }
    private var refundCategoryId: UUID { UUID(uuidString: "10000000-0000-0000-0000-000000000102")! }

    private var cashId: UUID { UUID(uuidString: "20000000-0000-0000-0000-000000000001")! }
    private var cmbDebitId: UUID { UUID(uuidString: "20000000-0000-0000-0000-000000000002")! }
    private var yebId: UUID { UUID(uuidString: "20000000-0000-0000-0000-000000000003")! }

    private func makeCatalog(merchantRules: [String: UUID] = [:]) -> CaptureCatalog {
        let categories = [
            CaptureCatalog.CategoryRef(id: foodId, name: "餐饮", kind: .expense),
            CaptureCatalog.CategoryRef(id: transitId, name: "交通出行", kind: .expense),
            CaptureCatalog.CategoryRef(id: shoppingId, name: "购物", kind: .expense),
            CaptureCatalog.CategoryRef(id: clothingId, name: "服饰鞋包", kind: .expense),
            CaptureCatalog.CategoryRef(id: dailyId, name: "日用", kind: .expense),
            CaptureCatalog.CategoryRef(id: salaryId, name: "工资", kind: .income),
            CaptureCatalog.CategoryRef(id: refundCategoryId, name: "退款", kind: .income)
        ]
        let accounts = [
            CaptureCatalog.AccountRef(id: cashId, name: "现金", bankId: nil, cardTail: nil, type: .cash),
            CaptureCatalog.AccountRef(id: cmbDebitId, name: "招商银行储蓄卡", bankId: "cmb", cardTail: "1234", type: .debit),
            CaptureCatalog.AccountRef(id: yebId, name: "余额宝", bankId: "yeb", cardTail: nil, type: .ewallet)
        ]
        return CaptureCatalog(
            categories: categories,
            accounts: accounts,
            merchantRules: merchantRules,
            lastAccountId: nil,
            lastCategoryId: nil
        )
    }

    private func parse(_ text: String, catalog: CaptureCatalog? = nil, source: CaptureSource = .voice) -> UnifiedEntryParseResult {
        UnifiedEntryParser.parse(
            text,
            catalog: catalog ?? makeCatalog(),
            source: source,
            now: fixedNow,
            calendar: calendar
        )
    }

    // MARK: - 口语金额增强与尾零省略

    func testSpokenSupermarketJiaoFenExact() {
        let result = parse("昨天超市 一百二十八块五")
        let draft = result.primary
        XCTAssertEqual(draft.amountMinor, 12850, "一百二十八块五 = 128.50 元 = 12850 分")
        XCTAssertTrue(draft.hasValidAmount)
        XCTAssertEqual(draft.type, .expense)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, 0.85)
        XCTAssertLessThanOrEqual(draft.confidence.amount, 1.0)
        XCTAssertEqual(result.items.count, 1)
    }

    func testSpokenLunchSanBaiKuaiWuMaoExact() {
        let draft = parse("午饭三百块五毛").primary
        XCTAssertEqual(draft.amountMinor, 30050, "三百块五毛 = 300.50 元 = 30050 分")
        XCTAssertTrue(draft.hasValidAmount)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, 0.85)
        XCTAssertEqual(draft.categoryId, foodId)
    }

    func testSpokenShoesQianErTrailingZero() {
        let draft = parse("买了双鞋三千二").primary
        XCTAssertEqual(draft.amountMinor, 320000, "三千二 = 3200 元 = 320000 分，不能算成 3002")
        XCTAssertNotEqual(draft.amountMinor, 300200)
        XCTAssertTrue(draft.hasValidAmount)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, 0.6)
        XCTAssertLessThanOrEqual(draft.confidence.amount, 1.0)
    }

    func testSanQianErVsSanWanErDistinguish() {
        let qian = parse("三千二").primary
        let wan = parse("三万二").primary
        XCTAssertEqual(qian.amountMinor, 320000, "三千二 = 3200 元 = 320,000 分")
        XCTAssertEqual(wan.amountMinor, 3_200_000, "三万二 = 32000 元 = 3,200,000 分")
        XCTAssertNotEqual(qian.amountMinor, wan.amountMinor)
        XCTAssertTrue(qian.hasValidAmount && wan.hasValidAmount)
    }

    // MARK: - 标准金额 / 收入 / 改口 / 退款不退步

    func testStandardLunchKeepsHighConfidenceAutoCommitThreshold() {
        let draft = parse("午饭 32 块").primary
        XCTAssertEqual(draft.amountMinor, 3200)
        XCTAssertEqual(draft.type, .expense)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, FieldConfidence.highThreshold)
        XCTAssertEqual(draft.confidence.amount, 0.95, accuracy: 0.0001, "base 与 kernel 一致时原置信度不动")
        XCTAssertEqual(draft.categoryId, foodId)
        XCTAssertEqual(draft.source, .voice)
        XCTAssertTrue(draft.canAutoCommit)
    }

    func testSalaryIncomeAmountAndTypePreserved() {
        let draft = parse("工资到账 15000").primary
        XCTAssertEqual(draft.type, .income)
        XCTAssertEqual(draft.amountMinor, 1_500_000, "15000 元 = 1,500,000 分")
        XCTAssertEqual(draft.categoryId, salaryId)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, 0.9)
    }

    func testCorrectionPhrasesPickLastAmountNotPreCorrection() {
        XCTAssertEqual(parse("午饭 38 不对是 32").primary.amountMinor, 3200)
        XCTAssertEqual(parse("午饭 不是 38 是 32").primary.amountMinor, 3200)
        XCTAssertEqual(parse("午饭 38 不是 32").primary.amountMinor, 3800, "否定后面的 32，保留前面的 38")
        let draft = parse("午饭 38 不对是 32").primary
        XCTAssertNotEqual(draft.amountMinor, 3800)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, FieldConfidence.highThreshold)
    }

    func testRefundDirectionAndFlagPreserved() {
        let draft = parse("退款 25 元").primary
        XCTAssertEqual(draft.amountMinor, 2500)
        XCTAssertEqual(draft.type, .income, "TextDraftParser 退款方向为 income")
        XCTAssertEqual(draft.isRefund, true, "isRefund 标记原样保留")
        XCTAssertEqual(draft.categoryId, refundCategoryId)
    }

    func testDiscountOriginalVersusActualPaidPreserved() {
        let draft = parse("原价 99 优惠 10 实付 89").primary
        XCTAssertEqual(draft.amountMinor, 8900, "实付 89 优先于原价 99，不被多金额竞争带偏")
        XCTAssertFalse(draft.warnings.isEmpty)
    }

    // MARK: - 商户规则 / 卡尾 / 时段保留

    func testLearnedMerchantRuleBeatsKeywordAndPayeeAliasPreserved() {
        var rules: [String: UUID] = [:]
        rules[MerchantRuleKey.normalize("星巴克")] = shoppingId
        let catalog = makeCatalog(merchantRules: rules)
        let draft = parse("星巴克 32 块", catalog: catalog).primary
        XCTAssertEqual(draft.payee, "星巴克")
        XCTAssertGreaterThanOrEqual(draft.confidence.payee, 0.9)
        XCTAssertEqual(draft.categoryId, shoppingId, "已学商家规则优先于「星巴克→餐饮」关键词")
        XCTAssertGreaterThanOrEqual(draft.confidence.category, 0.9)
        XCTAssertEqual(draft.amountMinor, 3200)
    }

    func testAccountCardTailMatchPreserved() {
        let draft = parse("用尾号1234的卡午饭32块").primary
        XCTAssertEqual(draft.accountId, cmbDebitId)
        XCTAssertGreaterThanOrEqual(draft.confidence.account, 0.9)
        XCTAssertEqual(draft.amountMinor, 3200)
        XCTAssertEqual(draft.categoryId, foodId)
    }

    // MARK: - 融合冲突优先级与保守分支

    func testConflictAdoptsKernelForLiangJiaoSpokenAmount() {
        let baseOnly = TextDraftParser(catalog: makeCatalog(), source: .voice, now: fixedNow, calendar: calendar).parse("午饭三块两毛")
        XCTAssertEqual(baseOnly.amountMinor, 300, "确认旧解析器在「三块两毛」上存在 300/20 拆分缺陷（前提检查）")

        let draft = parse("午饭三块两毛").primary
        XCTAssertEqual(draft.amountMinor, 320, "融合后应采用内核完整匹配的三块两毛 = 320 分")
        XCTAssertTrue(draft.hasValidAmount)
        XCTAssertGreaterThanOrEqual(draft.confidence.amount, FieldConfidence.highThreshold)
        XCTAssertLessThanOrEqual(draft.confidence.amount, 0.96)
        XCTAssertFalse(draft.warnings.contains { $0.contains("听到多个金额") })
        XCTAssertFalse(draft.warnings.contains { $0.contains("没听出金额") })
    }

    func testUnitlessChineseConflictUsesConservativeConfidence() {
        let draft = parse("第2期还款一千二").primary
        XCTAssertEqual(draft.amountMinor, 120000, "排除「第2期」的 2，取一千二 = 1200 元 = 120000 分")
        XCTAssertTrue(draft.hasValidAmount)
        XCTAssertEqual(draft.confidence.amount, 0.75, accuracy: 0.0001, "纯无单位中文数字冲突时保守给 0.75 核对")
        XCTAssertLessThan(draft.confidence.amount, FieldConfidence.highThreshold)
    }

    func testOverlongDigitsOverflowNotBacktrackedIntoFakeAmount() {
        let draft = parse("午饭 99999999999999999999块").primary
        XCTAssertNil(draft.amountMinor, "20 位溢出数字拒绝入账，不能被内核回退截断成 16 位假金额")
        XCTAssertFalse(draft.hasValidAmount)
        XCTAssertTrue(draft.warnings.contains { $0.contains("没听出金额") })
    }

    // MARK: - 多笔切句与千分位保护

    func testMultiUtteranceThreeItemsNeverSummed() {
        let result = parse("午饭32块，打车18块5，然后超市花了200")
        XCTAssertEqual(result.items.count, 3)
        XCTAssertEqual(result.items.map { $0.amountMinor }, [3200, 1850, 20000])
        XCTAssertEqual(result.items.map { $0.categoryId }, [foodId, transitId, dailyId]) // 「超市」按 TextDraftParser 规则归「日用」dailyId
        XCTAssertTrue(result.items.allSatisfy { $0.hasValidAmount })
        XCTAssertTrue(result.rejectedAccountBalanceNotice == nil)
        XCTAssertEqual(result.primary.amountMinor, 3200)
        XCTAssertEqual(result.primary.id, result.items[0].id)
        XCTAssertNotEqual(result.primary.amountMinor, 25050, "绝不把不同消费相加合成一笔")
        for item in result.items {
            XCTAssertFalse((item.rawText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    func testThousandsSeparatorCommaNotSplit() {
        let result = parse("花了1,234元，又花了56元")
        XCTAssertEqual(result.items.count, 2, "千分位逗号 1,234 不能当切句分隔符")
        XCTAssertEqual(result.items.map { $0.amountMinor }, [123400, 5600])
        XCTAssertEqual(result.primary.amountMinor, 123400)
        XCTAssertEqual(result.primary.id, result.items[0].id)
    }

    func testSecondarySplitWithoutPunctuationAlsoProducesSeparateItems() {
        let result = parse("午饭32块打车18块")
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.items.map { $0.amountMinor }, [3200, 1800])
        XCTAssertEqual(result.primary.amountMinor, 3200)
    }

    func testPrimarySkipsInvalidSegmentAndKeepsItemsComplete() {
        let result = parse("今天很开心，午饭32块")
        XCTAssertEqual(result.items.count, 2, "无金额段保留在 items 供 UI 提示")
        XCTAssertNil(result.items[0].amountMinor)
        XCTAssertFalse(result.items[0].hasValidAmount)
        XCTAssertEqual(result.items[1].amountMinor, 3200)
        XCTAssertEqual(result.primary.amountMinor, 3200, "primary 取第一条有有效金额的草稿")
        XCTAssertEqual(result.primary.id, result.items[1].id)
        XCTAssertFalse(result.primary.warnings.contains { $0.contains("没听出金额") })
    }

    // MARK: - 账户余额陈述拦截 vs 余额宝/支付语境

    func testAccountBalanceStatementRejectedNeverBecomesExpense() {
        let result = parse("招行卡余额五千")
        XCTAssertNotNil(result.rejectedAccountBalanceNotice)
        XCTAssertEqual(result.rejectedAccountBalanceNotice, UnifiedEntryParser.accountBalanceNotice)
        XCTAssertNil(result.primary.amountMinor)
        XCTAssertEqual(result.primary.confidence.amount, 0, accuracy: 0.0001)
        XCTAssertFalse(result.primary.hasValidAmount)
        XCTAssertTrue(result.items.allSatisfy { $0.amountMinor != 500000 }, "绝不产出 5000 元（500000 分）的消费草稿")
        XCTAssertTrue(result.primary.warnings.contains(UnifiedEntryParser.accountBalanceWarning))
        XCTAssertFalse(result.primary.canAutoCommit)

        let single = UnifiedEntryParser.parseDraft("招行卡余额五千", catalog: makeCatalog(), now: fixedNow, calendar: calendar)
        XCTAssertNil(single.amountMinor)
    }

    func testWechatBalanceStatementAfterInternalSplitStillRejected() {
        let result = parse("微信还有余额八百")
        XCTAssertTrue(result.items.allSatisfy { !$0.hasValidAmount })
        XCTAssertNil(result.primary.amountMinor)
        XCTAssertNotNil(result.rejectedAccountBalanceNotice)
        XCTAssertTrue(result.items.allSatisfy { $0.amountMinor != 80000 })
    }

    func testCreditAvailableLimitStatementAlsoRejected() {
        let result = parse("招行信用卡可用额度八千")
        XCTAssertTrue(UnifiedEntryParser.isBalanceStatement("招行信用卡可用额度八千"))
        XCTAssertNil(result.primary.amountMinor)
        XCTAssertNotNil(result.rejectedAccountBalanceNotice)
    }

    func testYuEBaoAndBalancePaymentNotKilledByBalanceGuard() {
        let cases = ["余额宝消费 32 块", "零钱余额支付 32 元", "用余额宝支付 32", "余额宝花 32"]
        for text in cases {
            XCTAssertFalse(UnifiedEntryParser.isBalanceStatement(text), "支付工具/支付语境不应判为余额陈述：\(text)")
            let result = parse(text)
            XCTAssertNil(result.rejectedAccountBalanceNotice, "不应产生余额拦截提示：\(text)")
            XCTAssertEqual(result.primary.amountMinor, 3200, "支付语境应正常识别出消费 32 元：\(text)")
            XCTAssertEqual(result.primary.type, .expense)
            XCTAssertTrue(result.primary.hasValidAmount)
        }
    }

    func testIsBalanceStatementDirectBoundaries() {
        XCTAssertTrue(UnifiedEntryParser.isBalanceStatement("招行卡余额五千"))
        XCTAssertTrue(UnifiedEntryParser.isBalanceStatement("余额还剩八百"))
        XCTAssertFalse(UnifiedEntryParser.isBalanceStatement("余额宝消费 30"))
        XCTAssertFalse(UnifiedEntryParser.isBalanceStatement("用余额宝付款 30"))
        XCTAssertFalse(UnifiedEntryParser.isBalanceStatement("余额支付 30 元"))
        XCTAssertFalse(UnifiedEntryParser.isBalanceStatement(""))
    }

    func testMixedBalanceAndConsumptionPicksConsumptionAsPrimaryWithoutGlobalNotice() {
        let result = parse("招行卡余额五千，午饭32块")
        XCTAssertEqual(result.items.count, 2)
        XCTAssertNil(result.items[0].amountMinor, "余额段不硬记金额")
        XCTAssertTrue(result.items[0].warnings.contains(UnifiedEntryParser.accountBalanceWarning))
        XCTAssertEqual(result.items[1].amountMinor, 3200)
        XCTAssertEqual(result.primary.amountMinor, 3200, "primary 跳过余额段取第一条有效消费")
        XCTAssertEqual(result.primary.id, result.items[1].id)
        XCTAssertNil(result.rejectedAccountBalanceNotice, "整段不全是余额陈述时 primary 已有正常消费")
    }

    // MARK: - 日期补齐与时段保留

    func testKernelDateHintFillsWhenBaseMissesChineseDayCount() {
        let draft = parse("三天前买鞋花了三十块").primary
        XCTAssertEqual(draft.amountMinor, 3000)
        let occurred = draft.occurredAt
        XCTAssertNotNil(occurred)
        XCTAssertEqual(occurred.map { calendar.component(.year, from: $0) }, 2026)
        XCTAssertEqual(occurred.map { calendar.component(.month, from: $0) }, 12)
        XCTAssertEqual(occurred.map { calendar.component(.day, from: $0) }, 14, "2026-12-17 的三天前是 12-14")
        XCTAssertEqual(draft.confidence.date, 0.85, accuracy: 0.0001)
    }

    func testBaseTimeOfDayHourPreservedOverKernelStartOfDay() {
        let draft = parse("昨天中午午饭 32 块").primary
        XCTAssertEqual(draft.amountMinor, 3200)
        let occurred = draft.occurredAt
        XCTAssertNotNil(occurred)
        XCTAssertEqual(occurred.map { calendar.component(.day, from: $0) }, 16)
        XCTAssertEqual(occurred.map { calendar.component(.hour, from: $0) }, 12, "「中午」时段 12 点不能被内核 startOfDay 覆盖")
        XCTAssertGreaterThanOrEqual(draft.confidence.date, 0.9)
    }

    func testChineseMonthDayDateHintFills() {
        let draft = parse("三月五日买鞋花了五十块").primary
        XCTAssertEqual(draft.amountMinor, 5000)
        let occurred = draft.occurredAt
        XCTAssertEqual(occurred.map { calendar.component(.year, from: $0) }, 2026)
        XCTAssertEqual(occurred.map { calendar.component(.month, from: $0) }, 3)
        XCTAssertEqual(occurred.map { calendar.component(.day, from: $0) }, 5)
        XCTAssertEqual(draft.confidence.date, 0.85, accuracy: 0.0001)
    }

    // MARK: - 空文本与来源透传、控制器接入

    func testEmptyAndBlankTextNeverCrashAndHaveNoValidAmount() {
        let empty = parse("")
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertNil(empty.primary.amountMinor)
        XCTAssertFalse(empty.primary.hasValidAmount)
        XCTAssertNil(empty.rejectedAccountBalanceNotice)
        XCTAssertFalse(empty.primary.warnings.isEmpty)

        let blank = parse("   \n  ")
        XCTAssertTrue(blank.items.isEmpty)
        XCTAssertFalse(blank.primary.hasValidAmount)
        XCTAssertNil(blank.primary.amountMinor)

        let singleBlank = UnifiedEntryParser.parseDraft("", catalog: CaptureCatalog(), now: fixedNow, calendar: calendar)
        XCTAssertFalse(singleBlank.hasValidAmount)
    }

    func testSourcePropagatesAndResultOnlyContainsCaptureDrafts() {
        let voiceResult = parse("午饭 32 块", source: .voice)
        let textResult = parse("午饭 32 块", source: .text)
        XCTAssertEqual(voiceResult.primary.source, .voice)
        XCTAssertEqual(textResult.primary.source, .text)
        let drafts: [CaptureDraft] = textResult.items
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.amountMinor, 3200)

        let emptyCatalogResult = UnifiedEntryParser.parse("午饭 32 块", catalog: CaptureCatalog(), source: .text, now: fixedNow, calendar: calendar)
        XCTAssertEqual(emptyCatalogResult.primary.amountMinor, 3200)
        XCTAssertNil(emptyCatalogResult.primary.categoryId)
    }

    @MainActor
    func testVoiceCaptureControllerMakeDraftDelegatesToUnifiedEntryParser() {
        let controller = VoiceCaptureController()
        let catalog = makeCatalog()

        controller.transcript = "午饭三百块五毛"
        XCTAssertEqual(controller.makeDraft(catalog: catalog, now: fixedNow).amountMinor, 30050)
        XCTAssertEqual(controller.makeDraft(catalog: catalog, now: fixedNow).source, .voice)

        controller.transcript = "招行卡余额五千"
        XCTAssertNil(controller.makeDraft(catalog: catalog, now: fixedNow).amountMinor)

        controller.transcript = "昨天超市 一百二十八块五"
        XCTAssertEqual(controller.makeDraft(catalog: catalog, now: fixedNow).amountMinor, 12850)
    }

    // MARK: - 源码守门与模式隔离

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
    }

    private func readSource(_ relativePath: String) -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testBridgeSourceOnlyUsesLedgerEntryKernelModeAndFoundation() throws {
        let source = readSource("Ledger/Capture/UnifiedEntryParser.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("import Foundation"))
        XCTAssertFalse(source.contains("import SwiftUI"))
        XCTAssertFalse(source.contains("import SwiftData"))
        XCTAssertFalse(source.contains("import Speech"))
        XCTAssertTrue(source.contains("parseLedgerEntries"))

        let accountOnlyTokens = [
            "Account" + "SetupDraft",
            "Account" + "CalibrationDraft",
            "opening" + "BalanceMinor",
            "parse" + "AccountSetups",
            "parse" + "AccountCalibrations",
            "mode:" + " .account"
        ]
        for token in accountOnlyTokens {
            XCTAssertFalse(source.contains(token), "流水统一入口绝不能调用账户建账/校准字段：\(token)")
        }

        // 模式隔离：只调 `.ledgerEntry` 语义入口，产出的全部是 CaptureDraft
        let result = parse("招行卡余额五千，午饭32块")
        XCTAssertEqual(result.items.count, 2)
        XCTAssertFalse(result.primary.hasValidAmount == false && result.primary.warnings.isEmpty)
    }

    func testVoiceControllerAndSheetSourceContractsAndForbiddenSubstrings() {
        let controller = readSource("Ledger/Capture/VoiceCaptureController.swift")
        XCTAssertFalse(controller.isEmpty)
        XCTAssertTrue(controller.contains("UnifiedEntryParser"))
        XCTAssertTrue(controller.contains("UnifiedEntryParser.parseDraft(transcript"))
        XCTAssertTrue(controller.contains("requiresOnDeviceRecognition = true"), "端侧离线识别硬约束不动")

        let sheet = readSource("Ledger/Capture/VoiceCaptureSheet.swift")
        XCTAssertFalse(sheet.isEmpty)
        XCTAssertTrue(sheet.contains("UnifiedEntryParser"))
        XCTAssertFalse(sheet.contains(".navigationTitle"))
        XCTAssertFalse(sheet.contains(".navigationTitle("))
        XCTAssertTrue(sheet.contains("LedgerHairline"), "自绘分隔线保持 LedgerHairline")

        let bridge = readSource("Ledger/Capture/UnifiedEntryParser.swift")
        let forbidden = [".shadow" + "(", "glass" + "Effect", "Sector" + "Mark", ".fileImporter" + "("]
        for token in forbidden {
            XCTAssertFalse(controller.contains(token), "VoiceCaptureController 含禁用子串")
            XCTAssertFalse(sheet.contains(token), "VoiceCaptureSheet 含禁用子串")
            XCTAssertFalse(bridge.contains(token), "UnifiedEntryParser 含禁用子串")
        }
    }
}
