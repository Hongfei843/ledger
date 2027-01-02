import SwiftUI

/// 等高指标带单项（轻账 2.0 M2-A）。
struct LedgerMetricItem {
    let title: String
    let value: String
    var valueColor: Color? = nil

    init(title: String, value: String, valueColor: Color? = nil) {
        self.title = title
        self.value = value
        self.valueColor = valueColor
    }
}

/// 全局等高指标带：首页主卡与洞察主卡共用，支持 2 或 3 项，统一上下 8pt 留白与轨道浅底。
struct LedgerMetricStrip: View {
    let items: [LedgerMetricItem]

    // 显式订阅皮肤与强调色：Theme 颜色用 UIColor 动态闭包读 UserDefaults，不订阅时换肤后横条会停留在旧皮肤色直到切页/切月才刷新
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
    @AppStorage(Theme.accentHexKey) private var accentHexRaw: String = Theme.defaultAccentHex

    init(items: [LedgerMetricItem]) {
        self.items = items
    }

    init(leftTitle: String, leftValue: String, rightTitle: String, rightValue: String) {
        self.items = [
            LedgerMetricItem(title: leftTitle, value: leftValue),
            LedgerMetricItem(title: rightTitle, value: rightValue)
        ]
    }

    var body: some View {
        let _ = skinIDRaw
        let _ = accentHexRaw
        return HStack(spacing: Theme.Spacing.m) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    LedgerHairline(axis: .vertical, length: 28)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(item.value)
                        .font(Theme.Fonts.amountM)
                        .monospacedDigit()
                        .foregroundStyle(item.valueColor ?? Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(
            Theme.accentSoft,
            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}
