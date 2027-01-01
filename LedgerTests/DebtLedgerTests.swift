import XCTest
import Foundation
import SwiftData
@testable import Ledger

/// 借入借出严格双边台账（DebtLedger）纯函数与内存 SwiftData 集成测试。
/// 所有测试人名均为虚构称呼，不使用任何真实个人数据。
final class DebtLedgerTests: XCTestCase {
    private let bookId = UUID()

    private func makeDebt(_ direction: DebtDirection, _ amount: Int64, name: String = "同学甲") -> Debt {
        Debt(bookId: bookId, direction: direction, counterparty: name, amountMinor: amount)
    }

    // MARK: - 纯函数：确定性 UUID 与双射

    func testTrackingAccountIdIsDeterministic() {
        let debtId = UUID()
        let first = DebtLedger.trackingAccountId(for: debtId)
        for _ in 0..<50 {
            XCTAssertEqual(DebtLedger.trackingAccountId(for: debtId), first)
        }
        XCTAssertNotEqual(first, debtId)
    }

    func testTrackingAccountIdIsBijectiveIncludingBitEdgeCases() {
        var inputs: [UUID] = (0..<2_000).map { _ in UUID() }
        // 全 0、全 FF，以及只差 version/variant 掩码位（第 6、8 字节）的输入，验证未覆写固定位破坏双射。
        let allZero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        let allFF = UUID(uuid: (255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255))
        inputs.append(allZero)
        inputs.append(allFF)
        for byteIndex in 0..<16 {
            for mask in [UInt8(1), 0x0F, 0x40, 0x80, 0xFF] {
                var bytes: [UInt8] = (0..<16).map { UInt8($0 * 11) }
                bytes[byteIndex] ^= mask
                let u: uuid_t = (
                    bytes[0], bytes[1], bytes[2], bytes[3],
                    bytes[4], bytes[5], bytes[6], bytes[7],
                    bytes[8], bytes[9], bytes[10], bytes[11],
                    bytes[12], bytes[13], bytes[14], bytes[15]
                )
                inputs.append(UUID(uuid: u))
            }
        }
        let outputs = Set(inputs.map { DebtLedger.trackingAccountId(for: $0) })
        XCTAssertEqual(outputs.count, Set(inputs).count, "trackingAccountId 必须为双射，不同输入绝不产生相同 UUID")
    }

    func testTrackingAccountLookupPrefersLiveAccount() {
        let debt = makeDebt(.lend, 10_000)
        let targetId = DebtLedger.trackingAccountId(for: debt.id)
        let account = Account(bookId: bookId, name: "借出 · 同学甲", type: .receivable, openingBalanceMinor: 10_000)
        account.id = targetId
        XCTAssertEqual(DebtLedger.trackingAccount(for: debt, in: [account])?.id, targetId)
        XCTAssertNil(DebtLedger.trackingAccount(for: makeDebt(.lend, 5_000), in: [account]))

        account.deletedAt = Date()
        // 仅有软删同 id 时兜底返回软删记录，由 outstanding/summary 判断软删状态。
        XCTAssertEqual(DebtLedger.trackingAccount(for: debt, in: [account])?.id, targetId)
        XCTAssertEqual(DebtLedger.outstandingMinor(for: debt, trackingAccount: account, transactions: []), debt.amountMinor, "tracking 已软删时走兜底逻辑")
    }

    // MARK: - 纯函数：期初、方向与金额校验

    func testSignedOpeningForDirectionAndSettlement() {
        let lend = makeDebt(.lend, 12_300)
        let borrow = makeDebt(.borrow, 45_600)
        XCTAssertEqual(DebtLedger.signedOpening(for: lend), 12_300)
        XCTAssertEqual(DebtLedger.signedOpening(for: borrow), -45_600)

        lend.isSettled = true
        borrow.isSettled = true
        XCTAssertEqual(DebtLedger.signedOpening(for: lend), 0)
        XCTAssertEqual(DebtLedger.signedOpening(for: borrow), 0)
    }

    func testCreationTransferDirectionsAreDoubleSided() {
        let funding = UUID()
        let tracking = UUID()

        let lendPair = DebtLedger.creationTransferAccounts(direction: .lend, fundingAccountId: funding, trackingAccountId: tracking)
        XCTAssertEqual(lendPair.accountId, funding)
        XCTAssertEqual(lendPair.counterAccountId, tracking)

        let borrowPair = DebtLedger.creationTransferAccounts(direction: .borrow, fundingAccountId: funding, trackingAccountId: tracking)
        XCTAssertEqual(borrowPair.accountId, tracking)
        XCTAssertEqual(borrowPair.counterAccountId, funding)

        // 用 BalanceService 验证借贷两方向的余额效果
        let lendTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 10_000, accountId: lendPair.accountId, counterAccountId: lendPair.counterAccountId)
        XCTAssertEqual(BalanceService.balance(of: AccountStub.account(id: funding, type: .cash), transactions: [lendTxn], openingBalanceMinor: 0), -10_000)
        XCTAssertEqual(BalanceService.balance(of: AccountStub.account(id: tracking, type: .receivable), transactions: [lendTxn], openingBalanceMinor: 0), 10_000)

