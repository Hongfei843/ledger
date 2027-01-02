import SwiftUI

/// 记一笔键盘 2.2.1 重排（按用户真机反馈）：5 列 × 4 行纸面键帽。
/// - 左侧 3 列放数字与小数点（`1-9` + 底行 `.` `0` `C`）；
/// - 第 4 列 `+` `−` `×` `÷` 从上到下竖着排一列；
/// - 第 5 列顶格退格 `⌫`，下方 `=` 为竖向 3×1 大主键（高 = 3 个键高 + 2 个间距，底部与左侧第 4 行像素级对齐）。
/// 采用 HStack 包 5 个 VStack 列布局，不使用 Grid 跨行占位机制，彻底避免跨行列错位。
struct EntryK5Keypad: View {
    var activeOperator: CalcOp? = nil
    let onDigit: (String) -> Void
    let onDecimal: () -> Void
    let onOperator: (CalcOp) -> Void
    let onClear: () -> Void
    let onBackspace: () -> Void
    let onEquals: () -> Void

    static let keySpacing: CGFloat = 6
    static let keyHeight: CGFloat = 44
    static let equalsHeight: CGFloat = keyHeight * 3 + keySpacing * 2

    var body: some View {
        HStack(alignment: .top, spacing: Self.keySpacing) {
            VStack(spacing: Self.keySpacing) {
                digitKey("1")
                digitKey("4")
                digitKey("7")
                decimalKey
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: Self.keySpacing) {
                digitKey("2")
                digitKey("5")
                digitKey("8")
                digitKey("0")
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: Self.keySpacing) {
                digitKey("3")
                digitKey("6")
                digitKey("9")
                clearKey
            }
            .frame(maxWidth: .infinity)

            // 第 4 列：加减乘除竖排一列
            VStack(spacing: Self.keySpacing) {
                operatorKey(CalcOp.plus)
                operatorKey(CalcOp.minus)
                operatorKey(CalcOp.multiply)
                operatorKey(CalcOp.divide)
            }
            .frame(maxWidth: .infinity)

            // 第 5 列：顶部退格，下方 3×1 竖大等号
            VStack(spacing: Self.keySpacing) {
                backspaceKey
                equalsKey
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func digitKey(_ digit: String) -> some View {
        Button {
            onDigit(digit)
        } label: {
            Text(digit)
                .font(Theme.Fonts.keypad)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .keycapStyle()
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(digit)
    }

    private var decimalKey: some View {
        Button {
            onDecimal()
        } label: {
            Text(".")
                .font(Theme.Fonts.keypad)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .keycapStyle()
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("小数点")
    }

    private func operatorKey(_ op: CalcOp) -> some View {
        let active = activeOperator == op
        return Button {
            onOperator(op)
        } label: {
            Text(op.symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background {
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .fill(active ? Theme.accentSoft : Theme.keycapBackground)
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(active ? Theme.accent : Theme.hairline, lineWidth: 1)
                }
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(op.accessibilityLabel)
    }

    private var clearKey: some View {
        Button {
            onClear()
        } label: {
            Text("C")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .keycapStyle()
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("清除")
    }

    private var backspaceKey: some View {
        Button {
            onBackspace()
        } label: {
            Text("⌫")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .keycapStyle()
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("删除一位")
    }

    private var equalsKey: some View {
        Button {
            onEquals()
        } label: {
            Text("=")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight * 3 + Self.keySpacing * 2)
                .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("等于")
    }
}
