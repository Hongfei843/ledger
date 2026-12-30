import XCTest
import SwiftData
@testable import Ledger

/// 备份/余额三处「静默毁数据」路径的回归测试。
///
/// 对应 2026-12-10 全盘审查的 P0-A / P0-C：
/// - 恢复前的自动备份不能落进「文件」App 可见的 Documents；
/// - 旧备份缺 `bookId` 时不能现造随机账本 ID，必须并回默认账本。
final class BackupSafetyTests: XCTestCase {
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

    func testAutoBackupFolderStaysOutOfDocuments() {
        let folder = BackupService.autoBackupFolder()
        XCTAssertTrue(
            folder.path.contains("Application Support"),
            "自动备份应落在 App 私有目录，实际：\(folder.path)"
        )
        XCTAssertFalse(
            folder.path.contains("/Documents/"),
            "自动备份不能落在 Documents：Info.plist 开了文件共享，明文会被「文件」App 直接看到"
        )
    }

    @MainActor
    func testRestoreReassignsMissingBookIdToDefaultBook() throws {
        let source = makeContext()
        let book = Book(name: "主账本", isDefault: true)
        source.insert(book)
        let account = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        source.insert(account)
        let txn = Txn(
            bookId: book.id,
            type: .expense,
            amountMinor: 1_250,
            accountId: account.id,
            occurredAt: Date(),
            payee: "面馆"
        )
        source.insert(txn)
        XCTAssertTrue(PersistenceGuard.save(source, "造测试数据"))

        var backup = try BackupService.makeBackup(context: source)
        XCTAssertEqual(backup.books.count, 1)
        let expectedBookId = try XCTUnwrap(backup.books.first?.id)

        // 模拟「旧备份 / 半损坏备份」：bookId 全部缺失，解码后落到哨兵值。
        backup.accounts = backup.accounts.map { dto in
            var copy = dto
            copy.bookId = BackupSentinel.missingBookId
            return copy
        }
        backup.txns = backup.txns.map { dto in
            var copy = dto
            copy.bookId = BackupSentinel.missingBookId
            return copy
        }

        let target = makeContext()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-safety-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        _ = try BackupService.restore(backup, into: target, autoBackupDirectory: tempDir)

        let accounts = try target.fetch(FetchDescriptor<Account>())
        let txns = try target.fetch(FetchDescriptor<Txn>())
        XCTAssertFalse(accounts.isEmpty)
        XCTAssertFalse(txns.isEmpty)
        XCTAssertTrue(
            accounts.allSatisfy { $0.bookId == expectedBookId },
            "缺 bookId 的账户应并回默认账本，实际：\(accounts.map(\.bookId))"
        )
        XCTAssertTrue(
            txns.allSatisfy { $0.bookId == expectedBookId },
            "缺 bookId 的流水应并回默认账本，实际：\(txns.map(\.bookId))"
        )
    }

    @MainActor
    func testDecodedMissingBookIdUsesSentinelNotRandomID() throws {
        let context = makeContext()
        let book = Book(name: "主账本")
        context.insert(book)
        let account = Account(bookId: book.id, name: "现金", type: .cash)
        context.insert(account)
        XCTAssertTrue(PersistenceGuard.save(context, "造测试数据"))

        let backup = try BackupService.makeBackup(context: context)
        let data = try BackupService.encode(backup)

        // 把 bookId 从 JSON 里挖掉，模拟缺字段的旧备份；日期仍是 encode 出来的 ISO 字符串。
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var accounts = object["accounts"] as? [[String: Any]] ?? []
        for index in accounts.indices { accounts[index].removeValue(forKey: "bookId") }
        object["accounts"] = accounts
        let stripped = try JSONSerialization.data(withJSONObject: object, options: [])

        let decoded = try BackupService.decode(stripped)
        let decodedAccount = try XCTUnwrap(decoded.accounts.first)
        XCTAssertEqual(
            decodedAccount.bookId,
            BackupSentinel.missingBookId,
            "缺 bookId 必须落到哨兵值，不能现造随机 UUID"
        )
    }

    func testLegacyAutoBackupFolderIsMigratedIntoPrivateFolder() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("migrate-\(UUID().uuidString)", isDirectory: true)
        let legacy = root.appendingPathComponent("Documents/AutoBackup", isDirectory: true)
        let target = root.appendingPathComponent("Support/AutoBackup", isDirectory: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        // 老目录里两份：一份新的、一份与目标同名（旧文件名冲突）。
        try Data("new".utf8).write(to: legacy.appendingPathComponent("恢复前自动备份-1.json"))
        try Data("old".utf8).write(to: legacy.appendingPathComponent("恢复前自动备份-2.json"))
        try Data("kept".utf8).write(to: target.appendingPathComponent("恢复前自动备份-2.json"))

        BackupService.migrateAutoBackupFolder(from: legacy, to: target, fileManager: fileManager)

        let migrated = try String(contentsOf: target.appendingPathComponent("恢复前自动备份-1.json"), encoding: .utf8)
        XCTAssertEqual(migrated, "new")
        let conflict = try String(contentsOf: target.appendingPathComponent("恢复前自动备份-2.json"), encoding: .utf8)
        XCTAssertEqual(conflict, "kept", "目标已有同名文件时应保留目标那份")
        XCTAssertFalse(
            fileManager.fileExists(atPath: legacy.path),
            "搬空后应删掉 Documents 里那个可见目录"
        )
    }

    func testMigrationLeavesFolderWhenItStillHasFiles() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("migrate-keep-\(UUID().uuidString)", isDirectory: true)
        let legacy = root.appendingPathComponent("Documents/AutoBackup", isDirectory: true)
        let target = root.appendingPathComponent("Support/AutoBackup", isDirectory: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        try Data("x".utf8).write(to: legacy.appendingPathComponent("a.json"))
        // 目标路径不可写（父路径是文件），搬运会失败；目录不该被删。
        try Data("blocker".utf8).write(to: root.appendingPathComponent("Support"))

        BackupService.migrateAutoBackupFolder(from: legacy, to: target, fileManager: fileManager)
        XCTAssertTrue(fileManager.fileExists(atPath: legacy.path))
    }
}
