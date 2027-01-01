import XCTest
@testable import Ledger

/// M2-A 根导航与触感反馈守门（反馈 3/4/5）：
/// Haptics 60ms 按类型节流纯函数契约 + RootTabView / LedgerFloatingTabBar / TabTransitionPlan / Haptics 源码契约。
final class RootNavigationM2ATests: XCTestCase {

    // MARK: - Haptics 60ms 节流纯函数

    func testHapticsMinimumIntervalConstantIs60Milliseconds() {
        XCTAssertEqual(Haptics.minimumInterval, 0.06)
        XCTAssertEqual(Haptics.minimumInterval, 0.06, accuracy: 0.000_001)
    }

    func testHapticsFirstCallDeliversWhenLastIsNil() {
        for kind in ["success", "warning", "selection", "tap"] {
            XCTAssertTrue(Haptics.shouldDeliver(kind: kind, now: 100.0, last: nil), "\(kind) 首次调用必须放行")
            XCTAssertTrue(Haptics.shouldDeliver(kind: kind, now: 0.0, last: nil))
        }
    }

    func testHapticsRepeatWithin60msIsSuppressed() {
        let last = 100.0
        for now in [100.0, 100.001, 100.03, 100.059] {
            XCTAssertFalse(
                Haptics.shouldDeliver(kind: "selection", now: now, last: last),
                "距上次仅 \(now - last)s（<60ms）同类震动必须拦截"
            )
        }
    }

    func testHapticsDeliverAtExactly60msAndBeyond() {
        let last = 100.0
        XCTAssertTrue(Haptics.shouldDeliver(kind: "selection", now: 100.06, last: last), "恰好 60ms 到达间隔上限必须放行")
        XCTAssertTrue(Haptics.shouldDeliver(kind: "selection", now: 100.061, last: last))
        XCTAssertTrue(Haptics.shouldDeliver(kind: "selection", now: 101.0, last: last))
        // 小数值起点同样验证 60ms 边界
        XCTAssertTrue(Haptics.shouldDeliver(kind: "tap", now: 0.16, last: 0.10))
        XCTAssertFalse(Haptics.shouldDeliver(kind: "tap", now: 0.159, last: 0.10))
    }

    func testHapticsClockRollbackDoesNotStarveDelivery() {
        XCTAssertTrue(Haptics.shouldDeliver(kind: "warning", now: 99.0, last: 100.0), "时间回拨 now < last 必须容错放行")
        XCTAssertTrue(Haptics.shouldDeliver(kind: "warning", now: 0, last: 100.0))
    }

    func testHapticsThrottleRuleAppliesPerKindIndependently() {
        let now = 100.03
        // selection 刚在 100.0 放行，30ms 后被拦截；此时 tap 若没有自己的放行记录（last 传各自的 lastDelivered）不受影响
        let selectionLast: TimeInterval? = 100.0
        let tapLast: TimeInterval? = nil
        XCTAssertFalse(Haptics.shouldDeliver(kind: "selection", now: now, last: selectionLast))
        XCTAssertTrue(Haptics.shouldDeliver(kind: "tap", now: now, last: tapLast))
        // 不同 kind 各自用自己的 last 查表即可互不干扰
        let lastByKind: [String: TimeInterval] = ["selection": 100.0, "tap": 99.0]
        XCTAssertFalse(Haptics.shouldDeliver(kind: "selection", now: now, last: lastByKind["selection"]))
        XCTAssertTrue(Haptics.shouldDeliver(kind: "tap", now: now, last: lastByKind["tap"]))
        XCTAssertTrue(Haptics.shouldDeliver(kind: "success", now: now, last: lastByKind["success"]))
    }

