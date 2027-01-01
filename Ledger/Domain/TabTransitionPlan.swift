import Foundation
import CoreGraphics

/// 底栏切换的动效与方向规则：四个 Tab 胶囊统一滑动；根层横滑切 Tab 已移除。
enum TabTransitionPlan {
    /// 内容页顺序（不含正中央记一笔动作槽）。
    static let contentOrder: [LedgerTab] = [.today, .insights, .assets, .settings]

    /// 底栏实际槽位序号（左二 0/1、中央记一笔动作槽占 2、右二 3/4）。
    private static func barSlot(_ tab: LedgerTab) -> Int {
        switch tab {
        case .today: return 0
        case .insights: return 1
        case .assets: return 3
        case .settings: return 4
        }
    }

    /// 物理相邻页（胶囊槽位紧邻）：今天↔洞察（槽 0↔1）、资产↔设置（槽 3↔4）；洞察↔资产隔中央槽（1↔3）。
    /// 注意：胶囊滑动动画不再局限于物理相邻，任意两个不同 Tab 之间都滑动；此属性保留物理相邻语义供需要处查询。
    static func isAdjacent(_ from: LedgerTab, _ to: LedgerTab) -> Bool {
        abs(barSlot(from) - barSlot(to)) == 1
    }

    /// 选中胶囊是否播放滑动动画：任意两个不同 Tab 之间（含跨中央记一笔槽）统一滑动；reduceMotion 或同 Tab 返回 false。
    static func animatesPill(from: LedgerTab, to: LedgerTab, reduceMotion: Bool) -> Bool {
        from != to && !reduceMotion
    }

    /// 根层横滑切 Tab 已按产品拍板移除（彻底防误触）。参数保留兼容调用签名，恒返回 false。
    static func canSwipeTabs(
        detailOpen: Bool,
        sheetOpen: Bool,
        childHorizontalDragActive: Bool
    ) -> Bool {
        false
    }

    /// 根层横滑切 Tab 已禁用：纯函数契约同步收口，任意输入恒返回 nil。参数保留兼容调用签名。
    static func targetTabOnSwipe(
        current: LedgerTab,
        translationX: Double,
        velocityX: Double
    ) -> LedgerTab? {
        nil
    }

    /// 内容页在 `contentOrder` 中的下标（0 / 1 / 2 / 3），用于计算跨页相对方向。
    static func contentIndex(of tab: LedgerTab) -> Int {
        contentOrder.firstIndex(of: tab) ?? 0
    }

    /// 页面过渡方向：目标页在内容顺序右侧返回 1，左侧返回 -1，相同返回 0。
    static func pageDirection(from: LedgerTab, to: LedgerTab) -> CGFloat {
        let delta = contentIndex(of: to) - contentIndex(of: from)
        if delta > 0 { return 1 }
        if delta < 0 { return -1 }
        return 0
    }
}
