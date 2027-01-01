import SwiftData
import XCTest
@testable import Ledger

/// 覆盖安装（不清数据）时的分类演进：老账本里只有旧名字，升级后要能自动合并并补齐新一级。
/// 真机上「升级后功能不生效」有很大一部分就是这条路没跑通。
@MainActor
final class SeedUpgradeTests: XCTestCase {

    func testLegacyStoreIsMergedAndToppedUp() throws {
        let container = try ModelContainerFactory.preview()
        let context = ModelContext(container)
        let book = Book(name: "旧账本")
        context.insert(book)
        // 模拟 v12 账本：只有合并前的旧名，没有拆分后的新一级。
        context.insert(Ledger.Category(bookId: book.id, name: "水电燃气", kind: .expense, colorHex: "5B7C99"))
        context.insert(Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense, colorHex: "B4644A"))
        context.insert(Ledger.Category(bookId: book.id, name: "休闲娱乐", kind: .expense, colorHex: "8A6FA8"))
        context.insert(Ledger.Category(bookId: book.id, name: "日用买菜", kind: .expense, colorHex: "7E8B54"))
        context.insert(Ledger.Category(bookId: book.id, name: "服饰美容", kind: .expense, colorHex: "A8768C"))
        context.insert(Ledger.Category(bookId: book.id, name: "运动健身", kind: .expense, colorHex: "4F8F7A"))
        try context.save()

        SeedData.seedCategoriesIfNeeded(context: context, bookId: book.id)

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        let names = Set(active.map(\.name))