    // MARK: - 源码契约守门（仅读取本次负责的文件）

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
    }

    private func readSource(_ relativePath: String) -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testRootTabViewRemovesRootSwipeGestureAndAccentHapticObserver() {
        let source = readSource("Ledger/App/RootTabView.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertFalse(source.contains("rootTabSwipeGesture"), "根层横滑手势属性与挂载必须全部删除")
        XCTAssertFalse(source.contains(".simultaneousGesture(rootTabSwipeGesture)"))
        XCTAssertFalse(source.contains("rootSwipeVelocityX"), "根层横滑速度采样必须删除")
        XCTAssertFalse(source.contains("lastTabSwitchAdjacent"), "相邻/跨页分支状态必须删除")
        XCTAssertFalse(source.contains("onChange(of: accentHex)"), "主题色变化不得再额外触发一次 Haptics.selection 造成双震")
        XCTAssertFalse(source.contains("PanVelocityEstimator"), "RootTabView 不再使用根手势速度估算器")
    }

    func testRootTabViewKeepsTabBarMountedInSafeAreaInsetWithHitTestingAndA11yGuards() {
        let source = readSource("Ledger/App/RootTabView.swift")
        XCTAssertFalse(source.contains("if !tabBarState.hiddenTabs.contains(selectedTab)"), "safeAreaInset 内不得再条件拆除底栏")
        XCTAssertTrue(source.contains("LedgerTabBarState(showDelay: 0)"), "tabBarState 恢复延迟必须为 0")

        guard let insetStart = source.range(of: ".safeAreaInset(edge: .bottom, spacing: 0)")?.lowerBound,
              let insetEnd = source.range(of: ".onOpenURL", range: insetStart..<source.endIndex)?.lowerBound else {
            XCTFail("未找到完整 safeAreaInset 到底部修饰器区间")
            return
        }
        let insetBlock = String(source[insetStart..<insetEnd])
        XCTAssertTrue(insetBlock.contains("LedgerFloatingTabBar("), "safeAreaInset 内必须常驻挂载 LedgerFloatingTabBar")
        XCTAssertFalse(insetBlock.contains("if !tabBarState.hiddenTabs"), "safeAreaInset 内不得有条件移除分支")
        XCTAssertTrue(insetBlock.contains("opacity(isTabBarHiddenForCurrentTab ? 0 : 1)"))
        XCTAssertTrue(insetBlock.contains("allowsHitTesting(!isTabBarHiddenForCurrentTab)"))
        XCTAssertTrue(insetBlock.contains("accessibilityHidden(isTabBarHiddenForCurrentTab)"))
        XCTAssertTrue(source.contains("private var isTabBarHiddenForCurrentTab: Bool"))
        XCTAssertTrue(source.contains("Theme.pageBackground"), "隐藏底栏的 inset 区域底色必须铺 Theme.pageBackground")
    }

    func testRootTabViewTabLayerUsesDirectionalOffsetAndUnifiedSpring() {
        let source = readSource("Ledger/App/RootTabView.swift")
        guard let layerStart = source.range(of: "private func tabLayer<Content: View>")?.lowerBound,
              let layerEnd = source.range(of: "private func handleIncomingURL", range: layerStart..<source.endIndex)?.lowerBound else {
            XCTFail("未找到 tabLayer 实现区间")
            return
        }
        let layerBlock = String(source[layerStart..<layerEnd])
        XCTAssertTrue(layerBlock.contains("TabContentHost("), "TabContentHost 包装必须保留")
        XCTAssertTrue(layerBlock.contains("TabTransitionPlan.contentIndex(of:"), "tabLayer 方向应基于 contentIndex 计算")
        XCTAssertTrue(layerBlock.contains(".offset(x: horizontalOffset)"))
        XCTAssertTrue(layerBlock.contains(".allowsHitTesting("))
        XCTAssertTrue(layerBlock.contains(".accessibilityElement(children:"))
        XCTAssertTrue(layerBlock.contains(".spring(response: 0.30, dampingFraction: 0.86)"))
        XCTAssertTrue(source.contains("withAnimation(.spring(response: 0.30, dampingFraction: 0.86))"), "switchToTab 统一弹簧节奏")
    }

    func testFloatingTabBarSharesPillSlidesAcrossAllTabsAndKeepsAnchors() {
        let source = readSource("Ledger/App/LedgerFloatingTabBar.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("matchedGeometryEffect(id: \"tabPill\", in: pill)"), "同一 Namespace 胶囊共享几何必须保留")
        XCTAssertTrue(source.contains("withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion))"))
        XCTAssertFalse(source.contains("withTransaction"), "跨页瞬移 withTransaction 分支必须删除")
        XCTAssertTrue(source.contains(".zIndex(1)"), "tabButton 层级 zIndex(1)")
        XCTAssertTrue(source.contains(".zIndex(10)"), "entrySlot 层级 zIndex(10) 高于滑动胶囊")
        XCTAssertTrue(source.contains(".frame(width: 54, height: 54)"), "中央键实色外环扩为 54pt 圆")

        // UI smoke / 无障碍锚点必须完整保留
        XCTAssertTrue(source.contains("\"tabbar.entry\""))
        XCTAssertTrue(source.contains("accessibilityLabel(\"记一笔\")"))
        XCTAssertTrue(source.contains("accessibilityLabel(tab.title)"))
        XCTAssertTrue(source.contains(".isSelected"))
        XCTAssertTrue(source.contains("Theme.tabBarFill"))
    }

    func testTabTransitionPlanSourceMatchesUnifiedPillAndDisabledSwipeContract() {
        let source = readSource("Ledger/Domain/TabTransitionPlan.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("from != to && !reduceMotion"))
        XCTAssertTrue(source.contains("static func contentIndex(of tab: LedgerTab) -> Int"))
        XCTAssertTrue(source.contains("static func pageDirection(from: LedgerTab, to: LedgerTab) -> CGFloat"))
        XCTAssertTrue(source.contains("static func canSwipeTabs("), "canSwipeTabs 签名保留兼容")
        XCTAssertTrue(source.contains("static func targetTabOnSwipe("), "targetTabOnSwipe 签名保留兼容")
    }

    func testHapticsSourceImplementsPerKindThrottleBeforeGenerators() {
        let source = readSource("Ledger/Core/Haptics.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("static let minimumInterval: TimeInterval = 0.06"))
        XCTAssertTrue(source.contains("shouldDeliver(kind:"))
        XCTAssertTrue(source.contains("NSLock"), "节流时间戳字典必须由锁保护")
        XCTAssertEqual(source.components(separatedBy: "guard isEnabled else { return }").count - 1, 4, "四个公开入口均须先检查开关")
        for kind in ["\"success\"", "\"warning\"", "\"selection\"", "\"tap\""] {
            XCTAssertTrue(source.contains("passesThrottle(kind: \(kind))"), "缺少 \(kind) 类型的节流闸门")
        }
    }

    func testModifiedSourceFilesContainZeroForbiddenSubstrings() {
        let files = [
            "Ledger/App/RootTabView.swift",
            "Ledger/App/LedgerFloatingTabBar.swift",
            "Ledger/Domain/TabTransitionPlan.swift",
            "Ledger/Core/Haptics.swift"
        ]
        let forbidden = [".shadow(", "glassEffect", "SectorMark", ".fileImporter("]
        for file in files {
            let source = readSource(file)
            XCTAssertFalse(source.isEmpty)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "\(file) 不得包含禁用子串 \(token)")
            }
        }
    }
}
