import XCTest
import SwiftData
@testable import Ledger

/// M3 封版前独立终审（m3-final-audit）修复回归测试：全用合成虚构数据。
@MainActor
final class M3FinalAuditFixTests: XCTestCase {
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

    /// P1-1：批量改分类绝不把支出分类挂到收入流水（并锁定），也绝不碰转账或贷款关联流水；P1-2：编辑态禁切账本。
    func testBatchCategoryKindEligibilityAndEntryEditBookGuard() {
        let bookId = UUID()
        let accId = UUID()
        let expenseCat = Ledger.Category(bookId: bookId, name: "虚构餐饮类", kind: .expense)
        let incomeCat = Ledger.Category(bookId: bookId, name: "虚构工资类", kind: .income)

        let expenseTxn = Txn(bookId: bookId, type: .expense, amountMinor: 1_200, accountId: accId, occurredAt: Date(), categoryId: expenseCat.id)
        let incomeTxn = Txn(bookId: bookId, type: .income, amountMinor: 5_000, accountId: accId, occurredAt: Date(), categoryId: incomeCat.id)
        let transferTxn = Txn(bookId: bookId, type: .transfer, amountMinor: 3_000, accountId: accId, occurredAt: Date(), counterAccountId: UUID())

        XCTAssertTrue(TransactionListView.canApplyBatchCategory(expenseTxn, to: expenseCat))
        XCTAssertFalse(TransactionListView.canApplyBatchCategory(incomeTxn, to: expenseCat), "收入流水不得被批量挂上支出分类")
        XCTAssertFalse(TransactionListView.canApplyBatchCategory(expenseTxn, to: incomeCat), "支出流水不得被批量挂上收入分类")
        XCTAssertTrue(TransactionListView.canApplyBatchCategory(incomeTxn, to: incomeCat))
        XCTAssertFalse(TransactionListView.canApplyBatchCategory(transferTxn, to: expenseCat), "转账流水不得被批量改分类")

        let loanLinked = Txn(bookId: bookId, type: .expense, amountMinor: 800, accountId: accId, occurredAt: Date(), categoryId: expenseCat.id)
        loanLinked.loanId = UUID()
        XCTAssertFalse(TransactionListView.canApplyBatchCategory(loanLinked, to: expenseCat), "贷款关联流水不得被批量改分类")

        let deleted = Txn(bookId: bookId, type: .expense, amountMinor: 800, accountId: accId, occurredAt: Date(), categoryId: expenseCat.id)
        deleted.deletedAt = Date()
        XCTAssertFalse(TransactionListView.canApplyBatchCategory(deleted, to: expenseCat))

        let entrySrc = readProjectSource("Ledger/Features/Entry/EntrySheet.swift")
        XCTAssertTrue(entrySrc.contains("if !activeBooks.isEmpty && editingTxn == nil"), "编辑已有流水时 moreMenu 不得显示切换账本入口")
        XCTAssertTrue(entrySrc.contains("guard editingTxn == nil else { return }"), "switchBook 必须有编辑态防御")
    }

    /// P1-4：导入批次撤销快照覆盖报销字段，同时兼容升级前旧 JSON 快照解码。
    func testTxnSnapshotProtectsReimbursableEditsAndLegacyDecode() throws {
        let bookId = UUID()
        let accId = UUID()
        let txn = Txn(bookId: bookId, type: .expense, amountMinor: 4_500, accountId: accId, occurredAt: Date(timeIntervalSince1970: 1_796_000_000), categoryId: UUID(), payee: "虚构商户", note: "虚构备注")

        let snap = ImportBatch.TxnSnapshot(txn: txn)
        XCTAssertTrue(snap.matches(txn))
        txn.isReimbursable = true
        XCTAssertFalse(snap.matches(txn), "导入后仅勾选可报销也必须视为已编辑，整批撤销不得误删")

        txn.isReimbursable = false
        XCTAssertTrue(snap.matches(txn))
        let claimId = UUID()
        txn.claimId = claimId
        XCTAssertFalse(snap.matches(txn), "导入后挂上报销单也必须保留")

        let reimbSnap = ImportBatch.TxnSnapshot(txn: txn)
        XCTAssertTrue(reimbSnap.matches(txn))
        txn.claimId = nil
        XCTAssertFalse(reimbSnap.matches(txn), "摘掉报销单归属同样视为手工编辑")

        // 模拟升级前旧版本 UserDefaults 里的 ImportBatch JSON（快照字典不含 isReimbursable / claimId 键）
        let batch = ImportBatch(sourceName: "旧批次", txnIds: [txn.id], snapshots: [ImportBatch.TxnSnapshot(txn: txn)])
        let encoded = try JSONEncoder().encode(batch)
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var snaps = try XCTUnwrap(obj["snapshots"] as? [[String: Any]])
        snaps[0].removeValue(forKey: "isReimbursable")
        snaps[0].removeValue(forKey: "claimId")
        obj["snapshots"] = snaps
        let legacyData = try JSONSerialization.data(withJSONObject: obj, options: [])
        let decoded = try JSONDecoder().decode(ImportBatch.self, from: legacyData)
        let legacySnap = try XCTUnwrap(decoded.snapshots?.first)
        XCTAssertNil(legacySnap.isReimbursable)

        // 旧快照在普通未勾报销流水上仍正常匹配；但若当前流水已挂报销，保守视为已编辑不撤
        txn.isReimbursable = false
        txn.claimId = nil
        XCTAssertTrue(legacySnap.matches(txn))
        txn.claimId = claimId
        XCTAssertFalse(legacySnap.matches(txn))
    }

