import XCTest
@testable import Ledger

final class CategoryMatcherTests: XCTestCase {
    private let bookId = UUID()

    /// v14 的 30 个支出一级（含交通出行/养车用车、话费/宽带网络、美妆护肤、家用电器、烟酒；不含报销与转账）。
    private static let v14ExpenseNames = [
        "餐饮", "烟酒", "日用", "服饰鞋包", "美妆护肤", "数码", "家用电器", "购物",
        "交通出行", "养车用车", "居住", "水费", "电费", "燃气费", "话费", "宽带网络",
        "软件订阅", "医疗", "娱乐", "运动", "旅行", "教育", "人情往来", "生活服务",
        "保险", "金融", "闲置", "宠物", "母婴", "其他"
    ]

    /// v14 的 11 个收入一级。
    private static let v14IncomeNames = [
        "工资", "奖金", "兼职", "投资收益", "报销收入", "退款",
        "租金收入", "红包收入", "转账收入", "闲置收入", "其他收入"
    ]

    private func categories() -> [Ledger.Category] {
        Self.v14ExpenseNames.map { Ledger.Category(bookId: bookId, name: $0, kind: .expense) }
    }

    private func incomeCategories() -> [Ledger.Category] {
        Self.v14IncomeNames.map { Ledger.Category(bookId: bookId, name: $0, kind: .income) }
    }

    func testExactNameWins() {
        let pool = categories()
        let matched = CategoryMatcher.match(name: "交通出行", kind: .expense, categories: pool)
        XCTAssertEqual(matched?.name, "交通出行")
        XCTAssertEqual(CategoryMatcher.match(name: "餐饮", kind: .expense, categories: pool)?.name, "餐饮")
    }

    func testKeywordMapping() {
        let pool = categories()
        XCTAssertEqual(CategoryMatcher.match(name: "咖啡奶茶", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "电费", kind: .expense, categories: pool)?.name, "电费")
        XCTAssertEqual(CategoryMatcher.match(name: "网约车", kind: .expense, categories: pool)?.name, "交通出行")
        XCTAssertEqual(CategoryMatcher.match(name: "理发", kind: .expense, categories: pool)?.name, "生活服务")
        XCTAssertEqual(CategoryMatcher.match(name: "提现手续费", kind: .expense, categories: pool)?.name, "金融")
        XCTAssertEqual(CategoryMatcher.match(name: "手机费", kind: .expense, categories: pool)?.name, "话费")
        XCTAssertEqual(CategoryMatcher.match(name: "盒马超市", kind: .expense, categories: pool)?.name, "日用")
        // 真实账单校准：细分词优先落到对应一级
        XCTAssertEqual(CategoryMatcher.match(name: "Type-C 充电器", kind: .expense, categories: pool)?.name, "数码")
        XCTAssertEqual(CategoryMatcher.match(name: "iPhone 手机壳 贴膜", kind: .expense, categories: pool)?.name, "数码")
        XCTAssertEqual(CategoryMatcher.match(name: "DeepSeek API 充值", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "自签证书续期", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "水费自动缴费", kind: .expense, categories: pool)?.name, "水费")
        XCTAssertEqual(CategoryMatcher.match(name: "手枪腿", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "闲鱼分账", kind: .expense, categories: pool)?.name, "闲置")
        // v14 拆分校准
        XCTAssertEqual(CategoryMatcher.match(name: "买菜", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "运动鞋", kind: .expense, categories: pool)?.name, "服饰鞋包")
        XCTAssertEqual(CategoryMatcher.match(name: "健身房", kind: .expense, categories: pool)?.name, "运动")
        XCTAssertEqual(CategoryMatcher.match(name: "电影票", kind: .expense, categories: pool)?.name, "娱乐")
        XCTAssertEqual(CategoryMatcher.match(name: "天然气", kind: .expense, categories: pool)?.name, "燃气费")
    }

