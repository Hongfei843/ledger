import XCTest
import SwiftData
@testable import Ledger

/// M3-B 本地规则中枢集成测试：分层优先级、词库清洗归一、v14 目标完整性、RuleHubStore 回放与锁定保护、四路一致性。
/// 所有商户与数据均为合成虚构样本，不读取任何真实账单文件。
@MainActor
final class RuleEngineHubIntegrationTests: XCTestCase {

    private static let v14ExpenseNames = [
        "餐饮", "烟酒", "日用", "服饰鞋包", "美妆护肤", "数码", "家用电器", "购物",
        "交通出行", "养车用车", "居住", "水费", "电费", "燃气费", "话费", "宽带网络",
        "软件订阅", "医疗", "娱乐", "运动", "旅行", "教育", "人情往来", "生活服务",
        "保险", "金融", "闲置", "宠物", "母婴", "其他"
    ]

    private static let v14IncomeNames = [
        "工资", "奖金", "兼职", "投资收益", "报销收入", "退款",
        "租金收入", "红包收入", "转账收入", "闲置收入", "其他收入"
    ]

    // MARK: - 工具

    private func expensePool(bookId: UUID = UUID()) -> [Ledger.Category] {
        Self.v14ExpenseNames.map { Ledger.Category(bookId: bookId, name: $0, kind: .expense) }
    }

    private func incomePool(bookId: UUID = UUID()) -> [Ledger.Category] {
        Self.v14IncomeNames.map { Ledger.Category(bookId: bookId, name: $0, kind: .income) }
    }

    private func items(from categories: [Ledger.Category]) -> [RuleCategoryItem] {
        categories.map { RuleCategoryItem(id: $0.id, name: $0.name, kind: $0.kind) }
    }

    private func cid(_ name: String, in pool: [Ledger.Category], file: StaticString = #filePath, line: UInt = #line) -> UUID {
        guard let found = pool.first(where: { $0.name == name && $0.kind == .expense })?.id else {
            XCTFail("分类池缺少支出分类「\(name)」", file: file, line: line)
            return UUID()
        }
        return found
    }

    private func makeStore() -> (container: ModelContainer, context: ModelContext) {
        let container = ModelContainerFactory.preview()
        // 直接用非 mainContext 的新上下文：默认不自动 save，便于精确断言 save:false 与 rollback 行为。
        let context = ModelContext(container)
        return (container, context)
    }

    @discardableResult
    private func seedStoreCategories(
        _ context: ModelContext,
        bookId: UUID
    ) -> (account: Account, food: Ledger.Category, travel: Ledger.Category, shop: Ledger.Category, other: Ledger.Category) {
        let account = Account(bookId: bookId, name: "测试现金", type: .cash, openingBalanceMinor: 100_000)
        let food = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let travel = Ledger.Category(bookId: bookId, name: "交通出行", kind: .expense)
        let shop = Ledger.Category(bookId: bookId, name: "购物", kind: .expense)
        let other = Ledger.Category(bookId: bookId, name: "其他", kind: .expense)
        for model in [food, travel, shop, other] { context.insert(model) }
        context.insert(account)
        try? context.save()
        return (account, food, travel, shop, other)
    }

    // MARK: - 一、分层优先级（纯函数）

