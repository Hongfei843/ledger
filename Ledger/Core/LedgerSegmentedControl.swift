import SwiftUI

/// 全局唯一分段选项（轻账 2.0 M2-A）。
struct LedgerSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var accessibilityLabel: String? = nil
    var accessibilityIdentifier: String? = nil

    var id: String { title }

    init(
        value: Value,
        title: String,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil
    ) {
        self.value = value
        self.title = title
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
    }
}

/// 全局唯一分段控件：浅灰/浅灰紫轨道（`subtleBackground`）+ 纸面实白选中块（`cardBackground`）+ 主题色选中字。
/// - 内块视觉高 33pt、横内边距 14pt；视觉轨道高 39pt（含 3pt 内边距），每个按钮触控热区 ≥44pt；
/// - 选中块用 `matchedGeometryEffect` 平滑移动，动效走 `Theme.Motion.resolved` 兼容减少动态效果；
/// - 组件内不做触感反馈，统一由调用方在 `onSelect` 中按需触发一次，避免重复震动。
struct LedgerSegmentedControl<Value: Hashable>: View {
    let options: [LedgerSegmentedOption<Value>]
    @Binding var selection: Value
    var onSelect: ((Value) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ns

    init(
        options: [LedgerSegmentedOption<Value>],
        selection: Binding<Value>,
        onSelect: ((Value) -> Void)? = nil
    ) {
        self.options = options
        self._selection = selection
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                segmentButton(option)
            }
        }
        .padding(.horizontal, 3)
        .frame(minHeight: 44)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.subtleBackground)
                .frame(height: 39)
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
        }
    }

    @ViewBuilder
    private func segmentButton(_ option: LedgerSegmentedOption<Value>) -> some View {
        let selected = selection == option.value
        let button = Button {
            guard selection != option.value else { return }
            withAnimation(Theme.Motion.resolved(Theme.Motion.springKind, reduceMotion: reduceMotion)) {
                selection = option.value
            }
            onSelect?(option.value)
        } label: {
            Text(option.title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 14)
                .frame(height: 33)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .fill(Theme.cardBackground)
                            .overlay {
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                            .matchedGeometryEffect(id: "selectedSegment", in: ns)
                    }
                }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(option.accessibilityLabel ?? option.title)
        .accessibilityAddTraits(selected ? .isSelected : [])

        if let identifier = option.accessibilityIdentifier {
            button.accessibilityIdentifier(identifier)
        } else {
            button
        }
    }
}
