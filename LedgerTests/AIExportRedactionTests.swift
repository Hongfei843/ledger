import XCTest
import Foundation
@testable import Ledger

/// AI 分析包的脱敏契约：
/// 勾选「脱敏」后，包内**每一个文件**都不允许出现原始备注与账户名——
/// 包括 03-transactions.csv 和 07-backup.json（后者曾经漏改，是真实的隐私口子）。
final class AIExportRedactionTests: XCTestCase {
    private let bookId = UUID()
    private let secretNote = "张三的理发钱"
    private let accountName = "招商银行工资卡"

    private func makeInput(redacted: Bool) -> AIExportBuilder.Input {
        let account = Account(
            bookId: bookId,
            name: accountName,
            type: .savings,
            openingBalanceMinor: 500_000
        )
        let category = Category(bookId: bookId, name: "生活服务", kind: .expense)
        let txn = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 3_800,
            accountId: account.id,
            occurredAt: Date(),
            categoryId: category.id,
            note: secretNote
        )
        let range = AppCalendar.monthInterval(containing: Date())
        return AIExportBuilder.Input(
            accounts: [account],
            categories: [category],
            transactions: [txn],
            claims: [],
            range: range,
            redacted: redacted
        )
    }

    private func entry(_ entries: [ZipEntry], _ name: String) throws -> String {
        guard let entry = entries.first(where: { $0.name == name }) else {
            XCTFail("包内缺少 \(name)")
            return ""
        }
        return String(decoding: entry.data, as: UTF8.self)
    }

    func testPackageContainsAllFiles() throws {
        let entries = try AIExportBuilder.packageEntries(input: makeInput(redacted: true))
        XCTAssertEqual(
            entries.map(\.name),
            [
                "00-README.md",
                "01-summary.md",
                "02-summary.json",
                "03-transactions.csv",
                "04-monthly.csv",
                "05-category.csv",
                "06-accounts.csv",
                "07-backup.json"
            ]
        )
    }

    func testRedactedPackageHasNoRawNoteOrAccountName() throws {
        let entries = try AIExportBuilder.packageEntries(input: makeInput(redacted: true))

        for entry in entries {
            let text = String(decoding: entry.data, as: UTF8.self)
            XCTAssertFalse(text.contains(secretNote), "\(entry.name) 泄漏了原始备注")
            XCTAssertFalse(text.contains(accountName), "\(entry.name) 泄漏了账户名")
        }

        let csv = try entry(entries, "03-transactions.csv")
        XCTAssertTrue(csv.contains("***"), "脱敏后的备注应显示为 ***")

        let json = try entry(entries, "07-backup.json")
        XCTAssertTrue(json.contains("***"), "备份 JSON 里的备注也必须脱敏")
    }

    func testUnredactedPackageKeepsOriginalNote() throws {
        let entries = try AIExportBuilder.packageEntries(input: makeInput(redacted: false))

        let csv = try entry(entries, "03-transactions.csv")
        XCTAssertTrue(csv.contains(secretNote))
        XCTAssertTrue(csv.contains(accountName))

        let json = try entry(entries, "07-backup.json")
        XCTAssertTrue(json.contains(secretNote))
    }

    func testRedactedAccountNameIsNumbered() throws {
        let entries = try AIExportBuilder.packageEntries(input: makeInput(redacted: true))
        let csv = try entry(entries, "03-transactions.csv")
        XCTAssertTrue(csv.contains("账户1"), "脱敏后账户应显示为「账户1」")
    }
}
