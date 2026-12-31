import Foundation

/// 底栏切换的动效与手势守卫规则（Florin 规则：相邻短滑、跨页瞬移不横扫中间页；有 push 页禁切页手势）。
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

    /// 相邻页：今天↔洞察（槽 0↔1）、资产↔设置（槽 3↔4）；洞察↔资产中间隔中央动作槽（1↔3），不做长距离横扫。
    static func isAdjacent(_ from: LedgerTab, _ to: LedgerTab) -> Bool {
        abs(barSlot(from) - barSlot(to)) == 1
    }

    /// 选中胶囊是否播放滑动弹簧：跨多页 / reduceMotion 都返回 false（瞬移，不扫过中间槽）。
    static func animatesPill(from: LedgerTab, to: LedgerTab, reduceMotion: Bool) -> Bool {
        guard from != to else { return false }
        return isAdjacent(from, to: to) && !reduceMotion
    }

    /// 当前页面是否允许横滑切 Tab：有 push 详情页打开、弹窗/sheet 打开或子视图正在横滑（如 Hero 翻页）时禁止。
    static func canSwipeTabs(
        detailOpen: Bool,
        sheetOpen: Bool,
        childHorizontalDragActive: Bool
    ) -> Bool {
        !detailOpen && !sheetOpen && !childHorizontalDragActive
    }

    /// 横滑松手目标 Tab：左滑去下一个内容 Tab，右滑去上一个，不循环、跨页不自动补中间页。
    static func targetTabOnSwipe(
        current: LedgerTab,
        translationX: Double,
        velocityX: Double
    ) -> LedgerTab? {
        let predicted = translationX + velocityX * MonthReelMath.velocityPredictionSeconds
        guard abs(predicted) >= 48, let index = contentOrder.firstIndex(of: current) else { return nil }
        let nextIndex = predicted < 0 ? index + 1 : index - 1
        guard contentOrder.indices.contains(nextIndex) else { return nil }
        return contentOrder[nextIndex]
    }
}
