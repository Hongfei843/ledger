import Foundation
import CoreGraphics

/// 版面感知地基（docs39 §2.1）：把 Vision 的归一化坐标变成可单测的纯逻辑，不依赖 UIKit / Vision。
/// 坐标系与 Vision 一致：原点左下，x/y/w/h ∈ 0…1。
struct OCRPage {
    let lines: [OCRLine]

    init(lines: [OCRLine]) {
        self.lines = lines
    }

    /// 阅读顺序：从上到下（centerY 降序）、同一视觉行从左到右；并列用 lineID 稳定。
    var topDown: [OCRLine] {
        lines.sorted { lhs, rhs in
            if lhs.centerY != rhs.centerY { return lhs.centerY > rhs.centerY }
            if lhs.x != rhs.x { return lhs.x < rhs.x }
            return lhs.lineID < rhs.lineID
        }
    }

    /// 去掉状态栏（顶部 >0.945）与 Home 指示条（底部 <0.03）残留。
    var withoutChrome: OCRPage {
        OCRPage(lines: lines.filter { $0.centerY <= 0.945 && $0.centerY >= 0.03 })
    }

    /// 行聚类动态阈值：含金额符号（+/-/¥/￥/元）时更宽，避免主金额与同行的小字分家；
    /// 普通正文更紧，避免把相邻两行粘成一行。
    static func rowTolerance(containsMoneyHint: Bool, maxHeight: Double, minHeight: Double) -> Double {
        if containsMoneyHint {
            return max(0.016, maxHeight * 0.48)
        }
        return max(0.012, minHeight * 0.58)
    }

    /// 与给定行同属一个视觉行（centerY 距离 ≤ tolerance），行内按 x 升序。
    func row(of line: OCRLine, tolerance: Double = 0.016) -> [OCRLine] {
        lines
            .filter { abs($0.centerY - line.centerY) <= tolerance }
            .sorted { lhs, rhs in
                if lhs.x != rhs.x { return lhs.x < rhs.x }
                return lhs.lineID < rhs.lineID
            }
    }

    /// 标签右侧第一个片段（同视觉行、x ≥ 标签右缘；允许 0.004 的 OCR 抖动重叠）。
    func value(beside label: OCRLine, tolerance: Double = 0.016) -> OCRLine? {
        row(of: label, tolerance: tolerance)
            .filter { $0.lineID != label.lineID && $0.x >= label.maxX - 0.004 }
            .sorted { lhs, rhs in
                if lhs.x != rhs.x { return lhs.x < rhs.x }
                return lhs.lineID < rhs.lineID
            }
            .first
    }

    /// 全部视觉行（topDown 顺序；逐行取尚未归类的最近中心线，距行锚点 ≤ tolerance）。
    func clusteredRows(tolerance: Double = 0.016) -> [[OCRLine]] {
        var rows: [[OCRLine]] = []
        var anchors: [Double] = []
        for line in topDown {
            if let index = anchors.indices
                .filter({ abs(anchors[$0] - line.centerY) <= tolerance })
                .min(by: { abs(anchors[$0] - line.centerY) < abs(anchors[$1] - line.centerY) }) {
                rows[index].append(line)
            } else {
                rows.append([line])
                anchors.append(line.centerY)
            }
        }
        return rows.map { row in
            row.sorted { lhs, rhs in
                if lhs.x != rhs.x { return lhs.x < rhs.x }
                return lhs.lineID < rhs.lineID
            }
        }
    }
}

