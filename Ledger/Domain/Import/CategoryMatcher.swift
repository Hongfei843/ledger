import Foundation

/// 把导入数据里的分类名映射到本地已有分类。
/// 目的：外部账单的分类叫法五花八门（「美食」「App 订阅」「电费」），
/// 直接建新分类会让分类表越滚越乱，应该落到已有的宽口径一级分类上。
/// v13：目标名必须与 `SeedData.expenseCategories` / `incomeCategories` 完全一致（27 + 11）。
/// 2026-12-24 v13：水电燃气拆为 水费/电费/燃气费，休闲娱乐拆为 娱乐/运动，买菜并入 餐饮，日用买菜→日用，服饰美容→服饰鞋包。
///
/// 2026-12-23 起支持 `detail`（交易对方 / 商品说明 / 银行附言）：
/// 支付宝的「商业服务 / 充值缴费 / 其他」和银行流水的「消费 / 缴费」太粗，
/// 光看分类名会把 DeepSeek API 归到生活服务、把水费归到通讯、把闲鱼验机归到其他。
/// 规则：先看明细里的关键词（最长命中），再看分类名本身；平台前缀（「XX支付-」等）先剥掉，
/// 这样「某平台支付-示例服饰」按「服饰」归类，而不是被平台名整包吞进购物。
enum CategoryMatcher {
    private struct Rule {
        let keywords: [String]
        let target: String
    }

