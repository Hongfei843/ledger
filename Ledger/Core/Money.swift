import Foundation

/// 金额工具：一切金额以「分」为单位的 Int64 存储，禁止 Double。
enum Money {
    static let symbol = "¥"

    // MARK: - 格式化

    /// 123456 -> "¥1,234.56"
    static func format(_ minor: Int64, showSign: Bool = false) -> String {
        let negative = minor < 0
        let magnitude = negative ? (minor == Int64.min ? Int64.max : -minor) : minor
        let yuan = magnitude / 100
        let cents = magnitude % 100
        let centsText = cents < 10 ? "0\(cents)" : "\(cents)"
        var text = symbol + groupDigits(yuan) + "." + centsText
        if negative {
            text = "-" + text
        } else if showSign && minor > 0 {
            text = "+" + text
        }
        return text
    }

    /// 123456 -> "1,234.56"（不带货币符号）
    static func formatPlain(_ minor: Int64) -> String {
        let negative = minor < 0
        let magnitude = negative ? (minor == Int64.min ? Int64.max : -minor) : minor
        let yuan = magnitude / 100
        let cents = magnitude % 100
        let centsText = cents < 10 ? "0\(cents)" : "\(cents)"
        let text = groupDigits(yuan) + "." + centsText
        return negative ? "-" + text : text
    }

    /// 123456 -> "1234.56"（无千分位，供 CSV / 机器解析使用）
    ///
    /// 为什么单独一个：`formatPlain` 会输出 `1,234.56`，直接拼进 CSV 会把一列拆成两列，
    /// 用户拿 Excel 打开就看到错位的表；CSV 里金额一律不带分隔符。
    static func csvText(_ minor: Int64) -> String {
        rawText(minor)
    }

    private static func groupDigits(_ value: Int64) -> String {
        let digits = String(value)
        guard digits.count > 3 else { return digits }
        var result = ""
        var counter = 0
        for ch in digits.reversed() {
            if counter == 3 {
                result = "," + result
                counter = 0
            }
            result = String(ch) + result
            counter += 1
        }
        return result
    }

    /// 123456 -> "1234.56"（无符号、无千分位，用于输入框回填）
    static func rawText(_ minor: Int64) -> String {
        let negative = minor < 0
        let magnitude = negative ? (minor == Int64.min ? Int64.max : -minor) : minor
        let yuan = magnitude / 100
        let cents = magnitude % 100
        let centsText = cents < 10 ? "0\(cents)" : "\(cents)"
        let text = "\(yuan).\(centsText)"
        return negative ? "-" + text : text
    }

    // MARK: - 解析

    /// "¥1,234.56" / "1234.56" / "1234" -> 123456
    /// 支持两种千分位写法：`1,234.56`（逗号千分位）与 `1.234,56`（欧洲格式，点千分位 + 逗号小数）。
    /// 超出 Int64 可表示范围（±9.2e18 分）返回 nil：用户输入宁可不接受，也不静默变成极值。
    static func parse(_ text: String) -> Int64? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        for junk in [symbol, "，", " ", "元"] {
            s = s.replacingOccurrences(of: junk, with: "")
        }
        guard !s.isEmpty else { return nil }
        // 分隔符归一化：逗号在最后一个点之后 → 欧洲格式（点作千分位、逗号作小数点）
        if let comma = s.lastIndex(of: ","), let dot = s.lastIndex(of: "."), comma > dot {
            s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        } else {
            s = s.replacingOccurrences(of: ",", with: "")
        }
        guard let value = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN else {
            return nil
        }
        let scaled = value * 100
        guard scaled <= Decimal(Int64.max), scaled >= Decimal(Int64.min) else {
            return nil
        }
        return minor(value)
    }

    /// 绝对值（分）。`abs(Int64.min)` 会 trap，这里饱和到 Int64.max。
    static func absMinor(_ minor: Int64) -> Int64 {
        minor == Int64.min ? Int64.max : abs(minor)
    }

    // MARK: - Decimal 互转

    static func decimal(_ minor: Int64) -> Decimal {
        Decimal(minor) / 100
    }

    /// 四舍五入到「分」。超出 Int64 可表示范围时饱和到极值：
    /// 内部计算结果宁可显式钳制，也不要依赖 `NSDecimalNumber.int64Value` 对越界值的未定义行为。
    static func minor(_ value: Decimal) -> Int64 {
        var scaled = value * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        if rounded >= Decimal(Int64.max) { return Int64.max }
        if rounded <= Decimal(Int64.min) { return Int64.min }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
