import XCTest
@testable import Ledger

/// v14 分类体系（docs/49 §10.2 拍板锁定：30 支出 + 11 收入，报销独立为开关、去掉报销与转账分类，交通/通讯/服饰/数码一对多拆分）。
/// 目的：以后再动分类表时，不允许出现「旧名残留 / 目标不存在 / 颜色撞车 / 无图标 / 二级提示指向不存在的一级」五类事故。
final class CategorySchemeTests: XCTestCase {
    func testSeedVersionIsFourteen() {
        XCTAssertEqual(SeedData.currentVersion, 14)
    }

    func testExpenseCategoryCount() {
        let expected = [
            "餐饮", "烟酒", "日用", "服饰鞋包", "美妆护肤", "数码", "家用电器", "购物", "交通出行", "养车用车",
            "居住", "水费", "电费", "燃气费", "话费", "宽带网络", "软件订阅", "医疗", "娱乐", "运动",
            "旅行", "教育", "人情往来", "生活服务", "保险", "金融", "闲置", "宠物", "母婴", "其他"
        ]
        XCTAssertEqual(SeedData.expenseCategories.count, 30, "v14 定为 30 个支出一级（docs/49 §10.2 锁定清单）")
        XCTAssertEqual(SeedData.expenseCategories.map(\.name), expected, "30 个支出一级顺序必须与 §10.2 表严格一致")
    }

    func testIncomeCategoryCount() {
        let expected = ["工资", "奖金", "兼职", "投资收益", "报销收入", "退款", "租金收入", "红包收入", "转账收入", "闲置收入", "其他收入"]
        XCTAssertEqual(SeedData.incomeCategories.count, 11, "v14 收入保持 11 个不变")
        XCTAssertEqual(SeedData.incomeCategories.map(\.name), expected, "11 个收入一级顺序保持不变")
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
        XCTAssertEqual(SeedData.subcategory(of: "交通出行", text: "滴滴快车"), "打车")
        XCTAssertEqual(SeedData.subcategory(of: "交通出行", text: "地铁 4 号线"), "公共交通")
        XCTAssertEqual(SeedData.subcategory(of: "养车用车", text: "中石化加油 200"), "加油充电")
        XCTAssertEqual(SeedData.subcategory(of: "餐饮", text: "麦当劳午餐"), "午餐")
        XCTAssertNil(SeedData.subcategory(of: "餐饮", text: "某笔说不上来的消费"))
        XCTAssertNil(SeedData.subcategory(of: "不存在的一级", text: "外卖"))
    }

    func testRemovedLegacyCategoriesAbsentFromSeed() {
        let expenseNames = Set(SeedData.expenseCategories.map(\.name))
        for gone in ["报销", "转账", "交通", "通讯"] {
            XCTAssertFalse(expenseNames.contains(gone), "v14 支出不应再有旧分类「\(gone)」")
        }
        let incomeNames = Set(SeedData.incomeCategories.map(\.name))
        XCTAssertTrue(incomeNames.contains("报销收入"))
        XCTAssertTrue(incomeNames.contains("转账收入"))
    }

    func testLegacySubcategoryTagNamesFreezeHistoricalLabels() {
        XCTAssertEqual(SeedData.legacySubcategoryTagNames.count, 64, "冻结 v13 及以前全部 64 个历史二级标签名")
        for name in ["午餐", "咖啡奶茶", "外卖", "打车", "公共交通", "差额", "还款", "转账", "宽带流量", "美妆护肤"] {
            XCTAssertTrue(SeedData.legacySubcategoryTagNames.contains(name), "历史二级名「\(name)」不能丢")
        }
        XCTAssertTrue(SeedData.legacySubcategoryTagNames.isSubset(of: SeedData.allSubcategoryNames))
        XCTAssertEqual(SeedData.subcategoryTag(in: "差额 · 少报补差"), "差额")
        XCTAssertEqual(SeedData.strippingSubcategoryTag("差额 · 少报补差"), "少报补差")
        XCTAssertNil(SeedData.strippingSubcategoryTag("差额"))
    }
}