    /// 支出侧关键词 → 目标一级分类。
    /// 顺序只在「关键词等长」时决定胜负：所以 餐饮 要在 购物 前（抖音生活服务/餐饮店）、
    /// 生活服务 要在 闲置 前（闲鱼寄件算快递费）、转账 要在 购物 前（京东白条是还款不是买手机）。
    private static let expenseRules: [Rule] = [
        // 买菜 / 生鲜按用户口径归入 餐饮（自己做饭的食材）；超市 / 便利店仍归 日用
        Rule(keywords: ["餐饮", "美食", "外卖", "快餐", "咖啡", "奶茶", "零食", "正餐", "早餐", "午餐", "晚餐", "夜宵", "烟酒", "食品", "烧烤", "火锅", "手枪腿", "鸡腿", "炸鸡", "汉堡", "面包", "蛋糕", "饭", "面", "粉", "汤", "粥", "饼", "烤", "鸡", "鸭", "鱼", "肉", "卤", "寿司", "披萨", "米线", "饺子", "包子", "馒头", "麻辣", "串", "魔法袋", "煌上煌", "猪脚饭", "牛肉汤", "绝味", "鸡排", "鸡柳", "热卤", "食府", "饭馆", "米粉", "馄饨", "粥铺", "速食", "懒人菜", "黑色经典", "臭豆腐", "买菜", "菜市场", "生鲜", "水果", "菜篮子", "农贸", "鲜生"], target: "餐饮"),
        Rule(keywords: ["日用", "生活用品", "超市", "便利店", "清洁", "纸品", "洗护", "百货", "盒马", "沃尔玛", "永辉", "购物广场", "五金"], target: "日用"),
        Rule(keywords: ["服饰", "衣服", "上衣", "裤", "T恤", "鞋", "靴", "帽", "裙", "箱包", "美妆", "化妆", "护肤", "面膜", "香水", "口红"], target: "服饰鞋包"),
        // 数码放在交通之前：「充电器」「充电宝」不能被「充电」抢走
        Rule(keywords: ["数码", "电脑", "笔记本", "平板", "相机", "耳机", "显示器", "数码电器", "电子", "充电器", "充电头", "充电宝", "数据线", "手机壳", "贴膜", "钢化膜", "保护套", "手机支架", "手机", "键盘", "鼠标", "硬盘", "路由器"], target: "数码"),
        Rule(keywords: ["订阅", "会员", "爱奇艺", "腾讯视频", "优酷", "Netflix", "网飞", "Spotify", "DeepSeek", "deepseek", "API", "api", "自签", "证书", "描述文件", "云服务", "服务器", "域名", "VPS", "ChatGPT", "Claude", "豆包", "iCloud", "App Store"], target: "软件订阅"),
        Rule(keywords: ["交通", "地铁", "公交", "停车", "过路", "高速", "速通", "ETC", "高铁", "火车", "滴滴", "打车", "网约车", "出租", "加油", "充电桩", "油费", "洗车", "保养", "爱车养车", "汽车", "玻璃水", "油膜", "停车场", "占道"], target: "交通"),
        // 水 / 电 / 燃气拆开：用量趋势要看，不再并进居住
        Rule(keywords: ["水费", "自来水", "水业", "供水"], target: "水费"),
        Rule(keywords: ["电费", "国家电网", "国网", "网上国网", "电网"], target: "电费"),
        Rule(keywords: ["燃气费", "燃气", "天然气", "煤气"], target: "燃气费"),
        Rule(keywords: ["居住", "房租", "租金", "物业", "房贷", "装修", "建材", "家具", "家电", "家居", "窗帘", "维修", "换锁", "居家维修", "暖气", "取暖"], target: "居住"),
        Rule(keywords: ["通讯", "话费", "流量", "手机费", "宽带", "充值缴费", "预存款", "电信", "移动", "联通", "物联", "流量卡", "三网"], target: "通讯"),
        Rule(keywords: ["医疗", "药品", "体检", "医院", "挂号", "看病", "牙科", "诊所", "药房", "药店", "大药房", "大参林", "医疗健康"], target: "医疗"),
        Rule(keywords: ["教育", "读书", "书籍", "课程", "培训", "学费", "考试", "文具", "网课", "图书"], target: "教育"),
        // 娱乐与运动拆开。两边都不放裸「运动」：避免「运动鞋」被运动抢走（鞋归服饰鞋包）。
        Rule(keywords: ["娱乐", "休闲娱乐", "休闲", "文化休闲", "电影", "电影票", "影院", "游戏", "Steam", "KTV", "演出", "演唱会", "剧本杀", "桌游", "酒吧", "网吧"], target: "娱乐"),
        Rule(keywords: ["运动健身", "健身", "健身房", "球馆", "羽毛球", "篮球", "足球", "网球", "乒乓", "游泳", "瑜伽", "跑步", "马拉松", "骑行", "徒步", "私教", "Keep"], target: "运动"),
        Rule(keywords: ["人情", "礼金", "送礼", "婚礼", "份子", "随礼", "红包"], target: "人情往来"),
        Rule(keywords: ["旅行", "旅游", "住宿", "酒店", "民宿", "景点", "门票", "机票", "航班"], target: "旅行"),
        Rule(keywords: ["宠物", "猫粮", "狗粮", "宠物医院"], target: "宠物"),
        Rule(keywords: ["母婴", "奶粉", "尿布", "尿不湿", "婴儿", "宝宝"], target: "母婴"),
        Rule(keywords: ["保险", "保费"], target: "保险"),
        Rule(keywords: ["转账", "还款", "信用还款", "信用卡还款", "花呗", "分付", "白条", "提现", "投资", "理财", "余额宝", "基金", "股票", "账户存取", "信用借还", "跨行", "汇兑"], target: "转账"),
        Rule(keywords: ["金融", "利息", "手续费", "年费", "提现费", "税费", "个税", "税", "罚款", "滞纳金", "罚息", "信用卡年费"], target: "金融"),
        Rule(keywords: ["理发", "美发", "洗衣", "洗鞋", "家政", "保洁", "钟点工", "快递", "顺丰", "菜鸟", "寄件", "寄件费", "物流", "复印", "打印", "晒图", "生活服务", "商业服务"], target: "生活服务"),
        Rule(keywords: ["闲置", "闲鱼", "二手", "转转", "孔夫子", "多抓鱼", "回收", "验机", "分账"], target: "闲置"),
        Rule(keywords: ["购物", "电商", "商城", "闪购"], target: "购物"),
        Rule(keywords: ["报销", "差额"], target: "报销")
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
        Rule(keywords: ["闲置", "闲鱼", "二手", "转转", "卖闲置", "手机", "电脑", "相机", "平板", "耳机", "Redmi", "redmi", "iPhone", "iphone", "小米", "华为", "荣耀", "OPPO", "vivo"], target: "闲置收入"),
        Rule(keywords: ["红包", "压岁", "礼金"], target: "红包收入"),
        Rule(keywords: ["转账", "转入", "收款"], target: "转账收入")
    ]

