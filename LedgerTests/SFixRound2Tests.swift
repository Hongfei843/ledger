import XCTest
import SwiftData
@testable import Ledger

/// 2027-01-02 用户 `2.2.1` 真机 18 条反馈与拍板回归测试。
/// H13：所有卡尾（6601/6605/6609/6633 虚构段）、金额、商户均为纯虚构，不含任何真实用户数据。
@MainActor
final class SFixRound2Tests: XCTestCase {
    private var retainedContainers: [ModelContainer] = []

    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        retainedContainers.append(container)
        return container.mainContext
    }

    private func makeDefaults() -> (String, UserDefaults) {
        let name = "SFixRound2Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (name, defaults)
    }

    private func readSource(_ rel: String) -> String {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        url.appendPathComponent(rel)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    // MARK: - 第 15 条：逗号隔开的「尾号，到期日，欠款」不裂成其他账户；余额 0 可识别

    func testAccountSetupCommaDueDebtMergesIntoOneCard() {
        let text = "中信信用卡6633，3月9到期，欠款66"
        let items = LocalLanguageKernel.parseAccountSetups(text)
        XCTAssertEqual(items.count, 1, "一张卡带到期与欠款的整行只能产出 1 条草稿，绝不裂出其他账户")
        let card = items[0]
        XCTAssertEqual(card.cardTail, "6633")
        XCTAssertEqual(card.dueDay, 9)
        XCTAssertNil(card.billDay)
        XCTAssertEqual(card.accountKindHint, .credit)
        XCTAssertEqual(card.openingBalanceMinor, -6_600)
        XCTAssertTrue(card.hasExplicitTarget)
        XCTAssertFalse(card.warnings.contains { $0.contains("没识别到余额") })

        let cals = LocalLanguageKernel.parseAccountCalibrations(text)
        XCTAssertEqual(cals.count, 1)
        XCTAssertTrue(cals[0].hasExplicitTargetBalance)
        XCTAssertEqual(cals[0].targetSignedBalanceMinor, -6_600)
    }

    func testAccountSetupMultilineHardBoundaryAndZeroBalanceRecognized() {
        let text = "网商银行6601余额120.35\n中信信用卡6633，3月9到期，欠款66\n招商储蓄卡6605余额0"
        let items = LocalLanguageKernel.parseAccountSetups(text)
        XCTAssertEqual(items.count, 3, "三行三个账户必须严格按行产出 3 条，绝不跨行合并")
        XCTAssertEqual(items[0].bankId, "mybank")
        XCTAssertEqual(items[0].cardTail, "6601")
        XCTAssertEqual(items[0].openingBalanceMinor, 12_035)
        XCTAssertEqual(items[1].cardTail, "6633")
        XCTAssertEqual(items[1].dueDay, 9)
        XCTAssertEqual(items[1].openingBalanceMinor, -6_600)
        XCTAssertEqual(items[2].cardTail, "6605")
        XCTAssertEqual(items[2].openingBalanceMinor, 0)
        XCTAssertTrue(items[2].hasExplicitTarget, "明确写「余额0」必须识别为明确目标 0，而不是未识别到余额")

        let commaZero = LocalLanguageKernel.parseAccountSetups("招商储蓄卡6605，余额为0")
        XCTAssertEqual(commaZero.count, 1, "「卡名，余额为0」必须合并为一张卡，绝不裂出假「其他账户」")
        XCTAssertEqual(commaZero.first?.cardTail, "6605")
        XCTAssertEqual(commaZero.first?.openingBalanceMinor, 0)
        XCTAssertTrue(commaZero.first?.hasExplicitTarget == true)
    }

    func testMultiBatchOutOfOrderUndoKeepsCalibratedBalanceInvariant() throws {
        let ctx = makeContext()
        let book = Book(name: "多批次撤销账本")
        ctx.insert(book)
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let (bank, anchor) = makeCalibratedBank(in: ctx, bookId: book.id, anchor: t0)
        try ctx.save()
        BalanceService.refreshAll(accounts: [bank], transactions: [anchor])

        // 批 A 早于校准补 100 元支出（-10_000），批 B 早于校准补 200 元支出（-20_000）
        let rA = try ImportService.importRowsDetailed([
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-5 * 86400), externalId: "FAKE-BA-1", amountMinor: 10_000, kind: .expense, categoryHint: "餐饮", payee: "甲店", note: nil, accountRaw: nil, accountIdOverride: bank.id)
        ], skippedNeutral: 0, defaultAccountId: bank.id, bookId: book.id, context: ctx)
        let rB = try ImportService.importRowsDetailed([
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-3 * 86400), externalId: "FAKE-BB-1", amountMinor: 20_000, kind: .expense, categoryHint: "日用", payee: "乙店", note: nil, accountRaw: nil, accountIdOverride: bank.id)
        ], skippedNeutral: 0, defaultAccountId: bank.id, bookId: book.id, context: ctx)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000)
        XCTAssertEqual(anchor.amountMinor, 80_000, "两批共 -30_000 被吸收进锚点：50_000 + 30_000 = 80_000")

        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let bA = ImportBatch(sourceName: "批A", txnIds: rA.insertedTxns.map(\.id), snapshots: rA.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) }, calibrationAbsorptions: rA.summary.calibrationAbsorptions)
        let bB = ImportBatch(sourceName: "批B", txnIds: rB.insertedTxns.map(\.id), snapshots: rB.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) }, calibrationAbsorptions: rB.summary.calibrationAbsorptions)
        ImportBatchStore.record(bA, defaults: defaults)
        ImportBatchStore.record(bB, defaults: defaults)

        // 非 LIFO 乱序：先撤旧批 A（新批 B 仍留在账上），余额必须仍为校准值 100_000！
        _ = ImportBatchStore.undoDetailed(batchId: bA.id, context: ctx, accounts: [bank], defaults: defaults)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "只撤旧批 A 时，新批 B 的历史流水仍被吸收，已校准余额不得变动")
        XCTAssertEqual(anchor.amountMinor, 70_000)

        // 再撤新批 B：全部撤净后余额依旧为校准值 100_000
        _ = ImportBatchStore.undoDetailed(batchId: bB.id, context: ctx, accounts: [bank], defaults: defaults)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000)
        XCTAssertEqual(anchor.amountMinor, 50_000, "两批全部撤销后锚点精确回到最初校准差额 +50_000")
    }

    // MARK: - 第 16 条：同名同卡号默认更新校准（不动期初），不同尾号或没金额不乱校准

    func testBatchSetupDefaultsToCalibrateExistingSameNameSameTail() throws {
        let ctx = makeContext()
        let book = Book(name: "校准测试账本")
        ctx.insert(book)
        let existing = Account(bookId: book.id, name: "中信信用卡", type: .credit, openingBalanceMinor: -10_000)
        existing.bankId = "citic"
        existing.cardTail = "6633"
        ctx.insert(existing)
        let fallback = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 0)
        ctx.insert(fallback)
        try ctx.save()

        let entries = AccountBatchApplier.parseEntries(
            text: "中信信用卡6633，3月9到期，欠款66",
            mode: .accountSetup,
            accounts: [existing, fallback],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].matchedAccountId, existing.id)
        XCTAssertEqual(entries[0].action, .calibrateExisting(existing.id), "同名同尾号已有账户默认更新校准")

        let outcome = AccountBatchApplier.apply(entries: entries, bookId: book.id, context: ctx, refreshNotifications: false)
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.createdCount, 0)
        XCTAssertEqual(outcome.adjustedCount, 1)
        XCTAssertEqual(existing.openingBalanceMinor, -10_000, "校准只写差额调整，绝不改期初")
        XCTAssertEqual(existing.cachedBalanceMinor, -6_600, "当前欠款精确校准为目标 -66 元")
        XCTAssertEqual(existing.dueDay, 9)

        // 同名但不同尾号 → 不算已有，默认新建
        let diffTail = AccountBatchApplier.parseEntries(
            text: "中信信用卡6609余额50",
            mode: .accountSetup,
            accounts: [existing, fallback],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(diffTail.count, 1)
        XCTAssertNil(diffTail[0].matchedAccountId, "同名不同卡尾绝不能当成已有账户")
        XCTAssertEqual(diffTail[0].action, .createNew)

        // 只写卡名没写金额 → 绝不默认按 0 校准清零
        let noAmount = AccountBatchApplier.parseEntries(
            text: "中信信用卡6633",
            mode: .accountSetup,
            accounts: [existing, fallback],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(noAmount.count, 1)
        XCTAssertFalse(noAmount[0].hasExplicitTargetBalance)
        XCTAssertEqual(noAmount[0].action, .skip, "未识别到明确金额时跳过，防按 0 误清零")
    }

    // MARK: - 第 3、4 条：初始化反向白名单彻底清业务缓存 + 占位默认账户清理

    func testResetCleanerClearsUnlistedBusinessKeysAndKeepsPreferences() {
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("future-cache-payload", forKey: "future.unlisted.business.cache")
        defaults.set("uuid-str", forKey: "some.newFeature.lastId")
        defaults.set("warmLatte", forKey: "ui.skinID")
        defaults.set(true, forKey: "security.lockEnabled")
        defaults.set("zh_CN", forKey: "AppleLocale")

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)

        XCTAssertNil(defaults.object(forKey: "future.unlisted.business.cache"), "未登记的新业务 key 也必须被反向白名单清掉")
        XCTAssertNil(defaults.object(forKey: "some.newFeature.lastId"))
        XCTAssertEqual(defaults.string(forKey: "ui.skinID"), "warmLatte")
        XCTAssertTrue(defaults.bool(forKey: "security.lockEnabled"))
        XCTAssertEqual(defaults.string(forKey: "AppleLocale"), "zh_CN")
    }

    func testRemoveDefaultPlaceholderAccountsRemovesOnlyUnusedSeedAccounts() throws {
        let ctx = makeContext()
        SeedData.bootstrapIfNeeded(context: ctx)
        // 自建一个带尾号与流水的同名储蓄卡，绝不能被占位清理误删
        let custom = Account(bookId: UUID(), name: "储蓄卡", type: .debit, openingBalanceMinor: 0)
        custom.cardTail = "6601"
        ctx.insert(custom)
        try ctx.save()

        SeedData.removeDefaultPlaceholderAccounts(context: ctx)

        let accounts = try ctx.fetch(FetchDescriptor<Account>()).filter { $0.deletedAt == nil }
        let names = accounts.map(\.name)
        XCTAssertFalse(names.contains("现金"), "零期初无流水现金占位应移除")
        XCTAssertFalse(names.contains("信用卡"), "零期初无流水信用卡占位应移除")
        XCTAssertTrue(names.contains("储蓄卡"), "带尾号的自建同名账户必须保留")
        XCTAssertEqual(accounts.count, 1)

        let onb = readSource("Ledger/Features/Onboarding/OnboardingView.swift")
        XCTAssertTrue(onb.contains("selectedPresets: Set<String> = []"), "初始引导预设默认一个都不勾")
    }

    // MARK: - 第 18 条：先校准后导入早期历史，当前已对齐余额不变；撤销批次可逆恢复

    private func makeCalibratedBank(in ctx: ModelContext, bookId: UUID, openingMinor: Int64 = 50_000, anchor: Date) -> (Account, Txn) {
        let bank = Account(bookId: bookId, name: "网商储蓄卡", type: .debit, openingBalanceMinor: openingMinor)
        bank.bankId = "mybank"
        bank.cardTail = "6601"
        ctx.insert(bank)
        let calTxn = Txn(bookId: bookId, type: .adjustment, amountMinor: 50_000, accountId: bank.id, occurredAt: anchor, note: "余额校准")
        ctx.insert(calTxn)
        return (bank, calTxn)
    }

    func testImportOlderHistoryKeepsCalibratedBalanceAndPostCutoffSpendApplies() throws {
        let ctx = makeContext()
        let book = Book(name: "时序测试账本")
        ctx.insert(book)
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let (bank, anchor) = makeCalibratedBank(in: ctx, bookId: book.id, anchor: t0)
        let cash = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 0)
        ctx.insert(cash)
        try ctx.save()
        BalanceService.refreshAll(accounts: [bank, cash], transactions: [anchor])
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "校准后当前余额 = 500 期初 + 500 校准差额 = 1000 元")

        let rows = [
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-5 * 86400), externalId: "FAKE-T18-EXP", amountMinor: 20_000, kind: .expense, categoryHint: "餐饮", payee: "测试面馆", note: nil, accountRaw: "网商储蓄卡(6601)", accountIdOverride: bank.id),
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-3 * 86400), externalId: "FAKE-T18-INC", amountMinor: 30_000, kind: .income, categoryHint: "工资", payee: "测试公司", note: nil, accountRaw: "网商储蓄卡(6601)", accountIdOverride: bank.id)
        ]
        let res = try ImportService.importRowsDetailed(rows, skippedNeutral: 0, defaultAccountId: cash.id, bookId: book.id, context: ctx)
        XCTAssertEqual(res.summary.inserted, 2)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "早于校准时刻的补导历史（净 +100 元）不得冲偏已校准的 1000 元余额")
        XCTAssertEqual(res.summary.calibrationAbsorptions.count, 1)
        XCTAssertEqual(anchor.amountMinor, 40_000, "历史净变动 +100 元应吸收为校准差额由 +500 变为 +400")

        // 校准时刻之后新发生的支出照常扣减当前余额
        let postRows = [
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(3600), externalId: "FAKE-T18-POST", amountMinor: 15_000, kind: .expense, categoryHint: "交通", payee: "测试打车", note: nil, accountRaw: "网商储蓄卡(6601)", accountIdOverride: bank.id)
        ]
        let res2 = try ImportService.importRowsDetailed(postRows, skippedNeutral: 0, defaultAccountId: cash.id, bookId: book.id, context: ctx)
        XCTAssertEqual(bank.cachedBalanceMinor, 85_000, "校准后新花的 150 元必须正常扣减为 850 元")
        XCTAssertEqual(res2.summary.calibrationAbsorptions.count, 0, "晚于校准的新流水不触发吸收")
        XCTAssertEqual(anchor.amountMinor, 40_000)
    }

    func testImportOlderTransfersAbsorbedAndUndoRestoresAnchorExactly() throws {
        let ctx = makeContext()
        let book = Book(name: "互转校准测试账本")
        ctx.insert(book)
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let (bank, anchor) = makeCalibratedBank(in: ctx, bookId: book.id, anchor: t0)
        let wallet = Account(bookId: book.id, name: "微信零钱", type: .ewallet, openingBalanceMinor: 0)
        wallet.bankId = "wechat"
        ctx.insert(wallet)
        try ctx.save()
        BalanceService.refreshAll(accounts: [bank, wallet], transactions: [anchor])

        // 两笔早于校准的互转：转出 400（wallet 收）与转入 250（wallet 付），对 bank 净变动 -150
        let rows = [
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-4 * 86400), externalId: "FAKE-TR-OUT", amountMinor: 40_000, kind: nil, categoryHint: "提现", payee: "零钱", note: nil, accountRaw: "网商储蓄卡(6601)", isBankTransfer: true, bankTransferIncoming: false, isTransferLike: true, transferCounterpartyHint: "微信零钱", accountIdOverride: bank.id),
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-2 * 86400), externalId: "FAKE-TR-IN", amountMinor: 25_000, kind: nil, categoryHint: "充值", payee: "零钱", note: nil, accountRaw: "网商储蓄卡(6601)", isBankTransfer: true, bankTransferIncoming: true, isTransferLike: true, transferCounterpartyHint: "微信零钱", accountIdOverride: bank.id)
        ]
        let res = try ImportService.importRowsDetailed(rows, skippedNeutral: 0, defaultAccountId: wallet.id, bookId: book.id, context: ctx)
        XCTAssertEqual(res.summary.inserted, 2)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "含互转双方向的历史补导被吸收后，校准账户当前余额严格不变")
        XCTAssertEqual(anchor.amountMinor, 65_000, "净变动 -150 被吸收为校准差额 500 - (-150) = 650")

        // 构造批次并经 ImportBatchStore 撤销：余额回到校准值、锚点恢复原值、导入流水进回收站
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let batch = ImportBatch(
            sourceName: "测试账单",
            txnIds: res.insertedTxns.map(\.id),
            snapshots: res.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) },
            calibrationAbsorptions: res.summary.calibrationAbsorptions
        )
        ImportBatchStore.record(batch, defaults: defaults)
        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: ctx, accounts: [bank, wallet], defaults: defaults)
        XCTAssertEqual(outcome.revoked, 2)
        XCTAssertEqual(anchor.amountMinor, 50_000, "撤销后校准锚点金额精确恢复原值 +500 元")
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "撤销后账户余额严格回到校准时的 1000 元")
    }

    func testUndoWithPartiallyEditedSurvivingOldHistoryCompensatesRemainder() throws {
        let ctx = makeContext()
        let book = Book(name: "部分撤销测试账本")
        ctx.insert(book)
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)
        let (bank, anchor) = makeCalibratedBank(in: ctx, bookId: book.id, anchor: t0)
        try ctx.save()
        BalanceService.refreshAll(accounts: [bank], transactions: [anchor])

        let rows = [
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-2 * 86400), externalId: "FAKE-KEEP", amountMinor: 10_000, kind: .expense, categoryHint: "日用", payee: "甲店", note: nil, accountRaw: "网商储蓄卡(6601)", accountIdOverride: bank.id),
            ImportService.ExternalBillRow(occurredAt: t0.addingTimeInterval(-1 * 86400), externalId: "FAKE-DROP", amountMinor: 20_000, kind: .expense, categoryHint: "餐饮", payee: "乙店", note: nil, accountRaw: "网商储蓄卡(6601)", accountIdOverride: bank.id)
        ]
        let res = try ImportService.importRowsDetailed(rows, skippedNeutral: 0, defaultAccountId: bank.id, bookId: book.id, context: ctx)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000)
        let (suite, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let batch = ImportBatch(
            sourceName: "测试账单",
            txnIds: res.insertedTxns.map(\.id),
            snapshots: res.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) },
            calibrationAbsorptions: res.summary.calibrationAbsorptions
        )
        ImportBatchStore.record(batch, defaults: defaults)

        // 手动修改第一笔备注使其撤销时被保护保留（幸存未撤流水为 10_000 的支出，余额增量 -10_000）
        let targetKeep = try XCTUnwrap(res.insertedTxns.first { $0.externalId == "FAKE-KEEP" })
        targetKeep.note = "手动改过备注"
        targetKeep.updatedAt = Date().addingTimeInterval(10)

        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: ctx, accounts: [bank], defaults: defaults)
        XCTAssertEqual(outcome.revoked, 1)
        XCTAssertEqual(outcome.skippedEdited, 1)
        // 幸存 1 笔 10_000 支出（对账户 -10_000）未撤，锚点应为 original - d_remain = 50_000 - (-10_000) = 60_000
        XCTAssertEqual(anchor.amountMinor, 60_000)
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "幸存历史支出仍被吸收，当前已校准余额依然不受污染")
    }

    func testUncalibratedAccountStillAccumulatesImportedHistoryNormally() throws {
        let ctx = makeContext()
        let book = Book(name: "未校准账户账本")
        ctx.insert(book)
        let bank = Account(bookId: book.id, name: "测试借记卡", type: .debit, openingBalanceMinor: 10_000)
        ctx.insert(bank)
        try ctx.save()

        let rows = [
            ImportService.ExternalBillRow(occurredAt: Date(timeIntervalSince1970: 1_769_000_000), externalId: "FAKE-UNC-1", amountMinor: 3_000, kind: .expense, categoryHint: "日用", payee: "丙店", note: nil, accountRaw: nil, accountIdOverride: bank.id)
        ]
        let res = try ImportService.importRowsDetailed(rows, skippedNeutral: 0, defaultAccountId: bank.id, bookId: book.id, context: ctx)
        XCTAssertEqual(res.summary.calibrationAbsorptions.count, 0)
        XCTAssertEqual(bank.cachedBalanceMinor, 7_000, "未做余额校准的账户导入历史仍正常累加余额")
    }

    // MARK: - 第 9 条：热力图分布排名分档（一笔极大额不压平日常多档）与第 17 条：月聚合等价性

    func testHeatQuantileLevelSpreadsEverydaySpendIntoFourBands() {
        let everyday: [Int64] = [500, 600, 800, 900, 1_400, 1_500, 3_000, 3_300, 3_700, 4_200, 4_800, 5_800, 8_000, 9_900, 10_100, 10_900, 13_000, 15_700, 16_100, 18_200, 21_000, 41_700]
        let all = (everyday + [571_800]).sorted()
        let levels = all.map { CalendarHeatmapMath.quantileLevel(expenseMinor: $0, sortedNonZeroExpenses: all) }
        XCTAssertEqual(Set(levels), Set([1, 2, 3, 4]), "即使有一笔 5718 元极大额，其余日常消费也必须拉开全部 4 个非零色阶")
        XCTAssertEqual(CalendarHeatmapMath.quantileLevel(expenseMinor: 0, sortedNonZeroExpenses: all), 0)
        let dup: [Int64] = [100, 100, 100, 200, 300, 400, 500, 600]
        XCTAssertEqual(
            CalendarHeatmapMath.quantileLevel(expenseMinor: 100, sortedNonZeroExpenses: dup),
            CalendarHeatmapMath.quantileLevel(expenseMinor: 100, sortedNonZeroExpenses: dup)
        )
    }

    func testSummariesByMonthKeyMatchesPerMonthSummaryExactly() {
        let cal = AppCalendar.gregorian
        let base = AppCalendar.startOfMonth(Date(timeIntervalSince1970: 1_760_000_000))
        let months = (0..<4).compactMap { cal.date(byAdding: .month, value: $0, to: base) }
        var txns: [Txn] = []
        func add(_ dayOffset: Int, _ type: TxnType, _ amount: Int64, reimb: Bool = false, refundOf: UUID? = nil, claimId: UUID? = nil, deleted: Bool = false) {
            let t = Txn(bookId: UUID(), type: type, amountMinor: amount, accountId: UUID(), occurredAt: base.addingTimeInterval(TimeInterval(dayOffset * 86400)))
            t.isReimbursable = reimb
            t.refundOfTxnId = refundOf
            t.claimId = claimId
            t.deletedAt = deleted ? Date() : nil
            txns.append(t)
        }
        let origExpenseId = UUID()
        add(2, .expense, 10_000, reimb: true)
        txns[0].id = origExpenseId
        add(40, .income, 5_000, refundOf: origExpenseId) // 跨月退款
        add(5, .income, 200_000)
        add(36, .expense, 12_000, reimb: true) // 次月另一笔报销
        add(70, .transfer, 8_000)
        add(72, .adjustment, 3_000)
        add(3, .expense, 99_900, deleted: true) // 软删不计
        let openClaimId = UUID()
        txns[3].claimId = openClaimId

        let monthStarts = months
        let batched = StatsEngine.summariesByMonthKey(monthStarts: monthStarts, txns: txns, claims: [], caliber: .cashFlow)
        for m in monthStarts {
            let single = StatsEngine.summary(range: AppCalendar.monthInterval(containing: m), caliber: .cashFlow, txns: txns, claims: [])
            let fromMap = batched[AppCalendar.monthKey(m)]
            XCTAssertEqual(fromMap?.incomeMinor, single.incomeMinor, "聚合收入必须与单月 summary 一致")
            XCTAssertEqual(fromMap?.expenseMinor, single.expenseMinor, "聚合净支出必须与单月 summary 一致")
            XCTAssertEqual(fromMap?.balanceMinor, single.balanceMinor, "聚合结余必须与单月 summary 一致")
        }
    }

    // MARK: - 架构与契约守门（图标 / 分类 sheet(item:) / 语音懒加载 / 规则不默认学 / 底栏 leaveNow）

    func testArchitectureAndAntiRegretContracts() {
        let plist = readSource("Ledger/Resources/Info.plist")
        for needle in ["CFBundleAlternateIcons", "AppIconMinimal", "AppIconCoin", "AppIconChart"] {
            XCTAssertTrue(plist.contains(needle), "Info.plist 缺少 \(needle)")
        }
        let settings = readSource("Ledger/Features/Settings/SettingsView.swift")
        XCTAssertTrue(settings.contains("AppIconPickerSection()"))

        let preview = readSource("Ledger/Features/Settings/ImportPreviewStepView.swift")
        XCTAssertTrue(preview.contains(".sheet(item: $categorySheetRequest)"))
        XCTAssertFalse(preview.contains("didInitPick"), "禁止再用一次性 didInitPick 守卫导致二次打开不刷新勾选")

        let voice = readSource("Ledger/Capture/VoiceCaptureController.swift")
        XCTAssertTrue(voice.contains("ensureRecognizer"))
        XCTAssertTrue(voice.contains("requiresOnDeviceRecognition = true"))
        XCTAssertFalse(voice.contains("private let recognizer = SFSpeechRecognizer"), "识别器不得在属性初始化时立即创建")

        let confirm = readSource("Ledger/Capture/CaptureConfirmSheet.swift")
        XCTAssertFalse(confirm.contains("defaultRememberRule"), "用户改分类不得再自动替用户勾上记住规则")

        // leaveNow 同步恢复：两个 token 时离开一个保持隐藏，离开最后一个立即恢复
        let state = LedgerTabBarState(showDelay: 0)
        let t1 = UUID(), t2 = UUID()
        state.enter(.settings, token: t1)
        state.enter(.settings, token: t2)
        state.leaveNow(.settings, token: t1)
        XCTAssertTrue(state.hiddenTabs.contains(.settings), "栈里还有一层二级页时底栏不能提前恢复")
        state.leaveNow(.settings, token: t2)
        XCTAssertFalse(state.hiddenTabs.contains(.settings), "最后一个二级页离开必须同步立即恢复，零延迟")
    }
}
