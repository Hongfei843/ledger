import Foundation
import SwiftData
import XCTest
@testable import Ledger

/// 分类 v14（30 支出 + 11 收入）：种子清单、一对多分流纯函数、迁移前安全备份、守恒/幂等/去重、
/// 排序三档、停写二级前缀后的历史兼容、差额兜底分类查询。
/// 全部使用内存容器与合成虚构数据；临时备份目录用完即删，UserDefaults 与当前账本在测试后恢复原值。
@MainActor
final class CategoryV14MigrationTests: XCTestCase {
    private var savedSeedVersion: Any?
    private var savedSortMode: Any?
    private var savedBookScopeRaw: String?

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedSeedVersion = defaults.object(forKey: "seed.categories.version")
        savedSortMode = defaults.object(forKey: CategorySortPreference.defaultsKey)
        savedBookScopeRaw = defaults.string(forKey: BookScope.key)
    }

    override func tearDown() async throws {
        let defaults = UserDefaults.standard
        if let savedSeedVersion {
            defaults.set(savedSeedVersion, forKey: "seed.categories.version")
        } else {
            defaults.removeObject(forKey: "seed.categories.version")
        }
        if let savedSortMode {
            defaults.set(savedSortMode, forKey: CategorySortPreference.defaultsKey)
        } else {
            defaults.removeObject(forKey: CategorySortPreference.defaultsKey)
        }
        if let savedBookScopeRaw {
            defaults.set(savedBookScopeRaw, forKey: BookScope.key)
        } else {
            defaults.removeObject(forKey: BookScope.key)
        }
    }

    // MARK: - 工具

    private func makeTempBackupDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("m3-cat-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func insertCategory(
        _ context: ModelContext,
        bookId: UUID,
        name: String,
        kind: Ledger.CategoryKind = .expense,
        sortOrder: Int = 0,
        colorHex: String = "ABCDEF"
    ) -> Ledger.Category {
        let cat = Ledger.Category(
            bookId: bookId,
            name: name,
            kind: kind,
            iconEmoji: "🏷️",
            colorHex: colorHex,
            sortOrder: sortOrder
        )
        context.insert(cat)
        return cat
    }

    @discardableResult
    private func insertTxn(
        _ context: ModelContext?,
        bookId: UUID,
        categoryId: UUID?,
        amount: Int64,
        type: TxnType = .expense,
        note: String? = nil,
        payee: String? = nil,
        isReimbursable: Bool = false,
        claimId: UUID? = nil,
        occurredAt: Date = Date(timeIntervalSince1970: 1_800_000_000),
        deletedAt: Date? = nil
    ) -> Txn {
        let t = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: UUID(),
            occurredAt: occurredAt,
            categoryId: categoryId,
            payee: payee,
            note: note
        )
        t.isReimbursable = isReimbursable
        t.claimId = claimId
        t.deletedAt = deletedAt
        context?.insert(t)
        return t
    }

    // MARK: - 1. v14 种子与图标/颜色/合并约束

    func testSeedExpenseExact30Order() {
        let expected = [
            "餐饮", "烟酒", "日用", "服饰鞋包", "美妆护肤", "数码", "家用电器", "购物", "交通出行", "养车用车",
            "居住", "水费", "电费", "燃气费", "话费", "宽带网络", "软件订阅", "医疗", "娱乐", "运动",
            "旅行", "教育", "人情往来", "生活服务", "保险", "金融", "闲置", "宠物", "母婴", "其他"
        ]
        XCTAssertEqual(SeedData.expenseCategories.map(\.name), expected)
        XCTAssertEqual(SeedData.currentVersion, 14)
    }

    func testSeedIncomeExact11OrderUnchanged() {
        let expected = ["工资", "奖金", "兼职", "投资收益", "报销收入", "退款", "租金收入", "红包收入", "转账收入", "闲置收入", "其他收入"]
        XCTAssertEqual(SeedData.incomeCategories.map(\.name), expected)
    }

    func testSeed41ColorsPairwiseUniqueUppercaseHexAndDisjoint() {
        let expense = SeedData.expenseCategories.map(\.colorHex)
        let income = SeedData.incomeCategories.map(\.colorHex)
        let all = expense + income
        let hexChars = Set("0123456789ABCDEF")
        for hex in all {
            XCTAssertEqual(hex.count, 6, "\(hex) 必须是 6 位")
            XCTAssertTrue(hex.allSatisfy { hexChars.contains($0) }, "\(hex) 必须是 6 位大写 hex 不带 #")
        }
        XCTAssertEqual(Set(all).count, 41, "41 个分类颜色必须两两不同")
        XCTAssertTrue(Set(expense).isDisjoint(with: Set(income)), "支出与收入颜色集合必须 disjoint")
    }

    func testSeedEveryCategoryHasEmojiAndNonTagSymbol() {
        for seed in SeedData.expenseCategories + SeedData.incomeCategories {
            XCTAssertFalse(seed.emoji.isEmpty, "\(seed.name) emoji 不能为空")
            let symbol = CategoryIcon.symbol(for: seed.name)
            XCTAssertNotEqual(symbol, "tag", "\(seed.name) 在 CategoryIcon 里落到了 tag 兜底")
            XCTAssertFalse(symbol.isEmpty)
        }
    }

    func testSeedHasNoReimburseOrTransferExpenseCategories() {
        let names = SeedData.expenseCategories.map(\.name)
        XCTAssertFalse(names.contains("报销"))
        XCTAssertFalse(names.contains("转账"))
        XCTAssertFalse(names.contains("通讯"))
        XCTAssertFalse(names.contains("交通"))
        XCTAssertTrue(SeedData.incomeCategories.map(\.name).contains("报销收入"))
        XCTAssertTrue(SeedData.incomeCategories.map(\.name).contains("转账收入"))
    }

    func testCategoryMergesTargetsAllV14AndNoReimburseOrTransferTarget() {
        let expenseNames = Set(SeedData.expenseCategories.map(\.name))
        let keys = Set(SeedData.categoryMerges.keys)
        for (old, target) in SeedData.categoryMerges {
            XCTAssertTrue(expenseNames.contains(target), "merge target \(target) 必须在 v14 seed")
            XCTAssertFalse(keys.contains(target), "禁止链式合并 \(old)->\(target)")
            XCTAssertFalse(expenseNames.contains(old), "旧名 \(old) 不能仍在 v14 seed")
            XCTAssertNotEqual(target, "报销")
            XCTAssertNotEqual(target, "转账")
        }
        XCTAssertEqual(SeedData.categoryMerges["家电"], "家用电器")
        XCTAssertEqual(SeedData.categoryMerges["美妆"], "美妆护肤")
        XCTAssertEqual(SeedData.categoryMerges["宽带"], "宽带网络")
        XCTAssertEqual(SeedData.categoryMerges["报销差额"], "其他")
    }

    // MARK: - 2. subcategoryHints 重组与历史二级标签冻结兼容

    func testSubcategoryHintsKeysAllV14AndNonEmpty() {
        let primaries = Set(SeedData.expenseCategories.map(\.name))
        for (key, hints) in SeedData.subcategoryHints {
            XCTAssertTrue(primaries.contains(key), "\(key) 不是 v14 支出一级")
            XCTAssertFalse(hints.isEmpty)
            for hint in hints {
                XCTAssertFalse(hint.name.isEmpty)
                XCTAssertFalse(hint.keywords.isEmpty)
            }
        }
        XCTAssertNil(SeedData.subcategoryHints["报销"])
        XCTAssertNil(SeedData.subcategoryHints["转账"])
        XCTAssertNil(SeedData.subcategoryHints["通讯"])
        XCTAssertNil(SeedData.subcategoryHints["交通"])
        XCTAssertEqual(SeedData.subcategory(of: "交通出行", text: "滴滴快车"), "打车")
        XCTAssertEqual(SeedData.subcategory(of: "交通出行", text: "地铁 4 号线"), "公共交通")
        XCTAssertEqual(SeedData.subcategory(of: "养车用车", text: "中石化加油"), "加油充电")
        XCTAssertEqual(SeedData.subcategory(of: "宽带网络", text: "联通宽带包年"), "宽带网络")
    }

    func testLegacySubcategoryTagNamesFrozenAndCompatStripping() {
        XCTAssertEqual(SeedData.legacySubcategoryTagNames.count, 64)
        XCTAssertTrue(SeedData.legacySubcategoryTagNames.isSubset(of: SeedData.allSubcategoryNames))
        for name in ["午餐", "咖啡奶茶", "外卖", "打车", "公共交通", "差额", "还款", "转账", "投资理财", "宽带流量"] {
            XCTAssertTrue(SeedData.legacySubcategoryTagNames.contains(name), "缺历史标签 \(name)")
        }
        XCTAssertEqual(SeedData.subcategoryTag(in: "差额 · 报销差额补记"), "差额")
        XCTAssertEqual(SeedData.strippingSubcategoryTag("差额 · 报销差额补记"), "报销差额补记")
        XCTAssertEqual(SeedData.strippingSubcategoryTag("打车 · 机场高速"), "机场高速")
        XCTAssertEqual(EntrySheet.removingKnownSubcategoryPrefixes(from: "午餐 · 盒饭"), "盒饭")
        XCTAssertEqual(EntrySheet.removingKnownSubcategoryPrefixes(from: "咖啡奶茶 · 拿铁"), "拿铁")
        XCTAssertEqual(EntrySheet.applyingSubcategory("午餐", to: "盒饭", previous: nil), "午餐 · 盒饭")
        XCTAssertEqual(EntrySheet.removingSubcategory("午餐", from: "午餐 · 盒饭"), "盒饭")
    }

    // MARK: - 3. 一对多分流纯函数

    func testSplitTelecomBroadbandVsPhone() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", note: "家庭宽带包年"), "宽带网络")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", payee: "电信光纤专线"), "宽带网络")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", note: "手机话费充值"), "话费")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯"), "话费")
    }

    func testSplitTransportCarVsTransit() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "中石化加油"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "ETC 高速过路费"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "停车场缴费"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "洗车保养"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "滴滴快车"), "交通出行")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "地铁 4 号线"), "交通出行")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通"), "交通出行")
    }

    func testSplitClothingBeautyVsClothing() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "服饰鞋包", note: "口红 面膜"), "美妆护肤")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "服饰鞋包", payee: "某美妆专柜"), "美妆护肤")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "服饰鞋包", note: "优衣库 T恤"), "服饰鞋包")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "服饰鞋包"), "服饰鞋包")
    }

    func testSplitDigitalApplianceVsDigital() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "数码", note: "海尔冰箱"), "家用电器")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "数码", payee: "美的空调旗舰店"), "家用电器")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "数码", note: "电饭煲 微波炉"), "家用电器")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "数码", note: "iPhone 手机"), "数码")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "数码"), "数码")
    }

    func testSplitReimburseAndShortfallKeywordsAndOtherFallback() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销", note: "客户午餐餐费"), "餐饮")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销", note: "出差打车费"), "交通出行")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销", note: "出差住酒店"), "旅行")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销", note: "公司宽带包年"), "宽带网络")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销", note: "一笔无法归类的垫付"), "其他")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销差额", note: "加油差额补记"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "报销差额", note: "差额"), "其他")
    }

    func testSplitTransferAndAliasesFallback() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "转账", txnTypeRaw: "expense", note: "给张三红包"), "人情往来")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "家电", note: "旧家电"), "家用电器")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "美妆", note: "面霜"), "美妆护肤")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "餐饮", note: "吃饭"), "餐饮")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "完全未知的旧类", note: "无关键词"), "其他")
    }

    // MARK: - 4. 排序三档纯函数与 EntrySheet.visibleCategories

    func testCategorySortPreferenceModeReadWriteAndFallback() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: CategorySortPreference.defaultsKey)
        XCTAssertEqual(CategorySortPreference.mode(), .fixed)
        CategorySortPreference.setMode(.smartOnOpen)
        XCTAssertEqual(CategorySortPreference.mode(), .smartOnOpen)
        XCTAssertEqual(CategorySortPreference.mode(defaults: defaults), .smartOnOpen)
        CategorySortPreference.setMode(.custom)
        XCTAssertEqual(CategorySortPreference.mode(), .custom)
        defaults.set("bogus-mode", forKey: CategorySortPreference.defaultsKey)
        XCTAssertEqual(CategorySortPreference.mode(), .fixed, "未知 raw 字符串回退 fixed")
    }

    func testSortPreferenceFixedAndCustomIgnoreFrequency() {
        let bookId = UUID()
        let a = Ledger.Category(bookId: bookId, name: "甲", kind: .expense, sortOrder: 1)
        let b = Ledger.Category(bookId: bookId, name: "乙", kind: .expense, sortOrder: 2)
        let c = Ledger.Category(bookId: bookId, name: "丙", kind: .expense, sortOrder: 3)
        let input = [c, a, b]
        let counts = [a.id: 100, b.id: 50, c.id: 1]

        XCTAssertEqual(CategorySortPreference.sortedCategories(input, mode: .fixed, usageCounts: counts).map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(CategorySortPreference.sortedCategories(input, mode: .custom, usageCounts: counts).map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(CategorySortPreference.sortedCategories(input, mode: .fixed).map(\.id), [a.id, b.id, c.id])
    }

    func testSortPreferenceSmartOnOpenSortsByFrequencyThenSortOrder() {
        let bookId = UUID()
        let a = Ledger.Category(bookId: bookId, name: "甲", kind: .expense, sortOrder: 1)
        let b = Ledger.Category(bookId: bookId, name: "乙", kind: .expense, sortOrder: 2)
        let c = Ledger.Category(bookId: bookId, name: "丙", kind: .expense, sortOrder: 3)
        let d = Ledger.Category(bookId: bookId, name: "丁", kind: .expense, sortOrder: 4)
        let counts = [a.id: 3, b.id: 9, d.id: 3]
        let sorted = CategorySortPreference.sortedCategories([a, b, c, d], mode: .smartOnOpen, usageCounts: counts)
        XCTAssertEqual(sorted.map(\.id), [b.id, a.id, d.id, c.id], "按频次降序，同频次按 sortOrder，未出现过的排最后")
    }

    func testUsageCountsWindowAndSoftDeleteAndTypeFilters() {
        let bookId = UUID()
        let catId = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-90.0 * 86_400)
        let inside = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 100, type: .expense, occurredAt: cutoff.addingTimeInterval(10))
        let incomeInside = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 200, type: .income, occurredAt: now.addingTimeInterval(-10))
        let tooOld = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 300, type: .expense, occurredAt: cutoff.addingTimeInterval(-1))
        let future = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 400, type: .expense, occurredAt: now.addingTimeInterval(60))
        let softDeleted = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 500, type: .expense, occurredAt: now, deletedAt: now)
        let transfer = insertTxn(nil, bookId: bookId, categoryId: catId, amount: 600, type: .transfer, occurredAt: now)
        let nilCat = insertTxn(nil, bookId: bookId, categoryId: nil, amount: 700, type: .expense, occurredAt: now)

        let counts = CategorySortPreference.usageCounts(
            txns: [inside, incomeInside, tooOld, future, softDeleted, transfer, nilCat],
            since: cutoff,
            now: now
        )
        XCTAssertEqual(counts[catId], 2, "只统计窗口内未软删的 expense/income 流水")
    }

    func testEntrySheetVisibleCategoriesThreeModesOutput() {
        let bookId = UUID()
        func cat(_ name: String, _ order: Int) -> Ledger.Category {
            Ledger.Category(bookId: bookId, name: name, kind: .expense, sortOrder: order)
        }
        let a = cat("餐饮", 10)
        let b = cat("购物", 20)
        let c = cat("交通出行", 30)
        let archived = cat("烟酒", 1)
        archived.isArchived = true
        let all = [c, b, a, archived]

        let fixedDefault = EntrySheet.visibleCategories(from: all, kind: .expense, rawBook: bookId.uuidString, selectedCategoryId: nil)
        XCTAssertEqual(fixedDefault.map(\.id), [a.id, b.id, c.id], "默认不传 sortMode 必须与旧版固定顺序完全一致")

        let custom = EntrySheet.visibleCategories(
            from: all,
            kind: .expense,
            rawBook: bookId.uuidString,
            selectedCategoryId: nil,
            sortMode: .custom,
            usageCounts: [c.id: 999]
        )
        XCTAssertEqual(custom.map(\.id), [a.id, b.id, c.id], ".custom 仍按 sortOrder 排")

        let smart = EntrySheet.visibleCategories(
            from: all,
            kind: .expense,
            rawBook: bookId.uuidString,
            selectedCategoryId: nil,
            sortMode: .smartOnOpen,
            usageCounts: [c.id: 5, b.id: 20]
        )
        XCTAssertEqual(smart.map(\.id), [b.id, c.id, a.id], ".smartOnOpen 按频次降序、同频次 sortOrder 兜底")
    }

    // MARK: - 5. 内存容器真实迁移：分流、守恒、备份、幂等、去重

    func testPerformMigrationSplitsAndRetiresOnlyExpectedCategories() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "v13主账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let telecom = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 0)
        let transit = insertCategory(context, bookId: book.id, name: "交通", sortOrder: 1)
        let clothing = insertCategory(context, bookId: book.id, name: "服饰鞋包", sortOrder: 2)
        let digital = insertCategory(context, bookId: book.id, name: "数码", sortOrder: 3)
        let reimburse = insertCategory(context, bookId: book.id, name: "报销", sortOrder: 4)
        let shortfall = insertCategory(context, bookId: book.id, name: "报销差额", sortOrder: 5)
        let transferCat = insertCategory(context, bookId: book.id, name: "转账", sortOrder: 6)
        let applianceLegacy = insertCategory(context, bookId: book.id, name: "家电", sortOrder: 7)
        let idleExpense = insertCategory(context, bookId: book.id, name: "闲置", sortOrder: 8)
        let dividendIncome = insertCategory(context, bookId: book.id, name: "分红", kind: .income, sortOrder: 0)
        try context.save()

        let txBroadband = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 12900, note: "宽带包年")
        let txPhone = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 5000, note: "话费")
        let txCar = insertTxn(context, bookId: book.id, categoryId: transit.id, amount: 35000, note: "加油")
        let txMetro = insertTxn(context, bookId: book.id, categoryId: transit.id, amount: 600, note: "地铁")
        let txBeauty = insertTxn(context, bookId: book.id, categoryId: clothing.id, amount: 19900, note: "口红")
        let txShirt = insertTxn(context, bookId: book.id, categoryId: clothing.id, amount: 9900, note: "衬衫")
        let txFridge = insertTxn(context, bookId: book.id, categoryId: digital.id, amount: 329900, note: "冰箱")
        let txHeadset = insertTxn(context, bookId: book.id, categoryId: digital.id, amount: 12900, note: "耳机")
        let txReimburseDining = insertTxn(context, bookId: book.id, categoryId: reimburse.id, amount: 25000, note: "客户餐费", isReimbursable: true)
        let txReimburseOther = insertTxn(context, bookId: book.id, categoryId: reimburse.id, amount: 3100, note: "不明垫付", isReimbursable: true)
        let txShortfall = insertTxn(context, bookId: book.id, categoryId: shortfall.id, amount: 888, note: "差额")
        let txTransferExpense = insertTxn(context, bookId: book.id, categoryId: transferCat.id, amount: 20000, note: "给亲友转账")
        let txTransferType = insertTxn(context, bookId: book.id, categoryId: transferCat.id, amount: 500000, type: .transfer, note: "卡间互转")
        let txAppliance = insertTxn(context, bookId: book.id, categoryId: applianceLegacy.id, amount: 89900, note: "旧家电合并")
        let txIdleExpense = insertTxn(context, bookId: book.id, categoryId: idleExpense.id, amount: 4500, note: "闲鱼买入二手书")
        let txDividend = insertTxn(context, bookId: book.id, categoryId: dividendIncome.id, amount: 120000, type: .income, note: "分红到账")
        try context.save()

        let report = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_100_000)
        )
        XCTAssertTrue(report.didSave)
        XCTAssertTrue(report.didChange)

        let allCategories = try context.fetch(FetchDescriptor<Ledger.Category>())
        func activeId(_ name: String, _ kind: Ledger.CategoryKind = .expense) -> UUID? {
            allCategories.first { $0.bookId == book.id && $0.deletedAt == nil && $0.kind == kind && $0.name == name }?.id
        }

        XCTAssertEqual(txBroadband.categoryId, activeId("宽带网络"))
        XCTAssertEqual(txPhone.categoryId, activeId("话费"))
        XCTAssertEqual(txCar.categoryId, activeId("养车用车"))
        XCTAssertEqual(txMetro.categoryId, activeId("交通出行"))
        XCTAssertEqual(txBeauty.categoryId, activeId("美妆护肤"))
        XCTAssertEqual(txShirt.categoryId, clothing.id, "服饰鞋包保留类里的普通服饰流水保持原分类")
        XCTAssertEqual(txFridge.categoryId, activeId("家用电器"))
        XCTAssertEqual(txHeadset.categoryId, digital.id, "数码保留类里的纯数码流水保持原分类")
        XCTAssertEqual(txReimburseDining.categoryId, activeId("餐饮"))
        XCTAssertEqual(txReimburseOther.categoryId, activeId("其他"))
        XCTAssertEqual(txShortfall.categoryId, activeId("其他"))
        XCTAssertEqual(txTransferExpense.categoryId, activeId("人情往来"))
        XCTAssertNil(txTransferType.categoryId, ".transfer 类型流水 categoryId 置 nil 且不转类型")
        XCTAssertEqual(txTransferType.typeRaw, "transfer")
        XCTAssertEqual(txAppliance.categoryId, activeId("家用电器"), "一对一 categoryMerges 家电→家用电器 也生效")
        XCTAssertEqual(txIdleExpense.categoryId, idleExpense.id, "支出「闲置」绝不能被 incomeMerges 误并到闲置收入")
        XCTAssertEqual(txDividend.categoryId, activeId("投资收益", .income), "incomeMerges 收入侧合并生效")
        XCTAssertEqual(txDividend.typeRaw, "income")

        for retired in [telecom, transit, reimburse, shortfall, transferCat, applianceLegacy, dividendIncome] {
            XCTAssertNotNil(retired.deletedAt, "\(retired.name) 应被软删而非物理删，且仍在库中")
            XCTAssertTrue(allCategories.contains(where: { $0.id == retired.id }))
        }
        XCTAssertNil(clothing.deletedAt, "服饰鞋包是 v14 同名保留类，不软删")
        XCTAssertNil(digital.deletedAt, "数码是 v14 同名保留类，不软删")
        XCTAssertNil(idleExpense.deletedAt)
    }

    func testMigrationConservationOfCountAmountTypeReimbursableAndClaim() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "守恒账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let names = ["通讯", "交通", "服饰鞋包", "数码", "报销", "报销差额", "转账"]
        var legacyCats: [Ledger.Category] = []
        for (index, name) in names.enumerated() {
            legacyCats.append(insertCategory(context, bookId: book.id, name: name, sortOrder: index))
        }
        try context.save()

        let claimId1 = UUID()
        let claimId2 = UUID()
        let softDeleteDate = Date(timeIntervalSince1970: 1_790_000_000)
        var txns: [Txn] = []
        var amountIndex: Int64 = 0
        for (catIndex, cat) in legacyCats.enumerated() {
            for j in 0..<3 {
                amountIndex += 137
                let amount: Int64 = 10_000 + Int64(catIndex * 1000 + j * 37) + amountIndex
                let type: TxnType = (cat.name == "转账" && j == 2) ? .transfer : .expense
                let note = ["宽带包年", "加油停车", "面膜口红"][j]
                let itemClaimId: UUID? = j == 1 ? claimId1 : (j == 2 && type != .transfer ? claimId2 : nil)
                let itemDeletedAt: Date? = j == 0 && catIndex % 2 == 0 ? softDeleteDate : nil
                let t = insertTxn(
                    context,
                    bookId: book.id,
                    categoryId: cat.id,
                    amount: amount,
                    type: type,
                    note: note,
                    payee: "合成商家\(catIndex)-\(j)",
                    isReimbursable: j != 0,
                    claimId: itemClaimId,
                    deletedAt: itemDeletedAt
                )
                t.isCategoryLocked = (j == 1)
                txns.append(t)
            }
        }
        try context.save()

        struct Snapshot {
            let amountMinor: Int64
            let isReimbursable: Bool
            let claimId: UUID?
            let typeRaw: String
            let deletedAt: Date?
            let isCategoryLocked: Bool
        }
        let beforeCount = txns.count
        let beforeSum = txns.reduce(Int64(0)) { $0 + $1.amountMinor }
        let beforeSnapshots = Dictionary(uniqueKeysWithValues: txns.map {
            ($0.id, Snapshot(amountMinor: $0.amountMinor, isReimbursable: $0.isReimbursable, claimId: $0.claimId, typeRaw: $0.typeRaw, deletedAt: $0.deletedAt, isCategoryLocked: $0.isCategoryLocked))
        })

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_200_000)
        )

        let afterTxns = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(afterTxns.count, beforeCount, "迁移后 Txn.count 必须不变")
        XCTAssertEqual(afterTxns.reduce(Int64(0)) { $0 + $1.amountMinor }, beforeSum, "sum(amountMinor) 必须不变")

        let afterById = Dictionary(uniqueKeysWithValues: afterTxns.map { ($0.id, $0) })
        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let activeCategoryIds = Set(categories.filter { $0.deletedAt == nil }.map(\.id))

        for (id, snapshot) in beforeSnapshots {
            let t = try XCTUnwrap(afterById[id], "每一笔原流水 id 都必须还在")
            XCTAssertEqual(t.amountMinor, snapshot.amountMinor)
            XCTAssertEqual(t.isReimbursable, snapshot.isReimbursable)
            XCTAssertEqual(t.claimId, snapshot.claimId)
            XCTAssertEqual(t.typeRaw, snapshot.typeRaw)
            XCTAssertEqual(t.deletedAt, snapshot.deletedAt, "迁移不得改变流水自身的软删状态")
            XCTAssertEqual(t.isCategoryLocked, snapshot.isCategoryLocked, "迁移不得改变流水分类锁定标记")
            if let cid = t.categoryId {
                XCTAssertTrue(activeCategoryIds.contains(cid), "迁移后每笔有分类的流水都指向未软删活跃分类")
            }
        }
    }

    func testMigrationSafetyBackupWrittenBeforeAnyMutationAndDecodable() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "备份验证账本")
        context.insert(book)
        let legacy = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 0)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = insertTxn(context, bookId: book.id, categoryId: legacy.id, amount: 9900, note: "宽带安装")
        _ = insertTxn(context, bookId: book.id, categoryId: legacy.id, amount: 5000, note: "话费")
        try context.save()

        let beforeCategories = try context.fetch(FetchDescriptor<Ledger.Category>()).count
        let beforeTxns = try context.fetch(FetchDescriptor<Txn>()).count

        let report = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_300_000)
        )

        let backupURL = try XCTUnwrap(report.backupURL)
        XCTAssertEqual(backupURL.deletingLastPathComponent().standardizedFileURL, tempDir.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        let data = try Data(contentsOf: backupURL)
        XCTAssertGreaterThan(data.count, 0, "备份文件必须非空")

        let decoded = try JSONDecoder().decode(LedgerBackup.self, from: data)
        XCTAssertEqual(decoded.txns.count, beforeTxns, "备份必须是迁移前的流水条数")
        XCTAssertEqual(decoded.categories.count, beforeCategories, "备份必须是迁移前的分类条数（尚未补建 30+11）")
        let decodedLegacy = decoded.categories.first { $0.id == legacy.id }
        XCTAssertEqual(decodedLegacy?.name, "通讯")
        XCTAssertTrue(legacy.deletedAt != nil, "迁移完成后旧通讯分类已软删")
    }

    func testMigrationIdempotentOnSecondRun() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "幂等账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let telecom = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 0)
        let clothing = insertCategory(context, bookId: book.id, name: "服饰鞋包", sortOrder: 1)
        try context.save()
        _ = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 9900, note: "光纤宽带")
        _ = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 3000, note: "话费")
        _ = insertTxn(context, bookId: book.id, categoryId: clothing.id, amount: 19900, note: "口红")
        _ = insertTxn(context, bookId: book.id, categoryId: clothing.id, amount: 5900, note: "外套")
        try context.save()

        let first = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_400_000)
        )
        XCTAssertTrue(first.didChange)

        let catsAfterFirst = try context.fetch(FetchDescriptor<Ledger.Category>())
        let txnsAfterFirst = try context.fetch(FetchDescriptor<Txn>())
        let catCount1 = catsAfterFirst.count
        let deletedAt1 = Dictionary(uniqueKeysWithValues: catsAfterFirst.map { ($0.id, $0.deletedAt) })
        let sortOrder1 = Dictionary(uniqueKeysWithValues: catsAfterFirst.map { ($0.id, $0.sortOrder) })
        let catIdByTxn1 = Dictionary(uniqueKeysWithValues: txnsAfterFirst.map { ($0.id, $0.categoryId) })

        let second = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_400_100)
        )
        XCTAssertTrue(second.didSave)
        XCTAssertFalse(second.didChange, "第二次迁移不应再产生任何分类或分流变化")
        XCTAssertEqual(second.createdCategoryCount, 0)
        XCTAssertEqual(second.retiredCategoryCount, 0)
        XCTAssertEqual(second.rehungTxnCount, 0)
        XCTAssertEqual(second.mergedDuplicateCount, 0)

        let catsAfterSecond = try context.fetch(FetchDescriptor<Ledger.Category>())
        let txnsAfterSecond = try context.fetch(FetchDescriptor<Txn>())
        XCTAssertEqual(catsAfterSecond.count, catCount1, "第二次迁移绝不能重复建分类")
        for cat in catsAfterSecond {
            XCTAssertEqual(cat.deletedAt, deletedAt1[cat.id] ?? nil, "软删时间戳不得被第二次迁移刷新")
            XCTAssertEqual(cat.sortOrder, sortOrder1[cat.id], "sortOrder 第二次迁移不得再变化")
        }
        for txn in txnsAfterSecond {
            XCTAssertEqual(txn.categoryId, catIdByTxn1[txn.id] ?? nil, "第二次迁移不得再改已迁移流水的 categoryId")
        }
    }

    func testMigrationDeduplicatesActiveDuplicateNamesAndSoftDeletedTargets() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "去重账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let food1 = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 1, colorHex: "111111")
        let food2 = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 50, colorHex: "222222")
        let preDeleted = insertCategory(context, bookId: book.id, name: "服饰美容", sortOrder: 3)
        preDeleted.deletedAt = Date(timeIntervalSince1970: 1_750_000_000)
        try context.save()

        let t1 = insertTxn(context, bookId: book.id, categoryId: food1.id, amount: 1000, note: "午餐")
        let t2 = insertTxn(context, bookId: book.id, categoryId: food2.id, amount: 2000, note: "晚餐")
        let t3 = insertTxn(context, bookId: book.id, categoryId: preDeleted.id, amount: 3000, note: "历史遗留挂载")
        try context.save()

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_500_000)
        )

        let allCategories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let active = allCategories.filter { $0.bookId == book.id && $0.deletedAt == nil }
        let activeExpenseNames = active.filter { $0.kind == .expense }.map(\.name)
        let activeIncomeNames = active.filter { $0.kind == .income }.map(\.name)
        XCTAssertEqual(activeExpenseNames.count, 30)
        XCTAssertEqual(Set(activeExpenseNames).count, 30, "活跃支出分类名去重后恰好 30 个")
        XCTAssertEqual(activeIncomeNames.count, 11)
        XCTAssertEqual(Set(activeIncomeNames).count, 11)

        XCTAssertEqual(active.filter { $0.name == "餐饮" }.count, 1)
        XCTAssertEqual(t1.categoryId, t2.categoryId, "重复分类下的流水合并挂到同一个保留分类")
        XCTAssertEqual(t1.categoryId, food1.id, "保留 sortOrder 更靠前的原分类")
        XCTAssertNotNil(food2.deletedAt, "重复分类只软删不物理删")

        let categoryById = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0) })
        let activeTxnList = try context.fetch(FetchDescriptor<Txn>()).filter { $0.deletedAt == nil }
        for txn in activeTxnList {
            if let cid = txn.categoryId {
                XCTAssertEqual(categoryById[cid]?.deletedAt, nil, "活跃流水绝不指向 deletedAt != nil 的分类")
            }
        }
        XCTAssertEqual(t3.categoryId, active.first { $0.name == "其他" && $0.kind == .expense }?.id, "原本已软删分类下的活跃流水经兜底重挂到活跃「其他」")
    }

    // MARK: - 6. 迁移失败安全与新建库 / 启动引导

    func testMigrationAbortsBeforeMutationWhenSafetyBackupFails() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "备份失败账本")
        context.insert(book)
        let legacy = insertCategory(context, bookId: book.id, name: "交通", sortOrder: 0)
        let t = insertTxn(context, bookId: book.id, categoryId: legacy.id, amount: 1234, note: "地铁")
        try context.save()

        // 用普通文件冒充备份目录：createDirectory / 写文件必抛错，稳定触发备份失败路径
        let blockerDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: blockerDir) }
        let blockerFile = blockerDir.appendingPathComponent("i-am-a-file")
        try Data("blocker".utf8).write(to: blockerFile)

        XCTAssertThrowsError(
            try CategoryMigrationV14.performMigration(
                context: context,
                books: [book],
                backupDirectory: blockerFile,
                now: Date(timeIntervalSince1970: 1_800_600_000)
            )
        )
        XCTAssertNil(legacy.deletedAt, "备份失败时绝不能软删任何旧分类")
        XCTAssertEqual(t.categoryId, legacy.id, "备份失败时绝不能改任何流水 categoryId")
        let activeCount = try context.fetch(FetchDescriptor<Ledger.Category>()).filter { $0.deletedAt == nil }.count
        XCTAssertEqual(activeCount, 1, "备份失败时绝不能补建新分类")
    }

    func testFreshBootstrapCreatesV14ThirtyPlusElevenAndAccounts() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        UserDefaults.standard.set(0, forKey: "seed.categories.version")

        SeedData.bootstrapIfNeeded(context: context)

        XCTAssertEqual(UserDefaults.standard.integer(forKey: "seed.categories.version"), 14)
        let books = try context.fetch(FetchDescriptor<Book>())
        XCTAssertEqual(books.count, 1)
        let bookId = try XCTUnwrap(books.first?.id)
        let active = try context.fetch(FetchDescriptor<Ledger.Category>()).filter { $0.deletedAt == nil }
        let expense = active.filter { $0.kind == .expense }.sorted { $0.sortOrder < $1.sortOrder }
        let income = active.filter { $0.kind == .income }.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(expense.map(\.name), SeedData.expenseCategories.map(\.name))
        XCTAssertEqual(expense.map(\.sortOrder), Array(0..<30))
        XCTAssertEqual(income.map(\.name), SeedData.incomeCategories.map(\.name))
        XCTAssertEqual(income.map(\.sortOrder), Array(0..<11))
        XCTAssertTrue(expense.allSatisfy { $0.bookId == bookId })
        XCTAssertEqual(try context.fetch(FetchDescriptor<Account>()).count, 3)
        XCTAssertFalse(expense.contains { $0.name == "报销" || $0.name == "转账" })

        // 重复 bootstrap 幂等：版本已是 14 且分类齐全，不再新建任何行
        SeedData.bootstrapIfNeeded(context: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Ledger.Category>()).count, 41)
    }

    func testClaimShortfallBackfillPrefersOtherCategoryThenLegacyShortfallName() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let bookId = UUID()
        let accountId = UUID()

        let other = insertCategory(context, bookId: bookId, name: "其他", sortOrder: 29, colorHex: "8E8E93")
        _ = insertCategory(context, bookId: bookId, name: "报销差额", sortOrder: 99)
        try context.save()

        let claim1 = Claim(bookId: bookId, title: "单1", periodMonth: "2026-12")
        claim1.status = .reimbursed
        claim1.shortfallMinor = 1200
        claim1.receivedAccountId = accountId
        claim1.reimbursedAt = Date(timeIntervalSince1970: 1_800_000_000)
        context.insert(claim1)
        try context.save()

        ReimbursementSettlementService.backfillMissingShortfalls(context: context)
        let txns1 = try context.fetch(FetchDescriptor<Txn>()).filter { $0.claimId == claim1.id && $0.source == .reimbursement }
        XCTAssertEqual(txns1.count, 1)
        XCTAssertEqual(txns1.first?.categoryId, other.id, "有活跃「其他」分类时差补记优先挂「其他」")

        // 第二个账本没有「其他」但有未软删「报销差额」→ 兼容回落
        let bookId2 = UUID()
        let legacyOnly = insertCategory(context, bookId: bookId2, name: "报销差额", sortOrder: 1)
        let claim2 = Claim(bookId: bookId2, title: "单2", periodMonth: "2026-12")
        claim2.status = .reimbursed
        claim2.shortfallMinor = 800
        claim2.receivedAccountId = accountId
        claim2.reimbursedAt = Date(timeIntervalSince1970: 1_800_000_100)
        context.insert(claim2)
        try context.save()

        ReimbursementSettlementService.backfillMissingShortfalls(context: context)
        let txns2 = try context.fetch(FetchDescriptor<Txn>()).filter { $0.claimId == claim2.id && $0.source == .reimbursement }
        XCTAssertEqual(txns2.count, 1)
        XCTAssertEqual(txns2.first?.categoryId, legacyOnly.id, "找不到「其他」时兼容查未软删旧「报销差额」")
    }

    // MARK: - 7. CategoryManageView 手动排序写回

    func testCategoryManageViewMoveCategoryWritesSortOrderAndPersistsCustomMode() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let bookId = UUID()
        let a = insertCategory(context, bookId: bookId, name: "甲", sortOrder: 10)
        let b = insertCategory(context, bookId: bookId, name: "乙", sortOrder: 20)
        let c = insertCategory(context, bookId: bookId, name: "丙", sortOrder: 30)
        try context.save()

        CategorySortPreference.setMode(.fixed)
        let ordered = [a, b, c]

        // 第一行上移无效：顺序不变、返回 false
        XCTAssertFalse(CategoryManageView.moveCategory(a, by: -1, within: ordered, context: context))
        XCTAssertEqual(ordered.map(\.sortOrder), [10, 20, 30])

        // b 上移一位：b 与 a 交换顺序，sortOrder 重排为 0,1,2，模式持久化为 .custom
        XCTAssertTrue(CategoryManageView.moveCategory(b, by: -1, within: ordered, context: context))
        XCTAssertEqual(CategorySortPreference.mode(), .custom)

        let freshContext = ModelContext(container)
        let persisted = try freshContext.fetch(FetchDescriptor<Ledger.Category>())
            .sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(persisted.map(\.id), [b.id, a.id, c.id], "重新从 ModelContext fetch 也按新顺序返回")
        XCTAssertEqual(persisted.map(\.sortOrder), [0, 1, 2])

        // b 再下移一位回到原位
        let newOrder = [b, a, c].sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertTrue(CategoryManageView.moveCategory(b, by: 1, within: newOrder, context: context))
        let restored = try ModelContext(container).fetch(FetchDescriptor<Ledger.Category>())
            .sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(restored.map(\.id), [a.id, b.id, c.id])

        // 最后一行下移无效
        XCTAssertFalse(CategoryManageView.moveCategory(c, by: 1, within: [a, b, c], context: context))
    }

    // MARK: - 8. 审查修复专项：sortOrder 锚点重排、剥前缀分流、非归档/kind 一致、连续记账开关与兜底

    private func readProjectSource(_ relative: String) -> String {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // repo root
        return (try? String(contentsOf: url.appendingPathComponent(relative), encoding: .utf8)) ?? ""
    }

    func testMigrationSortOrderAnchorsOtherLastAndContinuous() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "v13顺序账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let v13Order = [
            "餐饮", "日用", "服饰鞋包", "数码", "交通", "居住", "水费", "电费", "燃气费", "通讯",
            "软件订阅", "购物", "医疗", "娱乐", "运动", "旅行", "教育", "人情往来", "生活服务", "保险",
            "金融", "闲置", "宠物", "母婴", "报销", "转账", "其他"
        ]
        for (index, name) in v13Order.enumerated() {
            _ = insertCategory(context, bookId: book.id, name: name, sortOrder: index)
        }
        // 收入故意留 sortOrder 空洞，验证顺带规整为 0..10
        _ = insertCategory(context, bookId: book.id, name: "工资", kind: .income, sortOrder: 5)
        _ = insertCategory(context, bookId: book.id, name: "兼职", kind: .income, sortOrder: 99)
        try context.save()

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_700_000)
        )

        let activeUnarchived = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil && !$0.isArchived }
        let expense = activeUnarchived.filter { $0.kind == .expense }.sorted { $0.sortOrder < $1.sortOrder }
        let income = activeUnarchived.filter { $0.kind == .income }.sorted { $0.sortOrder < $1.sortOrder }

        let expectedNames = [
            "餐饮", "烟酒", "日用", "服饰鞋包", "美妆护肤", "数码", "家用电器", "交通出行", "养车用车", "居住",
            "水费", "电费", "燃气费", "话费", "宽带网络", "软件订阅", "购物", "医疗", "娱乐", "运动",
            "旅行", "教育", "人情往来", "生活服务", "保险", "金融", "闲置", "宠物", "母婴", "其他"
        ]
        XCTAssertEqual(expense.map(\.name), expectedNames)
        XCTAssertEqual(expense.map(\.sortOrder), Array(0..<30), "支出 sortOrder 必须连续 0..29 无空洞")
        XCTAssertEqual(income.map(\.sortOrder), Array(0..<11), "收入 sortOrder 空洞应顺带规整为 0..10")

        func idx(_ name: String) -> Int {
            expense.firstIndex { $0.name == name } ?? -1
        }
        XCTAssertLessThan(idx("烟酒"), 5, "新分类烟酒不能堆到尾部")
        XCTAssertEqual(idx("烟酒"), idx("餐饮") + 1)
        XCTAssertEqual(idx("美妆护肤"), idx("服饰鞋包") + 1)
        XCTAssertEqual(idx("家用电器"), idx("数码") + 1)
        XCTAssertEqual(idx("养车用车"), idx("交通出行") + 1)
        XCTAssertEqual(idx("宽带网络"), idx("话费") + 1)
        XCTAssertGreaterThan(idx("交通出行"), idx("家用电器"), "交通组落原交通槽位附近（数码组之后、居住之前）")
        XCTAssertLessThan(idx("交通出行"), idx("居住"))
        XCTAssertGreaterThan(idx("话费"), idx("燃气费"), "话费宽带落原通讯槽位附近")
        XCTAssertLessThan(idx("宽带网络"), idx("软件订阅"))
        XCTAssertEqual(expense.last?.name, "其他", "「其他」必须永远在最后一位")
    }

    func testMigrationSortOrderOnCustomSparseLegacyOrder() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "自定义乱序账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 自定义乱序且稀疏 sortOrder：存续旧类相对顺序应保持不变
        _ = insertCategory(context, bookId: book.id, name: "购物", sortOrder: 50)
        _ = insertCategory(context, bookId: book.id, name: "交通", sortOrder: 10)
        _ = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 20)
        _ = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 70)
        _ = insertCategory(context, bookId: book.id, name: "其他", sortOrder: 5, colorHex: "8E8E93")
        try context.save()

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_700_100)
        )

        let expense = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil && !$0.isArchived && $0.kind == .expense }
            .sorted { $0.sortOrder < $1.sortOrder }
        let names = expense.map(\.name)
        XCTAssertEqual(names.count, 30)
        XCTAssertEqual(expense.map(\.sortOrder), Array(0..<30))
        XCTAssertEqual(names.last, "其他", "即使自定义 sortOrder 把其他放最前，迁移后其他也要最后")
        func idx(_ name: String) -> Int { names.firstIndex(of: name) ?? -1 }
        XCTAssertEqual(idx("烟酒"), idx("餐饮") + 1)
        XCTAssertEqual(idx("养车用车"), idx("交通出行") + 1)
        XCTAssertEqual(idx("宽带网络"), idx("话费") + 1)
        // 存续旧类相对顺序：购物(sortOrder 50) 原本在 餐饮(20) 之后
        XCTAssertGreaterThan(idx("购物"), idx("餐饮"))
    }

    func testTargetCategoryNameStripsLegacyTagsAndKeywordBoundaries() {
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", note: "宽带流量 · 流量充值"), "话费", "剥掉旧「宽带流量」标签后正文只有流量充值，不能误进宽带")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", note: "宽带流量 · 光纤安装"), "宽带网络")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "通讯", note: "物流专线运费"), "话费", "裸「专线」货运不能误判成家庭宽带")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "养车用车 · 换玻璃水"), "养车用车", "剥掉标签后玻璃水命中养车词库")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "加油充电 · 汽车充电"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "公共交通 · 地铁"), "交通出行")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "fetch design sketch"), "交通出行", "英文 fetch/sketch 里的 etc 子串不能命中 ETC")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "ETC 通行扣费"), "养车用车")
        XCTAssertEqual(CategoryMigrationV14.targetCategoryName(forLegacyName: "交通", note: "ＥＴＣ扣费"), "养车用车", "全角 ETC 归一后同样命中")
    }

    func testMigrationCreatesActiveTargetWhenOnlyArchivedSeedExists() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "归档目标账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archivedBeauty = insertCategory(context, bookId: book.id, name: "美妆护肤", sortOrder: 1)
        archivedBeauty.isArchived = true
        let clothing = insertCategory(context, bookId: book.id, name: "服饰鞋包", sortOrder: 2)
        let telecom = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 3)
        try context.save()

        let tBeauty = insertTxn(context, bookId: book.id, categoryId: clothing.id, amount: 19900, note: "口红")
        let tPhone = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 5000, note: "话费")
        try context.save()

        let report = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_700_200)
        )

        // 新建了 29 个缺失的非归档支出（美妆护肤归档不算已有）+ 11 个收入 = 40
        XCTAssertEqual(report.createdCategoryCount, 40)
        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let activeBeauty = try XCTUnwrap(categories.first {
            $0.bookId == book.id && $0.name == "美妆护肤" && $0.deletedAt == nil && !$0.isArchived
        })
        XCTAssertNotEqual(activeBeauty.id, archivedBeauty.id, "不能把归档同名类当活跃目标复用")
        XCTAssertEqual(tBeauty.categoryId, activeBeauty.id, "美妆分流必须挂到新建的非归档活跃美妆护肤")
        let phoneCat = tPhone.categoryId.flatMap { id in categories.first { $0.id == id } }
        XCTAssertEqual(phoneCat?.name, "话费")
        XCTAssertNil(phoneCat?.deletedAt)
        XCTAssertFalse(phoneCat?.isArchived ?? true)
        XCTAssertEqual(archivedBeauty.deletedAt, nil, "归档类不能被去重逻辑软删")
        XCTAssertTrue(archivedBeauty.isArchived)
    }

    func testMigrationDedupNeverMergesActiveIntoArchivedKeeper() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "归档去重保护账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let foodA = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 0, colorHex: "111111")
        let foodB = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 1, colorHex: "222222")
        foodB.isArchived = true
        let shopC = insertCategory(context, bookId: book.id, name: "购物", sortOrder: 2, colorHex: "333333")
        let shopD = insertCategory(context, bookId: book.id, name: "购物", sortOrder: 3, colorHex: "444444")
        try context.save()

        let tA = insertTxn(context, bookId: book.id, categoryId: foodA.id, amount: 1000)
        let tB = insertTxn(context, bookId: book.id, categoryId: foodB.id, amount: 2000)
        let tC = insertTxn(context, bookId: book.id, categoryId: shopC.id, amount: 3000)
        let tD = insertTxn(context, bookId: book.id, categoryId: shopD.id, amount: 4000)
        try context.save()

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_700_300)
        )

        XCTAssertNil(foodA.deletedAt, "活跃未归档餐饮绝不能被去重软删")
        XCTAssertNil(foodB.deletedAt, "归档餐饮也保持归档原样、不被去重软删")
        XCTAssertEqual(tA.categoryId, foodA.id, "活跃餐饮流水留在活跃餐饮")
        XCTAssertEqual(tB.categoryId, foodB.id, "归档类历史流水保留在归档类")

        XCTAssertNil(shopC.deletedAt, "两个非归档购物仍正常去重到 keeper")
        XCTAssertNotNil(shopD.deletedAt)
        XCTAssertEqual(tC.categoryId, shopC.id)
        XCTAssertEqual(tD.categoryId, shopC.id)

        let activeExpense = try context.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil && !$0.isArchived && $0.kind == .expense }
        XCTAssertEqual(activeExpense.count, 30)
        XCTAssertEqual(Set(activeExpense.map(\.name)).count, 30)
    }

    func testMigrationKindConsistencyAcrossTransferAndIncomeTxns() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "kind一致性账本")
        context.insert(book)
        let tempDir = try makeTempBackupDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let telecom = insertCategory(context, bookId: book.id, name: "通讯", sortOrder: 0)
        let legacyDeleted = insertCategory(context, bookId: book.id, name: "已删旧支出", sortOrder: 1)
        legacyDeleted.deletedAt = Date(timeIntervalSince1970: 1_760_000_000)
        let salary = insertCategory(context, bookId: book.id, name: "工资", kind: .income, sortOrder: 0)
        try context.save()

        let tExp = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 5000, type: .expense, note: "话费")
        let tTransfer = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 80000, type: .transfer, note: "互转")
        let tIncomeOnTelecom = insertTxn(context, bookId: book.id, categoryId: telecom.id, amount: 1200, type: .income, note: "话费返还")
        let tIncomeOnDeleted = insertTxn(context, bookId: book.id, categoryId: legacyDeleted.id, amount: 300, type: .income)
        let tExpenseOnIncome = insertTxn(context, bookId: book.id, categoryId: salary.id, amount: 600, type: .expense, note: "错挂收入类的支出")
        let tDeletedTransfer = insertTxn(context, bookId: book.id, categoryId: salary.id, amount: 999, type: .transfer, deletedAt: Date(timeIntervalSince1970: 1_770_000_000))
        try context.save()

        _ = try CategoryMigrationV14.performMigration(
            context: context,
            books: [book],
            backupDirectory: tempDir,
            now: Date(timeIntervalSince1970: 1_800_700_400)
        )

        let categories = try context.fetch(FetchDescriptor<Ledger.Category>())
        let byId = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        XCTAssertNil(tTransfer.categoryId, ".transfer 流水即使原挂分类，迁移后 categoryId 置 nil")
        XCTAssertNil(tDeletedTransfer.categoryId)
        XCTAssertEqual(tTransfer.typeRaw, "transfer")

        let tExpCat = try XCTUnwrap(tExp.categoryId.flatMap { byId[$0] })
        XCTAssertEqual(tExpCat.name, "话费")
        XCTAssertEqual(tExpCat.kind, .expense)
        XCTAssertNil(tExpCat.deletedAt)

        for t in [tIncomeOnTelecom, tIncomeOnDeleted] {
            let cat = try XCTUnwrap(t.categoryId.flatMap { byId[$0] })
            XCTAssertEqual(cat.kind, .income, ".income 流水绝不能挂到支出分类")
            XCTAssertNil(cat.deletedAt)
            XCTAssertFalse(cat.isArchived)
        }

        let tExpenseCat = try XCTUnwrap(tExpenseOnIncome.categoryId.flatMap { byId[$0] })
        XCTAssertEqual(tExpenseCat.kind, .expense, ".expense 流水挂错收入类时兜底重挂回支出分类")
        XCTAssertNil(tExpenseCat.deletedAt)
    }

    func testEntrySheetKeepGoingMenuAndIsCategoryLockedSourceContracts() {
        let source = readProjectSource("Ledger/Features/Entry/EntrySheet.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("Toggle(isOn: $keepGoingAfterSave)"), "⚙ 菜单必须保留连续记账开关")
        XCTAssertTrue(source.contains("连续记账"))
        XCTAssertTrue(source.contains("管理分类与排序"))
        XCTAssertFalse(source.contains("smartSortBinding"), "常用前置开关不放在 ⚙，改由 CMV 三档承载")
        XCTAssertTrue(source.contains("newTxn.isCategoryLocked = selectedType != .transfer"), "手动保存非转账新流水须锁定分类")
        XCTAssertTrue(source.contains("editingTxn.isCategoryLocked = selectedType != .transfer"), "手动编辑保存非转账流水须锁定分类、转账置 false")

        let cmv = readProjectSource("Ledger/Features/Categories/CategoryManageView.swift")
        XCTAssertTrue(cmv.contains("常用前置"))
        XCTAssertTrue(cmv.contains("CategorySortPreference.setMode"))
    }

    func testBootstrapTopsUpBookWithOnlySoftDeletedCategoriesWhenVersionCurrent() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "只有软删分类的账本")
        context.insert(book)
        let oldFood = insertCategory(context, bookId: book.id, name: "餐饮", sortOrder: 0)
        oldFood.deletedAt = Date(timeIntervalSince1970: 1_750_000_000)
        try context.save()

        UserDefaults.standard.set(SeedData.currentVersion, forKey: "seed.categories.version")
        SeedData.bootstrapIfNeeded(context: context)

        XCTAssertNotNil(oldFood.deletedAt, "原软删分类不得被复活")
        let verifyContext = ModelContext(container)
        let activeExpense = try verifyContext.fetch(FetchDescriptor<Ledger.Category>())
            .filter { $0.bookId == book.id && $0.deletedAt == nil && $0.kind == .expense }
        XCTAssertEqual(activeExpense.count, 30, "只剩软删分类也视为缺分类，须补齐 30 个活跃支出一级")
        XCTAssertEqual(activeExpense.filter { $0.name == "餐饮" }.count, 1)
        let newDining = try XCTUnwrap(activeExpense.first { $0.name == "餐饮" })
        XCTAssertNotEqual(newDining.id, oldFood.id, "补建的是新建活跃餐饮，不是复活软删行")
    }

    func testClaimShortfallBackfillThirdFallbackIgnoresArchivedAndDeleted() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let bookId = UUID()
        let accountId = UUID()

        let deletedOther = insertCategory(context, bookId: bookId, name: "其他", sortOrder: 1)
        deletedOther.deletedAt = Date(timeIntervalSince1970: 1_750_000_000)
        let archivedShortfall = insertCategory(context, bookId: bookId, name: "报销差额", sortOrder: 2)
        archivedShortfall.isArchived = true
        let dining = insertCategory(context, bookId: bookId, name: "餐饮", sortOrder: 3)

        let claim = Claim(bookId: bookId, title: "三兜底报销单", periodMonth: "2026-12")
        claim.status = .reimbursed
        claim.shortfallMinor = 1500
        claim.receivedAccountId = accountId
        claim.reimbursedAt = Date(timeIntervalSince1970: 1_800_000_000)
        context.insert(claim)
        try context.save()

        ReimbursementSettlementService.backfillMissingShortfalls(context: context)

        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.claimId == claim.id && $0.source == .reimbursement }
        XCTAssertEqual(txns.count, 1)
        XCTAssertEqual(txns.first?.categoryId, dining.id, "无活跃其他/报销差额时，回落本账本任一活跃未归档支出分类，不选软删或归档类")

        let cdv = readProjectSource("Ledger/Features/Reimbursement/ClaimDetailView.swift")
        XCTAssertTrue(cdv.contains("shortfallCategoryId: (categories.first"))
        XCTAssertTrue(cdv.contains("$0.bookId == claim.bookId && $0.kind == .expense"), "ClaimDetailView 同样含第三层通用支出兜底")
    }
}
