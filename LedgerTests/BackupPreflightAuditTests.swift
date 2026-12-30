import XCTest
@testable import Ledger

/// 恢复前备份预检（DEF-16）：重复 UUID 必须在删库前拒恢复，悬空引用只报告不自动修。
final class BackupPreflightAuditTests: XCTestCase {
    private func makeBackup(
        books: [BookDTO] = [],
        accounts: [AccountDTO] = [],
        txns: [TxnDTO] = []
    ) -> LedgerBackup {
        LedgerBackup(
            formatVersion: 2,
            exportedAt: Date(),
            books: books,
            accounts: accounts,
            categories: [],
            txns: txns,
            claims: [],
            loans: [],
            scheduleItems: [],
            statements: [],
            reconciliationRuns: [],
            debts: [],
            merchantRules: [],
            captureRecords: [],
            recurringRules: [],
            quickTemplates: [],
            budgets: []
        )
    }

    func testCleanBackupHasNoFindings() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let txn = Txn(bookId: book.id, type: .expense, amountMinor: 2952, accountId: account.id)
        let backup = makeBackup(
            books: [BookDTO(book)],
            accounts: [AccountDTO(account)],
            txns: [TxnDTO(txn)]
        )
        XCTAssertTrue(BackupPreflightAudit.audit(backup).isClean)
    }

    func testDuplicateTxnUUIDBlocksRestoreWithClearError() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let txn = Txn(bookId: book.id, type: .expense, amountMinor: 2952, accountId: account.id)
        let dto = TxnDTO(txn)
        let backup = makeBackup(
            books: [BookDTO(book)],
            accounts: [AccountDTO(account)],
            txns: [dto, dto]
        )
        let report = BackupPreflightAudit.audit(backup)
        XCTAssertEqual(report.duplicateSummary?.entity, "Txn")
        XCTAssertEqual(report.duplicateSummary?.count, 1)
        let error = BackupError.duplicateUUID(entity: "Txn", count: 1)
        XCTAssertTrue((error.errorDescription ?? "").contains("重复"))
    }

    func testDanglingReferenceAndNonPositiveAmountAreReportedButNotBlocking() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let bad = Txn(bookId: book.id, type: .expense, amountMinor: 0, accountId: UUID())
        let backup = makeBackup(
            books: [BookDTO(book)],
            accounts: [AccountDTO(account)],
            txns: [TxnDTO(bad)]
        )
        let report = BackupPreflightAudit.audit(backup)
        XCTAssertNil(report.duplicateSummary)
        XCTAssertTrue(report.findings.contains { $0.code == "NON_POSITIVE_AMOUNT" })
        XCTAssertTrue(report.findings.contains { $0.code == "DANGLING_ACCOUNT" })
    }

    @MainActor
    func testDryRunInsertRoundTripsCountsInMemory() {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let category = Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense)
        let txn = Txn(bookId: book.id, type: .expense, amountMinor: 2952, accountId: account.id, categoryId: category.id)
        let backup = LedgerBackup(
            formatVersion: 2, exportedAt: Date(),
            books: [BookDTO(book)], accounts: [AccountDTO(account)], categories: [CategoryDTO(category)],
            txns: [TxnDTO(txn)], claims: [], loans: [], scheduleItems: [], statements: [],
            reconciliationRuns: [], debts: [], merchantRules: [], captureRecords: [],
            recurringRules: [], quickTemplates: [], budgets: []
        )
        let result = BackupService.dryRunInsert(backup)
        XCTAssertNil(result.failureReason)
        XCTAssertEqual(result.insertedBooks, 1)
        XCTAssertEqual(result.insertedAccounts, 1)
        XCTAssertEqual(result.insertedCategories, 1)
        XCTAssertEqual(result.insertedTxns, 1)
    }
}
