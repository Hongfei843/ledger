import XCTest
@testable import Ledger

/// v12 分类体系（2026-12-23 按真实流水二次校准：「覆盖全，但不过分细」）的不变量。
/// 目的：以后再动分类表时，不允许出现「旧名残留 / 目标不存在 / 颜色撞车 / 无图标 / 二级提示指向不存在的一级」五类事故。
final class CategorySchemeTests: XCTestCase {
    func testSeedVersionIsTwelve() {
        XCTAssertEqual(SeedData.currentVersion, 12)
    }

    func testExpenseCategoryCount() {
        XCTAssertEqual(SeedData.expenseCategories.count, 23, "v12 定为 23 个支出一级（v11 的 25 个合并水电燃气/装修家居/运动健身，拆出服饰美容）")
    }

    func testIncomeCategoryCount() {
        XCTAssertEqual(SeedData.incomeCategories.count, 11, "v11 收入 11 个（v10 的 10 个 + 闲置收入）")
    }

    func testNamesAreUnique() {
        let expense = SeedData.expenseCategories.map { $0.name }
        let income = SeedData.incomeCategories.map { $0.name }
        XCTAssertEqual(Set(expense).count, expense.count, "支出分类不能重名")
        XCTAssertEqual(Set(income).count, income.count, "收入分类不能重名")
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
        let expense = Set(SeedData.expenseCategories.map { $0.name })
        let income = Set(SeedData.incomeCategories.map { $0.name })
        for old in SeedData.categoryMerges.keys {
            XCTAssertFalse(expense.contains(old), "旧支出分类「\(old)」还留在 seed 里")
        }
        for old in SeedData.incomeMerges.keys {
            XCTAssertFalse(income.contains(old), "旧收入分类「\(old)」还留在 seed 里")
        }
    }

    /// 合并目标必须在 seed 里，否则迁移时只能跳过，历史流水会悬空。
    func testMergeTargetsExistInSeed() {
        let expense = Set(SeedData.expenseCategories.map { $0.name })
        let income = Set(SeedData.incomeCategories.map { $0.name })
        for (old, new) in SeedData.categoryMerges {
            XCTAssertTrue(expense.contains(new), "「\(old)」的合并目标「\(new)」不在支出 seed 里")
        }
        for (old, new) in SeedData.incomeMerges {
            XCTAssertTrue(income.contains(new), "「\(old)」的合并目标「\(new)」不在收入 seed 里")
        }
    }

    /// 禁止链式合并（A→B 又 B→C），否则一次迁移的结果取决于遍历顺序。
    func testNoChainedMerge() {
        let expenseSources = Set(SeedData.categoryMerges.keys)
        for (old, new) in SeedData.categoryMerges {
            XCTAssertFalse(expenseSources.contains(new), "「\(old)」的目标「\(new)」本身又被合并，表单有环")
        }
        let incomeSources = Set(SeedData.incomeMerges.keys)
        for (old, new) in SeedData.incomeMerges {
            XCTAssertFalse(incomeSources.contains(new), "「\(old)」的目标「\(new)」本身又被合并，表单有环")
        }
    }

    /// 每个 seed 分类都必须能解到一个真正的 SF Symbol。
    /// `CategoryIcon.symbol(for:)` 的兜底是 "tag"，一旦落回兜底，用户看到的就是一排灰色标签。
    func testEverySeedCategoryResolvesToRealSymbol() {
        for seed in SeedData.expenseCategories + SeedData.incomeCategories {
            let symbol = CategoryIcon.symbol(for: seed.name)
            XCTAssertNotEqual(symbol, "tag", "「\(seed.name)」没有图标映射，落到了兜底 tag")
            XCTAssertFalse(symbol.isEmpty, "「\(seed.name)」图标映射为空")
        }
    }

    /// 二级提示只能挂在真实存在的一级分类上，且关键词与名字都不能空。
    func testSubcategoryHintsPointAtRealPrimaries() {
        let primaries = Set(SeedData.expenseCategories.map { $0.name })
        for (primary, hints) in SeedData.subcategoryHints {
            XCTAssertTrue(primaries.contains(primary), "二级提示挂在了不存在的一级分类「\(primary)」上")
            XCTAssertFalse(hints.isEmpty, "「\(primary)」的二级提示为空")
            for hint in hints {
                XCTAssertFalse(hint.name.isEmpty, "「\(primary)」有空的二级名")
                XCTAssertFalse(hint.keywords.isEmpty, "「\(primary) · \(hint.name)」没有关键词")
                XCTAssertFalse(hint.keywords.contains(where: { $0.isEmpty }), "「\(primary) · \(hint.name)」有关键词为空串")
            }
        }
    }

    /// 二级提示的匹配行为：最长关键词优先，匹配不到返回 nil（UI 不显示）。
    func testSubcategoryMatchingPicksLongestKeyword() {
        XCTAssertEqual(SeedData.subcategory(of: "交通", text: "滴滴快车"), "打车")
        XCTAssertEqual(SeedData.subcategory(of: "交通", text: "地铁 4 号线"), "公共交通")
        XCTAssertEqual(SeedData.subcategory(of: "餐饮", text: "麦当劳午餐"), "午餐")
        XCTAssertNil(SeedData.subcategory(of: "餐饮", text: "某笔说不上来的消费"))
        XCTAssertNil(SeedData.subcategory(of: "不存在的一级", text: "外卖"))
    }
}
