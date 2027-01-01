import SwiftUI

// 轻账 2.0 M2-A 全局纸面顶栏（非玻璃、实色纸面 + 单层细描边，零阴影，替代系统液态玻璃返回/操作胶囊）。
//
// 标准接入范式（供二级页 / Sheet 替换任务参考）：
// 1. 外层改为 `VStack(spacing: 0) { LedgerPushHeader("页面标题", ...); 原内容 }`
//    （原内容若是 ScrollView/List/Form 保持其滚动结构不变，顶栏固定在滚动区上方）；
// 2. 外层容器挂 `.background(Theme.pageBackground)`（常驻页可加 `.ignoresSafeArea()` 到背景色）与
//    `.toolbar(.hidden, for: .navigationBar)`；
// 3. **移除**原页面内容上的系统导航栏标题与 inline 显示模式修饰器，以及原导航栏 `.toolbar { ... }`，
//    把原 toolbar 里的按钮动作与功能完整迁移到 `trailing` 闭包中（文字按钮套 `.ledgerHeaderCapsule()`，
//    图标按钮直接用 `LedgerIconButton(systemName:label:action:)`）；
// 4. push 页默认 `mode: .push`（左键 chevron.left，默认调 `dismiss()`；如需自定义返回逻辑传 `onLeading`）；
//    Sheet 页传 `mode: .sheet`（左键 xmark，默认关闭 Sheet）；
//    UI 测试若按 identifier 找关闭键，传 `closeIdentifier`（默认 `ledgerHeader.back` / `ledgerHeader.close`）；
// 5. 标题保持纯文本 label = `title`（不挂自定义 identifier），保证 XCUITest `app.staticTexts["页面标题"]` 可直接命中。

enum LedgerHeaderMode {
    case push
    case sheet
}

struct LedgerPushHeader<Trailing: View>: View {
    let title: String
    let mode: LedgerHeaderMode
    let subtitle: String?
    let closeIdentifier: String?
    let onLeading: (() -> Void)?
    let trailing: Trailing

    @Environment(\.dismiss) private var dismiss

    init(
        _ title: String,
        mode: LedgerHeaderMode = .push,
        subtitle: String? = nil,
        closeIdentifier: String? = nil,
        onLeading: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.mode = mode
        self.subtitle = subtitle
        self.closeIdentifier = closeIdentifier
        self.onLeading = onLeading
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    leadingButton
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        trailing
                    }
                }
                titleContent
                    .padding(.horizontal, 64)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.xs)
            .frame(minHeight: 56)

            LedgerHairline()
        }
        .background(Theme.pageBackground)
    }

    private var leadingButton: some View {
        Button {
            if let onLeading {
                onLeading()
            } else {
                dismiss()
            }
        } label: {
            Image(systemName: mode == .push ? "chevron.left" : "xmark")
                .font(.system(size: mode == .push ? 15 : 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Theme.cardBackground, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Theme.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .push ? "返回" : "关闭")
        .accessibilityIdentifier(closeIdentifier ?? (mode == .push ? "ledgerHeader.back" : "ledgerHeader.close"))
    }

    private var titleContent: some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .multilineTextAlignment(.center)
    }
}

extension LedgerPushHeader where Trailing == EmptyView {
    init(
        _ title: String,
        mode: LedgerHeaderMode = .push,
        subtitle: String? = nil,
        closeIdentifier: String? = nil,
        onLeading: (() -> Void)? = nil
    ) {
        self.init(
            title,
            mode: mode,
            subtitle: subtitle,
            closeIdentifier: closeIdentifier,
            onLeading: onLeading,
            trailing: { EmptyView() }
        )
    }
}

private struct LedgerHeaderCapsuleModifier: ViewModifier {
    let tint: Color
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(enabled ? tint : Theme.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

extension View {
    /// 纸面顶栏右侧文字按钮外壳（「保存」「编辑」「完成」等）：34pt 纸面实色视觉块 + 44pt 触控热区，无玻璃无阴影。
    func ledgerHeaderCapsule(tint: Color = Theme.accent, enabled: Bool = true) -> some View {
        modifier(LedgerHeaderCapsuleModifier(tint: tint, enabled: enabled))
    }
}
