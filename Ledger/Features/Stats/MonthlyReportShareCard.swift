import SwiftUI

/// 月报分享图：不依赖任何环境变量，直接交给 `ImageRenderer` 渲染成 PNG。
struct MonthlyReportShareCard: View {
    let report: MonthlyReport
    let monthTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("轻账 · 月度报告")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(monthTitle)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
            }

            HStack(alignment: .bottom, spacing: 22) {
                amountColumn("收入", minor: report.incomeMinor, color: .primary)
                amountColumn("支出", minor: report.expenseMinor, color: .primary)
                amountColumn(report.netMinor >= 0 ? "结余" : "超支", minor: abs(report.netMinor), color: report.netMinor >= 0 ? .primary : .red)
            }

            if let rate = report.savingsRatePercent {
                HStack(spacing: 14) {
                    Text("储蓄率 \(rate)%")
                        .font(Theme.Fonts.sectionLabel)
                        .foregroundStyle(.secondary)
                    if let change = report.expenseChangePercent {
                        Text(change >= 0 ? "支出比上月多 \(change)%" : "支出比上月少 \(abs(change))%")
                            .font(Theme.Fonts.sectionLabel)
                            .foregroundStyle(change >= 0 ? Color.orange : Color.green)
                    }
                }
            }

            if !report.categories.isEmpty {
                Divider()
                VStack(spacing: 10) {
                    ForEach(Array(report.categories.prefix(5))) { category in
                        HStack(spacing: 10) {
                            Text(category.emoji)
                                .font(.system(size: 17))
                            Text(category.name)
                                .font(.system(size: 14, weight: .medium))
                            Spacer(minLength: 12)
                            Text("\(Int((category.share * 100).rounded()))%")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text(Money.format(category.amountMinor))
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                    }
                }
            }

            Text("共 \(report.txnsCount) 笔流水 · 由轻账本机生成，未上传任何数据")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .background(Theme.cardBackground)
    }

    private func amountColumn(_ title: String, minor: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(Money.format(minor))
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }
}
