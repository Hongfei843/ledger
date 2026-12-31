import SwiftUI

/// 分级数字的字符串拆分（纯函数，便于单测）：
/// `"-¥12,345.06"` → `("-¥12,345", ".06")`；`"¥80.00"` → `("¥80", ".00")`。
enum NumericSplit {
    static func parts(fromFormatted text: String) -> (integer: String, fraction: String) {
        guard let dot = text.lastIndex(of: ".") else { return (text, "") }
        let whole = String(text[..<dot])
        let cents = String(text[dot...])
        guard !whole.isEmpty else { return (text, "") }
        return (whole, cents)
    }

    static func numericValue(fromFormatted text: String) -> Double {
        let cleaned = text
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "+", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(cleaned) ?? 0
    }
}

/// 轻账 2.0 统一金额数字组件（Florin 式「整数大、`.00` 小且灰」分级 + `.numericText(value:)` 带值滚动）。
/// 只使用 iOS 18 已有的 SwiftUI API；`accessibilityReduceMotion` 为 true 时不套 numericText 位移/插值。
struct LedgerNumericText: View {
    private let formattedText: String
    private let valueForInterpolation: Double
    private let size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design
    private let color: Color
    private let decimalsColor: Color
    private let decimalsRatio: CGFloat
    private let accessibilityText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        minor: Int64,
        size: CGFloat = 38,
        weight: Font.Weight? = nil,
        showSymbol: Bool = true,
        showSign: Bool = false,
        color: Color = .primary,
        decimalsColor: Color = Theme.textSecondary,
        decimalsRatio: CGFloat = 0.56
    ) {
        var formatted = Money.format(minor, showSign: showSign)
        if !showSymbol {
            formatted = formatted.replacingOccurrences(of: Money.symbol, with: "")
        }
        self.init(
            formattedText: formatted,
            valueForInterpolation: Double(minor),
            size: size,
            weight: weight,
            color: color,
            decimalsColor: decimalsColor,
            decimalsRatio: decimalsRatio,
            accessibilityText: Money.format(minor, showSign: showSign)
        )
    }

    /// 直接接收已经格式化好的 `Money.format` 字符串（供 `HeroAmountText` 等既有调用点无缝升级）。
    init(
        formattedText: String,
        size: CGFloat = 38,
        weight: Font.Weight? = nil,
        color: Color = .primary,
        decimalsColor: Color = Theme.textSecondary,
        decimalsRatio: CGFloat = 0.56
    ) {
        self.init(
            formattedText: formattedText,
            valueForInterpolation: NumericSplit.numericValue(fromFormatted: formattedText),
            size: size,
            weight: weight,
            color: color,
            decimalsColor: decimalsColor,
            decimalsRatio: decimalsRatio,
            accessibilityText: formattedText
        )
    }

    private init(
        formattedText: String,
        valueForInterpolation: Double,
        size: CGFloat,
        weight: Font.Weight?,
        color: Color,
        decimalsColor: Color,
        decimalsRatio: CGFloat,
        accessibilityText: String
    ) {
        self.formattedText = formattedText
        self.valueForInterpolation = valueForInterpolation
        self.size = size
        self.weight = weight ?? Theme.skinHeroWeight
        self.design = Theme.skinNumberDesign
        self.color = color
        self.decimalsColor = decimalsColor
        self.decimalsRatio = decimalsRatio
        self.accessibilityText = accessibilityText
    }

    var body: some View {
        let parts = NumericSplit.parts(fromFormatted: formattedText)
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            Text(parts.integer)
                .font(.system(size: size, weight: weight, design: design).monospacedDigit())
                .foregroundStyle(color)
                .kerning(size >= 30 ? -0.8 : -0.2)
            if !parts.fraction.isEmpty {
                Text(parts.fraction)
                    .font(.system(size: max(11, size * decimalsRatio), weight: .medium, design: design).monospacedDigit())
                    .foregroundStyle(decimalsColor)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.48)
        .modifier(NumericTransitionModifier(
            value: valueForInterpolation,
            reduceMotion: reduceMotion
        ))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

/// 把 `.contentTransition(.numericText(value:))` 包成独立条件修饰器：
/// 按 D8-d 规范「value 变化是唯一触发源；reduceMotion 时不套 transition」，同时避免 if/else 分支类型不一致。
private struct NumericTransitionModifier: ViewModifier {
    let value: Double
    let reduceMotion: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .contentTransition(.numericText(value: value))
                .animation(Theme.Motion.numericRoll, value: value)
        }
    }
}