    func testShortUserConfirmedKeywordBeatsLongerBuiltinKeyword() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let travelId = cid("旅行", in: pool)
        let rule = RuleHubEntry(keyword: "星河", categoryId: travelId, layer: .userConfirmed)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "星河咖啡", text: "星河咖啡 32 元",
            items: items(from: pool), rules: [rule], bookId: book
        )
        XCTAssertEqual(match.categoryId, travelId, "2 字用户确认词必须压过内置「咖啡→餐饮」")
        XCTAssertEqual(match.layer, .userConfirmed)
        XCTAssertGreaterThanOrEqual(match.confidence, 0.9)
        XCTAssertFalse(match.isFallbackOther)
    }

    func testShortLearnedKeywordBeatsLongerBuiltinKeyword() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let shopId = cid("购物", in: pool)
        let rule = RuleHubEntry(keyword: "北屿", categoryId: shopId, layer: .learned)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "北屿咖啡", text: "北屿咖啡外卖 28 元",
            items: items(from: pool), rules: [rule], bookId: book
        )
        XCTAssertEqual(match.categoryId, shopId)
        XCTAssertEqual(match.layer, .learned)
        XCTAssertGreaterThanOrEqual(match.confidence, 0.9)
    }

    func testUserConfirmedBeatsLearnedEvenWhenLearnedKeywordIsLonger() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let transitId = cid("交通出行", in: pool)
        let foodId = cid("餐饮", in: pool)
        let userRule = RuleHubEntry(keyword: "松云", categoryId: transitId, layer: .userConfirmed)
        let learnedRule = RuleHubEntry(keyword: "松云咖啡馆旗舰店", categoryId: foodId, layer: .learned)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "松云咖啡馆旗舰店", text: "松云咖啡馆旗舰店消费",
            items: items(from: pool), rules: [learnedRule, userRule], bookId: book
        )
        XCTAssertEqual(match.categoryId, transitId, "短用户确认词必须压过长学习词，不允许混池比长度")
        XCTAssertEqual(match.layer, .userConfirmed)
    }

    func testSameLayerLongerKeywordWinsThenPriority() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let foodId = cid("餐饮", in: pool)
        let dailyId = cid("日用", in: pool)
        let short = RuleHubEntry(keyword: "青松", categoryId: dailyId, layer: .learned, priority: 100)
        let long = RuleHubEntry(keyword: "青松茶室", categoryId: foodId, layer: .learned, priority: 0)

        let byLength = RuleEngineHub.classify(
            kind: .expense, payee: nil, text: "青松茶室",
            items: items(from: pool), rules: [short, long], bookId: book
        )
        XCTAssertEqual(byLength.categoryId, foodId, "同层先比词长，长词赢高 priority 短词")

        // 同为 3 字且都能命中「青松茶室」：「青松茶」与「松茶室」，比 priority
        let tieA = RuleHubEntry(keyword: "青松茶", categoryId: foodId, layer: .learned, priority: 1)
        let tieB = RuleHubEntry(keyword: "松茶室", categoryId: dailyId, layer: .learned, priority: 5)
        let byPriority = RuleEngineHub.classify(
            kind: .expense, payee: nil, text: "青松茶室",
            items: items(from: pool), rules: [tieA, tieB], bookId: book
        )
        XCTAssertEqual(byPriority.categoryId, dailyId)
    }

    func testDisabledRuleIsIgnoredAndFallsBackToBuiltin() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let travelId = cid("旅行", in: pool)
        let disabled = RuleHubEntry(keyword: "星河", categoryId: travelId, layer: .userConfirmed, isEnabled: false)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "星河咖啡", text: "星河咖啡",
            items: items(from: pool), rules: [disabled], bookId: book
        )
        XCTAssertEqual(match.layer, .builtin)
        XCTAssertEqual(match.categoryName, "餐饮", "停用规则不生效，落回内置咖啡→餐饮")
    }

    func testForeignBookRulesDoNotLeak() {
        let bookA = UUID()
        let bookB = UUID()
        let poolA = expensePool(bookId: bookA)
        let poolB = expensePool(bookId: bookB)
        let travelA = cid("旅行", in: poolA)
        let travelB = cid("旅行", in: poolB)

        // 规则自身 bookId 指向 B：即使目标分类 id 是 A 的，也不应在 bookA 生效
        let foreignEntry = RuleHubEntry(keyword: "跨账专用店", categoryId: travelA, layer: .userConfirmed, bookId: bookB)
        let m1 = RuleEngineHub.classify(
            kind: .expense, payee: "跨账专用店", text: "跨账专用店",
            items: items(from: poolA), rules: [foreignEntry], bookId: bookA
        )
        XCTAssertNotEqual(m1.layer, .userConfirmed)

        // 规则归属 bookA，但目标分类不在当前 pool（例如属于 bookB 的分类 id）：同样不命中
        let foreignCatEntry = RuleHubEntry(keyword: "跨账专用店", categoryId: travelB, layer: .userConfirmed, bookId: bookA)
        let m2 = RuleEngineHub.classify(
            kind: .expense, payee: "跨账专用店", text: "跨账专用店",
            items: items(from: poolA), rules: [foreignCatEntry], bookId: bookA
        )
        XCTAssertNotEqual(m2.categoryId, travelB)
        XCTAssertNotEqual(m2.layer, .userConfirmed)
    }

    func testExactMerchantRulesLegacyDictionaryHitsAsUserConfirmed() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let shopId = cid("购物", in: pool)
        let dict = ["星巴克": shopId]

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "星巴克", text: "星巴克咖啡",
            items: items(from: pool), exactMerchantRules: dict
        )
        XCTAssertEqual(match.categoryId, shopId)
        XCTAssertEqual(match.layer, .userConfirmed)
        XCTAssertGreaterThanOrEqual(match.confidence, 0.9)
    }

    func testCrossKindRuleDoesNotMatchOppositeDirection() {
        let book = UUID()
        let expense = expensePool(bookId: book)
        let income = incomePool(bookId: book)
        let salaryId = cidIncome("工资", in: income)
        let incomeRule = RuleHubEntry(keyword: "星河", categoryId: salaryId, layer: .userConfirmed)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: "星河", text: "星河消费",
            items: items(from: expense), rules: [incomeRule], bookId: book
        )
        XCTAssertNotEqual(match.categoryId, salaryId, "收入分类规则绝不能把支出流水改成收入分类")
        XCTAssertTrue(match.categoryId == nil || expense.contains(where: { $0.id == match.categoryId }))
    }

    private func cidIncome(_ name: String, in pool: [Ledger.Category]) -> UUID {
        pool.first { $0.name == name && $0.kind == .income }?.id ?? UUID()
    }

    // MARK: - 二、词库清洗与归一（纯函数）

    func testFullWidthLettersDigitsAndSpaceNormalized() {
        XCTAssertEqual(RuleEngineHub.normalizeText("Ｎｅｔｆｌｉｘ　１２３"), "netflix 123")
        let pool = expensePool()
        let match = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "Ｎｅｔｆｌｉｘ ３８元",
            sourceCategoryName: nil, categories: pool
        )
        XCTAssertEqual(match.categoryName, "软件订阅")
        XCTAssertFalse(match.isFallbackOther)
    }

    func testEnglishCaseInsensitiveMatches() {
        let pool = expensePool()
        XCTAssertEqual(
            RuleEngineHub.classifyBuiltinOnly(kind: .expense, payee: nil, text: "netflix 包月", categories: pool).categoryName,
            "软件订阅"
        )
        XCTAssertEqual(
            RuleEngineHub.classifyBuiltinOnly(kind: .expense, payee: nil, text: "STEAM", categories: pool).categoryName,
            "娱乐"
        )
    }

    func testASCIIBoundaryTaxAndAPI() {
        XCTAssertTrue(RuleEngineHub.keywordMatches("tax", in: "pay tax"))
        XCTAssertTrue(RuleEngineHub.keywordMatches("tax", in: "TAX"))
        XCTAssertFalse(RuleEngineHub.keywordMatches("tax", in: "taxi ride"), "tax 不能命中 taxi")
        XCTAssertTrue(RuleEngineHub.keywordMatches("API", in: "DeepSeek API 充值"))
        XCTAssertFalse(RuleEngineHub.keywordMatches("api", in: "rapid"), "api 不能命中 rapid 的子串")
        XCTAssertFalse(RuleEngineHub.keywordMatches("api", in: "myapi"))

        let book = UUID()
        let pool = expensePool(bookId: book)
        let finId = cid("金融", in: pool)
        let taxRule = RuleHubEntry(keyword: "tax", categoryId: finId, layer: .userConfirmed)
        let noHit = RuleEngineHub.classify(
            kind: .expense, payee: nil, text: "taxi 出行",
            items: items(from: pool), rules: [taxRule], bookId: book
        )
        XCTAssertNotEqual(noHit.categoryId, finId)
        let hit = RuleEngineHub.classify(
            kind: .expense, payee: nil, text: "pay tax 缴费",
            items: items(from: pool), rules: [taxRule], bookId: book
        )
        XCTAssertEqual(hit.categoryId, finId)
    }

    func testSingleCharacterRuleKeywordNeverBareMatches() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let foodId = cid("餐饮", in: pool)
        let singleCharRule = RuleHubEntry(keyword: "饭", categoryId: foodId, layer: .userConfirmed)

        let match = RuleEngineHub.classify(
            kind: .expense, payee: nil, text: "纯饭测试",
            items: items(from: pool), rules: [singleCharRule], bookId: book
        )
        XCTAssertNotEqual(match.layer, .userConfirmed, "单字关键词即使用户层注入也不裸匹配")
        XCTAssertTrue(match.isFallbackOther)
        XCTAssertFalse(RuleEngineHub.keywordMatches("饭", in: "吃饭"))
    }

    func testBuiltinAuditHasNoShortOrSingleCharacterKeywords() {
        let audit = RuleEngineHub.allBuiltinKeywordsForAudit()
        XCTAssertFalse(audit.isEmpty)
        for kw in audit {
            let norm = RuleEngineHub.normalizeText(kw).trimmingCharacters(in: .whitespaces)
            XCTAssertGreaterThanOrEqual(norm.count, 2, "内置关键词「\(kw)」长度不得小于 2")
        }
        let removed = ["饭", "面", "汤", "粥", "粉", "饼", "烤", "鸡", "鸭", "鱼", "肉", "卤", "串", "裤", "鞋", "靴", "帽", "裙", "税", "薪"]
        for single in removed {
            XCTAssertFalse(audit.contains(single))
        }
    }

    func testAllV14CategoryNamesHitExactOrFallbackHonestly() {
        let pool = expensePool()
        let income = incomePool()

        for name in Self.v14ExpenseNames {
            let m = RuleEngineHub.classifyBuiltinOnly(
                kind: .expense, payee: nil, text: "", sourceCategoryName: name, categories: pool
            )
            XCTAssertEqual(m.categoryId, cid(name, in: pool), "v14 支出名「\(name)」应落回自身 id")
            if name == "其他" {
                XCTAssertTrue(m.isFallbackOther)
            } else {
                XCTAssertFalse(m.isFallbackOther, "v14 非兜底支出名「\(name)」不应标兜底")
            }
        }

        for name in Self.v14IncomeNames {
            let m = RuleEngineHub.classifyBuiltinOnly(
                kind: .income, payee: nil, text: "", sourceCategoryName: name, categories: income
            )
            XCTAssertFalse(m.categoryName.isEmpty)
            if name == "其他收入" {
                XCTAssertTrue(m.isFallbackOther)
                XCTAssertEqual(m.categoryId, income.first(where: { $0.name == "其他收入" })?.id)
            } else {
                XCTAssertFalse(m.isFallbackOther)
                XCTAssertEqual(m.categoryId, income.first(where: { $0.name == name })?.id)
            }
        }
    }

    func testTransferKeywordExpenseGoesToRenqingNotDeletedCategory() {
        let pool = expensePool()
        let m = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "", sourceCategoryName: "转账", categories: pool
        )
        XCTAssertEqual(m.categoryName, "人情往来", "个人转账消费归人情往来")
        XCTAssertFalse(m.isFallbackOther)
        XCTAssertFalse(pool.contains { $0.name == "转账" || $0.name == "报销" })
    }

    func testChannelPrefixStrippedBeforeMatching() {
        XCTAssertEqual(RuleEngineHub.stripChannelPrefixes("抖音生活服务-示例餐饮店"), "示例餐饮店")
        XCTAssertEqual(RuleEngineHub.stripChannelPrefixes("某支付-示例餐饮"), "示例餐饮")

        let pool = expensePool()
        // 不剥渠道时「生活服务」4 字会抢过「餐饮」；剥掉后应归餐饮
        let m = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "抖音生活服务-示例餐饮店", sourceCategoryName: "消费", categories: pool
        )
        XCTAssertEqual(m.categoryName, "餐饮")

        let m2 = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "某支付-示例面馆牛肉面", sourceCategoryName: "消费", categories: pool
        )
        XCTAssertEqual(m2.categoryName, "餐饮")
    }

    func testFallbackOtherRealCategoryAndConfidence() {
        let pool = expensePool()
        let m = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "完全无法识别的备注甲乙丙", sourceCategoryName: "其他", categories: pool
        )
        XCTAssertTrue(m.isFallbackOther)
        XCTAssertEqual(m.layer, .builtin)
        XCTAssertEqual(m.categoryName, "其他")
        XCTAssertEqual(m.categoryId, cid("其他", in: pool))
        XCTAssertLessThan(m.confidence, 0.5)
    }

    func testPlatformFallbackShoppingMarkedNonFallback() {
        let pool = expensePool()
        let m = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "拼多多-看不出品类的杂货铺", sourceCategoryName: "其他", categories: pool
        )
        XCTAssertEqual(m.categoryName, "购物")
        XCTAssertFalse(m.isFallbackOther)
        XCTAssertEqual(m.categoryId, cid("购物", in: pool))
    }

    func testSourceExactNameBeatsDetailAndCoarseSourceYieldsDetail() {
        let pool = expensePool()
        let exactSource = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "酒店住宿", sourceCategoryName: "餐饮", categories: pool
        )
        XCTAssertEqual(exactSource.categoryName, "餐饮", "非粗源分类同名优先")

        let coarse = RuleEngineHub.classifyBuiltinOnly(
            kind: .expense, payee: nil, text: "酒店住宿", sourceCategoryName: "商业服务", categories: pool
        )
        XCTAssertEqual(coarse.categoryName, "旅行", "粗源分类让位明细具体词")
    }

    // MARK: - 三、RuleHubStore 真实 SwiftData 容器测试

    func testRememberRuleCreatesAndUpgradesLayerWithoutDuplicating() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        let first = try RuleHubStore.rememberRule(
            context: context, keyword: "晨光咖啡", categoryId: seed.food.id,
            kind: Ledger.CategoryKind.expense, bookId: book, asUserConfirmed: false, save: true
        )
        XCTAssertTrue(first.isNewRule)
        XCTAssertTrue(first.didWrite)

        let second = try RuleHubStore.rememberRule(
            context: context, keyword: "晨光咖啡", categoryId: seed.travel.id,
            kind: Ledger.CategoryKind.expense, bookId: book, asUserConfirmed: true, save: true
        )
        XCTAssertTrue(second.upgradedToUserConfirmed)
        XCTAssertFalse(second.isNewRule)

        let rules = try context.fetch(FetchDescriptor<MerchantRule>())
        XCTAssertEqual(rules.count, 1, "同关键词同账本更新原规则不新增重复行")
        XCTAssertEqual(rules.first?.kindRaw, RuleLayer.userConfirmed.rawValue)
        XCTAssertEqual(rules.first?.categoryId, seed.travel.id)
    }

    func testLearnedRememberDoesNotOverwriteUserConfirmed() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        try RuleHubStore.rememberRule(
            context: context, keyword: "晨星茶", categoryId: seed.food.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )
        let outcome = try RuleHubStore.rememberRule(
            context: context, keyword: "晨星茶", categoryId: seed.travel.id,
            kind: .expense, bookId: book, asUserConfirmed: false, save: true
        )
        XCTAssertFalse(outcome.didWrite)
        let rules = try context.fetch(FetchDescriptor<MerchantRule>())
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.categoryId, seed.food.id)
        XCTAssertEqual(rules.first?.kindRaw, RuleLayer.userConfirmed.rawValue)
    }

    func testCanonicalKeywordRulesAndInvalidThrowing() {
        XCTAssertEqual(RuleHubStore.canonicalKeyword("支付宝-晨光咖啡有限公司"), "晨光咖啡")
        XCTAssertEqual(RuleHubStore.canonicalKeyword("Ｎｅｔｆｌｉｘ"), "netflix")
        XCTAssertNil(RuleHubStore.canonicalKeyword("星"))
        XCTAssertNil(RuleHubStore.canonicalKeyword("支付"))
        XCTAssertNil(RuleHubStore.canonicalKeyword("微信支付"))
        XCTAssertNil(RuleHubStore.canonicalKeyword("123456"))
        XCTAssertNil(RuleHubStore.canonicalKeyword("   "))
    }

    func testRememberRuleThrowsOnInvalidKeyword() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        XCTAssertThrowsError(
            try RuleHubStore.rememberRule(
                context: context, keyword: "转账", categoryId: seed.food.id,
                kind: .expense, bookId: book
            )
        ) { error in
            guard let storeError = error as? RuleHubStoreError, case .invalidKeyword = storeError else {
                return XCTFail("期望 invalidKeyword，实际 \(error)")
            }
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<MerchantRule>()).count, 0)
    }

    func testRememberRuleAdoptsLegacyNilBookIdRule() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        let legacy = MerchantRule(payeeKey: "老店咖啡", categoryId: seed.food.id, bookId: nil, kindRaw: RuleLayer.learned.rawValue)
        context.insert(legacy)
        try context.save()

        let outcome = try RuleHubStore.rememberRule(
            context: context, keyword: "老店咖啡", categoryId: seed.travel.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )
        XCTAssertFalse(outcome.isNewRule)
        XCTAssertTrue(outcome.upgradedToUserConfirmed)
        let rules = try context.fetch(FetchDescriptor<MerchantRule>())
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.bookId, book, "bookId=nil 旧规则命中后认领当前账本")
        XCTAssertEqual(rules.first?.categoryId, seed.travel.id)
    }

    func testRememberRuleSaveFalseFollowsOuterCommitAndRollback() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        // 第一次：外层失败 rollback，save:false 的规则必须一并撤销
        _ = try RuleHubStore.rememberRule(
            context: context, keyword: "回滚测试店", categoryId: seed.food.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: false
        )
        context.rollback()
        XCTAssertEqual(try context.fetch(FetchDescriptor<MerchantRule>()).count, 0, "rollback 后未提交规则不得残留")

        // 第二次：外层保存成功，规则与流水一起落盘
        _ = try RuleHubStore.rememberRule(
            context: context, keyword: "回滚测试店", categoryId: seed.travel.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: false
        )
        XCTAssertTrue(PersistenceGuard.save(context, "测试外层提交"))
        let entries = RuleHubStore.loadEntries(context: context, bookId: book)
        XCTAssertTrue(entries.contains { $0.keyword == "回滚测试店" && $0.categoryId == seed.travel.id && $0.layer == .userConfirmed })
    }

    func testPreviewImpactSeparatesAutoChangeAndLockedConflicts() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        func makeTxn(_ payee: String, cat: UUID, locked: Bool, txnBook: UUID? = nil, deleted: Bool = false) -> Txn {
            let t = Txn(bookId: txnBook ?? book, type: .expense, amountMinor: 1000, accountId: seed.account.id, categoryId: cat, payee: payee)
            t.isCategoryLocked = locked
            if deleted { t.deletedAt = Date() }
            context.insert(t)
            return t
        }

        _ = makeTxn("星河书屋", cat: seed.food.id, locked: false)          // 计入 autoWouldChange
        _ = makeTxn("星河文具", cat: seed.food.id, locked: true)           // 计入 lockedConflicts
        _ = makeTxn("星河书店", cat: seed.shop.id, locked: false)          // 已是目标分类，不计
        _ = makeTxn("完全无关店", cat: seed.food.id, locked: false)         // 不含关键词，不计
        _ = makeTxn("星河回收站", cat: seed.food.id, locked: false, deleted: true) // 已软删，不计
        _ = makeTxn("星河他账本", cat: seed.food.id, locked: false, txnBook: UUID()) // 异账本，不计
        try context.save()

        let impact = RuleHubStore.previewImpact(
            context: context, keyword: "星河", targetCategoryId: seed.shop.id, kind: .expense, bookId: book
        )
        XCTAssertEqual(impact.autoWouldChange, 1)
        XCTAssertEqual(impact.lockedConflicts, 1)
    }

    func testApplyEnabledRulesProtectsLockedReimbursableRefundAndTransfer() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        try RuleHubStore.rememberRule(
            context: context, keyword: "星河", categoryId: seed.shop.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )

        let unlocked = Txn(bookId: book, type: .expense, amountMinor: 1000, accountId: seed.account.id, categoryId: seed.food.id, payee: "星河书店")
        let locked = Txn(bookId: book, type: .expense, amountMinor: 1000, accountId: seed.account.id, categoryId: seed.food.id, payee: "星河文具")
        locked.isCategoryLocked = true
        let reimb = Txn(bookId: book, type: .expense, amountMinor: 1000, accountId: seed.account.id, categoryId: seed.food.id, payee: "星河咖啡")
        reimb.isReimbursable = true
        let refundLinked = Txn(bookId: book, type: .expense, amountMinor: 1000, accountId: seed.account.id, categoryId: seed.food.id, payee: "星河百货")
        refundLinked.refundOfTxnId = UUID()
        let transfer = Txn(bookId: book, type: .transfer, amountMinor: 1000, accountId: seed.account.id, categoryId: seed.food.id, payee: "星河转账")
        for t in [unlocked, locked, reimb, refundLinked, transfer] { context.insert(t) }
        try context.save()

        let changed = try RuleHubStore.applyEnabledRulesToUnlockedHistory(context: context, bookId: book)
        XCTAssertEqual(changed, 1)
        XCTAssertEqual(unlocked.categoryId, seed.shop.id)
        XCTAssertEqual(locked.categoryId, seed.food.id, "已锁定分类流水绝不被后台回放改动")
        XCTAssertEqual(reimb.categoryId, seed.food.id, "报销流水不被回放改动")
        XCTAssertEqual(refundLinked.categoryId, seed.food.id, "退款关联流水不被回放改动")
        XCTAssertEqual(transfer.categoryId, seed.food.id, "转账流水不被回放改动")
    }

    func testApplyEnabledRulesNeverRewritesByBuiltinAloneAndSkipsDisabled() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        // 只有内置词能识别的「星巴克咖啡」，未配置任何用户/学习规则 → applyEnabledRules 不应动它
        let builtinOnly = Txn(bookId: book, type: .expense, amountMinor: 2000, accountId: seed.account.id, categoryId: seed.travel.id, payee: "星巴克咖啡")
        context.insert(builtinOnly)
        try context.save()
        let changedBuiltin = try RuleHubStore.applyEnabledRulesToUnlockedHistory(context: context, bookId: book)
        XCTAssertEqual(changedBuiltin, 0, "批量回放只应用用户/学习规则，不用内置词库偷改历史")
        XCTAssertEqual(builtinOnly.categoryId, seed.travel.id)

        // 停用规则同样不参与回放
        let rule = MerchantRule(payeeKey: "停用回放店", categoryId: seed.shop.id, bookId: book, kindRaw: RuleLayer.userConfirmed.rawValue, isEnabled: false)
        context.insert(rule)
        let txn = Txn(bookId: book, type: .expense, amountMinor: 1500, accountId: seed.account.id, categoryId: seed.food.id, payee: "停用回放店")
        context.insert(txn)
        try context.save()
        XCTAssertEqual(try RuleHubStore.applyEnabledRulesToUnlockedHistory(context: context, bookId: book), 0)
        XCTAssertEqual(txn.categoryId, seed.food.id)
    }

    func testLoadEntriesRespectsBookCategoryBookSoftDeleteAndEnabledFlag() throws {
        let env = makeStore()
        let context = env.context
        let bookA = UUID()
        let bookB = UUID()
        let seedA = seedStoreCategories(context, bookId: bookA)
        let seedB = seedStoreCategories(context, bookId: bookB)

        let r1 = MerchantRule(payeeKey: "甲店规则", categoryId: seedA.food.id, bookId: bookA)
        let r2 = MerchantRule(payeeKey: "停用店规则", categoryId: seedA.travel.id, bookId: bookA, isEnabled: false)
        let r3 = MerchantRule(payeeKey: "乙本店规则", categoryId: seedB.food.id, bookId: bookB)
        let r4 = MerchantRule(payeeKey: "已删店规则", categoryId: seedA.food.id, bookId: bookA)
        r4.deletedAt = Date()
        let r5 = MerchantRule(payeeKey: "无本旧规则", categoryId: seedA.food.id, bookId: nil)
        // 规则标 A 账本，但目标分类属于 B 账本：跨账本分类不采纳
        let r6 = MerchantRule(payeeKey: "错本分类规则", categoryId: seedB.travel.id, bookId: bookA)
        for r in [r1, r2, r3, r4, r5, r6] { context.insert(r) }
        try context.save()

        let entries = RuleHubStore.loadEntries(context: context, bookId: bookA)
        let keywords = Set(entries.map(\.keyword))
        XCTAssertTrue(keywords.contains("甲店规则"))
        XCTAssertTrue(keywords.contains("停用店规则"), "loadEntries 返回全部未软删投影（含停用项，isEnabled=false）")
        XCTAssertTrue(keywords.contains("无本旧规则"))
        XCTAssertFalse(keywords.contains("乙本店规则"))
        XCTAssertFalse(keywords.contains("已删店规则"))
        XCTAssertFalse(keywords.contains("错本分类规则"))
        XCTAssertEqual(entries.first(where: { $0.keyword == "停用店规则" })?.isEnabled, false)

        // 用 loadEntries 结果跑中枢：停用规则不会被命中
        let pool: [Ledger.Category] = [seedA.food, seedA.travel, seedA.shop, seedA.other]
        let m = RuleEngineHub.classify(
            kind: .expense, payee: "停用店规则", text: "停用店规则咖啡",
            categories: pool, rules: entries, bookId: bookA
        )
        XCTAssertNotEqual(m.categoryId, seedA.travel.id)
        XCTAssertEqual(m.categoryId, seedA.food.id)
        XCTAssertEqual(m.categoryName, "餐饮")
    }

    // MARK: - 四、四路一致性与生产查询接线

    func testFourPathsAgreeOnUserConfirmedRule() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        seedStoreCategories(context, bookId: book)
        let cleanPool = expensePool(bookId: book)
        for cat in cleanPool { context.insert(cat) }
        let travelInPool = try XCTUnwrap(cleanPool.first { $0.name == "旅行" })
        try context.save()

        let modelRule = MerchantRule(
            payeeKey: "星河驿站", categoryId: travelInPool.id, bookId: book, kindRaw: RuleLayer.userConfirmed.rawValue
        )
        context.insert(modelRule)
        try context.save()

        let catalog = CaptureCatalog.make(
            categories: cleanPool, accounts: [], rules: [modelRule], bookId: book
        )

        // 1) 手动文字/语音（TextDraftParser.parse 与 resolveCategory）
        let textDraft = TextDraftParser(catalog: catalog, source: .text).parse("星河驿站 88 元")
        XCTAssertEqual(textDraft.categoryId, travelInPool.id)

        // 2) 截图 OCR 草稿入口
        let lines = [
            OCRLine(text: "付款成功", height: 0.03),
            OCRLine(text: "星河驿站", height: 0.04),
            OCRLine(text: "¥88.00", height: 0.08)
        ]
        let ocrDraft = ScreenshotImportService.makeCaptureDraft(from: lines, catalog: catalog)
        XCTAssertEqual(ocrDraft.categoryId, travelInPool.id)

        // 3) 文件导入（带规则的 CategoryMatcher.matchWithRules）
        let importMatch = CategoryMatcher.matchWithRules(
            name: "餐饮美食", kind: .expense, categories: cleanPool,
            detail: "星河驿站 消费", rules: catalog.ruleHubEntries, bookId: book
        )
        XCTAssertEqual(importMatch.categoryId, travelInPool.id)
        XCTAssertEqual(importMatch.layer, .userConfirmed)

        // 4) 生产持久化查询 loadEntries → RuleEngineHub.classify（语音解析/后台共用）
        let loaded = RuleHubStore.loadEntries(context: context, bookId: book)
        let hubMatch = RuleEngineHub.classify(
            kind: .expense, payee: "星河驿站", text: "星河驿站",
            categories: cleanPool, rules: loaded, bookId: book
        )
        XCTAssertEqual(hubMatch.categoryId, travelInPool.id)

        // 5) MerchantRuleEngine 同步命中
        let legacyEngineHit = MerchantRuleEngine.match(
            payee: "星河驿站",
            rules: [MerchantRuleEngine.Rule(key: "星河驿站", categoryID: travelInPool.id, priority: 0, isDisabled: false)]
        )
        XCTAssertEqual(legacyEngineHit?.categoryID, travelInPool.id)
    }

    func testFourPathsAgreeOnBuiltinV14TargetsWithoutRules() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let catalog = CaptureCatalog.make(categories: pool, accounts: [], rules: [], bookId: book)

        let cases: [(input: String, expected: String)] = [
            ("地铁 4 元", "交通出行"),
            ("加油 200 元", "养车用车"),
            ("充话费 50 元", "话费"),
            ("安装宽带 300 元", "宽带网络")
        ]
        for item in cases {
            let textId = TextDraftParser.resolveCategory(
                text: item.input, type: .expense, payee: nil, catalog: catalog, fallbackId: nil
            ).id
            let importMatched = CategoryMatcher.match(
                name: item.input, kind: .expense, categories: pool, detail: item.input
            )
            let importHub = CategoryMatcher.matchWithRules(
                name: item.input, kind: .expense, categories: pool, detail: item.input
            )
            XCTAssertEqual(textId, cid(item.expected, in: pool), "文字解析：\(item.input)")
            XCTAssertEqual(importMatched?.id, cid(item.expected, in: pool), "导入薄壳：\(item.input)")
            XCTAssertEqual(importHub.categoryId, cid(item.expected, in: pool), "导入中枢：\(item.input)")
            XCTAssertEqual(importMatched?.id, textId, "四路内置分类结果一致：\(item.input)")
        }
    }

    func testMerchantRuleEngineCrossLayerShortBeatsLong() {
        let carId = UUID()
        let foodId = UUID()
        let shortUser = MerchantRuleEngine.Rule(
            key: "加油", categoryID: carId, priority: 0, isDisabled: false,
            layerRaw: RuleLayer.userConfirmed.rawValue
        )
        let longLearned = MerchantRuleEngine.Rule(
            key: "加油站便利店", categoryID: foodId, priority: 999, isDisabled: false,
            layerRaw: RuleLayer.learned.rawValue
        )
        let hit = MerchantRuleEngine.match(payee: "加油站便利店", rules: [longLearned, shortUser])
        XCTAssertEqual(hit?.categoryID, carId, "跨层不再用字数*100+priority 混池，短用户词压过长学习词")

        // 同层仍比词长：默认 layerRaw 兼容旧构造
        let s1 = MerchantRuleEngine.Rule(key: "加油", categoryID: carId, priority: 80, isDisabled: false)
        let s2 = MerchantRuleEngine.Rule(key: "加油站便利", categoryID: foodId, priority: 1, isDisabled: false)
        XCTAssertEqual(MerchantRuleEngine.match(payee: "加油站便利店", rules: [s1, s2])?.categoryID, foodId)

        // 同层同词长比 priority
        let p1 = MerchantRuleEngine.Rule(key: "加油", categoryID: carId, priority: 10, isDisabled: false)
        let p2 = MerchantRuleEngine.Rule(key: "油站", categoryID: foodId, priority: 20, isDisabled: false)
        XCTAssertEqual(MerchantRuleEngine.match(payee: "加油站", rules: [p1, p2])?.categoryID, foodId)
    }

    func testMerchantRuleEngineContainsKeywordNormalizesWidthAndCase() {
        XCTAssertTrue(MerchantRuleEngine.containsKeyword("ＡＰＩ", in: "DeepSeek API 充值"))
        XCTAssertTrue(MerchantRuleEngine.containsKeyword("tax", in: "PAY TAX NOW"))
        XCTAssertFalse(MerchantRuleEngine.containsKeyword("tax", in: "taxi"))
        XCTAssertTrue(MerchantRuleEngine.containsKeyword("咖啡", in: "星河咖啡馆"))
        XCTAssertFalse(MerchantRuleEngine.containsKeyword("", in: "任意文本"))
    }

    func testCaptureCatalogMerchantRulesCompatibilityAndDisabledFiltering() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let travelId = cid("旅行", in: pool)
        let shopId = cid("购物", in: pool)

        let enabled = MerchantRule(
            payeeKey: "兼容老店", categoryId: travelId, bookId: book, kindRaw: RuleLayer.learned.rawValue
        )
        let disabled = MerchantRule(
            payeeKey: "停用老店", categoryId: travelId, bookId: book, kindRaw: RuleLayer.userConfirmed.rawValue, isEnabled: false
        )
        let foreign = MerchantRule(
            payeeKey: "异本老店", categoryId: travelId, bookId: UUID(), kindRaw: RuleLayer.userConfirmed.rawValue
        )
        var catalog = CaptureCatalog.make(
            categories: pool, accounts: [], rules: [enabled, disabled, foreign], bookId: book
        )

        XCTAssertEqual(catalog.merchantRules["兼容老店"], travelId)
        XCTAssertNil(catalog.merchantRules["停用老店"], "停用规则不进旧精确字典")
        XCTAssertNil(catalog.merchantRules["异本老店"])
        XCTAssertEqual(catalog.ruleHubEntries.count, 2, "ruleHubEntries 保留停用标记由中枢过滤，异本规则被过滤")

        // 停用规则在 resolveCategory 中不生效
        let disabledRes = TextDraftParser.resolveCategory(
            text: "停用老店购物", type: .expense, payee: "停用老店", catalog: catalog, fallbackId: nil
        )
        XCTAssertNotEqual(disabledRes.id, travelId)

        // 旧测试直接写 merchantRules 字典仍命中（兼容字段保留）
        catalog.merchantRules["兼容字典商户"] = shopId
        let dictRes = TextDraftParser.resolveCategory(
            text: "随便买点东西", type: .expense, payee: "兼容字典商户", catalog: catalog, fallbackId: nil
        )
        XCTAssertEqual(dictRes.id, shopId)
        XCTAssertGreaterThanOrEqual(dictRes.confidence, 0.9)
    }

    func testTextDraftParserFallbackLastCategoryThenOther() {
        let book = UUID()
        let pool = expensePool(bookId: book)
        let travelId = cid("旅行", in: pool)
        let otherId = cid("其他", in: pool)
        var catalog = CaptureCatalog.make(categories: pool, accounts: [], rules: [], bookId: book)
        catalog.lastCategoryId = travelId

        let withFallback = TextDraftParser.resolveCategory(
            text: "今天随便花了 20", type: .expense, payee: nil, catalog: catalog, fallbackId: travelId
        )
        XCTAssertEqual(withFallback.id, travelId, "内置层未命中具体词时优先沿用上次分类")
        XCTAssertEqual(withFallback.confidence, 0.5)

        let noFallback = TextDraftParser.resolveCategory(
            text: "今天随便花了 20", type: .expense, payee: nil, catalog: catalog, fallbackId: nil
        )
        XCTAssertEqual(noFallback.id, otherId)
        XCTAssertLessThan(noFallback.confidence, 0.5)
    }

    func testEndToEndRememberPreviewApplyNeverTouchesLockedHistory() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        let locked = Txn(bookId: book, type: .expense, amountMinor: 2200, accountId: seed.account.id, categoryId: seed.food.id, payee: "蓝湾餐吧")
        locked.isCategoryLocked = true
        let unlocked = Txn(bookId: book, type: .expense, amountMinor: 3300, accountId: seed.account.id, categoryId: seed.food.id, payee: "蓝湾咖啡")
        context.insert(locked)
        context.insert(unlocked)
        try context.save()

        let impact = RuleHubStore.previewImpact(
            context: context, keyword: "蓝湾", targetCategoryId: seed.shop.id, kind: .expense, bookId: book
        )
        XCTAssertEqual(impact.autoWouldChange, 1)
        XCTAssertEqual(impact.lockedConflicts, 1)

        // 只记规则：绝不后台自动改任何历史流水
        _ = try RuleHubStore.rememberRule(
            context: context, keyword: "蓝湾", categoryId: seed.shop.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )
        XCTAssertEqual(locked.categoryId, seed.food.id)
        XCTAssertEqual(unlocked.categoryId, seed.food.id, "rememberRule 本身绝不回改历史流水")

        // 用户在规则页显式确认应用后：只改未锁定流水
        let changed = try RuleHubStore.applyEnabledRulesToUnlockedHistory(context: context, bookId: book)
        XCTAssertEqual(changed, 1)
        XCTAssertEqual(unlocked.categoryId, seed.shop.id)
        XCTAssertEqual(locked.categoryId, seed.food.id)
    }

    func testSoftDeleteAndRelearnRuleLifecycle() throws {
        let env = makeStore()
        let context = env.context
        let book = UUID()
        let seed = seedStoreCategories(context, bookId: book)

        _ = try RuleHubStore.rememberRule(
            context: context, keyword: "长青书店", categoryId: seed.travel.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )
        let firstRule = try XCTUnwrap(try context.fetch(FetchDescriptor<MerchantRule>()).first)

        // 软删：loadEntries 不再返回，中枢不再命中
        firstRule.deletedAt = Date()
        XCTAssertTrue(PersistenceGuard.save(context, "测试软删规则"))
        XCTAssertTrue(RuleHubStore.loadEntries(context: context, bookId: book).isEmpty)

        // 重新学习同关键词：不复用已软删行，新建干净活跃规则
        _ = try RuleHubStore.rememberRule(
            context: context, keyword: "长青书店", categoryId: seed.shop.id,
            kind: .expense, bookId: book, asUserConfirmed: true, save: true
        )
        let active = try context.fetch(FetchDescriptor<MerchantRule>()).filter { $0.deletedAt == nil }
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active.first?.categoryId, seed.shop.id)

        // 开关切回启用状态后重新参与匹配
        let pool: [Ledger.Category] = [seed.food, seed.travel, seed.shop, seed.other]
        let entries = RuleHubStore.loadEntries(context: context, bookId: book)
        let m = RuleEngineHub.classify(
            kind: .expense, payee: "长青书店", text: "长青书店",
            categories: pool, rules: entries, bookId: book
        )
        XCTAssertEqual(m.layer, .userConfirmed)
        XCTAssertEqual(m.categoryId, seed.shop.id)
    }

    func testReclassifierProtectsLockedReimbursableClaimAndRefundTxns() {
        let book = UUID()
        let baseDate = Date()
        func makeOcrTxn(payee: String) -> Txn {
            let t = Txn(
                bookId: book, type: .expense, amountMinor: 2000, accountId: UUID(),
                occurredAt: baseDate, categoryId: nil, payee: payee, source: .ocr
            )
            // 让 createdAt / updatedAt 固定同一时刻，排除「编辑时间晚于创建时间」干扰
            t.createdAt = baseDate
            t.updatedAt = baseDate
            return t
        }

        let cleanAuto = makeOcrTxn(payee: "星巴克咖啡")
        let locked = makeOcrTxn(payee: "星巴克甄选")
        locked.isCategoryLocked = true
        let reimb = makeOcrTxn(payee: "星巴克门店")
        reimb.isReimbursable = true
        let claimed = makeOcrTxn(payee: "星巴克外送")
        claimed.claimId = UUID()
        let refundLinked = makeOcrTxn(payee: "星巴克专星送")
        refundLinked.refundOfTxnId = UUID()

        let all = [cleanAuto, locked, reimb, claimed, refundLinked]
        XCTAssertFalse(MerchantRuleReclassifier.isUserConfirmed(cleanAuto))
        for protected in [locked, reimb, claimed, refundLinked] {
            XCTAssertTrue(MerchantRuleReclassifier.isUserConfirmed(protected), "受保护流水必须视为不可改")
        }
        let target = UUID()
        let planned = MerchantRuleReclassifier.plan(txns: all, ruleKey: "星巴克", categoryID: target)
        XCTAssertEqual(planned, [cleanAuto.id], "重分类计划只动干净的自动 OCR 流水，锁定/报销/退款一律不碰")
    }
}
