import XCTest
@testable import Ledger

/// 底栏隐藏状态机守门：token 幂等、嵌套 push、快速进出不闪回。
/// 真机仍需走查转场观感，这里先把纯逻辑时序钉死。
/// 注意：全部用同步测试 + 转 RunLoop，不用 async/@MainActor，避免 XCTest 与主队列调度互相等待。
final class LedgerTabBarStateTests: XCTestCase {

    private func spin(_ seconds: TimeInterval = 0.08) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func testEnterHidesOnlyItsOwnTab() {
        let state = LedgerTabBarState(showDelay: 0.01)
        state.enter(.today, token: UUID())
        XCTAssertTrue(state.hiddenTabs.contains(.today))
        XCTAssertFalse(state.hiddenTabs.contains(.insights))
        XCTAssertFalse(state.hiddenTabs.contains(.assets))
        XCTAssertFalse(state.hiddenTabs.contains(.settings))
    }

    func testDuplicateEnterWithSameTokenIsIdempotent() {
        let state = LedgerTabBarState(showDelay: 0.01)
        let token = UUID()
        state.enter(.today, token: token)
        state.enter(.today, token: token)
        state.leave(.today, token: token)
        spin()
        XCTAssertFalse(state.hiddenTabs.contains(.today), "同一实例重复 onAppear 不应让底栏永久消失")
    }

    func testTwoPushedPagesKeepBarHiddenUntilLastLeaves() {
        let state = LedgerTabBarState(showDelay: 0.01)
        let first = UUID()
        let second = UUID()
        state.enter(.today, token: first)
        state.enter(.today, token: second)
        state.leave(.today, token: first)
        spin()
        XCTAssertTrue(state.hiddenTabs.contains(.today), "栈里还有一层二级页时底栏不能提前恢复")
        state.leave(.today, token: second)
        spin()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testReenterWithinDelayCancelsPendingShow() {
        let state = LedgerTabBarState(showDelay: 0.05)
        let first = UUID()
        let second = UUID()
        state.enter(.today, token: first)
        state.leave(.today, token: first)
        state.enter(.today, token: second)
        spin(0.12)
        XCTAssertTrue(state.hiddenTabs.contains(.today), "转场瞬间接棒的页面应取消恢复，避免底栏闪回")
        state.leave(.today, token: second)
        spin(0.12)
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testLeavingUnknownTokenDoesNotReveal() {
        let state = LedgerTabBarState(showDelay: 0.01)
        state.enter(.insights, token: UUID())
        state.leave(.insights, token: UUID())
        spin()
        XCTAssertTrue(state.hiddenTabs.contains(.insights))
    }

    func testTabsHideIndependently() {
        let state = LedgerTabBarState(showDelay: 0.01)
        let todayToken = UUID()
        let assetsToken = UUID()
        state.enter(.today, token: todayToken)
        state.enter(.assets, token: assetsToken)
        state.leave(.today, token: todayToken)
        spin()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
        XCTAssertTrue(state.hiddenTabs.contains(.assets), "切到别的 Tab 不应影响仍在二级页的 Tab")
    }

    func testRevealIfAtRootSkipsPendingDelayWhenStackEmpty() {
        let state = LedgerTabBarState(showDelay: 0.05)
        let token = UUID()
        state.enter(.today, token: token)
        state.leave(.today, token: token)
        state.revealIfAtRoot(.today)
        // 不 spin 也应已恢复：根页出现时立即取消延迟，避免返回后底栏晚一拍。
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testRevealIfAtRootKeepsHiddenWhileChildStillPresent() {
        let state = LedgerTabBarState(showDelay: 0.01)
        state.enter(.today, token: UUID())
        state.revealIfAtRoot(.today)
        spin()
        XCTAssertTrue(state.hiddenTabs.contains(.today), "栈里仍有二级页时根页回调不能提前恢复底栏")
    }
}