import SwiftUI

/// 会话级的视觉件：卡片、图标底、分区标题、按压反馈。
///
/// 为什么单独开一个文件：这三类是「一改就要全站一致」的东西，散落在各页面里就会慢慢走形
/// （之前就出现过 5 种字号、3 种图标底、2 种卡片内边距）。这里只放结构，不放业务。
extension View {
    /// 标准卡片：纸白底 + 0.5pt 描边 + 极轻投影。
    ///
    /// 投影只给浅色：深色背景下投影看不出层次，反而会在卡片周围糊一圈灰。
    /// 1.1 起与 Theme.cardStyle 共用同一份实现，保留方法名是为了不动既有调用点。
    func ledgerSurface(
        radius: CGFloat = Theme.Radius.card,
        padding: CGFloat? = nil
    ) -> some View {
        cardStyle(radius: radius, padding: padding)
    }
}


/// 图标底：统一 12pt 圆角 + 12% 同色底，让 emoji/线条图标与品牌色图标看起来是同一套。
struct LedgerIconTile: View {
    let symbol: String
    var tint: Color = Theme.accent
    var size: CGFloat = 36
    var symbolSize: CGFloat = 15

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
    }
}

/// 分区标题：全站统一成「小、稳、灰」的一行，不再用系统 Section header 的大写字距。
struct LedgerSectionLabel: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }
}

/// 按压反馈：0.97 缩放 + 轻微降透明度，替代默认的灰色高亮，点击手感更「有回应」。
/// 全 App 唯一的按压样式（1.1 起合并了原来的 SoftPressButtonStyle）。
/// 数值取原 SoftPress 那一档：卡片和宫格 tile 面积大，缩放 0.975 已足够"按下去"，
/// 用 0.97 会连相邻元素一起晃。
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.975
    var pressedOpacity: CGFloat = 0.88

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, scale: scale, pressedOpacity: pressedOpacity)
    }

    private struct PressableBody: View {
        let configuration: PressableStyle.Configuration
        let scale: CGFloat
        let pressedOpacity: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
                .opacity(configuration.isPressed ? pressedOpacity : 1)
                .animation(Theme.Motion.resolved(.spring(response: 0.24, dampingFraction: 0.78), reduceMotion: reduceMotion), value: configuration.isPressed)
        }
    }
}

/// 数值列：中等字重 + 等宽数字，金额行统一走这个，避免各页面字重乱跳。
struct LedgerAmount: View {
    let text: String
    var size: CGFloat = 15
    var weight: Font.Weight = .semibold
    var color: Color = .primary

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .monospacedDigit()
            .foregroundStyle(color)
    }
}

/// 五个页面共用的月份切换条：左右箭头 + 月份胶囊（点开可选最近 13 个月）。
/// 之前明细、统计、报销、月报各写一份，箭头粗细、胶囊宽度、字号都不一致。
struct LedgerMonthSwitcher: View {
    @Binding var monthAnchor: Date
    var showsYear: Bool = true
    var onPrevious: (() -> Void)? = nil
    var onNext: (() -> Void)? = nil

    private var title: String {
        (showsYear ? DateFormatter.ledgerMonthYear : DateFormatter.ledgerMonthOnly).string(from: monthAnchor)
    }

    private var canGoNext: Bool {
        let anchorStart = AppCalendar.monthInterval(containing: monthAnchor).start
        let currentStart = AppCalendar.monthInterval(containing: Date()).start
        return anchorStart < currentStart
    }

    private var months: [Date] {
        let start = AppCalendar.monthInterval(containing: Date()).start
        return (0..<13).compactMap { offset in
            AppCalendar.gregorian.date(byAdding: .month, value: -offset, to: start)
        }
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            arrow("chevron.left", disabled: false) {
                if let onPrevious { onPrevious() } else { shift(-1) }
            }
            Menu {
                ForEach(months, id: \.self) { month in
                    Button {
                        monthAnchor = month
                    } label: {
                        if AppCalendar.gregorian.isDate(month, equalTo: monthAnchor, toGranularity: .month) {
                            Label(monthLabel(month), systemImage: "checkmark")
                        } else {
                            Text(monthLabel(month))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.accent)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent.opacity(0.7))
                }
                .padding(.horizontal, 12)
                .frame(minWidth: 76, minHeight: 44)
                .contentShape(Rectangle())
            }
            arrow("chevron.right", disabled: onNext == nil && !canGoNext) {
                if let onNext { onNext() } else { shift(1) }
            }
            Spacer(minLength: 0)
        }
    }

    private func monthLabel(_ date: Date) -> String {
        DateFormatter.ledgerMonthYear.string(from: date)
    }

    private func arrow(_ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Theme.accent)
                .frame(width: 32, height: 32)
                .background(Theme.subtleBackground, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(symbol == "chevron.left" ? "上个月" : "下个月")
    }

    private func shift(_ delta: Int) {
        if let next = AppCalendar.gregorian.date(byAdding: .month, value: delta, to: monthAnchor) {
            monthAnchor = next
        }
    }
}


extension Account {
    /// 账户名常常就等于类型名（「现金」「信用卡」），这时再显示一次类型没有信息量。
    /// 列表、资产总览、资产页副标题统一走这里，避免每处各写一遍判断。
    var typeSubtitle: String? {
        type.displayName == displayName ? nil : type.displayName
    }
}

extension DateFormatter {
    /// 月份切换条每帧刷新时复用，避免在 body 求值里反复创建 DateFormatter。
    static let ledgerMonthYear: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = AppCalendar.gregorian
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    static let ledgerMonthOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = AppCalendar.gregorian
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月"
        return formatter
    }()
}
