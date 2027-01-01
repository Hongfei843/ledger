import Foundation

/// 规则优先级层（rawValue 与 MerchantRule.kindRaw 对齐）：
/// 用户明确确认 > 学习积累 > 清洗内置词库。绝不使用「字数*100+priority」混池。
enum RuleLayer: String, CaseIterable, Codable {
    case userConfirmed = "userConfirmed"
    case learned = "learned"
    case builtin = "builtin"
}

/// 持久化规则 MerchantRule 的纯值投影，便于纯函数匹配与单测。
struct RuleHubEntry: Equatable {
    var id: UUID
    var keyword: String
    var categoryId: UUID
    var layer: RuleLayer
    var isEnabled: Bool
    var priority: Int
    var bookId: UUID?
    var hitCount: Int

    init(
        id: UUID = UUID(),
        keyword: String,
        categoryId: UUID,
        layer: RuleLayer,
        isEnabled: Bool = true,
        priority: Int = 0,
        bookId: UUID? = nil,
        hitCount: Int = 0
    ) {
        self.id = id
        self.keyword = keyword
        self.categoryId = categoryId
        self.layer = layer
        self.isEnabled = isEnabled
        self.priority = priority
        self.bookId = bookId
        self.hitCount = hitCount
    }
}

/// 参与分类池的轻量分类值类型（支持 [Category] 与 CaptureCatalog.CategoryRef 两种来源）。
struct RuleCategoryItem: Equatable {
    var id: UUID
    var name: String
    var kind: CategoryKind
    var isAvailable: Bool

    init(id: UUID, name: String, kind: CategoryKind, isAvailable: Bool = true) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isAvailable = isAvailable
    }
}

struct RuleHubMatch: Equatable {
    var categoryId: UUID?
    /// 实际命中的分类名（取自分类池中的真实名字）或目标分类名。
    var categoryName: String
    var layer: RuleLayer
    var matchedKeyword: String?
    /// 是否兜底落入「其他 / 其他收入」（导入预览据此真实统计「预计 N 笔落其他」，不再假报 0）。
    var isFallbackOther: Bool
    var confidence: Double
}

/// M3 本地规则匹配中枢：纯 Foundation 值类型纯函数，手动文字/语音、截图 OCR、文件导入共用同一入口。
enum RuleEngineHub {
    // MARK: - 归一化（全半角、英文小写、渠道前缀剥离）

    /// 全角 ASCII（FF01–FF5E）与全角空格转半角，英文统一小写，折叠多余空白。
    static func normalizeText(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if scalar.value == 0x3000 {
                scalars.append(" ")
            } else if scalar.value >= 0xFF01 && scalar.value <= 0xFF5E {
                if let mapped = Unicode.Scalar(scalar.value - 0xFEE0) {
                    scalars.append(mapped)
                }
            } else {
                scalars.append(scalar)
            }
        }
        let lowered = String(scalars).lowercased()
        return lowered.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static let platformPrefixes: [String] = [
        "财付通-微信支付-", "财付通-", "京东支付-",
        "支付宝-支付宝外部商户-", "支付宝-", "翼支付-", "微信支付-", "银联-",
        "淘宝闪购", "抖音生活服务-"
    ]

    private static let platformFallbackWords: [String] = ["拼多多", "淘宝", "天猫", "京东", "抖音", "1688"]

    private static let coarseSourceNames: Set<String> = [
        "商业服务", "消费", "缴费", "充值缴费", "其它", "其他", "其他收入"
    ]

    /// 剥掉「XX支付-」渠道标签与抖音生活服务渠道壳，防止渠道名盖过商户真实业态。
    static func stripChannelPrefixes(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "抖音生活服务/所见所得-", with: "")
            .replacingOccurrences(of: "抖音生活服务/所见所-", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            if let prefix = platformPrefixes.first(where: { text.hasPrefix($0) }) {
                text = String(text.dropFirst(prefix.count))
                continue
            }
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

    // MARK: - 关键词边界匹配（无 range(of: .regularExpression)，绝不受 Darwin 正则 Bug 影响）

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 48 && ascii <= 57) || (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    }