        XCTAssertFalse(names.contains("水电燃气"), "v13 起旧「水电燃气」拆成 水费/电费/燃气费")
        XCTAssertTrue(names.contains("水费"), "旧「水电燃气」合并到「水费」")
        XCTAssertTrue(names.contains("电费"), "拆分后的电费要自动补出来")
        XCTAssertTrue(names.contains("燃气费"), "拆分后的燃气费要自动补出来")
        XCTAssertFalse(names.contains("休闲娱乐"), "v13 起「休闲娱乐」拆为 娱乐 + 运动")
        XCTAssertTrue(names.contains("娱乐"))
        XCTAssertTrue(names.contains("运动"))
        XCTAssertFalse(names.contains("日用买菜"), "v13 起「日用买菜」拆为 日用 + 买菜归餐饮")
        XCTAssertTrue(names.contains("日用"))
        XCTAssertFalse(names.contains("服饰美容"), "v13 起改名「服饰鞋包」")
        XCTAssertTrue(names.contains("服饰鞋包"))
        XCTAssertFalse(names.contains("运动健身"), "v13 起改名「运动」")
        XCTAssertTrue(names.contains("居住"), "缺失的 seed 要自动补出来")
        XCTAssertTrue(names.contains("软件订阅"))
        XCTAssertTrue(names.contains("闲置"))
        XCTAssertEqual(active.filter { $0.name == "餐饮" }.count, 1, "已有分类不能被 seed 建重复")
        XCTAssertTrue(
            active.filter { $0.name == "餐饮" }.allSatisfy { !$0.iconEmoji.isEmpty },
            "老分类要有图标"
        )
    }

    /// 版本号已经是当前值、但账本一条分类都没有（旧数据直接覆盖安装、
    /// 或从备份恢复时漏了分类）——这时也要补，不能靠版本号挡掉。
    func testBookWithoutCategoriesIsToppedUpEvenWhenVersionIsCurrent() throws {
        let container = try ModelContainerFactory.preview()
        let context = ModelContext(container)
        let book = Book(name: "未初始化")
        context.insert(book)
        try context.save()

        let defaults = UserDefaults.standard
        let key = "seed.categories.version"
        let original = defaults.object(forKey: key)
        defaults.set(SeedData.currentVersion, forKey: key)
        defer {
            if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) }
        }

        SeedData.bootstrapIfNeeded(context: context)

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        XCTAssertFalse(active.isEmpty, "版本号已是最新也要给空账本补分类")
        XCTAssertTrue(active.contains { $0.name == "餐饮" })
        XCTAssertTrue(active.contains { $0.name == "居住" })
        XCTAssertTrue(active.contains { $0.name == "软件订阅" })
    }

    /// v14 种子补齐到单个新账本：30 支出（sortOrder 0..29）+ 11 收入（0..10），重复调用不翻倍。
    func testSeedV14PerBookSeedProducesUnique30And11() throws {
        let container = ModelContainerFactory.preview()
        let context = ModelContext(container)
        let book = Book(name: "新账本")
        context.insert(book)
        try context.save()

        SeedData.seedCategoriesIfNeeded(context: context, bookId: book.id)
        SeedData.seedCategoriesIfNeeded(context: context, bookId: book.id)

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        let expense = active.filter { $0.kind == .expense }.sorted { $0.sortOrder < $1.sortOrder }
        let income = active.filter { $0.kind == .income }.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(expense.count, 30)
        XCTAssertEqual(income.count, 11)
        XCTAssertEqual(expense.map(\.name), SeedData.expenseCategories.map(\.name))
        XCTAssertEqual(expense.map(\.sortOrder), Array(0..<30))
        XCTAssertEqual(income.map(\.sortOrder), Array(0..<11))
        XCTAssertTrue(expense.first(where: { $0.name == "交通出行" })?.defaultReimbursable == true)
        XCTAssertTrue(expense.first(where: { $0.name == "旅行" })?.defaultReimbursable == true)
        XCTAssertFalse(expense.first(where: { $0.name == "餐饮" })?.defaultReimbursable == true)
    }

    /// 老库 `bootstrapIfNeeded` 从 v13 自动升级：走迁移前备份 + 一对多分流，保存成功后写版本 14。
    func testBootstrapUpgradesFromV13AndWritesVersion14() throws {
        let container = ModelContainerFactory.preview()
        let context = ModelContext(container)
        let book = Book(name: "v13老账本")
        context.insert(book)
        let telecom = Ledger.Category(bookId: book.id, name: "通讯", kind: .expense, iconEmoji: "📱", colorHex: "5E8A82", sortOrder: 0)
        let transit = Ledger.Category(bookId: book.id, name: "交通", kind: .expense, iconEmoji: "🚇", colorHex: "5B7C99", sortOrder: 1)
        context.insert(telecom)
        context.insert(transit)
        let t1 = Txn(bookId: book.id, type: .expense, amountMinor: 9900, accountId: UUID(), categoryId: telecom.id, note: "家庭宽带包年")
        let t2 = Txn(bookId: book.id, type: .expense, amountMinor: 5000, accountId: UUID(), categoryId: telecom.id, note: "手机话费充值")
        let t3 = Txn(bookId: book.id, type: .expense, amountMinor: 30000, accountId: UUID(), categoryId: transit.id, note: "中石化加油")
        context.insert(t1)
        context.insert(t2)
        context.insert(t3)
        try context.save()

        let defaults = UserDefaults.standard
        let key = "seed.categories.version"
        let original = defaults.object(forKey: key)
        defer {
            if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.set(13, forKey: key)

        let backupFolder = BackupService.autoBackupFolder()
        let existingBackups = Set((try? FileManager.default.contentsOfDirectory(atPath: backupFolder.path)) ?? [])
        defer {
            let afterBackups = (try? FileManager.default.contentsOfDirectory(atPath: backupFolder.path)) ?? []
            for name in afterBackups where !existingBackups.contains(name) {
                try? FileManager.default.removeItem(at: backupFolder.appendingPathComponent(name))
            }
        }

        SeedData.bootstrapIfNeeded(context: context)

        XCTAssertEqual(defaults.integer(forKey: key), 14, "迁移保存成功后必须写入 v14 版本号")
        XCTAssertNotNil(telecom.deletedAt, "旧通讯分类应软删")
        XCTAssertNotNil(transit.deletedAt, "旧交通分类应软删")

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        let expenseNames = Set(active.filter { $0.kind == .expense }.map(\.name))
        let incomeNames = Set(active.filter { $0.kind == .income }.map(\.name))
        XCTAssertEqual(expenseNames.count, 30)
        XCTAssertEqual(incomeNames.count, 11)

        func targetId(_ name: String) -> UUID? {
            active.first { $0.kind == .expense && $0.name == name }?.id
        }
        XCTAssertEqual(t1.categoryId, targetId("宽带网络"))
        XCTAssertEqual(t2.categoryId, targetId("话费"))
        XCTAssertEqual(t3.categoryId, targetId("养车用车"))
        XCTAssertEqual(t1.amountMinor, 9900)
        XCTAssertEqual(t3.amountMinor, 30000)
    }
}