/// 金额 token 归一化（只作用于已锁定的金额 token，不污染商户名/备注）。
/// 纯函数；返回规范化后的普通十进制字符串（可带正负号），交给 `Money.parse` 统一转分。
enum OCRMoneyNormalizer {
    private static let circledMarkers: Set<Character> = ["?", "？", "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "○"]

    /// 如 "￥ 1,234.50" → "1234.50"；"9,42" → "9.42"；"−￥0.35" → "-0.35"；"0·500" → "0.500"。
    /// 没有任何数字返回 nil。
    static func canonicalToken(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // 全角数字/符号 → 半角；负号三种写法统一为 ASCII '-'。
        let fullwidthDigits = Array("０１２３４５６７８９")
        let asciiDigits = Array("0123456789")
        var mapped = ""
        for ch in s {
            if let digitIndex = fullwidthDigits.firstIndex(of: ch) {
                mapped.append(asciiDigits[digitIndex])
            } else {
                switch ch {
                case "．": mapped.append(".")
                case "，": mapped.append(",")
                case "＋": mapped.append("+")
                case "－", "−", "–", "—": mapped.append("-")
                case "￥": mapped.append("¥")
                case "＄": mapped.append("$")
                case "　": mapped.append(" ")
                default: mapped.append(ch)
                }
            }
        }
        s = mapped
        s.removeAll { circledMarkers.contains($0) || $0.isWhitespace }

        // 常见货币前缀/后缀与 OCR 把 ¥ 误读成 Y 的情况（只处理 token 两端的符号，不动中间文字）。
        for junk in ["¥", "$", "RMB", "CNY", "人民币", "元", "块"] {
            s = s.replacingOccurrences(of: junk, with: "")
        }
        if s.hasPrefix("Y") || s.hasPrefix("y") {
            s.removeFirst()
        } else if s.hasPrefix("+Y") || s.hasPrefix("+y") || s.hasPrefix("-Y") || s.hasPrefix("-y") {
            // 如 "+Y 0.50"：保留符号，只去掉 OCR 把 ¥ 误读成的 Y。
            s.remove(at: s.index(after: s.startIndex))
        }
        guard !s.isEmpty else { return nil }

        // 字母 O/o 与 l/I 只在 token 内已有数字时才纠成 0/1（避免把正常字母串当金额）。
        let hasDigit = s.contains { $0.isNumber }
        if hasDigit {
            var corrected = ""
            let chars = Array(s)
            for (index, ch) in chars.enumerated() {
                let prevIsNumeric = index > 0 && "0123456789.,·".contains(chars[index - 1])
                let nextIsNumeric = index + 1 < chars.count && "0123456789.,·".contains(chars[index + 1])
                if prevIsNumeric || nextIsNumeric {
                    switch ch {
                    case "O", "o": corrected.append("0")
                    case "l", "I": corrected.append("1")
                    default: corrected.append(ch)
                    }
                } else {
                    corrected.append(ch)
                }
            }
            s = corrected
        }

        // 只保留金额字符；如果过滤掉非金额字符后为空则失败。
        let allowed = Set("0123456789.,·+-")
        var filtered = String(s.filter { allowed.contains($0) })
        guard !filtered.isEmpty, filtered.contains(where: { $0.isNumber }) else { return nil }

        // 符号只允许在最前；中间多余的符号丢弃（OCR 常见 "¥ - 0.35"）。
        var sign = ""
        if filtered.hasPrefix("-") || filtered.hasPrefix("+") {
            sign = String(filtered.removeFirst())
        }
        filtered = String(filtered.filter { $0.isNumber || $0 == "." || $0 == "," || $0 == "·" })
        guard !filtered.isEmpty else { return nil }

        // 中点 OCR 误读 → 小数点。
        filtered = filtered.replacingOccurrences(of: "·", with: ".")

        // 逗号/点归一：同时存在时以最后一个为小数点（欧式 1.234,56）；只有逗号时 3 位且前缀非空视为千分位，否则当小数。
        if filtered.contains(".") && filtered.contains(",") {
            if let lastComma = filtered.lastIndex(of: ","), let lastDot = filtered.lastIndex(of: "."), lastComma > lastDot {
                filtered = filtered.replacingOccurrences(of: ".", with: "")
                filtered = filtered.replacingOccurrences(of: ",", with: ".")
            } else {
                filtered = filtered.replacingOccurrences(of: ",", with: "")
            }
        } else if filtered.contains(",") {
            let parts = filtered.split(separator: ",", omittingEmptySubsequences: false)
            let tail = parts.last.map(String.init) ?? ""
            let looksLikeThousands = parts.count >= 2 && tail.count == 3 && parts[0].count <= 3 && !parts[0].isEmpty
            if looksLikeThousands {
                filtered = filtered.replacingOccurrences(of: ",", with: "")
            } else if let lastComma = filtered.lastIndex(of: ",") {
                var prefix = String(filtered[..<lastComma]).replacingOccurrences(of: ",", with: "")
                let suffix = String(filtered[filtered.index(after: lastComma)...])
                if suffix.count > 2 {
                    prefix += suffix
                    filtered = prefix
                } else {
                    filtered = prefix + "." + suffix
                }
            }
        }

        // 多个小数点：保留最后一个作小数点，之前的合并为整数部分。
        let dots = filtered.indices.filter { filtered[$0] == "." }
        if dots.count > 1, let last = dots.last {
            let suffix = String(filtered[filtered.index(after: last)...])
            let prefix = String(filtered[..<last]).replacingOccurrences(of: ".", with: "")
            filtered = prefix + "." + suffix
        }

        // 小数部分超过 2 位（如 0·500）保留原值交给 Money.parse 四舍五入；不做主观截断。
        guard let first = filtered.first, first.isNumber else { return nil }

        // 去掉整数部分前导零（OCR 常见 +¥050 → 50；保留 "0.500" 的 0）。
        if let dot = filtered.firstIndex(of: ".") {
            var intPart = String(filtered[..<dot])
            let frac = String(filtered[dot...])
            while intPart.count > 1 && intPart.hasPrefix("0") { intPart.removeFirst() }
            if intPart.isEmpty { intPart = "0" }
            filtered = intPart + frac
        } else {
            while filtered.count > 1 && filtered.hasPrefix("0") { filtered.removeFirst() }
        }
        return sign + filtered
    }

    /// 规范 token 转分（正数保留、负号保留；调用方按用途取绝对值或判断方向）。
    static func minor(from raw: String) -> Int64? {
        guard let token = canonicalToken(raw) else { return nil }
        let unsigned = token.hasPrefix("+") ? String(token.dropFirst()) : token
        return Money.parse(unsigned)
    }

    /// 纯金额整行（用于 `amountIsCertain` 防状态栏电量「4」压过真正的 50 元）：
    /// 去掉货币符号/空格后必须只剩金额字符，且带小数、货币标记或「元/块」之一。
    static func isCertainWholeLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let hasMoneyMarker = trimmed.contains("¥") || trimmed.contains("￥") || trimmed.contains("$")
            || trimmed.contains("元") || trimmed.contains("块") || trimmed.contains("人民币")
        guard canonicalToken(trimmed) != nil else { return false }
        // 去掉允许的金额字符后必须不剩其它正文。
        var rest = trimmed
        for junk in ["¥", "￥", "$", "元", "块", "人民币", " ", "　"] {
            rest = rest.replacingOccurrences(of: junk, with: "")
        }
        let allowed = Set("0123456789.,·+-OolIYy")
        guard rest.allSatisfy({ allowed.contains($0) }) else { return false }
        let hasDecimalOrMarker = hasMoneyMarker || rest.contains(".") || rest.contains(",") || rest.contains("·")
        return hasDecimalOrMarker
    }
}

/// 截图交易状态词表（docs39 §2.2）：先做纯分类，接入 parser 后决定「跳过/保留/提示」。
enum OCRTransactionStatus: Equatable {
    case success
    case refund
    case failedOrClosed
    case neutral

    static let deadWords = ["交易关闭", "已关闭", "支付失败", "交易失败", "已撤销", "已取消", "已失效", "已退单"]
    static let refundWords = ["已退款", "退款成功", "退款到账", "部分退款"]
    static let incomeWords = ["已存入零钱", "收款到账", "已到账"]
    static let expenseWords = ["支付成功", "付款成功", "已支付", "待付款", "使用零钱支付"]

    /// 判定顺序：失败/关闭优先（不把失败当成功）→ 退款（保留）→ 收入 → 支出 → 中性。
    static func classify(_ text: String) -> OCRTransactionStatus {
        if deadWords.contains(where: { text.contains($0) }) { return .failedOrClosed }
        if refundWords.contains(where: { text.contains($0) }) { return .refund }
        if incomeWords.contains(where: { text.contains($0) }) { return .success }
        if expenseWords.contains(where: { text.contains($0) }) { return .success }
        if text.contains("收/支") && text.contains("/") { return .neutral }
        return .neutral
    }
}