    /// 对已归一化的小写关键词与已归一化文本做匹配：含 ASCII 字母数字的词要求前后非 ASCII 字母数字边界。
    static func keywordMatchesNormalized(_ normalizedKeyword: String, in normalizedText: String) -> Bool {
        guard !normalizedKeyword.isEmpty, !normalizedText.isEmpty else { return false }
        let hasASCII = normalizedKeyword.unicodeScalars.contains { $0.value < 128 && (isASCIIByte($0.value)) }
        if !hasASCII {
            return normalizedText.contains(normalizedKeyword)
        }
        // 中英混合词（含英文字母且含中文）也做边界检查；纯英文整词必须词边界匹配
        var searchStart = normalizedText.startIndex
        while searchStart < normalizedText.endIndex,
              let found = normalizedText.range(of: normalizedKeyword, options: [.literal], range: searchStart..<normalizedText.endIndex) {
            let beforeOK: Bool = {
                guard found.lowerBound > normalizedText.startIndex else { return true }
                let prev = normalizedText[normalizedText.index(before: found.lowerBound)]
                return !isASCIIWordChar(prev)
            }()
            let afterOK: Bool = {
                guard found.upperBound < normalizedText.endIndex else { return true }
                let next = normalizedText[found.upperBound]
                return !isASCIIWordChar(next)
            }()
            if beforeOK && afterOK { return true }
            searchStart = found.upperBound
        }
        return false
    }