    /// P1-3：导入还信用卡互转立即重建信用卡账单核销；撤销该批次后核销同步归零并原子落盘。
    func testImportAndUndoCreditCardTransferRebuildsStatement() throws {
        let ctx = makeContext()
        let book = Book(name: "信用卡核销测试账本")
        ctx.insert(book)

        let debit = Account(bookId: book.id, name: "测试储蓄账户A", type: .debit, openingBalanceMinor: 500_000)
        let credit = Account(bookId: book.id, name: "测试信用账户B", type: .credit, openingBalanceMinor: 0)
        ctx.insert(debit)
        ctx.insert(credit)

        let cal = AppCalendar.gregorian
        let payDate = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 10)))
        let dueDate = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12)))
        let statement = Statement(
            accountId: credit.id,
            periodMonth: "2026-11",
            billAmountMinor: 50_000,
            minimumPaymentMinor: 5_000,
            dueDate: dueDate
        )
        statement.paidAmountMinor = 0
        ctx.insert(statement)
        try ctx.save()

        let row = ImportService.ExternalBillRow(
            occurredAt: payDate,
            externalId: "M3-CC-REPAY-0001",
            amountMinor: 20_000,
            kind: nil,
            categoryHint: "转账还款",
            payee: credit.name,
            note: "本人信用卡还款",
            accountRaw: debit.name,
            isBankTransfer: true,
            bankTransferIncoming: false,
            isTransferLike: true,
            transferCounterpartyHint: credit.name,
            accountIdOverride: debit.id
        )

        let detailed = try ImportService.importRowsDetailed(
            [row],
            skippedNeutral: 0,
            defaultAccountId: debit.id,
            bookId: book.id,
            context: ctx,
            importTransfersAsTransfer: true
        )
        XCTAssertEqual(detailed.summary.inserted, 1)
        let importedTxn = try XCTUnwrap(detailed.insertedTxns.first)
        XCTAssertEqual(importedTxn.type, .transfer)
        XCTAssertEqual(importedTxn.accountId, debit.id)
        XCTAssertEqual(importedTxn.counterAccountId, credit.id, "对侧提示必须匹配到已有信用卡账户")
        XCTAssertEqual(statement.paidAmountMinor, 20_000, "导入完成后（未重启 boot）信用卡账单已还金额必须立即更新")

        let defaults = UserDefaults(suiteName: "m3.audit.cc.\(UUID().uuidString)")!
        let batch = ImportBatch(
            sourceName: "测试银行导入",
            txnIds: detailed.insertedTxns.map(\.id),
            snapshots: detailed.insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) }
        )
        ImportBatchStore.record(batch, defaults: defaults)

        // 导入后只勾选「可报销」另一笔无关流水保护已在上面单测覆盖；这里验证撤销恢复账单核销
        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: ctx, accounts: [debit, credit], defaults: defaults)
        XCTAssertEqual(outcome.revoked, 1)
        XCTAssertNotNil(importedTxn.deletedAt)
        XCTAssertEqual(statement.paidAmountMinor, 0, "撤销导入还款后信用卡账单已还金额必须立即归零")
        XCTAssertEqual(statement.outstandingMinor, 50_000)
    }

    /// 源码锁：统一导入写库包含信用卡账单核销重建（防后续重构回退）。
    func testImportServiceStatementRebuildSourceContract() {
        let src = readProjectSource("Ledger/Data/Store/ImportService.swift")
        XCTAssertTrue(src.contains("StatementSettlementService.rebuild("), "ImportService 写库保存前必须重建信用卡账单核销")
    }
}
