import XCTest
import SwiftData
@testable import Ledger

/// `2.2.0` 真机反馈修复回归测试（问题 1/2/4/5/6/7）。
/// H13 纪律：句法结构镜像用户反馈场景，但所有尾号（66xx/04xx 段任选虚构值）、金额、日期均纯虚构，绝不含任何真实用户数据。
@MainActor
final class M3RealDeviceFeedbackTests: XCTestCase {
    private var retainedContainers: [ModelContainer] = []

    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        retainedContainers.append(container)
        return container.mainContext
    }

    private func readProjectSource(_ relativePath: String) -> String {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // repo root
        url.appendPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// 问题 1：7 行句式尾号、网商银行、还款日、0 余额与欠款识别，且不产生多个同名「其他账户」。
    func testBatchAccountTextSevenLinesRecognizesTailsBankAndDueDay() throws {
        let text = [
            "微信余额120.35",
            "建行储蓄卡6601余额205.50",
            "招商银行储蓄卡6602余额0",
            "农行储蓄6603余额48.75",
            "中信储蓄6604余额9.90",
            "网商银行6605余额777.80",
            "中信信用卡3月9到期欠款88"
        ].joined(separator: "\n")

        let items = LocalLanguageKernel.parseAccountSetups(text)
        XCTAssertEqual(items.count, 7, "7 行账户必须全部各自独立成行解析")
        XCTAssertEqual(Set(items.map(\.suggestedName)).count, 7, "7 行解析出的建议账户名必须互不重复，绝不出现多个「其他账户」")

        XCTAssertEqual(items[0].bankId, "wechat")
        XCTAssertEqual(items[0].openingBalanceMinor, 12_035)

        XCTAssertEqual(items[1].bankId, "ccb")
        XCTAssertEqual(items[1].cardTail, "6601", "紧跟储蓄卡后的裸 4 位尾号必须识别")
        XCTAssertEqual(items[1].accountKindHint, .debit)
        XCTAssertEqual(items[1].openingBalanceMinor, 20_550)

        XCTAssertEqual(items[2].cardTail, "6602")
        XCTAssertEqual(items[2].openingBalanceMinor, 0, "余额为 0 必须保留 0")

        XCTAssertEqual(items[3].bankId, "abc")
        XCTAssertEqual(items[3].cardTail, "6603", "「农行储蓄6603」不带「卡」字也要识别尾号")
        XCTAssertEqual(items[3].openingBalanceMinor, 4_875)

        XCTAssertEqual(items[4].cardTail, "6604")
        XCTAssertEqual(items[4].openingBalanceMinor, 990)

        XCTAssertEqual(items[5].bankId, "mybank", "网商银行必须识别为 mybank 而不是落入其他账户")
        XCTAssertEqual(items[5].cardTail, "6605")
        XCTAssertEqual(items[5].accountKindHint, .debit)
        XCTAssertEqual(items[5].suggestedName, "网商储蓄卡")
        XCTAssertEqual(items[5].openingBalanceMinor, 77_780)

        XCTAssertEqual(items[6].accountKindHint, .credit)
        XCTAssertEqual(items[6].dueDay, 9, "「3月9到期」必须识别出还款日 9 而不是把月份 3 或账单日算错")
        XCTAssertNil(items[6].billDay, "未提账单日绝不瞎猜账单日")
        XCTAssertEqual(items[6].openingBalanceMinor, -8_800, "欠款 88 内部带符号余额必须为负")
        XCTAssertNil(items[6].cardTail, "未给尾号的信用卡不得把日期数字误当尾号")
    }

    /// 问题 1 边界：前导零尾号保留字符串；带小数点的金额、5 位以上数字、普通余额数字不误判为尾号；微众/宁波银行入表。
    func testCardTailBoundariesAndMoreBankAliases() {
        XCTAssertEqual(LocalLanguageKernel.parseAccountSetups("农行储蓄0402余额35.80").first?.cardTail, "0402", "前导零尾号必须按字符串保留前导零")
        XCTAssertNil(LocalLanguageKernel.parseAccountSetups("测试储蓄卡801.53余额100").first?.cardTail, "带小数点的金额绝不能误判为卡尾")
        XCTAssertNil(LocalLanguageKernel.parseAccountSetups("测试储蓄卡123456余额100").first?.cardTail, "6 位以上数字不当 4 位卡尾")
        XCTAssertNil(LocalLanguageKernel.parseAccountSetups("微信零钱余额120.35").first?.cardTail)
        XCTAssertNil(LocalLanguageKernel.parseAccountSetups("测试银行2026年流水余额100").first?.cardTail, "年份 2026 绝不能被误当卡尾")

        XCTAssertEqual(LocalLanguageKernel.parseAccountSetups("中信信用卡还款日 8欠款100").first?.dueDay, 8, "「还款日 8」无冒号无日字也要识别还款日")
        let bothDays = LocalLanguageKernel.parseAccountSetups("中信信用卡账单日5还款日25欠款100").first
        XCTAssertEqual(bothDays?.dueDay, 25)
        XCTAssertEqual(bothDays?.billDay, 5)

        let weBank = LocalLanguageKernel.parseAccountSetups("微众银行余额500").first
        XCTAssertEqual(weBank?.bankId, "webank")
        XCTAssertEqual(weBank?.accountKindHint, .debit)
        let nbBank = LocalLanguageKernel.parseAccountSetups("宁波银行余额600").first
        XCTAssertEqual(nbBank?.bankId, "nbcb")
    }

    /// 问题 1：写库落还款日且不瞎写账单日；同一批 entries 重复执行两次绝不重复建卡。
    func testApplyWritesDueDayAndIsIdempotentAgainstDoubleApply() throws {
        let ctx = makeContext()
        let book = Book(name: "反馈测试账本")
        ctx.insert(book)
        let fallback = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 0)
        ctx.insert(fallback)
        try ctx.save()

        let text = "网商银行6611余额888\n中信信用卡5月16到期欠款66"
        let entries = AccountBatchApplier.parseEntries(
            text: text,
            mode: .accountSetup,
            accounts: [fallback],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(entries.count, 2)

        let first = AccountBatchApplier.apply(entries: entries, bookId: book.id, context: ctx)
        XCTAssertTrue(first.saved)
        XCTAssertEqual(first.createdCount, 2)

        let fetched1 = try ctx.fetch(FetchDescriptor<Account>()).filter { $0.deletedAt == nil }
        let credit = try XCTUnwrap(fetched1.first { $0.type == .credit })
        XCTAssertEqual(credit.dueDay, 16, "写库后信用卡还款日必须为解析出的 16")
        XCTAssertNil(credit.billDay, "未提账单日的新建卡 billDay 保持 nil")
        XCTAssertEqual(credit.openingBalanceMinor, -6_600)
        let mybank = try XCTUnwrap(fetched1.first { $0.bankId == "mybank" })
        XCTAssertEqual(mybank.cardTail, "6611")

        // 模拟用户不关闭弹窗或对旧草稿列表再点一次「确认执行」
        let second = AccountBatchApplier.apply(entries: entries, bookId: book.id, context: ctx)
        XCTAssertTrue(second.saved)
        XCTAssertEqual(second.createdCount, 0, "重复执行同一批草稿绝不新建重复账户")
        let fetched2 = try ctx.fetch(FetchDescriptor<Account>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(fetched2.count, fetched1.count, "账户总数不得因重复执行增加")
    }

    /// 问题 1c：仅设还款日（未设账单日）时准确算下次还款日与剩余天数，绝不把 1月到期算成去年 12月已逾期。
    func testStandaloneDueDateNeverFalseOverdue() throws {
        let cal = AppCalendar.gregorian
        let ref = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 10)))
        let next = try XCTUnwrap(CreditCardBillService.nextStandaloneDueDate(dueDay: 8, reference: ref, calendar: cal))
        let nComps = cal.dateComponents([.year, .month, .day], from: next)
        XCTAssertEqual(nComps.year, 2027)
        XCTAssertEqual(nComps.month, 1)
        XCTAssertEqual(nComps.day, 8, "1月2 看每月8号还款日应是 1月8（6 天后），绝不能算成 2026年12月8 已逾期")
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: ref), to: cal.startOfDay(for: next)).day
        XCTAssertEqual(days, 6)

        // 短月钳制：2027-02-15 看每月 31 日 → 2027-02-28
        let febRef = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 2, day: 15)))
        let febNext = try XCTUnwrap(CreditCardBillService.nextStandaloneDueDate(dueDay: 31, reference: febRef, calendar: cal))
        let fc = cal.dateComponents([.year, .month, .day], from: febNext)
        XCTAssertEqual(fc.month, 2)
        XCTAssertEqual(fc.day, 28)
    }

    /// 问题 2 & 4：去掉独立主题色圆点、指标带改主题浅底并订阅换肤刷新、启动一次性对齐迁移存在。
    func testThemeColorFollowsSkinContracts() {
        let settings = readProjectSource("Ledger/Features/Settings/SettingsView.swift")
        XCTAssertFalse(settings.contains("private func themeDot("), "设置页不应再有独立主题色圆点函数")
        XCTAssertFalse(settings.contains("Text(\"主题色\")"), "设置页不应再展示主题色独立行")

        let strip = readProjectSource("Ledger/Core/LedgerMetricStrip.swift")
        XCTAssertTrue(strip.contains("Theme.accentSoft"), "Hero 指标带应跟随当前皮肤主题浅底而非旧色")
        XCTAssertTrue(strip.contains("@AppStorage(Theme.skinIDKey)"), "指标带必须订阅皮肤 key 使换肤立即重绘")

        let app = readProjectSource("Ledger/LedgerApp.swift")
        XCTAssertTrue(app.contains("ui.accentFollowsSkin.v1"), "启动应有一次性将残留主题色对齐到当前皮肤的迁移")
    }

    /// 问题 5：同日同额疑似筛选成对展示与库内对照（底层去重标记逻辑不变，UI 筛选把首笔与库内已有带出来）。
    func testSoftDuplicateFilterPairsDisplayContracts() {
        let src = readProjectSource("Ledger/Features/Settings/ImportPreviewStepView.swift")
        XCTAssertFalse(src.contains("case .softDuplicate: return items.filter { $0.isSoftDuplicate }"), "不得再只筛选被标疑似的单行而藏起首笔")
        XCTAssertTrue(src.contains("dayAmountSignature("))
        XCTAssertTrue(src.contains("配对首笔"))
        XCTAssertTrue(src.contains("已在账本"))
        XCTAssertTrue(src.contains("libraryReferenceRow"))

        // 底层 analyze 行为不变：同批首笔不标软重复、第二笔标软重复（测试已有契约，这里复核不被本轮改动误伤）
        let d = Date(timeIntervalSince1970: 1_770_000_000)
        let r1 = ImportService.ExternalBillRow(occurredAt: d, externalId: "FAKE-A1", amountMinor: 2_500, kind: .expense, categoryHint: "虚构", payee: nil, note: nil, accountRaw: nil)
        let r2 = ImportService.ExternalBillRow(occurredAt: d.addingTimeInterval(3600), externalId: "FAKE-A2", amountMinor: 2_500, kind: .expense, categoryHint: "虚构", payee: nil, note: nil, accountRaw: nil)
        let marks = ImportDuplicateDetector.analyze(rows: [r1, r2], existingTxns: [])
        XCTAssertFalse(marks[0].isSoftSuggestion)
        XCTAssertTrue(marks[1].isSoftSuggestion)
    }

    /// 问题 3/6/7：记一笔 6 行全露紧凑无框格、首页明细全量展开且无多余入口卡、月份标题口径统一。
    func testHomeAndEntryLayoutFeedbackContracts() {
        let home = readProjectSource("Ledger/Features/Today/TodayHomeView.swift")
        XCTAssertFalse(home.contains("recentDayLimit"), "首页明细不得再限制最多 4 天")
        XCTAssertFalse(home.contains("recentTxnLimit"), "首页明细不得再限制最多 10 笔")
        XCTAssertTrue(home.contains("LazyVStack("), "全量明细须用 LazyVStack 保证长列表流畅")
        XCTAssertTrue(home.contains("\"本月明细\""))
        XCTAssertFalse(home.contains("today.allTransactions"), "首页不再放「全部流水」入口卡（回收站统一从设置进）")
        XCTAssertTrue(home.contains("DateFormatter.ledgerMonthYear.string(from: monthAnchor)"), "非本月顶部主标题必须显示所选月份")
        XCTAssertTrue(home.contains("不计收支 · 账户余额调整"), "余额校准流水须明确标不计收支而非「未分类」")
        XCTAssertTrue(home.contains(".safeAreaPadding(.bottom"), "底部须额外留白防内容被底栏遮挡")

        let cellSrc = readProjectSource("Ledger/Features/Entry/EntryLBSections.swift")
        XCTAssertTrue(cellSrc.contains("CategoryIconView(category: category, size: 36)"), "用户 2.2.1 拍板：分类图标放大至 36pt、约 5.4 行可滑、选中仅单层框")
        let entrySrc = readProjectSource("Ledger/Features/Entry/EntrySheet.swift")
        XCTAssertTrue(entrySrc.contains("private var inlineInfoRow: some View"), "时间/备注/商家/报销必须在一行 inlineInfoRow")
    }
}
