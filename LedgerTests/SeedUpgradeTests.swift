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
        // 模拟 v10 及更早：只有「水费」「餐饮」，没有「水电燃气 / 订阅 / 闲置」。
        context.insert(Ledger.Category(bookId: book.id, name: "水费", kind: .expense, colorHex: "5B7C99"))
        context.insert(Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense, colorHex: "B4644A"))
        try context.save()

        SeedData.seedCategoriesIfNeeded(context: context, bookId: book.id)

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        let names = Set(active.map(\.name))

        XCTAssertFalse(names.contains("水费"), "旧分类应该被合并进「水电燃气」")
        XCTAssertTrue(names.contains("水电燃气"), "合并目标要自动补出来")
        XCTAssertTrue(names.contains("订阅"))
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
        let original = defaults.integer(forKey: key)
        defaults.set(SeedData.currentVersion, forKey: key)
        defer { defaults.set(original, forKey: key) }

        SeedData.bootstrapIfNeeded(context: context)

        let active = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil }
        XCTAssertFalse(active.isEmpty, "版本号已是最新也要给空账本补分类")
        XCTAssertTrue(active.contains { $0.name == "餐饮" })
        XCTAssertTrue(active.contains { $0.name == "水电燃气" })
    }
}
