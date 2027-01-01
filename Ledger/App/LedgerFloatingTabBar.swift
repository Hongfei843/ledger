import SwiftUI
import QuartzCore

/// 轻账 2.0 底部导航栏：「四页面 + 中央记一笔」5 槽自绘非玻璃实底栏。
/// 左二「今天 / 洞察」+ 正中央「记一笔」动作键（弹面板、不切 Tab）+ 右二「资产 / 设置」；右下 FAB 已取消。
/// 选中胶囊：同一份 `matchedGeometryEffect` 整块滑动；任意 Tab 间统一短滑弹簧穿过中央键背后，reduceMotion 瞬切。
struct LedgerFloatingTabBar: View {
    @Binding var selection: LedgerTab
    var onEntry: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue

    /// 选中胶囊共享几何。
    @Namespace private var pill

    private let tabs: [LedgerTab] = [.today, .insights, .assets, .settings]

    var body: some View {
        HStack(spacing: 0) {
            tabButton(tabs[0])
                .zIndex(1)
            tabButton(tabs[1])
                .zIndex(1)
            entrySlot
                .zIndex(10)
            tabButton(tabs[2])
                .zIndex(1)
            tabButton(tabs[3])
                .zIndex(1)
        }
        .padding(.horizontal, Theme.Spacing.s)
        .frame(height: Theme.Layout.tabBarHeight)
        .background {
            Theme.tabBarFill
                .padding(.bottom, -8)
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private func selectTab(_ tab: LedgerTab) {
        guard selection != tab else {
            Haptics.tap()
            return
        }
        Haptics.selection()
        withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
            selection = tab
        }
    }

    private func tabButton(_ tab: LedgerTab) -> some View {
        let selected = selection == tab
        return Button {
            selectTab(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .frame(height: 22)
                Text(tab.title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.Radius.tabPill, style: .continuous)
                        .fill(Theme.accentSoft)
                        .matchedGeometryEffect(id: "tabPill", in: pill)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 正中央「记一笔」动作键：主题实色圆钮 + tabBar 实色外环（纯几何分层，不用阴影/玻璃）+ 小字标签。
    /// 点开弹记一笔面板，不改变 `selection`（不切 Tab）。
    private var entrySlot: some View {
        Button {
            Haptics.tap()
            onEntry()
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    // 与底栏同色的实色底衬：选中胶囊横穿槽 2 时完全隐入中央槽背后，不露出花角，也不遮槽 1/槽 3 静止胶囊。
                    RoundedRectangle(cornerRadius: Theme.Radius.tabPill, style: .continuous)
                        .fill(Theme.tabBarFill)
                        .frame(width: 60, height: 58)
                    Circle()
                        .fill(Theme.tabBarFill)
                        .frame(width: 54, height: 54)
                    Circle()
                        .fill(Theme.accentSolid)
                        .frame(width: 42, height: 42)
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(height: 50)
                Text("记一笔")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
            }
            .offset(y: 4)
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.94, pressedOpacity: 0.92))
        .accessibilityLabel("记一笔")
        .accessibilityHint("打开记一笔面板，不切换当前页面")
        .accessibilityIdentifier("tabbar.entry")
    }
}