    /// 支付宝/银行的粗分类（商业服务 / 充值缴费 / 消费 / 其他）必须让位给明细里的真实线索。
    func testDetailTextWinsOverCoarseCategoryHint() {
        let pool = categories()
        let cases: [(hint: String, detail: String, expected: String)] = [
            ("商业服务", "杭州深度求索 DeepSeek-API服务", "软件订阅"),
            ("充值缴费", "南昌水业 水费自动缴费-示例小区", "水费"),
            ("充值缴费", "国网汇通金财 网上国网", "电费"),
            ("其他", "示例用户 闲鱼序列号验机报告订单", "闲置"),
            ("消费", "示例平台支付-示例服饰 ****0000/***服饰", "服饰鞋包"),
            ("消费", "示例平台支付-示例生鲜专营店 ****0000/***营店", "餐饮"),
            ("消费", "抖音支付-抖音生活服务/所见所得-示例区示例餐饮店", "餐饮"),
            ("消费", "拼多多-示例饰品小店 ****0000/***店", "购物"),
            // 停车过路费（「速通」）在 v14 归养车用车，不再混进公共交通出行
            ("缴费", "财付通-微信支付-示例速通科技有限公司", "养车用车"),
            ("消费", "示例平台支付-示例数码配件 ****0000/***配件", "数码"),
            ("消费", "示例酒店管理有限公司", "旅行")
        ]
        for item in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: item.hint, kind: .expense, categories: pool, detail: item.detail)?.name,
                item.expected,
                "「\(item.hint)」+「\(item.detail)」应该落到「\(item.expected)」"
            )
        }
    }

    /// 支付宝自带分类落到 v14 一级；互转/理财类不是消费，落「其他」（由导入互转开关处理）。
    func testAlipayCategoryNamesMapToPrimary() {
        let pool = categories()
        let cases: [(String, String)] = [
            ("餐饮美食", "餐饮"),
            ("日用百货", "日用"),
            ("数码电器", "数码"),
            ("爱车养车", "养车用车"),
            ("充值缴费", "话费"),
            ("文化休闲", "娱乐"),
            ("医疗健康", "医疗"),
            ("服饰装扮", "服饰鞋包"),
            ("商业服务", "生活服务"),
            // 投资理财 / 信用借还 / 账户存取属互转或理财非消费，中枢内置消费词库不硬归消费类，落「其他」由导入互转管线处理
            ("投资理财", "其他"),
            ("信用借还", "其他"),
            ("账户存取", "其他"),
            ("其他", "其他")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: input, kind: .expense, categories: pool)?.name,
                expected,
                "「\(input)」应该落到「\(expected)」"
            )
        }
    }

    /// 合成商户名口语写法映射验证。
    func testRealMerchantNamesFromStatements() {
        let pool = categories()
        let cases: [(String, String)] = [
            ("惜食魔法袋 新力有家(示例店)魔法袋", "餐饮"),
            ("煌上煌 C00000-直属示例店", "餐饮"),
            ("示例猪脚饭（示例路店）", "餐饮"),
            ("示例区示例牛肉汤店（个体工商户）", "餐饮"),
            ("鸡柳鸡排-示例热卤", "餐饮"),
            ("示例花园停车场-赣A00000", "养车用车"),
            ("示例市政停车管理有限公司 临时占道-消费", "养车用车"),
            ("示例复印室 收款方备注:二维码收款", "生活服务"),
            ("示例物流科技有限公司 闲鱼寄件-寄件费", "生活服务"),
            ("益丰大药房", "医疗"),
            ("中国电信 预存款（不可电话代扣）", "话费"),
            ("面膜", "美妆护肤")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: input, kind: .expense, categories: pool)?.name,
                expected,
                "「\(input)」应该落到「\(expected)」"
            )
        }
    }

    /// 卖出旧手机应该进「闲置收入」，而不是「转账收入」。
    func testSoldPhoneGoesToIdleIncome() {
        let pool = [
            Ledger.Category(bookId: bookId, name: "转账收入", kind: .income),
            Ledger.Category(bookId: bookId, name: "闲置收入", kind: .income),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        XCTAssertEqual(CategoryMatcher.match(name: "红米 Redmi 14C 黑色 4G + 64G", kind: .income, categories: pool)?.name, "闲置收入")
        XCTAssertEqual(CategoryMatcher.match(name: "iPhone 17 Pro Max 512G 国行 银色", kind: .income, categories: pool)?.name, "闲置收入")
        XCTAssertEqual(CategoryMatcher.match(name: "闲鱼转账", kind: .income, categories: pool)?.name, "闲置收入")
    }

    func testUnknownFallsBackToOther() {
        let pool = categories()
        let matched = CategoryMatcher.match(name: "某个不存在的分类", kind: .expense, categories: pool)
        XCTAssertEqual(matched?.name, "其他")
    }

    func testIncomeMapping() {
        let pool = incomeCategories()
        XCTAssertEqual(CategoryMatcher.match(name: "月薪", kind: .income, categories: pool)?.name, "工资")
        XCTAssertEqual(CategoryMatcher.match(name: "年终奖", kind: .income, categories: pool)?.name, "奖金")
        XCTAssertEqual(CategoryMatcher.match(name: "余额宝收益", kind: .income, categories: pool)?.name, "投资收益")
        XCTAssertEqual(CategoryMatcher.match(name: "不认识", kind: .income, categories: pool)?.name, "其他收入")
    }

    func testDoesNotCrossKind() {
        let pool = [
            Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        // 支出名不能匹配到收入分类
        let matched = CategoryMatcher.match(name: "餐饮", kind: .income, categories: pool)
        XCTAssertEqual(matched?.name, "其他收入")
    }

    // MARK: - v14 词库清洗回归

    /// 原 20 个中文单字裸词不再出现在中枢词表里，也不再被单字子串误伤。
    func testCleanedSingleCharacterKeywordsDoNotBareMatch() {
        let pool = categories()
        let removed = ["饭", "面", "汤", "粥", "粉", "饼", "烤", "鸡", "鸭", "鱼", "肉", "卤", "串", "裤", "鞋", "靴", "帽", "裙", "税", "薪"]
        let audit = RuleEngineHub.allBuiltinKeywordsForAudit()
        for single in removed {
            XCTAssertFalse(audit.contains(single), "内置词库不应再含单字裸词「\(single)」")
        }
        XCTAssertTrue(audit.allSatisfy { $0.trimmingCharacters(in: .whitespaces).count >= 2 }, "内置词库不得有长度 < 2 的词")

        // 含「面」的「水面」「税号」「围裙架」不应仅凭单字被抢走，落兜底「其他」
        XCTAssertEqual(CategoryMatcher.match(name: "水面", kind: .expense, categories: pool)?.name, "其他")
        XCTAssertEqual(CategoryMatcher.match(name: "税号", kind: .expense, categories: pool)?.name, "其他")
        XCTAssertEqual(CategoryMatcher.match(name: "围裙架", kind: .expense, categories: pool)?.name, "其他")
        // 多字词仍正常命中（「面膜」在美妆护肤词库）
        XCTAssertEqual(CategoryMatcher.match(name: "面膜", kind: .expense, categories: pool)?.name, "美妆护肤")
    }

    /// 英文统一小写并带 ASCII 词边界：子串藏在大单词里不命中，整词命中。
    func testEnglishLowercaseAndWordBoundary() {
        let pool = categories()
        XCTAssertEqual(CategoryMatcher.match(name: "netflix", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "STEAM", kind: .expense, categories: pool)?.name, "娱乐")
        // 「rapid」中间含子串「api」，但前后都是 ASCII 字母，不能误判为 API 订阅
        XCTAssertEqual(CategoryMatcher.match(name: "rapid", kind: .expense, categories: pool)?.name, "其他")
        XCTAssertEqual(CategoryMatcher.match(name: "OpenAI API", kind: .expense, categories: pool)?.name, "软件订阅")
    }

    /// 全角 ASCII 字母与数字统一归一半角后再匹配。
    func testFullWidthAlphanumericNormalized() {
        let pool = categories()
        XCTAssertEqual(CategoryMatcher.match(name: "Ｎｅｔｆｌｉｘ", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "Ｓｔｅａｍ", kind: .expense, categories: pool)?.name, "娱乐")
        XCTAssertEqual(RuleEngineHub.normalizeText("ＡＢＣ　１２３"), "abc 123")
    }

    /// 通讯拆分为话费（手机话费/流量月租）与宽带网络（家庭宽带/光纤）。
    func testTelecomSplitIntoPhoneAndBroadband() {
        let pool = categories()
        XCTAssertEqual(CategoryMatcher.match(name: "手机话费充值", kind: .expense, categories: pool)?.name, "话费")
        XCTAssertEqual(CategoryMatcher.match(name: "流量包", kind: .expense, categories: pool)?.name, "话费")
        XCTAssertEqual(CategoryMatcher.match(name: "家庭宽带包年", kind: .expense, categories: pool)?.name, "宽带网络")
        XCTAssertEqual(CategoryMatcher.match(name: "光纤安装", kind: .expense, categories: pool)?.name, "宽带网络")
    }

    /// 带规则的完整入口：用户确认层压过内置词库，停用后不生效退回内置。
    func testMatchWithRulesHonorsUserLayerAndDisabledFlag() {
        let pool = categories()
        guard let travel = pool.first(where: { $0.name == "旅行" }) else {
            return XCTFail("测试池缺少旅行分类")
        }
        let userRule = RuleHubEntry(keyword: "某咖啡", categoryId: travel.id, layer: .userConfirmed)
        let hit = CategoryMatcher.matchWithRules(
            name: "餐饮美食", kind: .expense, categories: pool, detail: "某咖啡拿铁", rules: [userRule]
        )
        XCTAssertEqual(hit.categoryId, travel.id)
        XCTAssertEqual(hit.layer, .userConfirmed)

        var disabled = userRule
        disabled.isEnabled = false
        let fallback = CategoryMatcher.matchWithRules(
            name: "餐饮美食", kind: .expense, categories: pool, detail: "某咖啡拿铁", rules: [disabled]
        )
        XCTAssertEqual(fallback.categoryName, "餐饮")
        XCTAssertEqual(fallback.layer, .builtin)
    }
}