    private static func isASCIIByte(_ v: UInt32) -> Bool {
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    static func keywordMatches(_ keyword: String, in text: String) -> Bool {
        let kw = normalizeText(keyword).trimmingCharacters(in: .whitespaces)
        guard kw.count >= 2 else { return false }
        // 拦截中文单字（即使字符数被空白影响也保护一道）
        if kw.count < 2 { return false }
        let body = stripChannelPrefixes(text)
        return keywordMatchesNormalized(kw, in: normalizeText(body)) || keywordMatchesNormalized(kw, in: normalizeText(text))
    }

    // MARK: - v14 清洗内置词库（目标名严格属于 v14 30 支出 + 11 收入；零中文单字裸词）

    private struct BuiltinRule {
        let target: String
        let keywords: [String]
    }

    private static let coreExpenseRules: [BuiltinRule] = [
        // 顺序原则：细分/高频大类的长词优先同级决胜；生活服务在闲置前（闲鱼寄件归生活服务）；数码在家电/养车前（充电器不被充电抢走）。
        BuiltinRule(target: "餐饮", keywords: ["餐饮", "美食", "餐饮美食", "外卖", "快餐", "咖啡", "奶茶", "零食", "正餐", "早餐", "午餐", "晚餐", "夜宵", "食品", "烧烤", "火锅", "手枪腿", "鸡腿", "炸鸡", "汉堡", "面包", "蛋糕", "寿司", "披萨", "米线", "饺子", "包子", "馒头", "麻辣", "魔法袋", "煌上煌", "猪脚饭", "牛肉汤", "绝味", "鸡排", "鸡柳", "热卤", "食府", "饭馆", "米粉", "馄饨", "粥铺", "速食", "懒人菜", "黑色经典", "臭豆腐", "买菜", "菜市场", "生鲜", "水果", "菜篮子", "农贸", "鲜生", "米饭", "炒饭", "盖饭", "面条", "拉面", "拌面", "牛肉面", "汤面", "小面", "螺蛳粉", "酸辣粉", "河粉", "肠粉", "骨汤", "鸡汤", "煲汤", "白粥", "小米粥", "烧饼", "煎饼", "手抓饼", "馅饼", "饼干", "月饼", "烤串", "烤肉", "烤鱼", "烤鸭", "烤鸡", "烤串", "卤味", "卤肉", "卤菜", "羊肉串", "串串香", "牛腩", "红烧肉", "水煮鱼", "酸菜鱼", "星巴克", "瑞幸", "麦当劳", "肯德基"]),
        BuiltinRule(target: "日用", keywords: ["日用", "生活用品", "超市", "便利店", "清洁", "纸品", "洗护", "日用百货", "盒马", "沃尔玛", "永辉", "购物广场", "五金", "洗衣液", "纸巾", "牙膏", "洗发水", "沐浴露"]),
        BuiltinRule(target: "美妆护肤", keywords: ["美妆", "化妆", "彩妆", "护肤", "护肤品", "面膜", "香水", "口红", "精华", "面霜", "乳液", "洗面奶", "防晒", "粉底", "眼影", "卸妆", "唇膏", "眼霜"]),
        BuiltinRule(target: "服饰鞋包", keywords: ["服饰", "衣服", "上衣", "外套", "长裤", "裤子", "牛仔裤", "t恤", "运动鞋", "鞋子", "皮鞋", "靴子", "帽子", "箱包", "背包", "行李箱", "羽绒服", "卫衣", "毛衣", "内衣", "袜子", "服饰装扮", "裤装"]),
        BuiltinRule(target: "数码", keywords: ["数码", "电脑", "笔记本", "平板", "相机", "耳机", "显示器", "电子配件", "充电器", "充电头", "充电宝", "数据线", "手机壳", "贴膜", "钢化膜", "保护套", "手机支架", "手机", "键盘", "鼠标", "硬盘", "路由器", "耳机"]),
        BuiltinRule(target: "家用电器", keywords: ["家用电器", "家电", "冰箱", "洗衣机", "空调", "电视", "电视机", "电饭煲", "电饭锅", "微波炉", "烤箱", "洗碗机", "热水器", "油烟机", "燃气灶", "净水器", "吸尘器", "扫地机", "电风扇", "电吹风", "电水壶", "破壁机", "小家电", "家电维修"]),
        BuiltinRule(target: "软件订阅", keywords: ["订阅", "会员", "爱奇艺", "腾讯视频", "优酷", "bilibili", "哔哩哔哩", "netflix", "网飞", "spotify", "deepseek", "api", "自签", "证书", "描述文件", "云服务", "服务器", "域名", "vps", "chatgpt", "claude", "豆包", "icloud", "app store", "apple music", "openai", "软件"]),
        BuiltinRule(target: "烟酒", keywords: ["香烟", "烟酒", "卷烟", "白酒", "啤酒", "红酒", "葡萄酒", "洋酒", "威士忌", "电子烟", "烟草"]),
        BuiltinRule(target: "交通出行", keywords: ["交通", "公共交通", "地铁", "公交", "巴士", "高铁", "火车", "动车", "城际", "滴滴", "打车", "网约车", "出租车", "的士", "共享单车", "乘车码", "交通卡", "车费"]),
        BuiltinRule(target: "养车用车", keywords: ["加油", "油费", "中石化", "中石油", "充电桩", "汽车充电", "停车", "停车场", "停车费", "过路", "过路费", "高速", "速通", "etc", "爱车养车", "养车", "洗车", "汽车保养", "保养", "汽车维修", "修车", "玻璃水", "油膜", "机油", "轮胎", "占道"]),
        BuiltinRule(target: "水费", keywords: ["水费", "自来水", "水业", "供水"]),
        BuiltinRule(target: "电费", keywords: ["电费", "国家电网", "国网", "网上国网", "电网", "电力缴费"]),
        BuiltinRule(target: "燃气费", keywords: ["燃气费", "燃气", "天然气", "煤气"]),
        BuiltinRule(target: "居住", keywords: ["居住", "房租", "租金", "物业", "装修", "建材", "家具", "家居", "窗帘", "换锁", "居家维修", "暖气", "取暖", "维修", "家电清洗"]),
        BuiltinRule(target: "宽带网络", keywords: ["宽带", "宽带包年", "家庭宽带", "光纤", "网络专线", "宽带安装", "宽带费", "wifi"]),
        BuiltinRule(target: "话费", keywords: ["话费", "手机费", "手机话费", "流量", "流量包", "流量充值", "话费充值", "月租", "套餐费", "预存款", "中国电信", "中国移动", "中国联通", "电信", "移动", "联通", "物联", "流量卡", "三网", "充值缴费", "手机号"]),
        BuiltinRule(target: "医疗", keywords: ["医疗", "药品", "体检", "医院", "挂号", "看病", "牙科", "齿科", "诊所", "药房", "药店", "大药房", "大参林", "医疗健康", "买药", "门诊", "急诊"]),
        BuiltinRule(target: "教育", keywords: ["教育", "读书", "书籍", "课程", "培训", "学费", "考试", "文具", "网课", "图书", "书店", "绘本", "教辅"]),
        BuiltinRule(target: "娱乐", keywords: ["娱乐", "休闲娱乐", "休闲", "文化休闲", "电影", "电影票", "影院", "游戏", "steam", "ktv", "演出", "演唱会", "剧本杀", "桌游", "酒吧", "网吧", "游乐场"]),
        BuiltinRule(target: "运动", keywords: ["运动健身", "健身", "健身房", "球馆", "羽毛球", "篮球", "足球", "网球", "乒乓", "游泳", "瑜伽", "跑步", "马拉松", "骑行", "徒步", "私教", "keep", "滑雪"]),
        BuiltinRule(target: "人情往来", keywords: ["人情", "礼金", "送礼", "婚礼", "份子", "随礼", "红包", "微信转账", "个人转账", "转账"]),
        BuiltinRule(target: "旅行", keywords: ["旅行", "旅游", "住宿", "酒店", "民宿", "景点", "景区门票", "门票", "机票", "航班", "度假"]),
        BuiltinRule(target: "保险", keywords: ["保险", "保费", "车险", "重疾险", "医疗险", "寿险", "意外险", "保单"]),
        BuiltinRule(target: "金融", keywords: ["金融", "利息", "手续费", "年费", "提现费", "税费", "个税", "罚款", "滞纳金", "罚息", "信用卡年费", "印花税"]),
        BuiltinRule(target: "生活服务", keywords: ["理发", "美发", "洗衣", "洗鞋", "家政", "保洁", "钟点工", "快递", "顺丰", "菜鸟", "寄件", "寄件费", "物流", "复印", "打印", "晒图", "生活服务", "商业服务"]),
        BuiltinRule(target: "闲置", keywords: ["闲置", "闲鱼", "二手", "转转", "孔夫子", "多抓鱼", "回收", "验机", "分账", "闲置置换"]),
        BuiltinRule(target: "宠物", keywords: ["宠物", "猫粮", "狗粮", "宠物医院", "猫砂", "宠物用品"]),
        BuiltinRule(target: "母婴", keywords: ["母婴", "奶粉", "尿布", "尿不湿", "纸尿裤", "婴儿", "宝宝", "奶瓶", "童装"]),
        BuiltinRule(target: "购物", keywords: ["购物", "电商", "商城", "闪购", "网购"])
    ]

    private static let coreIncomeRules: [BuiltinRule] = [
        BuiltinRule(target: "工资", keywords: ["工资", "薪水", "月薪", "发薪", "薪资"]),
        BuiltinRule(target: "奖金", keywords: ["奖金", "年终奖", "年终", "绩效", "提成", "十三薪"]),
        BuiltinRule(target: "兼职", keywords: ["兼职", "外快", "副业", "稿费"]),
        BuiltinRule(target: "投资收益", keywords: ["投资收益", "理财收益", "余额宝收益", "投资", "理财", "利息", "分红", "基金", "股票", "收益", "结息"]),
        BuiltinRule(target: "报销收入", keywords: ["报销收入", "报销到账", "报销"]),
        BuiltinRule(target: "退款", keywords: ["退款到账", "退款", "退回", "退货"]),
        BuiltinRule(target: "租金收入", keywords: ["租金收入", "房租收入", "房租", "收租"]),
        BuiltinRule(target: "闲置收入", keywords: ["闲置收入", "闲置", "闲鱼", "二手", "转转", "卖闲置", "redmi", "iphone", "小米", "华为", "荣耀", "oppo", "vivo"]),
        BuiltinRule(target: "红包收入", keywords: ["红包收入", "红包", "压岁", "礼金"]),
        BuiltinRule(target: "转账收入", keywords: ["转账收入", "转账", "转入", "收款"])
    ]

    private static let expenseRules: [BuiltinRule] = buildMergedExpenseRules()
    private static let incomeRules: [BuiltinRule] = coreIncomeRules

    /// 把 SeedData.subcategoryHints 中全部 ≥2 字旧细分关键词并入对应 v14 一级词库（兑现「旧细分词并入一级匹配」），
    /// 并补充少量高频口语词。规则：
    /// 1) 不抢占核心词表已归属的关键词，防跨 target 撞词与顺序歧义；
    /// 2) 严格剔除单字词与平台兜底词；
    /// 3) 字典 key 先排序保证构建顺序确定（同长词决胜不受哈希种子影响）。
    private static func buildMergedExpenseRules() -> [BuiltinRule] {
        var owner: [String: String] = [:]
        for rule in coreExpenseRules {
            for kw in rule.keywords {
                let norm = normalizeText(kw)
                if norm.count >= 2 && owner[norm] == nil { owner[norm] = rule.target }
            }
        }
        for word in platformFallbackWords {
            owner[normalizeText(word)] = "__platform__"
        }

        var extraByTarget: [String: [String]] = [:]
        func addExtra(_ rawWord: String, to target: String) {
            let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { return }
            let norm = normalizeText(trimmed)
            guard norm.count >= 2, owner[norm] == nil else { return }
            owner[norm] = target
            extraByTarget[target, default: []].append(trimmed)
        }

        let validTargets = Set(coreExpenseRules.map(\.target)).subtracting(["其他"])
        for key in SeedData.subcategoryHints.keys.sorted() where validTargets.contains(key) {
            let hints = SeedData.subcategoryHints[key] ?? []
            for hint in hints {
                for word in hint.keywords { addExtra(word, to: key) }
                addExtra(hint.name, to: key)
            }
        }

        // 统一口语补充词（导入与语音/文字同享，不再只存在旁路补丁里）
        let oralExtras: [(String, String)] = [
            ("午饭", "餐饮"), ("晚饭", "餐饮"), ("早饭", "餐饮"), ("宵夜", "餐饮"), ("聚餐", "餐饮"), ("面馆", "餐饮"),
            ("盒饭", "餐饮"), ("豆浆", "餐饮"), ("油条", "餐饮"), ("小龙虾", "餐饮"), ("喜茶", "餐饮"), ("蜜雪冰城", "餐饮"),
            ("美团", "餐饮"), ("饿了么", "餐饮"), ("快餐盒饭", "餐饮"),
            ("买鞋", "服饰鞋包"), ("水乳", "美妆护肤"),
            ("手机充值", "话费"), ("专线", "宽带网络"),
            ("快车", "交通出行"), ("出租", "交通出行"), ("车票", "交通出行"), ("12306", "交通出行"), ("哈啰", "交通出行"), ("青桔", "交通出行"),
            ("路桥", "养车用车"), ("换胎", "养车用车"),
            ("房东", "居住"), ("房租缴费", "居住"),
            ("视频会员", "软件订阅"), ("音乐会员", "软件订阅"),
            ("话剧", "娱乐"), ("聚会", "娱乐"), ("球场", "运动"),
            ("洗牙", "医疗"), ("当当", "购物"), ("礼物", "人情往来"),
            ("景区", "旅行"), ("驱虫", "宠物"), ("重疾", "保险"), ("服务费", "金融"),
            ("剪发", "生活服务"), ("干洗", "生活服务")
        ]
        for (word, target) in oralExtras where validTargets.contains(target) {
            addExtra(word, to: target)
        }

        return coreExpenseRules.map { rule in
            let merged = rule.keywords + (extraByTarget[rule.target] ?? [])
            return BuiltinRule(target: rule.target, keywords: merged)
        }
    }

    /// 内置规则目标名别名映射（兼容外部旧分类叫法或测试池里仍存在的旧一级名；优先精确名再别名）。
    private static func poolItem(forTarget target: String, kind: CategoryKind, pool: [RuleCategoryItem]) -> RuleCategoryItem? {
        if let exact = pool.first(where: { $0.name == target }) {
            return exact
        }
        let aliases: [String: [String]] = [
            "交通出行": ["交通"],
            "养车用车": ["交通", "养车"],
            "话费": ["通讯"],
            "宽带网络": ["通讯"],
            "交通": ["交通出行"]
        ]
        if let list = aliases[target] {
            for alias in list where kind == .expense {
                if let found = pool.first(where: { $0.name == alias }) { return found }
            }
        }
        return nil
    }

    private static func bestBuiltinTarget(in text: String, kind: CategoryKind) -> (target: String, keyword: String)? {
        guard !text.isEmpty else { return nil }
        let entries = kind == .income ? normalizedIncomeEntries : normalizedExpenseEntries
        var bestTarget: String?
        var bestKeyword: String?
        var bestLength = 0
        for entry in entries {
            guard entry.isASCII ? containsASCIIWord(entry.normKeyword, in: text) : text.contains(entry.normKeyword) else { continue }
            if bestTarget == nil || entry.length > bestLength {
                bestTarget = entry.target
                bestKeyword = entry.keyword
                bestLength = entry.length
            }
        }
        guard let target = bestTarget, let keyword = bestKeyword else { return nil }
        return (target, keyword)
    }

    private struct NormalizedBuiltinEntry {
        let target: String
        let keyword: String
        let normKeyword: String
        let length: Int
        let isASCII: Bool
    }

    private static let normalizedExpenseEntries: [NormalizedBuiltinEntry] = buildNormalizedEntries(from: expenseRules)
    private static let normalizedIncomeEntries: [NormalizedBuiltinEntry] = buildNormalizedEntries(from: incomeRules)

    private static func buildNormalizedEntries(from rules: [BuiltinRule]) -> [NormalizedBuiltinEntry] {
        var result: [NormalizedBuiltinEntry] = []
        for rule in rules {
            for rawKeyword in rule.keywords {
                let kw = normalizeText(rawKeyword).trimmingCharacters(in: .whitespaces)
                guard kw.count >= 2 else { continue }
                let isASCII = kw.unicodeScalars.allSatisfy { $0.value < 128 }
                result.append(NormalizedBuiltinEntry(target: rule.target, keyword: rawKeyword, normKeyword: kw, length: kw.count, isASCII: isASCII))
            }
        }
        return result
    }

    private static func containsASCIIWord(_ normKeyword: String, in normalizedText: String) -> Bool {
        var searchStart = normalizedText.startIndex
        while searchStart < normalizedText.endIndex,
              let found = normalizedText.range(of: normKeyword, options: [.literal], range: searchStart..<normalizedText.endIndex) {
            let beforeOK: Bool = found.lowerBound == normalizedText.startIndex
                || !isASCIIWordChar(normalizedText[normalizedText.index(before: found.lowerBound)])
            let afterOK: Bool = found.upperBound == normalizedText.endIndex
                || !isASCIIWordChar(normalizedText[found.upperBound])
            if beforeOK && afterOK { return true }
            searchStart = found.upperBound
        }
        return false
    }

    // MARK: - 主入口（统一规则中枢）

    /// 只跑清洗内置词库（供 CategoryMatcher 兼容薄壳与纯内置匹配单测）。
    static func classifyBuiltinOnly(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String? = nil,
        categories: [Category],
        fallbackName: String? = nil
    ) -> RuleHubMatch {
        let items = categories.map {
            RuleCategoryItem(id: $0.id, name: $0.name, kind: $0.kind, isAvailable: $0.deletedAt == nil && !$0.isArchived)
        }
        return builtinLayer(
            kind: kind,
            payee: payee,
            text: text,
            sourceCategoryName: sourceCategoryName,
            pool: items.filter { $0.isAvailable && $0.kind == kind },
            forcedFallbackName: fallbackName
        )
    }

    static func classify(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String? = nil,
        categories: [Category],
        rules: [RuleHubEntry] = [],
        bookId: UUID? = nil,
        exactMerchantRules: [String: UUID] = [:]
    ) -> RuleHubMatch {
        let items = categories.map {
            RuleCategoryItem(id: $0.id, name: $0.name, kind: $0.kind, isAvailable: $0.deletedAt == nil && !$0.isArchived)
        }
        return classify(
            kind: kind,
            payee: payee,
            text: text,
            sourceCategoryName: sourceCategoryName,
            items: items,
            rules: rules,
            bookId: bookId,
            exactMerchantRules: exactMerchantRules
        )
    }

    static func classify(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String? = nil,
        items: [RuleCategoryItem],
        rules: [RuleHubEntry] = [],
        bookId: UUID? = nil,
        exactMerchantRules: [String: UUID] = [:]
    ) -> RuleHubMatch {
        let pool = items.filter { $0.isAvailable && $0.kind == kind }
        let fallbackName = kind == .income ? "其他收入" : "其他"
        guard !pool.isEmpty else {
            return RuleHubMatch(categoryId: nil, categoryName: fallbackName, layer: .builtin, matchedKeyword: nil, isFallbackOther: true, confidence: 0)
        }

        let searchText = [payee, text]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let normalizedSearch = normalizeText(stripChannelPrefixes(searchText.isEmpty ? text : searchText))
        let normalizedRawSearch = normalizeText(searchText.isEmpty ? text : searchText)

        let poolIds = Set(pool.map(\.id))
        var itemById: [UUID: RuleCategoryItem] = [:]
        for p in pool where itemById[p.id] == nil { itemById[p.id] = p }
        // 每条 classify 只对用户规则做一次关键词归一化并预查池内目标项，供两层循环复用
        var preparedRules: [(entry: RuleHubEntry, kw: String, target: RuleCategoryItem)] = []
        preparedRules.reserveCapacity(rules.count)
        for entry in rules where entry.isEnabled {
            if let eb = entry.bookId, let bid = bookId, eb != bid { continue }
            guard poolIds.contains(entry.categoryId), let target = itemById[entry.categoryId] else { continue }
            let kw = normalizeText(entry.keyword).trimmingCharacters(in: .whitespaces)
            guard kw.count >= 2 else { continue }
            preparedRules.append((entry, kw, target))
        }

        // 第 1 / 2 层：用户明确确认规则 > 学习积累规则（先分层，同层比规范化词长 → priority → hitCount）
        func layerMatch(_ layer: RuleLayer) -> RuleHubMatch? {
            var candidates: [(entry: RuleHubEntry, target: RuleCategoryItem, length: Int)] = []
            for prepared in preparedRules where prepared.entry.layer == layer {
                let kw = prepared.kw
                let hitInSearch = keywordMatchesNormalized(kw, in: normalizedSearch)
                let hitInRaw = hitInSearch ? false : keywordMatchesNormalized(kw, in: normalizedRawSearch)
                if hitInSearch || hitInRaw {
                    candidates.append((prepared.entry, prepared.target, kw.count))
                }
            }
            guard !candidates.isEmpty else { return nil }
            candidates.sort { a, b in
                if a.length != b.length { return a.length > b.length }
                if a.entry.priority != b.entry.priority { return a.entry.priority > b.entry.priority }
                if a.entry.hitCount != b.entry.hitCount { return a.entry.hitCount > b.entry.hitCount }
                return a.entry.keyword < b.entry.keyword
            }
            guard let top = candidates.first else { return nil }
            let item = top.target
            return RuleHubMatch(
                categoryId: item.id,
                categoryName: item.name,
                layer: layer,
                matchedKeyword: top.entry.keyword,
                isFallbackOther: item.name == fallbackName,
                confidence: layer == .userConfirmed ? 0.96 : 0.9
            )
        }

        // 1) 先跑真正的用户确认规则数组，绝不让学习规则借字典通道插队成用户层
        if let userMatch = layerMatch(.userConfirmed) { return userMatch }

        // 2) 再跑学习层规则（同层内完整比词长与优先级，不被字典精确键截胡）
        if let learnedMatch = layerMatch(.learned) { return learnedMatch }

        // 3) 兼容旧精确字典 merchantRules 兜底：仅在用户层与学习层规则数组都未命中时查一次（O(1) 字典键查询，不全表归一化扫描）
        if !exactMerchantRules.isEmpty {
            let rawPayee = (payee ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
            let legacyKey = MerchantRuleKey.normalize(rawPayee)
            let hitCid = !legacyKey.isEmpty ? exactMerchantRules[legacyKey] : nil
            if let cid = hitCid, let item = pool.first(where: { $0.id == cid }) {
                let resolvedLayer: RuleLayer = rules.isEmpty ? .userConfirmed : .learned
                return RuleHubMatch(
                    categoryId: item.id,
                    categoryName: item.name,
                    layer: resolvedLayer,
                    matchedKeyword: legacyKey,
                    isFallbackOther: item.name == fallbackName,
                    confidence: rules.isEmpty ? 0.93 : 0.91
                )
            }
        }

        // 第 3 层：清洗内置词库
        return builtinLayer(
            kind: kind,
            payee: payee,
            text: text,
            sourceCategoryName: sourceCategoryName,
            pool: pool,
            forcedFallbackName: nil
        )
    }

    private static func builtinLayer(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String?,
        pool: [RuleCategoryItem],
        forcedFallbackName: String?
    ) -> RuleHubMatch {
        let fallbackName = forcedFallbackName ?? (kind == .income ? "其他收入" : "其他")
        let sourceRaw = (sourceCategoryName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceNorm = normalizeText(sourceRaw)

        // 1. 源分类名与池内活跃分类完全同名（兜底「其他/其他收入」与粗分类除外）
        if !sourceRaw.isEmpty, sourceRaw != fallbackName, !coarseSourceNames.contains(sourceRaw),
           let exact = pool.first(where: { $0.name == sourceRaw }) {
            return RuleHubMatch(categoryId: exact.id, categoryName: exact.name, layer: .builtin, matchedKeyword: sourceRaw, isFallbackOther: false, confidence: 0.88)
        }

        // 2. 明细（对手 + 商品/备注）优先：先剥渠道前缀匹配，粗分类名再跑一次原文，平台电商兜底购物
        let detailTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedDetail = [payee, detailTrimmed]
            .compactMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !combinedDetail.isEmpty {
            let rawDetail = combinedDetail
            let cleanedDetail = normalizeText(stripChannelPrefixes(rawDetail))
            if let hit = bestBuiltinTarget(in: cleanedDetail, kind: kind),
               let item = poolItem(forTarget: hit.target, kind: kind, pool: pool) {
                return RuleHubMatch(categoryId: item.id, categoryName: item.name, layer: .builtin, matchedKeyword: hit.keyword, isFallbackOther: false, confidence: 0.84)
            }
            if sourceRaw.isEmpty || sourceRaw == fallbackName || coarseSourceNames.contains(sourceRaw) {
                let rawNorm = normalizeText(rawDetail)
                if let hit = bestBuiltinTarget(in: rawNorm, kind: kind),
                   let item = poolItem(forTarget: hit.target, kind: kind, pool: pool) {
                    return RuleHubMatch(categoryId: item.id, categoryName: item.name, layer: .builtin, matchedKeyword: hit.keyword, isFallbackOther: false, confidence: 0.82)
                }
            }
            if kind == .expense,
               platformFallbackWords.contains(where: { normalizeText(rawDetail).contains(normalizeText($0)) }),
               let shopping = pool.first(where: { $0.name == "购物" }) {
                return RuleHubMatch(categoryId: shopping.id, categoryName: shopping.name, layer: .builtin, matchedKeyword: nil, isFallbackOther: false, confidence: 0.7)
            }
        }

        // 3. 看源分类名本身的关键词（如「餐饮美食」「爱车养车」「手机费」）
        if !sourceNorm.isEmpty, let hit = bestBuiltinTarget(in: sourceNorm, kind: kind),
           let item = poolItem(forTarget: hit.target, kind: kind, pool: pool) {
            return RuleHubMatch(categoryId: item.id, categoryName: item.name, layer: .builtin, matchedKeyword: hit.keyword, isFallbackOther: false, confidence: 0.8)
        }

        // 4. 兜底「其他 / 其他收入」，如实标记 isFallbackOther
        let fallbackItem = pool.first(where: { $0.name == fallbackName }) ?? pool.first(where: { $0.name == "其他" })
        return RuleHubMatch(
            categoryId: fallbackItem?.id,
            categoryName: fallbackItem?.name ?? fallbackName,
            layer: .builtin,
            matchedKeyword: nil,
            isFallbackOther: true,
            confidence: 0.3
        )
    }

    /// 供单测与审计：列出内置层全部关键词，证明零中文单字裸词。
    static func allBuiltinKeywordsForAudit() -> [String] {
        return (expenseRules + incomeRules).flatMap(\.keywords)
    }
}
