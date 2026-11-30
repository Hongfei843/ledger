import XCTest
@testable import Ledger

/// v9 分类体系（2026-11-30 重做）的不变量。
/// 这套断言的目的：以后再动分类表时，不允许出现「旧名残留 / 目标不存在 / 颜色撞车 / 无图标」四类事故。
final class CategorySchemeV9Tests: XCTestCase {
    func testSeedVersionIsNine() {
        XCTAssertEqual(SeedData.currentVersion, 9)
    }

    func testExpenseCategoryCount() {
        XCTAssertEqual(SeedData.expenseCategories.count, 26, "v9 定为 26 个支出分类")
    }

    func testExpenseNamesAreUnique() {
        let names = SeedData.expenseCategories.map { $0.name }
        XCTAssertEqual(Set(names).count, names.count, "分类名不能重复")
    }

    func testIncomeNamesAreUnique() {
        let names = SeedData.incomeCategories.map { $0.name }
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testEveryCategoryHasEmoji() {
        for seed in SeedData.expenseCategories + SeedData.incomeCategories {
            XCTAssertFalse(seed.emoji.isEmpty, "\(seed.name) 缺图标")
        }
    }

    func testColorsAreUniqueAcrossSeed() {
        let colors = (SeedData.expenseCategories + SeedData.incomeCategories).map { $0.colorHex }
        XCTAssertEqual(Set(colors).count, colors.count, "主题色重复会让环形图分不清分类")
    }

    /// 合并表里的旧名字必须已经不在 seed 里，否则升级后会同时存在新旧两个分类。
    func testMergedNamesAreGoneFromSeed() {
        let names = Set(SeedData.expenseCategories.map { $0.name })
        for old in SeedData.categoryMerges.keys {
            XCTAssertFalse(names.contains(old), "旧分类「\(old)」还留在 seed 里")
        }
    }

    /// 合并目标必须在 seed 里，否则迁移时只能跳过，历史流水会悬空。
    func testMergeTargetsExistInSeed() {
        let names = Set(SeedData.expenseCategories.map { $0.name })
        for (old, new) in SeedData.categoryMerges {
            XCTAssertTrue(names.contains(new), "「\(old)」的合并目标「\(new)」不在 seed 里")
        }
    }

    /// 禁止链式合并（A→B 又 B→C），否则一次迁移的结果取决于遍历顺序。
    func testNoChainedMerge() {
        let sources = Set(SeedData.categoryMerges.keys)
        for (old, new) in SeedData.categoryMerges {
            XCTAssertFalse(sources.contains(new), "「\(old)」的目标「\(new)」本身又被合并，表单有环")
        }
    }
}