        let borrowTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 10_000, accountId: borrowPair.accountId, counterAccountId: borrowPair.counterAccountId)
        XCTAssertEqual(BalanceService.balance(of: AccountStub.account(id: funding, type: .cash), transactions: [borrowTxn], openingBalanceMinor: 0), 10_000)
        XCTAssertEqual(BalanceService.balance(of: AccountStub.account(id: tracking, type: .payable), transactions: [borrowTxn], openingBalanceMinor: 0), -10_000)
    }

    func testSettlementTransferDirectionsAreOppositeOfCreation() {
        let funding = UUID()
        let tracking = UUID()

        let lendSettle = DebtLedger.settlementTransferAccounts(direction: .lend, fundingAccountId: funding, trackingAccountId: tracking)
        XCTAssertEqual(lendSettle.accountId, tracking, "收回：钱从应收往来账户回资金账户")
        XCTAssertEqual(lendSettle.counterAccountId, funding)

        let borrowSettle = DebtLedger.settlementTransferAccounts(direction: .borrow, fundingAccountId: funding, trackingAccountId: tracking)
        XCTAssertEqual(borrowSettle.accountId, funding, "归还：钱从资金账户还到应付往来账户")
        XCTAssertEqual(borrowSettle.counterAccountId, tracking)
    }

    func testNonCashAdjustmentAmountsZeroOutBalances() {
        let receivable = AccountStub.account(id: UUID(), type: .receivable)
        let payable = AccountStub.account(id: UUID(), type: .payable)

        let lendAmount = DebtLedger.nonCashAdjustmentAmount(direction: .lend, remainingMinor: 7_500)
        XCTAssertEqual(lendAmount, -7_500)
        let lendAdj = Txn(bookId: bookId, type: .adjustment, amountMinor: lendAmount, accountId: receivable.id)
        XCTAssertEqual(BalanceService.balance(of: receivable, transactions: [lendAdj], openingBalanceMinor: 7_500), 0)

        let borrowAmount = DebtLedger.nonCashAdjustmentAmount(direction: .borrow, remainingMinor: 7_500)
        XCTAssertEqual(borrowAmount, 7_500)
        let borrowAdj = Txn(bookId: bookId, type: .adjustment, amountMinor: borrowAmount, accountId: payable.id)
        XCTAssertEqual(BalanceService.balance(of: payable, transactions: [borrowAdj], openingBalanceMinor: -7_500), 0)
    }

    func testSettlementAmountValidationBoundaries() {
        XCTAssertFalse(DebtLedger.isValidSettlementAmount(0, outstandingMinor: 1_000))
        XCTAssertFalse(DebtLedger.isValidSettlementAmount(-1, outstandingMinor: 1_000))
        XCTAssertFalse(DebtLedger.isValidSettlementAmount(100, outstandingMinor: 0))
        XCTAssertFalse(DebtLedger.isValidSettlementAmount(1_001, outstandingMinor: 1_000), "超出剩余 1 分也必须拒绝")
        XCTAssertTrue(DebtLedger.isValidSettlementAmount(1_000, outstandingMinor: 1_000), "恰好全额允许")
        XCTAssertTrue(DebtLedger.isValidSettlementAmount(1, outstandingMinor: 1_000), "1 分部分还款允许")

        XCTAssertEqual(DebtLedger.remainingAfterSettlement(outstandingMinor: 1_000, settledAmountMinor: 300), 700)
        XCTAssertEqual(DebtLedger.remainingAfterSettlement(outstandingMinor: 300, settledAmountMinor: 300), 0)
        XCTAssertEqual(DebtLedger.remainingAfterSettlement(outstandingMinor: 100, settledAmountMinor: 500), 0)
    }

    func testOutstandingMinorPureAndSummary() {
        let lend = makeDebt(.lend, 10_000)
        let borrow = makeDebt(.borrow, 6_000)

        // 无 trackingAccount 时兜底
        XCTAssertEqual(DebtLedger.outstandingMinor(for: lend, trackingAccount: nil, transactions: []), 10_000)
        lend.isSettled = true
        XCTAssertEqual(DebtLedger.outstandingMinor(for: lend, trackingAccount: nil, transactions: []), 0)
        lend.isSettled = false

        // 部分收回后 tracking 余额决定真实剩余
        let receivableAcc = Account(bookId: bookId, name: "借出 · 同学甲", type: .receivable, openingBalanceMinor: 10_000)
        receivableAcc.id = DebtLedger.trackingAccountId(for: lend.id) // 真实跟踪账户用确定性 ID 关联
        // 应收账户转出 5_000 = 收回 5_000，余额剩 5_000
        let outTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 5_000, accountId: receivableAcc.id, counterAccountId: UUID())
        XCTAssertEqual(DebtLedger.outstandingMinor(for: lend, trackingAccount: receivableAcc, transactions: [outTxn]), 5_000)
        // 超额转出 15_000 使余额变成 -5_000 时，lend 取 max(0, balance) = 0，绝不变成负应收
        let overTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 15_000, accountId: receivableAcc.id, counterAccountId: UUID())
        XCTAssertEqual(DebtLedger.outstandingMinor(for: lend, trackingAccount: receivableAcc, transactions: [overTxn]), 0)

        let payableAcc = Account(bookId: bookId, name: "借入 · 同事乙", type: .payable, openingBalanceMinor: -6_000)
        payableAcc.id = DebtLedger.trackingAccountId(for: borrow.id)
        XCTAssertEqual(DebtLedger.outstandingMinor(for: borrow, trackingAccount: payableAcc, transactions: []), 6_000)
        // 应付账户转入 2_000 = 归还 2_000，负债余额从 -6000 变为 -4000，剩余应付 4000
        let repayInTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 2_000, accountId: UUID(), counterAccountId: payableAcc.id)
        XCTAssertEqual(DebtLedger.outstandingMinor(for: borrow, trackingAccount: payableAcc, transactions: [repayInTxn]), 4_000)

        // 汇总：lend 应收 + borrow 应付，软删 debt 忽略，无账户未结清兜底
        let orphanLend = makeDebt(.lend, 2_000, name: "邻居丙")
        let deletedDebt = makeDebt(.lend, 99_000, name: "已删除")
        deletedDebt.deletedAt = Date()
        let summary = DebtLedger.summary(
            debts: [lend, borrow, orphanLend, deletedDebt],
            accounts: [receivableAcc, payableAcc],
            transactions: [outTxn]
        )
        XCTAssertEqual(summary.receivable, 5_000 + 2_000)
        XCTAssertEqual(summary.payable, 6_000)

        // 不破坏旧 DebtService.summary 契约
        let legacySummary = DebtService.summary([lend, borrow])
        XCTAssertEqual(legacySummary.receivable, 10_000)
        XCTAssertEqual(legacySummary.payable, 6_000)
    }

    // MARK: - 内存 SwiftData 集成测试

    private var containers: [ModelContainer] = []

    override func tearDown() {
        containers = []
        super.tearDown()
    }

    @MainActor
    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        containers.append(container)
        return container.mainContext
    }

    @MainActor
    private func seedBookAndBank(opening: Int64 = 200_000, in context: ModelContext) throws -> (Book, Account) {
        let book = Book()
        context.insert(book)
        let bank = Account(bookId: book.id, name: "储蓄卡", type: .debit, openingBalanceMinor: opening)
        context.insert(bank)
        XCTAssertTrue(PersistenceGuard.save(context, "造测试账本与银行卡"))
        return (book, bank)
    }

    private func liveTotals(context: ModelContext, bookId: UUID) throws -> NetWorthTotals {
        let accounts = try context.fetch(FetchDescriptor<Account>())
        let txns = try context.fetch(FetchDescriptor<Txn>())
        return BalanceService.totals(accounts: accounts, transactions: txns, bookId: bookId)
    }

    private func tracking(in context: ModelContext, for debt: Debt) throws -> Account? {
        let accounts = try context.fetch(FetchDescriptor<Account>())
        return DebtLedger.trackingAccount(for: debt, in: accounts).flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    @MainActor
    func testEnsureTrackingAccountCreatesSystemAccountAndReusesWithoutResettingOpening() throws {
        let context = makeContext()
        let (book, _) = try seedBookAndBank(in: context)
        let debt = Debt(bookId: book.id, direction: .borrow, counterparty: "朋友甲", amountMinor: 8_000, occurredAt: Date())
        context.insert(debt)

        let tracking = DebtLedger.ensureTrackingAccount(for: debt, in: context)
        XCTAssertEqual(tracking.id, DebtLedger.trackingAccountId(for: debt.id))
        XCTAssertEqual(tracking.type, .payable)
        XCTAssertTrue(tracking.isSystem)
        XCTAssertTrue(tracking.includeInNetWorth)
        XCTAssertEqual(tracking.name, "借入 · 朋友甲")
        XCTAssertEqual(tracking.openingBalanceMinor, -8_000)

        // 模拟已有期初被调整后再次 ensure：绝不重置期初
        tracking.openingBalanceMinor = -7_000
        debt.counterparty = "朋友甲（改名）"
        let again = DebtLedger.ensureTrackingAccount(for: debt, in: context, existingAccounts: [tracking])
        XCTAssertTrue(again === tracking)
        XCTAssertEqual(again.openingBalanceMinor, -7_000)
        XCTAssertEqual(again.name, "借入 · 朋友甲（改名）")
        XCTAssertTrue(PersistenceGuard.save(context, "保存往来账户测试"))

        let allAccounts = try context.fetch(FetchDescriptor<Account>())
        XCTAssertEqual(allAccounts.filter { $0.id == tracking.id }.count, 1, "同 id 账户只存在一份")
    }

    @MainActor
    func testCreateLinkedLendConservesAssetsAndNetWorth() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 200_000, in: context)

        guard let debt = DebtLedger.createLinkedDebt(
            bookId: book.id,
            direction: .lend,
            counterparty: "同学甲",
            amountMinor: 60_000,
            fundingAccountId: bank.id,
            note: "借出应急",
            context: context
        ) else {
            return XCTFail("联动借出创建失败")
        }

        let bankTxns = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(bankTxns.count, 1)
        let txn = try XCTUnwrap(bankTxns.first)
        XCTAssertEqual(txn.type, .transfer)
        XCTAssertEqual(txn.amountMinor, 60_000)
        XCTAssertEqual(txn.accountId, bank.id)
        XCTAssertEqual(txn.counterAccountId, DebtLedger.trackingAccountId(for: debt.id))
        XCTAssertNil(txn.loanId, "借贷流水不设 loanId，避免污染贷款查询")
        XCTAssertNil(txn.externalId)
        XCTAssertFalse(txn.type.countsAsCashFlow, "借出不计消费收支")
        XCTAssertEqual(txn.note, "借出 · 同学甲")

        let tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.type, .receivable)
        XCTAssertTrue(tAccount.isSystem)
        XCTAssertEqual(tAccount.openingBalanceMinor, 0)
        XCTAssertEqual(tAccount.cachedBalanceMinor, 60_000, "写入时已刷新缓存余额")
        XCTAssertEqual(bank.cachedBalanceMinor, 140_000)

        let totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 200_000, "借出只是银行卡资产转为应收资产，总资产不变")
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 200_000, "借出净资产不变")

        let summary = DebtLedger.summary(debts: [debt], accounts: [bank, tAccount], transactions: bankTxns)
        XCTAssertEqual(summary.receivable, 60_000)
        XCTAssertEqual(summary.payable, 0)
    }

    @MainActor
    func testCreateLinkedBorrowIncreasesAssetsAndLiabilitiesKeepingNetWorth() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 50_000, in: context)

        guard let debt = DebtLedger.createLinkedDebt(
            bookId: book.id,
            direction: .borrow,
            counterparty: "同事乙",
            amountMinor: 40_000,
            fundingAccountId: bank.id,
            context: context
        ) else {
            return XCTFail("联动借入创建失败")
        }

        let txns = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(txns.count, 1)
        let txn = try XCTUnwrap(txns.first)
        XCTAssertEqual(txn.accountId, DebtLedger.trackingAccountId(for: debt.id), "借入从应付往来账户转出到资金账户")
        XCTAssertEqual(txn.counterAccountId, bank.id)
        XCTAssertEqual(txn.note, "借入 · 同事乙")
        XCTAssertNil(txn.loanId)

        let tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.type, .payable)
        XCTAssertEqual(tAccount.cachedBalanceMinor, -40_000, "应付负债账户余额为 -40_000")
        XCTAssertEqual(bank.cachedBalanceMinor, 90_000, "银行卡收到 40_000")

        let totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 90_000, "借入使总资产 +40000")
        XCTAssertEqual(totals.liabilitiesMinor, 40_000, "借入使总负债 +40000")
        XCTAssertEqual(totals.netWorthMinor, 50_000, "借入净资产不变")
    }

    @MainActor
    func testCreateLinkedDebtRejectsInvalidInputsWithoutSideEffects() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 50_000, in: context)
        let initialAccountCount = try context.fetch(FetchDescriptor<Account>()).count

        XCTAssertNil(DebtLedger.createLinkedDebt(bookId: book.id, direction: .lend, counterparty: "甲", amountMinor: 0, fundingAccountId: bank.id, context: context))
        XCTAssertNil(DebtLedger.createLinkedDebt(bookId: book.id, direction: .lend, counterparty: "甲", amountMinor: -500, fundingAccountId: bank.id, context: context))
        XCTAssertNil(DebtLedger.createLinkedDebt(bookId: book.id, direction: .lend, counterparty: "   ", amountMinor: 500, fundingAccountId: bank.id, context: context))
        XCTAssertNil(DebtLedger.createLinkedDebt(bookId: book.id, direction: .lend, counterparty: "甲", amountMinor: 500, fundingAccountId: UUID(), context: context))

        XCTAssertEqual(try context.fetch(FetchDescriptor<Debt>()).count, 0, "参数非法时不留下半截 Debt")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, 0, "参数非法时不留下任何流水")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Account>()).count, initialAccountCount)
        XCTAssertEqual(bank.cachedBalanceMinor, 50_000)
    }

    @MainActor
    func testCreateDebtWithoutFundingUsesSignedOpeningAndNoTransfer() throws {
        let context = makeContext()
        let (book, _) = try seedBookAndBank(opening: 100_000, in: context)

        let lend = try XCTUnwrap(DebtLedger.createLinkedDebt(bookId: book.id, direction: .lend, counterparty: "历史借出", amountMinor: 30_000, fundingAccountId: nil, context: context))
        let borrow = try XCTUnwrap(DebtLedger.createLinkedDebt(bookId: book.id, direction: .borrow, counterparty: "历史借入", amountMinor: 20_000, fundingAccountId: nil, context: context))

        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, 0, "不记资金流水时不写任何交易")
        let tLend = try XCTUnwrap(try tracking(in: context, for: lend))
        let tBorrow = try XCTUnwrap(try tracking(in: context, for: borrow))
        XCTAssertEqual(tLend.openingBalanceMinor, 30_000)
        XCTAssertEqual(tBorrow.openingBalanceMinor, -20_000)

        let totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 130_000, "银行卡 100000 + 借出应收 30000")
        XCTAssertEqual(totals.liabilitiesMinor, 20_000)
        XCTAssertEqual(totals.netWorthMinor, 110_000, "净增净资产 = 补记应收 30000 - 补记应付 20000")
    }

    @MainActor
    func testLendPartialSettlementThenFullSettlementLifecycle() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 200_000, in: context)
        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .lend, counterparty: "同学甲", amountMinor: 100_000,
            fundingAccountId: bank.id, context: context
        ))
        XCTAssertEqual(bank.cachedBalanceMinor, 100_000, "借出后银行卡减少 100000")

        // 部分收回 30_000
        let firstSettle = DebtLedger.recordSettlement(
            debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 30_000
        )
        XCTAssertNotNil(firstSettle)
        XCTAssertEqual(bank.cachedBalanceMinor, 130_000, "收回 300 元后银行卡从 1000 元变 1300 元（分单位 130000）")
        var tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, 70_000, "借出应收剩余 70_000")
        XCTAssertEqual(DebtLedger.outstandingMinor(for: debt, trackingAccount: tAccount, transactions: try context.fetch(FetchDescriptor<Txn>())), 70_000)
        XCTAssertFalse(debt.isSettled, "部分收回后仍未结清")
        XCTAssertNil(debt.settledAt)

        var totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 200_000, "收回部分借款总资产不变")
        XCTAssertEqual(totals.netWorthMinor, 200_000, "收回部分借款净资产不变")

        // 边界拒绝：0、负数、超额、不存在的资金账户——全部零副作用
        let txnCountBefore = try context.fetch(FetchDescriptor<Txn>()).count
        XCTAssertNil(DebtLedger.recordSettlement(debt: debt, trackingAccount: tAccount, fundingAccountId: bank.id, amountMinor: 0, context: context))
        XCTAssertNil(DebtLedger.recordSettlement(debt: debt, trackingAccount: tAccount, fundingAccountId: bank.id, amountMinor: -100, context: context))
        XCTAssertNil(DebtLedger.recordSettlement(debt: debt, trackingAccount: tAccount, fundingAccountId: bank.id, amountMinor: 70_001, context: context))
        XCTAssertNil(DebtLedger.recordSettlement(debt: debt, trackingAccount: tAccount, fundingAccountId: UUID(), amountMinor: 100, context: context))
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, txnCountBefore)
        XCTAssertEqual(try liveTotals(context: context, bookId: book.id), totals)

        // 全额收回剩余 70_000 → 自动结清
        let finalSettle = DebtLedger.recordSettlement(
            debt: debt, in: context, trackingAccount: tAccount, fundingAccountId: bank.id, amountMinor: 70_000
        )
        XCTAssertNotNil(finalSettle)
        tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, 0)
        XCTAssertEqual(bank.cachedBalanceMinor, 200_000, "全部收回后银行卡回到最初 200_000")
        XCTAssertTrue(debt.isSettled)
        XCTAssertNotNil(debt.settledAt)

        totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 200_000)
        XCTAssertEqual(totals.netWorthMinor, 200_000)
        let allAccounts = try context.fetch(FetchDescriptor<Account>())
        let allTxns = try context.fetch(FetchDescriptor<Txn>())
        let summary = DebtLedger.summary(debts: [debt], accounts: allAccounts, transactions: allTxns)
        XCTAssertEqual(summary.receivable, 0)
        XCTAssertEqual(summary.payable, 0)
    }

    @MainActor
    func testBorrowRepaymentLifecycleReducesCashAndLiabilityKeepingNetWorth() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 50_000, in: context)
        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .borrow, counterparty: "同事乙", amountMinor: 40_000,
            fundingAccountId: bank.id, context: context
        ))
        XCTAssertEqual(bank.cachedBalanceMinor, 90_000)

        let partial = DebtLedger.recordSettlement(
            debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 15_000
        )
        XCTAssertNotNil(partial)
        XCTAssertEqual(bank.cachedBalanceMinor, 75_000)
        var tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, -25_000, "部分归还后应付负债余额 -25000")
        XCTAssertFalse(debt.isSettled)
        var totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 75_000)
        XCTAssertEqual(totals.liabilitiesMinor, 25_000)
        XCTAssertEqual(totals.netWorthMinor, 50_000, "归还借款本金不改变净资产")

        let full = DebtLedger.recordSettlement(
            debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 25_000
        )
        XCTAssertNotNil(full)
        tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, 0, "全部归还后应付负债清零")
        XCTAssertEqual(bank.cachedBalanceMinor, 50_000)
        XCTAssertTrue(debt.isSettled)
        totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.liabilitiesMinor, 0)
        XCTAssertEqual(totals.netWorthMinor, 50_000)
    }

    @MainActor
    func testNonCashSettlementForgivesLendReceivableAndSupportsUndo() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 100_000, in: context)
        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .lend, counterparty: "朋友丙", amountMinor: 100_000,
            fundingAccountId: bank.id, context: context
        ))
        // 先收回 40_000，再豁免剩余 60_000
        _ = DebtLedger.recordSettlement(debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 40_000)
        var totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.netWorthMinor, 100_000)

        guard let result = DebtLedger.settleWithoutCash(debt: debt, context: context) else {
            return XCTFail("非现金结清失败")
        }
        let adjustment = try XCTUnwrap(result.adjustment)
        XCTAssertEqual(adjustment.type, .adjustment)
        XCTAssertEqual(adjustment.amountMinor, -60_000, "应收豁免写负 adjustment")
        XCTAssertNil(adjustment.loanId)
        XCTAssertTrue(debt.isSettled)
        XCTAssertNotNil(debt.settledAt)
        let tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, 0)

        totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.assetsMinor, 40_000, "银行收回 40000，豁免部分不再计入应收资产")
        XCTAssertEqual(totals.netWorthMinor, 40_000, "豁免别人欠款使净资产减少 60000")

        // 模拟撤销：软删 adjustment、恢复 isSettled/settledAt、重算余额
        adjustment.deletedAt = Date()
        debt.isSettled = result.previousIsSettled
        debt.settledAt = result.previousSettledAt
        let allAccounts = try context.fetch(FetchDescriptor<Account>())
        let allTxns = try context.fetch(FetchDescriptor<Txn>())
        BalanceService.refreshAll(accounts: allAccounts, transactions: allTxns)
        XCTAssertTrue(PersistenceGuard.save(context, "测试撤销豁免"))

        totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertFalse(debt.isSettled)
        XCTAssertEqual(totals.assetsMinor, 100_000)
        XCTAssertEqual(totals.netWorthMinor, 100_000, "撤销后应收与净资产完全恢复")
    }

    @MainActor
    func testNonCashSettlementForgivesBorrowPayableAndZeroRemainingWritesNothing() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 10_000, in: context)
        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .borrow, counterparty: "朋友丁", amountMinor: 50_000,
            fundingAccountId: bank.id, context: context
        ))
        guard let result = DebtLedger.settleWithoutCash(debt: debt, context: context) else {
            return XCTFail("借入免债结清失败")
        }
        let adjustment = try XCTUnwrap(result.adjustment)
        XCTAssertEqual(adjustment.amountMinor, 50_000, "应付免债写正 adjustment 使负余额归零")
        XCTAssertTrue(debt.isSettled)
        let tAccount = try XCTUnwrap(try tracking(in: context, for: debt))
        XCTAssertEqual(tAccount.cachedBalanceMinor, 0)

        var totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.liabilitiesMinor, 0, "免债后总负债清零")
        XCTAssertEqual(totals.netWorthMinor, 60_000, "原资产 10000 + 免债 50000")

        // 剩余已为 0 时重复调用不写 adjustment、不产生新流水
        let txnCount = try context.fetch(FetchDescriptor<Txn>()).count
        let repeatResult = DebtLedger.settleWithoutCash(debt: debt, context: context)
        XCTAssertNotNil(repeatResult)
        XCTAssertNil(repeatResult?.adjustment, "剩余已为 0 不重复写调整")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, txnCount)
        totals = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals.netWorthMinor, 60_000)
    }

    @MainActor
    func testSoftDeleteDebtCleansOnlyOwnTrackingAccountAndTxns() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 200_000, in: context)
        let lend = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .lend, counterparty: "甲", amountMinor: 30_000,
            fundingAccountId: bank.id, context: context
        ))
        let borrow = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .borrow, counterparty: "乙", amountMinor: 40_000,
            fundingAccountId: bank.id, context: context
        ))
        // 另加一笔普通支出到银行卡，绝不能被连带软删
        let normalExpense = Txn(bookId: book.id, type: .expense, amountMinor: 5_000, accountId: bank.id)
        context.insert(normalExpense)
        XCTAssertTrue(PersistenceGuard.save(context, "落盘普通支出"))
        let allAccountsBefore = try context.fetch(FetchDescriptor<Account>())
        let allTxnsBefore = try context.fetch(FetchDescriptor<Txn>())
        BalanceService.refreshAll(accounts: allAccountsBefore, transactions: allTxnsBefore)
        XCTAssertTrue(PersistenceGuard.save(context, "造多笔借贷"))

        let bankBalanceBefore = bank.cachedBalanceMinor
        let borrowTrackingId = DebtLedger.trackingAccountId(for: borrow.id)
        XCTAssertNotNil(try tracking(in: context, for: borrow))
        let lendTrackingId = DebtLedger.trackingAccountId(for: lend.id)

        let accountsSnapshot = try context.fetch(FetchDescriptor<Account>())
        let txnsSnapshot = try context.fetch(FetchDescriptor<Txn>())
        let softDeleted = DebtLedger.softDeleteDebt(lend, in: context, accounts: accountsSnapshot, transactions: txnsSnapshot)

        XCTAssertNotNil(lend.deletedAt)
        XCTAssertEqual(softDeleted.count, 1, "借出的创建转账被软删并返回")
        XCTAssertTrue(softDeleted.allSatisfy { $0.deletedAt != nil })

        let afterAccounts = try context.fetch(FetchDescriptor<Account>())
        let afterTxns = try context.fetch(FetchDescriptor<Txn>())
        let lendTracking = try XCTUnwrap(afterAccounts.first { $0.id == lendTrackingId })
        XCTAssertNotNil(lendTracking.deletedAt, "借出的往来账户被软删")

        let borrowTrackingAfter = try XCTUnwrap(afterAccounts.first { $0.id == borrowTrackingId })
        XCTAssertNil(borrowTrackingAfter.deletedAt, "绝不触碰其他 Debt 的往来账户")
        XCTAssertNil(borrow.deletedAt)
        XCTAssertNil(normalExpense.deletedAt, "普通账户流水不受影响")

        // 借出 30000 转出被软删后，银行卡加回 30000（还回当初扣的钱）；其余不受影响
        XCTAssertEqual(bank.cachedBalanceMinor, bankBalanceBefore + 30_000, "软删借出联动后转出账户余额同步回退")

        let allTxnsAfter = try context.fetch(FetchDescriptor<Txn>())
        let summary = DebtLedger.summary(debts: [lend, borrow], accounts: afterAccounts, transactions: allTxnsAfter)
        XCTAssertEqual(summary.receivable, 0, "已删除借出不再计入应收")
        XCTAssertEqual(summary.payable, 40_000, "另一笔借入应付仍正常计入")
        XCTAssertEqual(try liveTotals(context: context, bookId: book.id).liabilitiesMinor, 40_000)
    }

    @MainActor
    func testReconcileAllMigratesLegacyDebtsAndIsIdempotent() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 100_000, in: context)

        let d1 = Debt(bookId: book.id, direction: .lend, counterparty: "旧借出", amountMinor: 50_000)
        let d2 = Debt(bookId: book.id, direction: .borrow, counterparty: "旧借入", amountMinor: 30_000)
        let d3 = Debt(bookId: book.id, direction: .lend, counterparty: "旧已结清", amountMinor: 20_000)
        d3.isSettled = true
        d3.settledAt = Date()
        context.insert(d1)
        context.insert(d2)
        context.insert(d3)
        XCTAssertTrue(PersistenceGuard.save(context, "造历史台账数据"))

        DebtLedger.reconcileAll(context: context)

        let accountsAfterFirst = try context.fetch(FetchDescriptor<Account>())
        let txnsAfterFirst = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(accountsAfterFirst.count, 4, "原有 1 个银行卡 + 新补 3 个往来账户")
        XCTAssertEqual(txnsAfterFirst.count, 0, "迁移绝不补建历史流水")

        let openings1 = Dictionary(uniqueKeysWithValues: accountsAfterFirst.map { ($0.id, $0.openingBalanceMinor) })
        let balances1 = Dictionary(uniqueKeysWithValues: accountsAfterFirst.map { ($0.id, BalanceService.balance(of: $0, transactions: txnsAfterFirst, openingBalanceMinor: $0.openingBalanceMinor)) })

        let t1 = try XCTUnwrap(accountsAfterFirst.first { $0.id == DebtLedger.trackingAccountId(for: d1.id) })
        let t2 = try XCTUnwrap(accountsAfterFirst.first { $0.id == DebtLedger.trackingAccountId(for: d2.id) })
        let t3 = try XCTUnwrap(accountsAfterFirst.first { $0.id == DebtLedger.trackingAccountId(for: d3.id) })
        XCTAssertEqual(t1.openingBalanceMinor, 50_000)
        XCTAssertEqual(t2.openingBalanceMinor, -30_000)
        XCTAssertEqual(t3.openingBalanceMinor, 0)
        XCTAssertTrue(t1.isSystem && t2.isSystem && t3.isSystem)

        let totalsAfterFirst = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totalsAfterFirst.assetsMinor, 150_000)
        XCTAssertEqual(totalsAfterFirst.liabilitiesMinor, 30_000)
        XCTAssertEqual(totalsAfterFirst.netWorthMinor, 120_000)

        // 第二次调用必须完全幂等
        DebtLedger.reconcileAll(context: context)
        let accountsAfterSecond = try context.fetch(FetchDescriptor<Account>())
        let txnsAfterSecond = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(accountsAfterSecond.count, accountsAfterFirst.count)
        XCTAssertEqual(txnsAfterSecond.count, txnsAfterFirst.count)
        for account in accountsAfterSecond {
            XCTAssertEqual(account.openingBalanceMinor, openings1[account.id])
            XCTAssertEqual(BalanceService.balance(of: account, transactions: txnsAfterSecond, openingBalanceMinor: account.openingBalanceMinor), balances1[account.id])
        }
        XCTAssertFalse(d1.isSettled)
        XCTAssertFalse(d2.isSettled)
        XCTAssertTrue(d3.isSettled)

        // 第三次前手动改已有期初与称呼：只同步名称，绝不重置期初
        t1.openingBalanceMinor = 45_000
        d1.counterparty = "改名后"
        DebtLedger.reconcileAll(context: context)
        XCTAssertEqual(t1.openingBalanceMinor, 45_000)
        XCTAssertEqual(t1.name, "借出 · 改名后")
        XCTAssertEqual(try context.fetch(FetchDescriptor<Txn>()).count, 0)
        XCTAssertEqual(accountsAfterSecond.count, try context.fetch(FetchDescriptor<Account>()).count)

        // 已软删 Debt 与孤儿账本 Debt 不生成往来账户
        let dDeleted = Debt(bookId: book.id, direction: .lend, counterparty: "已删", amountMinor: 10_000)
        dDeleted.deletedAt = Date()
        let dOrphan = Debt(bookId: UUID(), direction: .lend, counterparty: "孤儿账本", amountMinor: 10_000)
        context.insert(dDeleted)
        context.insert(dOrphan)
        DebtLedger.reconcileAll(context: context)
        let finalAccounts = try context.fetch(FetchDescriptor<Account>())
        XCTAssertNil(finalAccounts.first { $0.id == DebtLedger.trackingAccountId(for: dDeleted.id) })
        XCTAssertNil(finalAccounts.first { $0.id == DebtLedger.trackingAccountId(for: dOrphan.id) })
    }

    @MainActor
    func testReconcileAllDoesNotDuplicateOrAlterLinkedDebtTransfers() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 100_000, in: context)
        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .lend, counterparty: "联动", amountMinor: 25_000,
            fundingAccountId: bank.id, context: context
        ))
        _ = DebtLedger.recordSettlement(debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 10_000)

        let accountsBefore = try context.fetch(FetchDescriptor<Account>())
        let txnsBefore = try context.fetch(FetchDescriptor<Txn>())
        let t = try XCTUnwrap(accountsBefore.first { $0.id == DebtLedger.trackingAccountId(for: debt.id) })
        XCTAssertEqual(t.openingBalanceMinor, 0)

        DebtLedger.reconcileAll(context: context)
        DebtLedger.reconcileAll(context: context)

        let accountsAfter = try context.fetch(FetchDescriptor<Account>())
        let txnsAfter = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(accountsAfter.count, accountsBefore.count)
        XCTAssertEqual(txnsAfter.count, txnsBefore.count)
        XCTAssertEqual(t.openingBalanceMinor, 0, "联动账户期初始终为 0")
        XCTAssertEqual(t.cachedBalanceMinor, 15_000, "剩余应收 25000-10000 不受 reconcile 影响")
        XCTAssertEqual(bank.cachedBalanceMinor, 85_000)
        XCTAssertFalse(debt.isSettled)
    }

    @MainActor
    func testDebtLedgerNetWorthHistoryAndStatsUnaffected() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 200_000, in: context)
        let currentStart = AppCalendar.startOfMonth(Date())
        let lendingDate = currentStart.addingTimeInterval(86_400)
        let settlementDate = currentStart.addingTimeInterval(3 * 86_400)
        let endingAt = currentStart.addingTimeInterval(10 * 86_400)

        let debt = try XCTUnwrap(DebtLedger.createLinkedDebt(
            bookId: book.id, direction: .lend, counterparty: "月度", amountMinor: 80_000,
            fundingAccountId: bank.id, occurredAt: lendingDate, context: context
        ))
        _ = DebtLedger.recordSettlement(
            debt: debt, in: context, fundingAccountId: bank.id, amountMinor: 50_000,
            occurredAt: settlementDate
        )

        let accounts = try context.fetch(FetchDescriptor<Account>())
        let allTxns = try context.fetch(FetchDescriptor<Txn>())
        let points = NetWorthHistory.monthly(months: 2, endingAt: endingAt, accounts: accounts, transactions: allTxns)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[1].netWorthMinor, 200_000, "借出与部分收回全程净资产平直为 2000 元")
        XCTAssertEqual(points[1].netWorthMinor, BalanceService.totals(accounts: accounts, transactions: allTxns).netWorthMinor)

        // StatsEngine 支出/收入统计对往来转账完全为 0（.transfer 不计收支）
        let summary = StatsEngine.summary(
            range: AppCalendar.monthInterval(containing: currentStart),
            caliber: .cashFlow,
            txns: allTxns,
            claims: []
        )
        XCTAssertEqual(summary.expenseMinor, 0, "借入借出转账不计支出")
        XCTAssertEqual(summary.incomeMinor, 0, "收回往来转账不计收入")
    }

    private func makeLoanEntity(bookId: UUID, bankId: UUID, name: String, principal: Int64, outstanding: Int64) -> Loan {
        let loan = Loan(
            bookId: bookId,
            name: name,
            type: .consumerInstallment,
            principalMinor: principal,
            annualRateBp: 500,
            termMonths: 12,
            startDate: Date(),
            firstDueDate: Date(),
            dueDay: 1,
            repaymentMethod: .equalInstallment,
            paymentAccountId: bankId
        )
        loan.outstandingPrincipalMinor = outstanding
        return loan
    }

    @MainActor
    func testReconcileLoanAccountsBackfillsMissingActiveLoanLiabilityAndIsIdempotent() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 1_000_000, in: context)
        let activeLoan = makeLoanEntity(bookId: book.id, bankId: bank.id, name: "缺账户车贷", principal: 600_000, outstanding: 300_000)
        let paidLoan = makeLoanEntity(bookId: book.id, bankId: bank.id, name: "已结清贷款", principal: 100_000, outstanding: 0)
        paidLoan.status = .paidOff
        context.insert(activeLoan)
        context.insert(paidLoan)
        XCTAssertTrue(PersistenceGuard.save(context, "造无账户贷款"))

        DebtLedger.reconcileLoanAccounts(context: context)

        let accounts1 = try context.fetch(FetchDescriptor<Account>())
        XCTAssertEqual(accounts1.count, 2, "只为缺活跃负债账户的活跃贷款补建 1 个账户")
        let liability = try XCTUnwrap(accounts1.first { $0.linkedLoanId == activeLoan.id })
        XCTAssertEqual(liability.type, .loan)
        XCTAssertTrue(liability.isSystem)
        XCTAssertTrue(liability.includeInNetWorth)
        XCTAssertEqual(liability.iconEmoji, "🏦")
        XCTAssertEqual(liability.name, activeLoan.name)
        XCTAssertEqual(liability.openingBalanceMinor, -300_000)
        XCTAssertEqual(liability.cachedBalanceMinor, -300_000)
        XCTAssertTrue(accounts1.filter { $0.linkedLoanId == paidLoan.id }.isEmpty, "已结清且无剩余本金的贷款不补账户")

        let totals1 = try liveTotals(context: context, bookId: book.id)
        XCTAssertEqual(totals1.assetsMinor, 1_000_000)
        XCTAssertEqual(totals1.liabilitiesMinor, 300_000, "补建后顶部总负债包含贷款未还本金，与贷款页口径对齐")
        XCTAssertEqual(totals1.netWorthMinor, 700_000)

        // 模拟 LoanDetailView.repay 的本金还款到该账户后，账户欠款降至 250000
        let repay = Txn(bookId: book.id, type: .transfer, amountMinor: 50_000, accountId: bank.id, counterAccountId: liability.id)
        context.insert(repay)
        XCTAssertTrue(PersistenceGuard.save(context, "落盘还本流水"))
        let allTxns1 = try context.fetch(FetchDescriptor<Txn>())
        BalanceService.refreshAll(accounts: accounts1, transactions: allTxns1)
        XCTAssertTrue(PersistenceGuard.save(context, "测试贷款还本"))

        // 连续跑两次均幂等：账户数、期初、余额、流水数完全不变，绝不清掉还本成果
        DebtLedger.reconcileLoanAccounts(context: context)
        DebtLedger.reconcileLoanAccounts(context: context)

        let accounts2 = try context.fetch(FetchDescriptor<Account>())
        let txns2 = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(accounts2.count, 2)
        XCTAssertEqual(txns2.count, 1)
        XCTAssertEqual(accounts2.filter { $0.linkedLoanId == activeLoan.id && $0.deletedAt == nil && !$0.isArchived }.count, 1)
        XCTAssertEqual(liability.openingBalanceMinor, -300_000)
        XCTAssertEqual(liability.cachedBalanceMinor, -250_000, "补齐逻辑绝不重置已有负债账户余额")
        XCTAssertEqual(bank.cachedBalanceMinor, 950_000)
    }

    @MainActor
    func testReconcileAllAlsoBackfillsMissingLoanAccountsAndArchivesOnlyReplacement() throws {
        let context = makeContext()
        let (book, bank) = try seedBookAndBank(opening: 500_000, in: context)
        let loan = makeLoanEntity(bookId: book.id, bankId: bank.id, name: "截图种子贷款", principal: 400_000, outstanding: 400_000)
        context.insert(loan)
        XCTAssertTrue(PersistenceGuard.save(context, "造种子贷款"))

        // 走启动同一入口 reconcileAll 也能补齐
        DebtLedger.reconcileAll(context: context)
        var loanAccounts = try context.fetch(FetchDescriptor<Account>()).filter { $0.linkedLoanId == loan.id && $0.deletedAt == nil && !$0.isArchived }
        XCTAssertEqual(loanAccounts.count, 1)
        XCTAssertEqual(loanAccounts.first?.openingBalanceMinor, -400_000)

        // 把已有负债账户归档：LoanDetailView.liabilityAccount 找不到（要求 !isArchived），reconcile 应补一个活跃新账户
        loan.outstandingPrincipalMinor = 320_000
        let oldAccount = loanAccounts[0]
        oldAccount.isArchived = true
        DebtLedger.reconcileAll(context: context)

        loanAccounts = try context.fetch(FetchDescriptor<Account>()).filter { $0.linkedLoanId == loan.id && $0.deletedAt == nil && !$0.isArchived }
        XCTAssertEqual(loanAccounts.count, 1, "旧账户归档后补齐新的活跃负债账户供 LoanDetailView 使用")
        let replacement = try XCTUnwrap(loanAccounts.first)
        XCTAssertNotEqual(replacement.id, oldAccount.id)
        XCTAssertEqual(replacement.openingBalanceMinor, -320_000)
        XCTAssertEqual(replacement.cachedBalanceMinor, -320_000)
        XCTAssertTrue(oldAccount.isArchived, "旧归档账户原样保留")

        // 新活跃账户存在后再次 reconcile 不再重复创建
        DebtLedger.reconcileAll(context: context)
        let stillActive = try context.fetch(FetchDescriptor<Account>()).filter { $0.linkedLoanId == loan.id && $0.deletedAt == nil && !$0.isArchived }
        XCTAssertEqual(stillActive.count, 1)
        XCTAssertEqual(stillActive.first?.id, replacement.id)
    }
}

/// 纯值辅助构造非托管 Account 用于余额公式测试（不 insert 进任何 context）。
private enum AccountStub {
    static func account(id: UUID, type: AccountType) -> Account {
        let account = Account(bookId: UUID(), name: "测试", type: type, openingBalanceMinor: 0)
        account.id = id
        return account
    }
}
