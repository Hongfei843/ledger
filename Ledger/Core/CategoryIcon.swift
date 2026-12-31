import SwiftUI

/// 分类图标风格。目前支持 Emoji 与线条图标，后续可扩展扁平/拟物。
enum IconStyle: String, CaseIterable, Identifiable {
    case emoji
    case symbol

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .emoji: return "Emoji"
        case .symbol: return "线条图标"
        }
    }
}

enum CategoryIcon {
    static let styleKey = "ui.iconStyle"

    /// 分类名 → SF Symbol
    static func symbol(for name: String) -> String {
        if let symbol = mapping[name] { return symbol }
        // 二级分类常带后缀，做一次包含匹配
        for (key, value) in mapping where name.contains(key) {
            return value
        }
        return "tag"
    }

    private static let mapping: [String: String] = [
        // 支出
        "餐饮": "fork.knife",
        "咖啡奶茶": "cup.and.saucer",
        "外卖": "takeoutbag.and.cup.and.straw",
        "买菜": "basket",
        "水果": "leaf",
        "零食": "birthday.cake",
        "烟酒": "wineglass",
        "交通": "tram",
        "打车": "car",
        "公交地铁": "tram.fill",
        "加油": "fuelpump",
        "加油充电": "fuelpump",
        "停车": "parkingsign",
        "购物": "bag",
        "服饰": "tshirt",
        "美妆": "sparkles",
        "数码": "laptopcomputer",
        "日用": "shippingbox",
        "家电": "tv",
        "快递": "shippingbox.fill",
        "家政": "broom",
        "维修": "wrench.and.screwdriver",
        "居家维修": "wrench.and.screwdriver",
        "生活服务": "scissors",
        "理发": "scissors",
        "分红": "chart.pie.fill",
        "卖闲置": "shippingbox",
        "家装": "hammer",
        "居住": "house",
        "物业": "building.2",
        "房租": "key",
        "水电燃气": "bolt",
        "水费": "drop",
        "电费": "lightbulb",
        "燃气费": "flame",
        "宽带": "wifi",
        "话费": "antenna.radiowaves.left.and.right",
        "母婴": "stroller",
        "捐款": "hand.raised",
        "通讯": "antenna.radiowaves.left.and.right",
        "娱乐": "gamecontroller",
        "电影": "film",
        "游戏": "gamecontroller.fill",
        "健身": "figure.run",
        "运动健身": "figure.run",
        "医疗": "cross.case",
        "药品": "pills",
        "体检": "stethoscope",
        "保险": "shield",
        "教育": "graduationcap",
        "学习": "book",
        "书籍": "books.vertical",
        "人情送礼": "gift",
        "人情": "gift",
        "旅行": "airplane",
        "住宿": "bed.double",
        "宠物": "pawprint",
        "订阅服务": "bell",
        "利息支出": "building.columns",
        "手续费": "doc.text",
        "金融费用": "creditcard",
        "报销差额": "paperclip",
        "税费": "percent",
        "其他": "shippingbox",
        // v10 / v11 新增的一级分类
        "人情往来": "gift",
        "订阅": "bell",
        "闲置": "arrow.2.squarepath",
        "闲置收入": "tray.and.arrow.up",
        "装修家居": "hammer",
        "转账": "arrow.left.arrow.right",
        "金融": "creditcard",
        "报销": "paperclip",
        // v12 新增 / 改名的一级分类（必须显式登记，否则会落到兜底 tag）
        "日用买菜": "basket",
        "服饰美容": "tshirt",
        "软件订阅": "bell",
        "休闲娱乐": "gamecontroller",
        // v13 新增 / 改名的一级分类（水费 / 电费 / 燃气费 / 娱乐 上面已有映射）
        "服饰鞋包": "tshirt",
        "运动": "figure.run",
        // 预留 v14 一级名称（M3 启用，提前登记避免落兜底 tag）
        "交通出行": "tram",
        "养车用车": "fuelpump",
        "家用电器": "tv",
        "美妆护肤": "sparkles",
        "宽带网络": "wifi",
        "服饰鞋包美妆": "tshirt",
        // 收入
        "工资": "banknote",
        "奖金": "trophy",
        "年终奖": "gift.fill",
        "兼职": "briefcase",
        "报销收入": "doc.text.fill",
        "投资收益": "chart.line.uptrend.xyaxis",
        "利息收入": "percent",
        "红包": "gift",
        "退款": "arrow.uturn.backward",
        "礼金": "envelope",
        "租金收入": "house",
        "转账收入": "arrow.down.circle",
        "红包收入": "gift",
        "其他收入": "shippingbox"
    ]
}

/// 统一的分类图标视图，随设置切换风格。
struct CategoryIconView: View {
    let emoji: String
    let name: String
    let colorHex: String
    var size: CGFloat = 44

    @AppStorage(CategoryIcon.styleKey) private var styleRaw: String = IconStyle.symbol.rawValue

    private var tint: Color {
        Color(hexString: colorHex)
    }

    /// 图标底与选中描边共用的圆角，避免页面里再写一份 `size * 0.28` 魔数。
    static func cornerRadius(for size: CGFloat) -> CGFloat { size * 0.28 }

    var body: some View {
        // 2.0 D4：图标符号本身保留清爽分类识别色（布卡式小点缀），底衬从 20% 重色块降到 9% 极浅衬底，不再灰脏成一片。
        ZStack {
            RoundedRectangle(cornerRadius: Self.cornerRadius(for: size), style: .continuous)
                .fill(tint.opacity(0.09))
            if styleRaw == IconStyle.symbol.rawValue {
                Image(systemName: CategoryIcon.symbol(for: name))
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                Text(emoji)
                    .font(.system(size: size * 0.46))
            }
        }
        .frame(width: size, height: size)
    }
}

extension CategoryIconView {
    init(category: Category?, size: CGFloat = 44) {
        self.init(
            emoji: category?.iconEmoji ?? "📦",
            name: category?.name ?? "其他",
            colorHex: category?.colorHex ?? "5B7C99",
            size: size
        )
    }
}
