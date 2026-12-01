import Foundation

/// 把导入数据里的分类名映射到本地已有分类。
/// 目的：外部账单的分类叫法五花八门（「美食」「App 订阅」「电费」），
/// 直接建新分类会让分类表越滚越乱，应该落到已有的宽口径一级分类上。
/// v10：目标名必须与 `SeedData.expenseCategories` / `incomeCategories` 完全一致（22 + 10）。
enum CategoryMatcher {
    private struct Rule {
        let keywords: [String]
        let target: String
    }

    /// 支出侧关键词 → 目标一级分类。
    /// 顺序不影响结果（取最长命中），但同长度时先遍历到的胜出，所以「手机费」必须比「手机」长。
    private static let expenseRules: [Rule] = [
        Rule(keywords: ["餐饮", "美食", "外卖", "快餐", "咖啡", "奶茶", "零食", "正餐", "早餐", "午餐", "晚餐", "夜宵", "烟酒", "食品", "烧烤", "火锅"], target: "餐饮"),
        Rule(keywords: ["日用", "生活用品", "超市", "便利店", "清洁", "纸品", "洗护", "买菜", "生鲜", "水果", "菜市场", "农贸", "百货"], target: "日用"),
        Rule(keywords: ["交通", "地铁", "公交", "停车", "过路", "高速", "ETC", "高铁", "火车", "滴滴", "打车", "网约车", "出租", "加油", "充电", "油费", "洗车", "保养", "爱车养车"], target: "交通"),
        Rule(keywords: ["居住", "房租", "租金", "物业", "房贷", "水电", "电费", "水费", "燃气", "暖气", "取暖"], target: "居住"),
        Rule(keywords: ["通讯", "话费", "流量", "手机费", "宽带", "充值缴费", "电信", "移动", "联通"], target: "通讯"),
        Rule(keywords: ["购物", "服饰", "衣服", "美妆", "化妆", "护肤", "电商", "淘宝", "天猫", "京东", "拼多多", "商城"], target: "购物"),
        Rule(keywords: ["娱乐", "电影", "影院", "游戏", "演出", "KTV", "酒吧", "文化休闲", "桌游", "剧本杀"], target: "娱乐"),
        Rule(keywords: ["医疗", "药品", "体检", "医院", "挂号", "看病", "牙科", "诊所", "药房", "医疗健康"], target: "医疗"),
        Rule(keywords: ["教育", "读书", "书籍", "课程", "培训", "学费", "考试", "文具", "网课"], target: "教育"),
        Rule(keywords: ["人情", "礼金", "送礼", "婚礼", "份子", "随礼"], target: "人情往来"),
        Rule(keywords: ["旅行", "旅游", "住宿", "酒店", "民宿", "景点", "门票", "机票"], target: "旅行"),
        Rule(keywords: ["数码", "电脑", "笔记本", "平板", "相机", "耳机", "显示器", "数码电器", "电子"], target: "数码"),
        Rule(keywords: ["宠物", "猫粮", "狗粮", "宠物医院"], target: "宠物"),
        Rule(keywords: ["母婴", "奶粉", "尿布", "尿不湿", "婴儿", "宝宝"], target: "母婴"),
        Rule(keywords: ["保险", "保费"], target: "保险"),
        Rule(keywords: ["金融", "利息", "手续费", "年费", "提现费", "税费", "个税", "税", "罚款", "滞纳金", "罚息"], target: "金融"),
        Rule(keywords: ["理发", "美发", "洗衣", "洗鞋", "家政", "保洁", "钟点工", "快递", "顺丰", "菜鸟", "生活服务", "商业服务"], target: "生活服务"),
        Rule(keywords: ["装修", "建材", "家具", "家电", "家居", "窗帘", "维修", "换锁", "居家维修"], target: "装修家居"),
        Rule(keywords: ["健身", "运动", "瑜伽", "游泳", "球场", "羽毛球", "篮球"], target: "运动健身"),
        Rule(keywords: ["报销", "差额"], target: "报销"),
        Rule(keywords: ["转账", "还款", "信用还款", "信用卡还款", "花呗", "分付", "提现", "投资", "理财", "余额宝", "基金", "股票", "账户存取", "信用借还"], target: "转账")
    ]

    /// 收入侧关键词 → 目标收入分类
    private static let incomeRules: [Rule] = [
        Rule(keywords: ["工资", "薪", "薪水", "月薪"], target: "工资"),
        Rule(keywords: ["奖金", "年终", "绩效", "提成"], target: "奖金"),
        Rule(keywords: ["兼职", "外快", "副业"], target: "兼职"),
        Rule(keywords: ["投资", "理财", "利息", "分红", "基金", "股票", "收益"], target: "投资收益"),
        Rule(keywords: ["报销"], target: "报销收入"),
        Rule(keywords: ["退款", "退回", "退货"], target: "退款"),
        Rule(keywords: ["房租", "租金收入"], target: "租金收入"),
        Rule(keywords: ["红包", "压岁", "礼金"], target: "红包收入"),
        Rule(keywords: ["转账", "转入", "收款"], target: "转账收入")
    ]

    /// 返回能落到的已有分类；支出匹配不上返回「其他」，收入匹配不上返回「其他收入」。
    static func match(name: String, kind: CategoryKind, categories: [Category]) -> Category? {
        let pool = categories.filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == kind }
        guard !pool.isEmpty else { return nil }

        let trimmed = name.trimmingCharacters(in: .whitespaces)

        // 1. 完全同名
        if let exact = pool.first(where: { $0.name == trimmed }) {
            return exact
        }

        // 2. 关键词包含匹配（取最长命中，避免「宠物医院」被「医院」抢走又不像宠物）
        let rules = kind == .income ? incomeRules : expenseRules
        var best: (target: String, length: Int)?
        for rule in rules {
            for keyword in rule.keywords where trimmed.contains(keyword) {
                if best == nil || keyword.count > best!.length {
                    best = (rule.target, keyword.count)
                }
            }
        }
        if let best, let matched = pool.first(where: { $0.name == best.target }) {
            return matched
        }

        // 3. 兜底：支出「其他」/ 收入「其他收入」
        let fallback = kind == .income ? "其他收入" : "其他"
        return pool.first(where: { $0.name == fallback }) ?? pool.first(where: { $0.name == "其他" })
    }
}
