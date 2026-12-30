import XCTest
@testable import Ledger

/// 手动调度器：捕获 `LedgerTabBarState` 的延迟恢复任务，由测试显式触发。
/// 不再依赖 `DispatchQueue.main.asyncAfter` 与 RunLoop 的真实时间——慢 runner/并行测试下也不会假失败。
private final class ManualShowScheduler {
    private var jobs: [(delay: TimeInterval, work: () -> Void)] = []

    var pendingCount: Int { jobs.count }
    var lastDelay: TimeInterval? { jobs.last?.delay }

    func schedule(delay: TimeInterval, work: @escaping () -> Void) {
        jobs.append((delay, work))
    }

    func runAll() {
        while !jobs.isEmpty {
            let job = jobs.removeFirst()
            job.work()
        }
    }
}

/// 底栏隐藏状态机守门：token 幂等、嵌套 push、快速进出不闪回。
/// 真机仍需走查转场观感，这里先把纯逻辑时序钉死。
final class LedgerTabBarStateTests: XCTestCase {

    private func makeState(showDelay: TimeInterval = 0.01) -> (LedgerTabBarState, ManualShowScheduler) {
        let scheduler = ManualShowScheduler()
        let state = LedgerTabBarState(showDelay: showDelay, scheduleShow: { delay, work in
            scheduler.schedule(delay: delay, work: work)
        })
        return (state, scheduler)
    }

    func testEnterHidesOnlyItsOwnTab() {
        let (state, _) = makeState()
        state.enter(.today, token: UUID())
        XCTAssertTrue(state.hiddenTabs.contains(.today))
        XCTAssertFalse(state.hiddenTabs.contains(.insights))
        XCTAssertFalse(state.hiddenTabs.contains(.assets))
        XCTAssertFalse(state.hiddenTabs.contains(.settings))
    }

    func testDuplicateEnterWithSameTokenIsIdempotent() {
        let (state, scheduler) = makeState()
        let token = UUID()
        state.enter(.today, token: token)
        state.enter(.today, token: token)
        state.leave(.today, token: token)
        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertEqual(scheduler.lastDelay ?? 0, 0.01, accuracy: 0.0001)
        scheduler.runAll()
        XCTAssertFalse(state.hiddenTabs.contains(.today), "同一实例重复 onAppear 不应让底栏永久消失")
    }

    func testTwoPushedPagesKeepBarHiddenUntilLastLeaves() {
        let (state, scheduler) = makeState()
        let first = UUID()
        let second = UUID()
        state.enter(.today, token: first)
        state.enter(.today, token: second)
        state.leave(.today, token: first)
        scheduler.runAll()
        XCTAssertTrue(state.hiddenTabs.contains(.today), "栈里还有一层二级页时底栏不能提前恢复")
        state.leave(.today, token: second)
        scheduler.runAll()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testReenterWithinDelayCancelsPendingShow() {
        let (state, scheduler) = makeState(showDelay: 0.05)
        let first = UUID()
        let second = UUID()
        state.enter(.today, token: first)
        state.leave(.today, token: first)
        XCTAssertEqual(scheduler.pendingCount, 1)
        // 慢转场里新页在旧页延迟恢复之前出现：enter 清掉待恢复 token，旧任务即使稍后执行也必须作废。
        state.enter(.today, token: second)
        scheduler.runAll()
        XCTAssertTrue(state.hiddenTabs.contains(.today), "转场瞬间接棒的页面应取消恢复，避免底栏闪回")
        state.leave(.today, token: second)
        scheduler.runAll()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testLeavingUnknownTokenDoesNotReveal() {
        let (state, scheduler) = makeState()
        state.enter(.insights, token: UUID())
        state.leave(.insights, token: UUID())
        scheduler.runAll()
        XCTAssertTrue(state.hiddenTabs.contains(.insights))
    }

    func testTabsHideIndependently() {
        let (state, scheduler) = makeState()
        let todayToken = UUID()
        let assetsToken = UUID()
        state.enter(.today, token: todayToken)
        state.enter(.assets, token: assetsToken)
        state.leave(.today, token: todayToken)
        scheduler.runAll()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
        XCTAssertTrue(state.hiddenTabs.contains(.assets), "切到别的 Tab 不应影响仍在二级页的 Tab")
    }

    func testRevealIfAtRootSkipsPendingDelayWhenStackEmpty() {
        let (state, scheduler) = makeState(showDelay: 0.05)
        let token = UUID()
        state.enter(.today, token: token)
        state.leave(.today, token: token)
        state.revealIfAtRoot(.today)
        // 不调度也应已恢复：根页出现时立即取消延迟，避免返回后底栏晚一拍。
        XCTAssertFalse(state.hiddenTabs.contains(.today))
        // 之前排队的旧回调即使被触发也必须失效。
        scheduler.runAll()
        XCTAssertFalse(state.hiddenTabs.contains(.today))
    }

    func testRevealIfAtRootKeepsHiddenWhileChildStillPresent() {
        let (state, scheduler) = makeState()
        state.enter(.today, token: UUID())
        state.revealIfAtRoot(.today)
        scheduler.runAll()
        XCTAssertTrue(state.hiddenTabs.contains(.today), "栈里仍有二级页时根页回调不能提前恢复底栏")
    }
}
