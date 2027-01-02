import XCTest
import SwiftData
@testable import Ledger

/// M2-B 账户批量建账与校准闭环测试：
/// 覆盖类型映射、匹配优先级与防错配、纯执行计划公式、内存库写入与撤销、严格模式隔离与源码守门。
/// 测试数据全部虚构：卡尾只用 4 位虚构尾号（0000/1234 等），不写完整卡号；独立 bookId 隔离，不改全局 UserDefaults。
@MainActor
final class AccountBatchApplierTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var savedBookScopeRaw: String?

    override func setUp() async throws {
        savedBookScopeRaw = UserDefaults.standard.string(forKey: BookScope.key)
        container = ModelContainerFactory.preview()
        context = container.mainContext
    }

    override func tearDown() async throws {
        if let savedBookScopeRaw {
            UserDefaults.standard.set(savedBookScopeRaw, forKey: BookScope.key)
        } else {
            UserDefaults.standard.removeObject(forKey: BookScope.key)
        }
        context = nil
        container = nil
    }

    // MARK: - 测试夹具

    @discardableResult
    private func makeBook(name: String = "隔离测试账本") -> Book {
        let book = Book(name: name, isDefault: false)
        context.insert(book)
        return book
    }

    @discardableResult
    private func makeAccount(
        bookId: UUID,
        name: String,
        type: AccountType,
        opening: Int64 = 0,
        bankId: String? = nil,
        tail: String? = nil,
        sortOrder: Int = 0,
        isArchived: Bool = false,
        isSystem: Bool? = nil,
        isDeleted: Bool = false
    ) -> Account {
        let account = Account(
            bookId: bookId,
            name: name,
            type: type,
            openingBalanceMinor: opening,
            iconEmoji: "🏦",
            colorHex: "5B7C99",
            sortOrder: sortOrder
        )
        account.bankId = bankId
        account.cardTail = tail
        account.isArchived = isArchived
        if let isSystem { account.isSystem = isSystem }
        account.deletedAt = isDeleted ? Date() : nil
        context.insert(account)
        return account
    }

    @discardableResult
    private func makeTxn(
        bookId: UUID,
        accountId: UUID,
        type: TxnType,
        amount: Int64,
        occurredAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> Txn {
        let txn = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: occurredAt,
            categoryId: nil,
            counterAccountId: nil,
            payee: nil,
            note: nil,
            source: .manual
        )
        context.insert(txn)
        return txn
    }

    private func fetchAccounts() throws -> [Account] {
        try context.fetch(FetchDescriptor<Account>())
    }

    private func fetchTxns() throws -> [Txn] {
        try context.fetch(FetchDescriptor<Txn>())
    }

    private func liveTxns(bookId: UUID) throws -> [Txn] {
        try fetchTxns().filter { $0.bookId == bookId && $0.deletedAt == nil }
    }

    private var wideRange: DateInterval {
        DateInterval(
            start: Date(timeIntervalSince1970: 1_600_000_000),
            end: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        return url
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 1. 类型映射

    func testAccountKindHintMappingCoversAllCases() {
        XCTAssertEqual(AccountBatchApplier.accountType(for: .cash), .cash)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .debit), .debit)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .credit), .credit)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .ewallet), .ewallet)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .bnpl), .bnpl)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .prepaid), .prepaid)
        XCTAssertEqual(AccountBatchApplier.accountType(for: .other), .other)

        XCTAssertEqual(AccountBatchApplier.resolvedAccountType(hint: .other, bankId: "huabei"), .bnpl)
        XCTAssertEqual(AccountBatchApplier.resolvedAccountType(hint: .other, bankId: "wechat"), .ewallet)
        XCTAssertEqual(AccountBatchApplier.resolvedAccountType(hint: .other, bankId: "cmb"), .debit)
        XCTAssertEqual(AccountBatchApplier.resolvedAccountType(hint: .other, bankId: nil), .other)
        XCTAssertEqual(AccountBatchApplier.resolvedAccountType(hint: .debit, bankId: "citic"), .debit)
    }

    // MARK: - 2. 匹配优先级与防错配

    func testMatchCardTailAndBankIdTakesHighestPriority() {
        let book = makeBook()
        let t1234 = makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "1234", sortOrder: 1)
        let t5678 = makeAccount(bookId: book.id, name: "招商工资卡", type: .debit, bankId: "cmb", tail: "5678", sortOrder: 0)
        makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "9999", sortOrder: 2)
        let all = (try? fetchAccounts()) ?? []

        let draft = AccountSetupDraft(
            suggestedName: "招商储蓄卡",
            bankKeyword: "招行",
            bankId: "cmb",
            cardTail: "5678",
            accountKindHint: .debit,
            balanceMinor: 10000
        )
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: draft, in: all, bookId: book.id)?.id, t5678.id)

        let tailOnly = AccountSetupDraft(
            suggestedName: "储蓄卡",
            bankId: nil,
            cardTail: "1234",
            accountKindHint: .debit,
            balanceMinor: 10000
        )
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: tailOnly, in: all, bookId: book.id)?.id, t1234.id)
    }

    func testMatchSameCardTailDifferentBankDoesNotCrossMatch() {
        let book = makeBook()
        makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "1234")
        makeAccount(bookId: book.id, name: "储蓄卡", type: .debit, bankId: "other", sortOrder: 5)
        let all = (try? fetchAccounts()) ?? []

        let ccbDraft = AccountSetupDraft(
            suggestedName: "建设储蓄卡",
            bankKeyword: "建行",
            bankId: "ccb",
            cardTail: "1234",
            accountKindHint: .debit,
            balanceMinor: 500000
        )
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: ccbDraft, in: all, bookId: book.id))

        // 两张不同银行卡同尾号且话术未给银行时，歧义拒配。
        makeAccount(bookId: book.id, name: "建设储蓄卡", type: .debit, bankId: "ccb", tail: "1234")
        let allTwo = (try? fetchAccounts()) ?? []
        let tailOnly = AccountSetupDraft(suggestedName: "储蓄卡", cardTail: "1234", accountKindHint: .debit)
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: tailOnly, in: allTwo, bookId: book.id))
    }

    func testMatchSameBankAndTypeConsistency() {
        let book = makeBook()
        let debit = makeAccount(bookId: book.id, name: "招商银行储蓄卡", type: .debit, bankId: "cmb", sortOrder: 0)
        let credit = makeAccount(bookId: book.id, name: "招商银行信用卡", type: .credit, bankId: "cmb", sortOrder: 1)
        makeAccount(bookId: book.id, name: "储蓄卡", type: .debit, bankId: "other", sortOrder: 2)
        let all = (try? fetchAccounts()) ?? []

        let debitDraft = AccountSetupDraft(
            suggestedName: "招商储蓄卡",
            bankKeyword: "招行",
            bankId: "cmb",
            accountKindHint: .debit
        )
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: debitDraft, in: all, bookId: book.id)?.id, debit.id)

        let creditDraft = AccountSetupDraft(
            suggestedName: "招商信用卡",
            bankKeyword: "招行",
            bankId: "cmb",
            accountKindHint: .credit
        )
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: creditDraft, in: all, bookId: book.id)?.id, credit.id)

        let unknownBankDraft = AccountSetupDraft(
            suggestedName: "工商储蓄卡",
            bankKeyword: "工行",
            bankId: "icbc",
            accountKindHint: .debit
        )
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: unknownBankDraft, in: all, bookId: book.id))
    }

    func testMatchNameFallbackAndWechatWalletAlias() {
        let book1 = makeBook()
        let wx = makeAccount(bookId: book1.id, name: "微信零钱", type: .ewallet, bankId: "wechat")
        let all1 = (try? fetchAccounts()) ?? []
        let wxDraft = AccountSetupDraft(
            suggestedName: "微信零钱",
            bankKeyword: "微信零钱",
            bankId: "wechat",
            accountKindHint: .ewallet
        )
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: wxDraft, in: all1, bookId: book1.id)?.id, wx.id)

        // 已有账户叫「零钱」（同平台钱包）时，规范名归一后唯一命中。
        let book2 = makeBook()
        let lingqian = makeAccount(bookId: book2.id, name: "零钱", type: .ewallet, bankId: "wechat")
        let all2 = (try? fetchAccounts()) ?? []
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: wxDraft, in: all2, bookId: book2.id)?.id, lingqian.id)

        // 跨平台冲突：微信话术不能匹配支付宝名下的「零钱」。
        let book3 = makeBook()
        makeAccount(bookId: book3.id, name: "零钱", type: .ewallet, bankId: "alipay")
        let all3 = (try? fetchAccounts()) ?? []
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: wxDraft, in: all3, bookId: book3.id))

        let customDraft = AccountSetupDraft(suggestedName: " 张三的零钱罐 ", accountKindHint: .other)
        let custom = makeAccount(bookId: book1.id, name: "张三的零钱罐", type: .other, bankId: nil, sortOrder: 9)
        let all4 = (try? fetchAccounts()) ?? []
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: customDraft, in: all4, bookId: book1.id)?.id, custom.id)
    }

    func testMatchIsolatesBookIdAndFiltersIneligibleAccounts() {
        let bookA = makeBook()
        let bookB = makeBook()
        makeAccount(bookId: bookA.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "1234")
        let draft = AccountSetupDraft(
            suggestedName: "招商储蓄卡",
            bankKeyword: "招行",
            bankId: "cmb",
            cardTail: "1234",
            accountKindHint: .debit
        )
        let allInitial = (try? fetchAccounts()) ?? []
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: draft, in: allInitial, bookId: bookB.id))

        makeAccount(bookId: bookB.id, name: "已删卡", type: .debit, bankId: "cmb", tail: "1234", isDeleted: true)
        makeAccount(bookId: bookB.id, name: "已归档卡", type: .debit, bankId: "cmb", tail: "1234", isArchived: true)
        makeAccount(bookId: bookB.id, name: "系统卡", type: .debit, bankId: "cmb", tail: "1234", isSystem: true)
        makeAccount(bookId: bookB.id, name: "贷款卡", type: .loan, bankId: "cmb", tail: "1234", isSystem: false)
        let allFiltered = (try? fetchAccounts()) ?? []
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: draft, in: allFiltered, bookId: bookB.id))

        let normal = makeAccount(bookId: bookB.id, name: "正常招行卡", type: .debit, bankId: "cmb", tail: "1234")
        let allWithNormal = (try? fetchAccounts()) ?? []
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: draft, in: allWithNormal, bookId: bookB.id)?.id, normal.id)
    }

    func testMatchReturnsNilWhenMultipleCandidatesTie() {
        let book = makeBook()
        makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "1111", sortOrder: 1)
        makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, bankId: "cmb", tail: "2222", sortOrder: 2)
        let all = (try? fetchAccounts()) ?? []

        let draft = AccountSetupDraft(
            suggestedName: "招商储蓄卡",
            bankKeyword: "招行",
            bankId: "cmb",
            accountKindHint: .debit
        )
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: draft, in: all, bookId: book.id))

        // 解析入口遇到并列高分时：标为新建并附「未唯一匹配已有账户」警告，而不是猜一张去校准。
        let entries = AccountBatchApplier.parseEntries(
            text: "招行储蓄卡余额一千",
            mode: .accountSetup,
            accounts: all,
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertNil(entries.first?.matchedAccountId)
        XCTAssertEqual(entries.first?.action, .createNew)
        XCTAssertTrue(entries.first?.warnings.contains(AccountBatchApplier.ambiguousWarning) == true)
    }

    func testGenericNameOnlyMatchesWithinCompatibleBank() {
        let book = makeBook()
        let generic = makeAccount(bookId: book.id, name: "储蓄卡", type: .debit, bankId: "other")
        let all = (try? fetchAccounts()) ?? []

        let specificBankGenericName = AccountSetupDraft(
            suggestedName: "储蓄卡",
            bankId: "cmb",
            accountKindHint: .debit
        )
        XCTAssertNil(AccountBatchApplier.matchExistingAccount(setup: specificBankGenericName, in: all, bookId: book.id))

        let genericDraft = AccountSetupDraft(suggestedName: "储蓄卡", bankId: nil, accountKindHint: .debit)
        XCTAssertEqual(AccountBatchApplier.matchExistingAccount(setup: genericDraft, in: all, bookId: book.id)?.id, generic.id)
    }

    // MARK: - 3. 草稿构造与纯执行计划

    func testBatchDraftEntryDefaultsAndManualTargetSync() {
        let assetSetup = AccountSetupDraft(suggestedName: "现金", bankId: "cash", accountKindHint: .cash, balanceMinor: 50000)
        let e1 = BatchDraftEntry(setupDraft: assetSetup)
        XCTAssertEqual(e1.mode, .accountSetup)
        XCTAssertEqual(e1.targetSignedBalanceMinor, 50000)
        XCTAssertEqual(e1.setup.openingBalanceMinor, 50000)
        XCTAssertEqual(e1.action, .createNew)

        let debtSetup = AccountSetupDraft(suggestedName: "花呗", bankId: "huabei", accountKindHint: .bnpl, balanceMinor: 200000, isDebtBalance: true)
        let e2 = BatchDraftEntry(setupDraft: debtSetup)
        XCTAssertEqual(debtSetup.openingBalanceMinor, -200000)
        XCTAssertEqual(e2.targetSignedBalanceMinor, -200000)

        let someId = UUID()
        let matchedSetupEntry = BatchDraftEntry(setupDraft: assetSetup, matchedAccountId: someId)
        XCTAssertEqual(matchedSetupEntry.action, .calibrateExisting(someId), "拍板：同名同卡已有账户默认更新校准")

        let cal = AccountCalibrationDraft(
            setup: debtSetup,
            targetSignedBalanceMinor: -180000,
            currentSignedBalanceMinor: -200000,
            hasExplicitTargetBalance: true
        )
        let calMatched = BatchDraftEntry(calibrationDraft: cal, matchedAccountId: someId)
        XCTAssertEqual(calMatched.action, .calibrateExisting(someId))

        var calLimitOnly = cal
        calLimitOnly.hasExplicitTargetBalance = false
        var limitEntry = BatchDraftEntry(calibrationDraft: calLimitOnly, matchedAccountId: someId)
        XCTAssertEqual(limitEntry.action, .skip)
        limitEntry.applyManualTargetSignedBalance(-123000)
        XCTAssertTrue(limitEntry.hasExplicitTargetBalance)
        XCTAssertEqual(limitEntry.targetSignedBalanceMinor, -123000)
        XCTAssertEqual(limitEntry.setup.openingBalanceMinor, -123000)
        XCTAssertEqual(limitEntry.action, .calibrateExisting(someId))
    }

    func testPurePlanCreateNewUsesOpeningBalanceAndCleanNameAndNoTxns() {
        let bookId = UUID()
        let genericBankSetup = AccountSetupDraft(
            suggestedName: "储蓄卡",
            bankId: "cmb",
            cardTail: "1234",
            accountKindHint: .debit,
            balanceMinor: 320000
        )
        let entry = BatchDraftEntry(setupDraft: genericBankSetup)
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let step = AccountBatchApplier.plan(
            for: entry,
            accounts: [],
            transactions: [],
            bookId: bookId,
            sortOrder: 7,
            occurredAt: now
        )
        XCTAssertEqual(step.kind, .createNew)
        XCTAssertEqual(step.name, "招商银行储蓄卡")
        XCTAssertFalse(step.name.contains("1234"))
        XCTAssertFalse(step.name.contains("••"))
        XCTAssertEqual(step.cardTail, "1234")
        XCTAssertEqual(step.type, .debit)
        XCTAssertEqual(step.openingBalanceMinor, genericBankSetup.openingBalanceMinor)
        XCTAssertEqual(step.openingBalanceMinor, 320000)
        XCTAssertEqual(step.colorHex, "C7000B")
        XCTAssertEqual(step.sortOrder, 7)
        XCTAssertNil(step.adjustmentAmountMinor)
        XCTAssertEqual(step.occurredAt, now)

        let debtSetup = AccountSetupDraft(
            suggestedName: "花呗",
            bankId: "huabei",
            accountKindHint: .bnpl,
            balanceMinor: 120000,
            isDebtBalance: true
        )
        let debtStep = AccountBatchApplier.plan(
            for: BatchDraftEntry(setupDraft: debtSetup),
            accounts: [],
            transactions: [],
            bookId: bookId,
            sortOrder: 8,
            occurredAt: now
        )
        XCTAssertEqual(debtStep.openingBalanceMinor, -120000)
        XCTAssertEqual(debtStep.type, .bnpl)
    }

    func testPurePlanCalibrationSignedDeltaPositiveNegativeAndZero() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, opening: 1_000_000, bankId: "cmb")
        makeTxn(bookId: book.id, accountId: account.id, type: .expense, amount: 200_000)
        let txns = try fetchTxns()
        let current = AccountBatchApplier.currentSignedBalance(of: account, transactions: txns)
        XCTAssertEqual(current, 800_000)
        let now = Date(timeIntervalSince1970: 1_700_200_000)

        let upEntry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: AccountSetupDraft(suggestedName: "招商储蓄卡", bankId: "cmb", accountKindHint: .debit),
            targetSignedBalanceMinor: 1_200_000,
            action: .calibrateExisting(account.id)
        )
        let upStep = AccountBatchApplier.plan(for: upEntry, accounts: [account], transactions: txns, bookId: book.id, occurredAt: now)
        XCTAssertEqual(upStep.kind, .adjustment)
        XCTAssertEqual(upStep.adjustmentAmountMinor, 400_000)
        XCTAssertNil(upStep.categoryId)
        XCTAssertEqual(upStep.note, "余额校准")

        let downEntry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: upEntry.setup,
            targetSignedBalanceMinor: 500_000,
            action: .calibrateExisting(account.id)
        )
        let downStep = AccountBatchApplier.plan(for: downEntry, accounts: [account], transactions: txns, bookId: book.id, occurredAt: now)
        XCTAssertEqual(downStep.kind, .adjustment)
        XCTAssertEqual(downStep.adjustmentAmountMinor, -300_000)
        XCTAssertEqual(current + (downStep.adjustmentAmountMinor ?? 0), 500_000)

        let zeroEntry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: upEntry.setup,
            targetSignedBalanceMinor: 800_000,
            action: .calibrateExisting(account.id)
        )
        let zeroStep = AccountBatchApplier.plan(for: zeroEntry, accounts: [account], transactions: txns, bookId: book.id, occurredAt: now)
        XCTAssertEqual(zeroStep.kind, .unchanged)
        XCTAssertNil(zeroStep.adjustmentAmountMinor)

        // 同批连续两次校准同一账户时，第二步按第一步调整后的中间余额计算差额。
        let seqSteps = AccountBatchApplier.planAll(
            entries: [upEntry, BatchDraftEntry(
                mode: .accountCalibration,
                setup: upEntry.setup,
                targetSignedBalanceMinor: 900_000,
                action: .calibrateExisting(account.id)
            )],
            accounts: [account],
            transactions: txns,
            bookId: book.id,
            occurredAt: now
        )
        XCTAssertEqual(seqSteps.count, 2)
        XCTAssertEqual(seqSteps.compactMap(\.adjustmentAmountMinor), [400_000, -300_000])
    }

    func testPurePlanAndApplyNeverCalibrateWithoutExplicitTarget() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "招商信用卡", type: .credit, opening: -50_000, bankId: "cmb")
        let setup = AccountSetupDraft(suggestedName: "招商信用卡", bankId: "cmb", accountKindHint: .credit)
        let entry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: setup,
            targetSignedBalanceMinor: 0,
            hasExplicitTargetBalance: false,
            action: .calibrateExisting(account.id)
        )

        let step = AccountBatchApplier.plan(for: entry, accounts: [account], transactions: [], bookId: book.id)
        XCTAssertEqual(step.kind, .skip)
        XCTAssertNil(step.adjustmentAmountMinor)

        let outcome = AccountBatchApplier.apply(
            entries: [entry],
            bookId: book.id,
            context: context,
            refreshNotifications: false
        )
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.adjustedCount, 0)
        XCTAssertEqual(outcome.skippedCount, 1)
        XCTAssertTrue(try liveTxns(bookId: book.id).isEmpty)
        XCTAssertEqual(AccountBatchApplier.currentSignedBalance(of: account, transactions: []), -50_000)

        // 已删、系统账户或不存在的 UUID 校准同样被纯计划拦截。
        let ghostId = UUID()
        let ghostEntry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: setup,
            targetSignedBalanceMinor: 1000,
            action: .calibrateExisting(ghostId)
        )
        XCTAssertEqual(AccountBatchApplier.plan(for: ghostEntry, accounts: [account], transactions: [], bookId: book.id).kind, .skip)

        let deletedAcc = makeAccount(bookId: book.id, name: "已删卡", type: .debit, isDeleted: true)
        let sysAcc = makeAccount(bookId: book.id, name: "系统往来", type: .other, isSystem: true)
        for target in [deletedAcc, sysAcc] {
            let e = BatchDraftEntry(
                mode: .accountCalibration,
                setup: setup,
                targetSignedBalanceMinor: 1000,
                action: .calibrateExisting(target.id)
            )
            XCTAssertEqual(AccountBatchApplier.plan(for: e, accounts: [deletedAcc, sysAcc], transactions: [], bookId: book.id).kind, .skip)
        }
    }

    // MARK: - 4. 内存 SwiftData 集成测试

    func testApplyCreateNewWritesOpeningBalanceAndZeroIncomeExpenseTxns() throws {
        let book = makeBook()
        let debitSetup = AccountSetupDraft(
            suggestedName: "招商储蓄卡",
            bankKeyword: "招行",
            bankId: "cmb",
            cardTail: "1234",
            accountKindHint: .debit,
            balanceMinor: 50000
        )
        let debtSetup = AccountSetupDraft(
            suggestedName: "花呗",
            bankKeyword: "花呗",
            bankId: "huabei",
            accountKindHint: .bnpl,
            balanceMinor: 200000,
            isDebtBalance: true
        )
        let now = Date(timeIntervalSince1970: 1_700_300_000)
        let outcome = AccountBatchApplier.apply(
            entries: [BatchDraftEntry(setupDraft: debitSetup), BatchDraftEntry(setupDraft: debtSetup)],
            bookId: book.id,
            context: context,
            occurredAt: now,
            refreshNotifications: false
        )

        XCTAssertTrue(outcome.saved)
        XCTAssertNil(outcome.errorMessage)
        XCTAssertEqual(outcome.createdCount, 2)
        XCTAssertEqual(outcome.adjustedCount, 0)
        XCTAssertEqual(outcome.createdAccountIds.count, 2)
        XCTAssertTrue(outcome.adjustmentTxnIds.isEmpty)

        let allAccounts = try fetchAccounts().filter { $0.bookId == book.id && $0.deletedAt == nil }
        XCTAssertEqual(allAccounts.count, 2)
        let debit = try XCTUnwrap(allAccounts.first { $0.bankId == "cmb" })
        let huabei = try XCTUnwrap(allAccounts.first { $0.bankId == "huabei" })

        XCTAssertEqual(debit.openingBalanceMinor, 50000)
        XCTAssertEqual(debit.cachedBalanceMinor, 50000)
        XCTAssertEqual(debit.type, .debit)
        XCTAssertEqual(debit.cardTail, "1234")
        XCTAssertEqual(debit.name, "招商储蓄卡")
        XCTAssertEqual(debit.displayName, "招商储蓄卡 ••1234")

        XCTAssertEqual(huabei.openingBalanceMinor, -200000)
        XCTAssertEqual(huabei.cachedBalanceMinor, -200000)
        XCTAssertEqual(huabei.type, .bnpl)
        XCTAssertNil(huabei.cardTail)
        XCTAssertTrue(huabei.sortOrder > debit.sortOrder || debit.sortOrder > huabei.sortOrder)
        XCTAssertNotEqual(debit.sortOrder, huabei.sortOrder)

        let bookTxns = try liveTxns(bookId: book.id)
        XCTAssertTrue(bookTxns.isEmpty, "新建期初绝不能产生任何 income/expense 流水")
        XCTAssertEqual(BalanceService.balance(of: debit, transactions: bookTxns, openingBalanceMinor: debit.openingBalanceMinor), 50000)
        XCTAssertEqual(BalanceService.balance(of: huabei, transactions: bookTxns, openingBalanceMinor: huabei.openingBalanceMinor), -200000)

        let totals = BalanceService.totals(accounts: allAccounts, transactions: bookTxns, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 50000)
        XCTAssertEqual(totals.liabilitiesMinor, 200000)
        XCTAssertEqual(totals.netWorthMinor, -150000)
    }

    func testApplyCalibrateExistingWritesAdjustmentAndKeepsOpeningUntouched() throws {
        let book = makeBook()
        let account = makeAccount(
            bookId: book.id,
            name: "招商储蓄卡",
            type: .debit,
            opening: 1_000_000,
            bankId: "cmb",
            tail: "1234"
        )
        makeTxn(bookId: book.id, accountId: account.id, type: .expense, amount: 200_000)
        try context.save()

        let summaryBefore = StatsEngine.summary(
            range: wideRange,
            caliber: .cashFlow,
            txns: try liveTxns(bookId: book.id),
            claims: []
        )
        XCTAssertEqual(summaryBefore.expenseMinor, 200_000)
        XCTAssertEqual(summaryBefore.incomeMinor, 0)

        let entry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: AccountSetupDraft(suggestedName: "招商储蓄卡", bankId: "cmb", cardTail: "1234", accountKindHint: .debit),
            targetSignedBalanceMinor: 1_100_000,
            action: .calibrateExisting(account.id)
        )
        let outcome = AccountBatchApplier.apply(
            entries: [entry],
            bookId: book.id,
            context: context,
            occurredAt: Date(timeIntervalSince1970: 1_700_400_000),
            refreshNotifications: false
        )

        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.adjustedCount, 1)
        XCTAssertEqual(outcome.createdCount, 0)
        XCTAssertEqual(outcome.adjustmentTxnIds.count, 1)

        let bookTxns = try liveTxns(bookId: book.id)
        let adjustments = bookTxns.filter { $0.type == .adjustment }
        XCTAssertEqual(adjustments.count, 1)
        let adj = try XCTUnwrap(adjustments.first)
        XCTAssertEqual(adj.amountMinor, 300_000)
        XCTAssertEqual(adj.accountId, account.id)
        XCTAssertNil(adj.categoryId)
        XCTAssertNil(adj.loanId)
        XCTAssertEqual(adj.note, "余额校准")
        XCTAssertFalse(adj.type.countsAsCashFlow)
        XCTAssertEqual(adj.balanceDelta, 300_000)

        XCTAssertEqual(account.openingBalanceMinor, 1_000_000, "校准已有账户绝不能改期初余额")
        XCTAssertEqual(account.cachedBalanceMinor, 1_100_000)
        XCTAssertEqual(BalanceService.balance(of: account, transactions: bookTxns, openingBalanceMinor: account.openingBalanceMinor), 1_100_000)

        let summaryAfter = StatsEngine.summary(range: wideRange, caliber: .cashFlow, txns: bookTxns, claims: [])
        XCTAssertEqual(summaryAfter.incomeMinor, 0, "正差额调整不得计为收入")
        XCTAssertEqual(summaryAfter.expenseMinor, 200_000, "调整不得影响既有消费统计")
    }

    func testCalibrateDownwardDeltaIsNegativeAndLowersBalanceToTarget() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "微信零钱", type: .ewallet, opening: 500_000, bankId: "wechat")
        makeTxn(bookId: book.id, accountId: account.id, type: .income, amount: 300_000)
        try context.save()

        let allBefore = try liveTxns(bookId: book.id)
        XCTAssertEqual(AccountBatchApplier.currentSignedBalance(of: account, transactions: allBefore), 800_000)

        let entry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: AccountSetupDraft(suggestedName: "微信零钱", bankId: "wechat", accountKindHint: .ewallet),
            targetSignedBalanceMinor: 600_000,
            action: .calibrateExisting(account.id)
        )
        let outcome = AccountBatchApplier.apply(
            entries: [entry],
            bookId: book.id,
            context: context,
            occurredAt: Date(timeIntervalSince1970: 1_700_500_000),
            refreshNotifications: false
        )
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.adjustedCount, 1)

        let bookTxns = try liveTxns(bookId: book.id)
        let adj = try XCTUnwrap(bookTxns.first { $0.type == .adjustment })
        XCTAssertEqual(adj.amountMinor, -200_000, "当前高于目标时差额必须为负，绝不能取 abs")
        XCTAssertEqual(adj.balanceDelta, -200_000)
        XCTAssertEqual(account.openingBalanceMinor, 500_000)
        XCTAssertEqual(account.cachedBalanceMinor, 600_000)
        XCTAssertEqual(BalanceService.balance(of: account, transactions: bookTxns, openingBalanceMinor: account.openingBalanceMinor), 600_000)

        let summary = StatsEngine.summary(range: wideRange, caliber: .cashFlow, txns: bookTxns, claims: [])
        XCTAssertEqual(summary.incomeMinor, 300_000, "负差额调整不得被当作支出冲减")
        XCTAssertEqual(summary.expenseMinor, 0)
    }

    func testRepeatedSameCalibrationIsIdempotentAndSkipsZeroDelta() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, opening: 1_000_000, bankId: "cmb")
        let setup = AccountSetupDraft(suggestedName: "招商储蓄卡", bankId: "cmb", accountKindHint: .debit)
        let entry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: setup,
            targetSignedBalanceMinor: 1_200_000,
            action: .calibrateExisting(account.id)
        )

        let first = AccountBatchApplier.apply(entries: [entry], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(first.saved)
        XCTAssertEqual(first.adjustedCount, 1)

        let second = AccountBatchApplier.apply(entries: [entry], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(second.saved)
        XCTAssertEqual(second.adjustedCount, 0)
        XCTAssertEqual(second.unchangedCount, 1)
        XCTAssertTrue(second.adjustmentTxnIds.isEmpty)
        XCTAssertEqual(try liveTxns(bookId: book.id).filter { $0.type == .adjustment }.count, 1)
        XCTAssertEqual(account.cachedBalanceMinor, 1_200_000)

        // 同批内重复两行校准到同一目标：第一行调整、第二行自动识别为差额 0。
        let batchBoth = AccountBatchApplier.apply(
            entries: [entry, entry],
            bookId: book.id,
            context: context,
            refreshNotifications: false
        )
        // 当前已是 1_200_000，两行都无需调整。
        XCTAssertTrue(batchBoth.saved)
        XCTAssertEqual(batchBoth.adjustedCount, 0)
        XCTAssertEqual(batchBoth.unchangedCount, 2)

        // 从未调整状态一次提交两条同目标校准，也只写 1 笔调整。
        let account2 = makeAccount(bookId: book.id, name: "建行储蓄卡", type: .debit, opening: 100_000, bankId: "ccb")
        let entry2 = BatchDraftEntry(
            mode: .accountCalibration,
            setup: AccountSetupDraft(suggestedName: "建行储蓄卡", bankId: "ccb", accountKindHint: .debit),
            targetSignedBalanceMinor: 300_000,
            action: .calibrateExisting(account2.id)
        )
        let batchNew = AccountBatchApplier.apply(entries: [entry2, entry2], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(batchNew.saved)
        XCTAssertEqual(batchNew.adjustedCount, 1)
        XCTAssertEqual(batchNew.unchangedCount, 1)
        XCTAssertEqual(account2.cachedBalanceMinor, 300_000)
    }

    func testUndoBatchRestoresBalancesAndSoftDeletesOnlyBatchItems() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "招商储蓄卡", type: .debit, opening: 1_000_000, bankId: "cmb")
        let existingExpense = makeTxn(bookId: book.id, accountId: account.id, type: .expense, amount: 50_000)
        try context.save()

        let preAccounts = try fetchAccounts()
        let preTxns = try fetchTxns()
        let preTotals = BalanceService.totals(accounts: preAccounts, transactions: preTxns, bookId: book.id)
        XCTAssertEqual(AccountBatchApplier.currentSignedBalance(of: account, transactions: preTxns), 950_000)

        let createEntry = BatchDraftEntry(setupDraft: AccountSetupDraft(
            suggestedName: "现金",
            bankId: "cash",
            accountKindHint: .cash,
            balanceMinor: 30_000
        ))
        let calEntry = BatchDraftEntry(
            mode: .accountCalibration,
            setup: AccountSetupDraft(suggestedName: "招商储蓄卡", bankId: "cmb", accountKindHint: .debit),
            targetSignedBalanceMinor: 800_000,
            action: .calibrateExisting(account.id)
        )
        let outcome = AccountBatchApplier.apply(entries: [createEntry, calEntry], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.createdAccountIds.count, 1)
        XCTAssertEqual(outcome.adjustmentTxnIds.count, 1)
        XCTAssertEqual(account.cachedBalanceMinor, 800_000)

        let undone = AccountBatchApplier.undoBatch(
            createdAccountIds: outcome.createdAccountIds,
            adjustmentTxnIds: outcome.adjustmentTxnIds,
            context: context,
            refreshNotifications: false
        )
        XCTAssertTrue(undone)

        let accountsAfterUndo = try fetchAccounts()
        let txnsAfterUndo = try fetchTxns()
        let createdAccount = try XCTUnwrap(accountsAfterUndo.first { $0.id == outcome.createdAccountIds[0] })
        XCTAssertNotNil(createdAccount.deletedAt)
        let adjTxn = try XCTUnwrap(txnsAfterUndo.first { $0.id == outcome.adjustmentTxnIds[0] })
        XCTAssertNotNil(adjTxn.deletedAt)
        XCTAssertNil(existingExpense.deletedAt, "撤销只软删本批写入，绝不动原有流水")
        XCTAssertEqual(account.openingBalanceMinor, 1_000_000)
        XCTAssertEqual(account.cachedBalanceMinor, 950_000)

        let postAccounts = try fetchAccounts()
        let postTxns = try fetchTxns()
        let postTotals = BalanceService.totals(accounts: postAccounts, transactions: postTxns, bookId: book.id)
        XCTAssertEqual(postTotals, preTotals)
        XCTAssertEqual(AccountBatchApplier.currentSignedBalance(of: account, transactions: postTxns), 950_000)
    }

    func testEmptyEntriesApplyAndUndoAreNoopSuccess() throws {
        let book = makeBook()
        let account = makeAccount(bookId: book.id, name: "现金", type: .cash, opening: 1000, bankId: "cash")
        let txnCountBefore = try fetchTxns().count
        let accountUpdatedAt = account.updatedAt

        let outcome = AccountBatchApplier.apply(entries: [], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.totalWrittenCount, 0)
        XCTAssertEqual(try fetchTxns().count, txnCountBefore)
        XCTAssertEqual(account.updatedAt, accountUpdatedAt)
        XCTAssertTrue(AccountBatchApplier.undoBatch(createdAccountIds: [], adjustmentTxnIds: [], context: context, refreshNotifications: false))
    }

    // MARK: - 5. 模式严格隔离与解析入口集成

    func testStrictModeIsolationNeverProducesLedgerEntries() throws {
        let book = makeBook()
        let text = "午饭花了32块，招行储蓄卡尾号1234余额三千二，工资到账8000元"

        let setupEntries = AccountBatchApplier.parseEntries(
            text: text,
            mode: .accountSetup,
            accounts: [],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(setupEntries.count, 1)
        XCTAssertEqual(setupEntries.first?.setup.cardTail, "1234")
        XCTAssertEqual(setupEntries.first?.targetSignedBalanceMinor, 320000)

        let calEntries = AccountBatchApplier.parseEntries(
            text: text,
            mode: .accountCalibration,
            accounts: [],
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(calEntries.count, 1)
        XCTAssertEqual(calEntries.first?.mode, .accountCalibration)

        let pureExpense = "午饭花了32"
        XCTAssertTrue(AccountBatchApplier.parseEntries(text: pureExpense, mode: .accountSetup, accounts: [], transactions: [], bookId: book.id).isEmpty)
        XCTAssertTrue(AccountBatchApplier.parseEntries(text: pureExpense, mode: .accountCalibration, accounts: [], transactions: [], bookId: book.id).isEmpty)

        // UI 层传入 .ledgerEntry 时兜底映射为建账，绝不进入流水解析。
        XCTAssertEqual(AccountBatchSetupSheet.normalizedMode(.ledgerEntry), .accountSetup)
        XCTAssertEqual(AccountBatchSetupSheet.normalizedMode(.accountSetup), .accountSetup)
        XCTAssertEqual(AccountBatchSetupSheet.normalizedMode(.accountCalibration), .accountCalibration)

        let normalizedEntry = BatchDraftEntry(mode: .ledgerEntry, setup: setupEntries[0].setup)
        XCTAssertEqual(normalizedEntry.mode, .accountSetup)
    }

    func testEndToEndParseEntriesSetupVsCalibrationDefaultActions() throws {
        let book = makeBook()
        let wx = makeAccount(bookId: book.id, name: "微信零钱", type: .ewallet, opening: 10_000, bankId: "wechat")
        let all = try fetchAccounts()

        let setupEntries = AccountBatchApplier.parseEntries(
            text: "微信零钱还有八百五；招行储蓄卡尾号0000余额三千二",
            mode: .accountSetup,
            accounts: all,
            transactions: try liveTxns(bookId: book.id),
            bookId: book.id
        )
        XCTAssertEqual(setupEntries.count, 2)
        let wxEntry = try XCTUnwrap(setupEntries.first { $0.setup.bankId == "wechat" })
        let cmbEntry = try XCTUnwrap(setupEntries.first { $0.setup.bankId == "cmb" })
        XCTAssertEqual(wxEntry.matchedAccountId, wx.id)
        XCTAssertEqual(wxEntry.action, .calibrateExisting(wx.id), "建账模式匹配到同名同卡已有账户默认更新校准，不覆盖期初")
        XCTAssertEqual(cmbEntry.action, .createNew)
        XCTAssertEqual(cmbEntry.targetSignedBalanceMinor, 320_000)

        let setupOutcome = AccountBatchApplier.apply(entries: setupEntries, bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(setupOutcome.saved)
        XCTAssertEqual(setupOutcome.createdCount, 1)
        XCTAssertEqual(setupOutcome.adjustedCount, 1)
        XCTAssertEqual(setupOutcome.skippedCount, 0)
        XCTAssertEqual(wx.openingBalanceMinor, 10_000)
        XCTAssertEqual(wx.cachedBalanceMinor, 85_000)

        let calEntries = AccountBatchApplier.parseEntries(
            text: "微信零钱余额一千；建行信用卡尾号0000额度五万",
            mode: .accountCalibration,
            accounts: try fetchAccounts(),
            transactions: try liveTxns(bookId: book.id),
            bookId: book.id
        )
        XCTAssertEqual(calEntries.count, 2)
        let wxCal = try XCTUnwrap(calEntries.first { $0.setup.bankId == "wechat" })
        let unmatchedCal = try XCTUnwrap(calEntries.first { $0.setup.bankId == "ccb" })
        XCTAssertEqual(wxCal.action, .calibrateExisting(wx.id))
        XCTAssertEqual(wxCal.targetSignedBalanceMinor, 100_000)
        XCTAssertEqual(unmatchedCal.action, .skip, "校准模式未匹配已有账户默认跳过，不乱建账户")

        let calOutcome = AccountBatchApplier.apply(entries: calEntries, bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(calOutcome.saved)
        XCTAssertEqual(calOutcome.createdCount, 0)
        XCTAssertEqual(calOutcome.adjustedCount, 1)
        XCTAssertEqual(wx.openingBalanceMinor, 10_000)
        XCTAssertEqual(wx.cachedBalanceMinor, 100_000)
        let incomeExpense = try liveTxns(bookId: book.id).filter { $0.type == .income || $0.type == .expense }
        XCTAssertTrue(incomeExpense.isEmpty)
    }

    func testLimitOnlyPhraseNeverWritesCalibrationInDomain() throws {
        let book = makeBook()
        let credit = makeAccount(bookId: book.id, name: "招商信用卡", type: .credit, opening: -50_000, bankId: "cmb")
        let entries = AccountBatchApplier.parseEntries(
            text: "招行信用卡额度五万",
            mode: .accountCalibration,
            accounts: try fetchAccounts(),
            transactions: [],
            bookId: book.id
        )
        XCTAssertEqual(entries.count, 1)
        let parsed = entries[0]
        XCTAssertFalse(parsed.hasExplicitTargetBalance)
        XCTAssertEqual(parsed.matchedAccountId, credit.id)
        XCTAssertEqual(parsed.action, .skip)

        // 即使用户误把它改成校准动作，领域层 hasExplicitTargetBalance == false 仍强制不写调整。
        var forced = parsed
        forced.action = .calibrateExisting(credit.id)
        let outcome = AccountBatchApplier.apply(entries: [forced], bookId: book.id, context: context, refreshNotifications: false)
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.adjustedCount, 0)
        XCTAssertEqual(outcome.skippedCount, 1)
        XCTAssertTrue(try liveTxns(bookId: book.id).isEmpty)
        XCTAssertEqual(credit.openingBalanceMinor, -50_000)
        XCTAssertEqual(credit.cachedBalanceMinor, -50_000)
    }

    // MARK: - 6. 源码守门测试

    func testSourceGuardPaperHeadersAndDesignRedLines() throws {
        let viewFiles = [
            "Ledger/Features/Accounts/AccountBatchSetupSheet.swift",
            "Ledger/Features/Accounts/AccountsView.swift",
            "Ledger/Features/Onboarding/OnboardingView.swift"
        ]
        let forbiddenSubstrings = [".shadow(", "glassEffect", "SectorMark", ".fileImporter("]
        let forbiddenNavTokens = [
            ".navigationBarTitleDisplayMode(.inline)",
            ".navigationTitle(",
            ".toolbar {",
            "ToolbarItem(placement: .topBarTrailing",
            "ToolbarItem(placement: .topBarLeading"
        ]

        for path in viewFiles {
            let source = try readSource(path)
            XCTAssertFalse(source.isEmpty, path)
            XCTAssertTrue(source.contains("LedgerPushHeader"), "\(path) 必须含 LedgerPushHeader")
            XCTAssertTrue(source.contains(".toolbar(.hidden, for: .navigationBar)"), "\(path) 必须隐藏系统导航栏")
            for token in forbiddenSubstrings {
                XCTAssertFalse(source.contains(token), "\(path) 含禁用子串 \(token)")
            }
            for token in forbiddenNavTokens {
                XCTAssertFalse(source.contains(token), "\(path) 残留系统导航栏 token \(token)")
            }
            XCTAssertFalse(source.contains("Divider("), "\(path) 不使用裸 Divider，统一 LedgerHairline")
            let chunks = source.components(separatedBy: "cornerRadius(").dropFirst()
            for chunk in chunks {
                let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
                XCTAssertNotEqual(trimmed.first?.isNumber, true, "\(path) 禁止数字字面量 cornerRadius")
            }
        }

        let domain = try readSource("Ledger/Domain/AccountBatchApplier.swift")
        XCTAssertTrue(domain.contains("openingBalanceMinor"))
        XCTAssertTrue(domain.contains(".adjustment"))
        XCTAssertTrue(domain.contains("type: .adjustment"))
        XCTAssertTrue(domain.contains("LocalLanguageKernel.calibrationAdjustmentMinor"))
        XCTAssertTrue(domain.contains("hasExplicitTargetBalance"))
        XCTAssertTrue(domain.contains("PersistenceGuard.save(context, \"批量账户建账与校准\")"))
        XCTAssertTrue(domain.contains("BalanceService.refreshAll(accounts: mergedAccounts, transactions: mergedTxns)"))
        if let refreshRange = domain.range(of: "BalanceService.refreshAll(accounts: mergedAccounts"),
           let saveRange = domain.range(of: "PersistenceGuard.save(context, \"批量账户建账与校准\")") {
            XCTAssertLessThan(refreshRange.lowerBound, saveRange.lowerBound, "合并余额刷新必须在唯一一次原子落盘之前")
        } else {
            XCTFail("未找到原子落盘或合并余额刷新锚点")
        }
        XCTAssertTrue(domain.contains("NotificationService.reschedule(context: context)"))
        XCTAssertTrue(domain.contains("parseAccountSetups"))
        XCTAssertTrue(domain.contains("parseAccountCalibrations"))
        XCTAssertFalse(domain.contains("parseLedgerEntries"), "领域写入器绝不调用流水解析入口")

        let sheet = try readSource("Ledger/Features/Accounts/AccountBatchSetupSheet.swift")
        XCTAssertTrue(sheet.contains("LedgerPushHeader(\"批量账户设置\", mode: .sheet"))
        XCTAssertTrue(sheet.contains("LedgerSegmentedControl("))
        XCTAssertTrue(sheet.contains("init(initialMode: LocalParseMode = .accountSetup)"))
        XCTAssertTrue(sheet.contains("voice.requestAndStart()"))
        XCTAssertTrue(sheet.contains("voice.finish()"))
        XCTAssertTrue(sheet.contains(".onDisappear"))
        XCTAssertTrue(sheet.contains("AccountBatchApplier.apply("))
        XCTAssertTrue(sheet.contains("AccountBatchApplier.undoBatch("))
        XCTAssertFalse(sheet.contains("parseLedgerEntries"))
        XCTAssertFalse(sheet.contains("VoiceCaptureSheet("), "不复用记流水确认面板，避免模式混用")
    }

    func testSourceGuardAccountsEntryAndOnboardingSmokeContract() throws {
        let accounts = try readSource("Ledger/Features/Accounts/AccountsView.swift")
        XCTAssertTrue(accounts.contains("LedgerPushHeader(\"管理账户\", mode: .push)"))
        XCTAssertTrue(accounts.contains("LedgerIconButton(systemName: \"plus\", label: \"新建账户\")"))
        XCTAssertTrue(accounts.contains(".accessibilityIdentifier(\"accounts.batchAdd\")"))
        XCTAssertTrue(accounts.contains("AccountBatchSetupSheet()"))
        XCTAssertTrue(accounts.contains(".sheet(isPresented: $showAdd)"))
        XCTAssertTrue(accounts.contains(".sheet(item: $editingAccount)"))
        XCTAssertFalse(accounts.contains("init("), "AccountsView 保持默认无参初始化以兼容预览与截图测试")

        let onboarding = try readSource("Ledger/Features/Onboarding/OnboardingView.swift")
        XCTAssertTrue(onboarding.contains("ProgressView(value: Double(step + 1), total: 4)"))
        XCTAssertTrue(onboarding.contains("case 2: batchAccountStep"))
        XCTAssertTrue(onboarding.contains("Button(\"跳过\") { finishOnboarding() }"))
        XCTAssertTrue(onboarding.contains(".accessibilityLabel(\"跳过\")"))
        XCTAssertTrue(onboarding.contains("onLeading: { finishOnboarding() }"))
        XCTAssertTrue(onboarding.contains("closeIdentifier: \"onboarding.close\""))
        XCTAssertTrue(onboarding.contains("AccountBatchSetupSheet()"))
        XCTAssertTrue(onboarding.contains("Text(step == 3 ? \"开始记账\" : \"下一步\")"))
        XCTAssertTrue(onboarding.contains("!$0.isSystem"))
        XCTAssertTrue(onboarding.contains("existingNames.insert(preset.name)"))

        let skipCount = onboarding.components(separatedBy: "Button(\"跳过\")").count - 1
        XCTAssertEqual(skipCount, 1, "页面只能有一个「跳过」按钮，保证 app.buttons[\"跳过\"] 唯一命中")
        if let headerRange = onboarding.range(of: "LedgerPushHeader("), let progressRange = onboarding.range(of: "ProgressView(value:") {
            XCTAssertLessThan(headerRange.lowerBound, progressRange.lowerBound)
        } else {
            XCTFail("OnboardingView 顶栏与进度条结构缺失")
        }

        // 确认 UI smoke 原测试锚点未被破坏（只读校验，不修改既有测试文件）。
        let smoke = try readSource("LedgerUITests/SmokeUITests.swift")
        XCTAssertTrue(smoke.contains("func testOnboardingSkipReachesInteractiveToday"))
        XCTAssertTrue(smoke.contains("app.buttons[\"跳过\"]"))
    }
}