    /// 支付渠道 / 平台前缀：先剥掉，避免平台名盖过商户名里的真实线索。
    /// 平台名本身不当关键词用：只在明细里找不到任何商品/商户线索时才作为「购物」兜底。
    /// 通用「XX支付-」前缀（电商、渠道名等）由 `cleaned` 按「以支付结尾的短前缀」统一剥离，
    /// 不把具体平台字样写进代码，既通用也避免真实账单片段进仓库。
    private static let platformPrefixes: [String] = [
        "财付通-微信支付-", "财付通-", "京东支付-",
        "支付宝-支付宝外部商户-", "支付宝-", "翼支付-", "微信支付-", "银联-",
        "淘宝闪购", "抖音生活服务-"
    ]

    private static let platformFallbackWords: [String] = ["拼多多", "淘宝", "天猫", "京东", "抖音", "1688"]

    private static func cleaned(_ raw: String) -> String {
        // 「抖音生活服务/所见所得-」是支付渠道标签，不是商户业态；不剥掉会被「生活服务」抢走餐饮店
        var text = raw.replacingOccurrences(of: "抖音生活服务/所见所得-", with: "")
            .replacingOccurrences(of: "抖音生活服务/所见所-", with: "")
        // 最多剥 4 层，防止极端输入死循环
        for _ in 0..<4 {
            if let prefix = platformPrefixes.first(where: { text.hasPrefix($0) }) {
                text = String(text.dropFirst(prefix.count))
                continue
            }
            // 通用「XX支付-」短前缀（2–8 个字符、以「支付」结尾）：电商名/渠道名不写死在代码里
            if let dash = text.firstIndex(of: "-") {
                let head = String(text[..<dash])
                if head.count >= 2, head.count <= 8, head.hasSuffix("支付") {
                    text = String(text[text.index(after: dash)...])
                    continue
                }
            }
            break
        }
        return text
    }

    /// 在一段文本里找最长命中的规则；同样长时先出现的规则胜出。
    private static func bestMatch(in text: String, rules: [Rule]) -> String? {
        var best: (target: String, length: Int)?
        for rule in rules {
            for keyword in rule.keywords where text.contains(keyword) {
                if best == nil || keyword.count > best!.length {
                    best = (rule.target, keyword.count)
                }
            }
        }
        return best?.target
    }

    /// 返回能落到的已有分类；支出匹配不上返回「其他」，收入匹配不上返回「其他收入」。
    /// - Parameters:
    ///   - name: 外部账单的分类名（支付宝交易分类 / 微信交易类型或商户拼接文本 / 银行摘要）
    ///   - detail: 交易对方、商品说明、附言等补充线索，可空
    static func match(name: String, kind: CategoryKind, categories: [Category], detail: String? = nil) -> Category? {
        let pool = categories.filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == kind }
        guard !pool.isEmpty else { return nil }

        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let fallbackName = kind == .income ? "其他收入" : "其他"

        // 1. 完全同名（「其他」除外：它只是兜底，不能压过明细里更具体的线索）
        if trimmed != fallbackName, let exact = pool.first(where: { $0.name == trimmed }) {
            return exact
        }

        let rules = kind == .income ? incomeRules : expenseRules

        // 2. 明细优先：外部粗分类 + 商户/商品里往往藏着真正的分类线索
        if let detail, !detail.isEmpty {
            let raw = detail.trimmingCharacters(in: .whitespaces)
            let cleanedDetail = cleaned(raw)
            if let target = bestMatch(in: cleanedDetail, rules: rules),
               let matched = pool.first(where: { $0.name == target }) {
                return matched
            }
            if trimmed.isEmpty || trimmed == fallbackName || trimmed == "商业服务" || trimmed == "消费" || trimmed == "缴费" {
                if let target = bestMatch(in: raw, rules: rules),
                   let matched = pool.first(where: { $0.name == target }) {
                    return matched
                }
            }
            // 电商平台兜底：明细里只剩「购物但看不出具体品类」时落在购物
            if kind == .expense,
               platformFallbackWords.contains(where: { raw.contains($0) }),
               let shopping = pool.first(where: { $0.name == "购物" }) {
                return shopping
            }
        }

        // 3. 再看分类名本身（外部账单分类叫法：餐饮美食 / 日用百货 / App 订阅…）
        if let target = bestMatch(in: trimmed, rules: rules),
           let matched = pool.first(where: { $0.name == target }) {
            return matched
        }

        // 4. 兜底：支出「其他」/ 收入「其他收入」
        return pool.first(where: { $0.name == fallbackName }) ?? pool.first(where: { $0.name == "其他" })
    }
}