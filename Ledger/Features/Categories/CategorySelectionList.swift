import SwiftUI
import SwiftData

/// 分类选择列表：搜索筛选与常用组合共用。
///
/// 图标统一走 `CategoryIconView`，跟随设置里的 Emoji / 线条风格切换；
/// 选中后写回 binding 并调用 `dismiss()`：被 push 时返回上一页，作为 sheet 根视图时关闭弹层。
struct CategorySelectionList: View {
    let title: String
    let categories: [Category]
    @Binding var selection: UUID?
    var noneTitle: String = "全部"
    var headerMode: LedgerHeaderMode = .push
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(title, mode: headerMode)
            List {
            Section {
                row(title: noneTitle, isSelected: selection == nil) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(
                            Theme.subtleBackground,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                        )
                } action: {
                    selection = nil
                    dismiss()
                }

                ForEach(categories, id: \.id) { category in
                    row(title: category.name, isSelected: selection == category.id) {
                        CategoryIconView(category: category, size: 30)
                    } action: {
                        selection = category.id
                        dismiss()
                    }
                }
            }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func row<Icon: View>(
        title: String,
        isSelected: Bool,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                icon()
                Text(title)
                    .font(Theme.Fonts.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Theme.Spacing.s)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
