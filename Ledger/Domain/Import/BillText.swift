import Foundation

/// 账单文本清洗：把各家导出里的占位符、营销文案、重复片段剔掉，再拼成备注。
///
/// 起因（2026-12-03 真账单验证）：
/// - 支付宝/微信里「商品说明」为 `/` 或 `-` 时，备注会变成「电费 · /」；
/// - 微信把「打开拼多多，领更多现金红包」这类引流文案写进了商品或备注；
/// - 商品与备注经常是同一句话，拼两遍。
enum BillText {
    /// 各家导出里表示「空」的占位符。
    private static let placeholders: Set<String> = [
        "/", "./", ".", "-", "—", "－", "无", "暂无", "n/a", "N/A"
    ]

    /// 营销/引流文案特征词。命中即整段丢弃——这类文本对记账没有任何信息量。
    private static let advertisementKeywords = [
        "领现金", "领红包", "领券", "优惠券", "打开拼多多", "打开淘宝", "打开京东",
        "抽奖", "福利", "去看看", "立即领取", "领取红包", "领取优惠", "广告",
        "下载APP", "下载 APP", "关注公众号", "扫码", "关注店铺", "积分兑换"
    ]

    /// 去掉首尾空白、合并连续空白，并把占位符归一成空串。
    static func normalized(_ raw: String?) -> String {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "·|,，;； "))
        if placeholders.contains(text) { return "" }
        return text
    }

    static func isAdvertisement(_ text: String) -> Bool {
        advertisementKeywords.contains { text.contains($0) }
    }

    /// 广告文案里常藏着品牌名（「打开拼多多，领更多现金红包」）。
    /// 商户列保留品牌比留整句有用，也比整段丢掉好——丢了就只剩一个金额。
    private static let brands = [
        "拼多多", "淘宝", "天猫", "京东", "美团", "饿了么", "抖音", "快手",
        "闲鱼", "小红书", "支付宝", "微信", "盒马", "唯品会", "苏宁"
    ]

    static func brand(in text: String) -> String? {
        brands.first { text.contains($0) }
    }

    /// 拼备注：逐段清洗 → 丢掉占位符与广告 → 去重 → 用「 · 」连接。
    static func composeNote(_ parts: [String?]) -> String? {
        var kept: [String] = []
        for raw in parts {
            let text = normalized(raw)
            guard !text.isEmpty, !isAdvertisement(text) else { continue }
            // 商品与备注常常是同一句，或其中一段是另一段的前缀。
            // 同名跳过；新段更短（被已有段包住）跳过；新段更长（包住已有段）就替换掉短的——
            // 「兰州拉面」之后再来「兰州拉面（加肉）」，要留信息多的那条。
            var merged = false
            for (index, existing) in kept.enumerated() {
                if existing == text || existing.contains(text) {
                    merged = true
                    break
                }
                if text.contains(existing) {
                    kept[index] = text
                    merged = true
                    break
                }
            }
            guard !merged else { continue }
            kept.append(text)
        }
        guard !kept.isEmpty else { return nil }
        return kept.joined(separator: " · ")
    }

    /// 商户/对方名同样要清洗：`/` 与广告文案都不该出现在「商户」里。
    /// 形如「」「/」「-」「./」「无」的占位值，展示层直接当作没有。
    static func isPlaceholder(_ value: String) -> Bool {
        placeholders.contains(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func composePayee(_ parts: [String?]) -> String? {
        // 先按正常规则清洗；全被广告词吃掉时再退一步找品牌名。
        if let note = composeNote(parts) { return note }
        for raw in parts {
            if let text = raw, let hit = brand(in: text) { return hit }
        }
        return nil
    }
}
