import SwiftUI

/// 记账键盘：左侧 3 列数字（含小数点与退格），右侧一列「清空 / + / − / =」。
/// 加减是为了「午饭 28 + 咖啡 32」这种一次记多笔的日常场景，不必退出去再记一条。
struct EntryKeypad: View {
    let onDigit: (String) -> Void
    let onDot: () -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void
    let onOperator: (String) -> Void
    let onEquals: () -> Void

    private let digitRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"]
    ]

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(spacing: Theme.Spacing.s) {
                ForEach(digitRows, id: \.self) { row in
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(row, id: \.self) { key in
                            keyButton(key) { onDigit(key) }
                        }
                    }
                }
                HStack(spacing: Theme.Spacing.s) {
                    keyButton(".") { onDot() }
                    keyButton("0") { onDigit("0") }
                    keyButton("⌫") { onBackspace() }
                }
            }

            VStack(spacing: Theme.Spacing.s) {
                keyButton("C", tint: Theme.textSecondary) { onClear() }
                keyButton("+", tint: Theme.accent) { onOperator("+") }
                keyButton("−", tint: Theme.accent) { onOperator("-") }
                keyButton("=", tint: Theme.accent) { onEquals() }
            }
            .frame(width: 54)
        }
        .padding(.horizontal, Theme.Spacing.l)
    }

    private func keyButton(_ title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.keypad)
                .foregroundStyle(tint ?? .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}
