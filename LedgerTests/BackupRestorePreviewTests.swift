import XCTest
@testable import Ledger

/// 恢复前预览（DEF-16）：版本、新增/重叠流水编号、备份内重复与完整性提示计数。
final class BackupRestorePreviewTests: XCTestCase {
    private func makeBackup(txns: [TxnDTO], accounts: [AccountDTO] = []) -> LedgerBackup {
        LedgerBackup(
            formatVersion: 2, exportedAt: Date(), books: [], accounts: accounts, categories: [],
            txns: txns, claims: [], loans: [], scheduleItems: [], statements: [],
            reconciliationRuns: [], debts: [], merchantRules: [], captureRecords: [],
            recurringRules: [], quickTemplates: [], budgets: []
        )
    }

    func testPreviewCountsNewOverlappingDuplicateAndAuditHints() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let a = Txn(bookId: book.id, type: .expense, amountMinor: 1000, accountId: account.id)
        let b = Txn(bookId: book.id, type: .expense, amountMinor: 2000, accountId: account.id)
        let c = Txn(bookId: book.id, type: .expense, amountMinor: 0, accountId: UUID())
        let dtoA = TxnDTO(a), dtoB = TxnDTO(b), dtoC = TxnDTO(c)

        let backup = makeBackup(txns: [dtoA, dtoB, dtoA, dtoC], accounts: [AccountDTO(account)])
        let preview = BackupRestorePreviewBuilder.make(
            backup, existingTxnIDs: [a.id], existingAccountIDs: [account.id]
        )
        XCTAssertEqual(preview.formatVersion, 2)
        XCTAssertEqual(preview.newToDeviceTxnIDs, 2) // b + c
        XCTAssertEqual(preview.overlappingTxnIDs, 1) // a
        XCTAssertEqual(preview.duplicateInsideBackup, 1) // 重复 a
        XCTAssertEqual(preview.auditHintCount, 2) // 非正金额 + 悬空账户
        XCTAssertTrue(preview.isBlockedByDuplicates)
        XCTAssertTrue(preview.summaryText.contains("新增 2 笔"))
        XCTAssertTrue(preview.summaryText.contains("完整性提示 2 条"))
    }

    func testCleanBackupPreviewHasNoDuplicateBlock() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let a = Txn(bookId: book.id, type: .expense, amountMinor: 1000, accountId: account.id)
        let preview = BackupRestorePreviewBuilder.make(makeBackup(txns: [TxnDTO(a)]))
        XCTAssertFalse(preview.isBlockedByDuplicates)
        XCTAssertEqual(preview.newToDeviceTxnIDs, 1)
        XCTAssertEqual(preview.overlappingTxnIDs, 0)
    }
}
