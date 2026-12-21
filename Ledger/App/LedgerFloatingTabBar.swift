import SwiftUI
import QuartzCore

/// 底部导航栏：4 个 Tab 等宽（今天 / 洞察 / 资产 / 设置）。
/// 记一笔入口改为「今天」页右下角悬浮按钮：轻点记账，长按弹出语音 / 文字菜单，
/// 不再占用 Tab 栏中枢位置；设置重新回到 Tab 栏，不再藏进首页角标。
struct LedgerFloatingTabBar: View {
    @Binding var selection: LedgerTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 选中胶囊用同一份几何在 Tab 之间滑动。
    @Namespace private var pill

    private let tabs: [LedgerTab] = [.today, .insights, .assets, .settings]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { tab in
                tabButton(tab)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(height: Theme.Layout.tabBarHeight)
        .background {
            // 实底贴边栏：不再用悬浮玻璃胶囊，内容滚到栏下是干脆的边界，不会透出半截图例。
            Theme.tabBarFill.ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.divider)
                .frame(height: 0.5)
                .allowsHitTesting(false)
        }
    }

    private func tabButton(_ tab: LedgerTab) -> some View {
        let selected = selection == tab
        return Button {
            guard selection != tab else { return }
            Haptics.selection()
            let started = CACurrentMediaTime()
            PerfMetrics.measureFrameCommit("tabSwitch:\(tab.title)") {
                selection = tab
            }
            DispatchQueue.main.async {
                PerfMetrics.record("tabBuild:\(tab.title)", seconds: CACurrentMediaTime() - started)
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .frame(height: 22)
                Text(tab.title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                        .fill(Theme.accentSoft)
                        .matchedGeometryEffect(id: "tabPill", in: pill)
                        .animation(Theme.Motion.resolved(.spring(response: 0.24, dampingFraction: 0.9), reduceMotion: reduceMotion), value: selection)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
