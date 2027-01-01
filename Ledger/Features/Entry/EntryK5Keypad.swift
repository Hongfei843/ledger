import SwiftUI

/// 记一笔 2.0 K-5 键盘：5 列 × 4 行共 20 键，`+` `−` `×` `÷` 全部独立成键。
/// - 键帽视觉高 44pt（触控热区同为 44pt），间距与 5 列分类网格同为 6pt，左右边距同为 16pt；
/// - 末行 `.` `0` 各一列，`=` 跨第 3–5 列（`.gridCellColumns(3)`）；
/// - 纸面键帽细描边零底唇，`=` 实色主题色白字主键，运算符用主题色。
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

    var body: some View {
        Grid(horizontalSpacing: Self.keySpacing, verticalSpacing: Self.keySpacing) {
            GridRow {
                digitKey("1")
                digitKey("2")
                digitKey("3")
                operatorKey(CalcOp.plus)
                operatorKey(CalcOp.minus)
            }
            GridRow {
                digitKey("4")
                digitKey("5")
                digitKey("6")
                operatorKey(CalcOp.multiply)
                operatorKey(CalcOp.divide)
            }
            GridRow {
                digitKey("7")
                digitKey("8")
                digitKey("9")
                clearKey
                backspaceKey
            }
            GridRow {
                decimalKey
                digitKey("0")
                equalsKey
                    .gridCellColumns(3)
            }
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
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel("等于")
    }
}
