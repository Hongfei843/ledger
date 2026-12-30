import XCTest

/// 真导航链路的黑盒 smoke：经过 LedgerApp 场景 → RootTabView → 真实 NavigationStack / fullScreenCover。
/// 只做只读操作（打开/返回/取消），不保存、不删除、不输入，不依赖流水条数，避免模拟器数据残留影响。
final class SmokeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(forceFirstRun: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        // NSArgumentDomain 优先级高于持久域且不写盘：稳定控制引导/应用锁，不污染容器数据。
        app.launchArguments += [
            "-onboarding.completed", forceFirstRun ? "NO" : "YES",
            "-security.lockEnabled", "NO"
        ]
        app.launch()
        return app
    }

    private func waitForHittable(
        _ element: XCUIElement,
        timeout: TimeInterval = 30,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // 用系统谓词等待（XCUITest 自己的轮询），不要在外层手写 0.2s 轮询狂刷快照——
        // 慢 Intel runner 上高频 exists/isHittable 快照会把 automation session 拖到 3 分钟超时。
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"),
            object: element
        )
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed {
            XCTFail("等待可点击超时：\(message) \(element)", file: file, line: line)
        }
    }

    private func waitForExist(
        _ element: XCUIElement,
        timeout: TimeInterval = 20,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if element.waitForExistence(timeout: timeout) { return }
        XCTFail("等待出现超时：\(message) \(element)", file: file, line: line)
    }

    private func waitForDisappear(
        _ element: XCUIElement,
        timeout: TimeInterval = 25,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // 不用 XCTNSPredicateExpectation("exists == false")：run 558 里元素其实已关闭，
        // 谓词等待却在慢快照上重试到超时，随后失败消息取 element.frame 又触发「No matches found」。
        // 直接低频轮询 exists（每 0.25s 一次），元素一消失即返回；失败消息也不再查询元素快照。
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("等待消失超时：\(message)", file: file, line: line)
    }

    /// 按 `accessibilityIdentifier` 找元素：不依赖 XCUITest 对 SwiftUI Menu / 按钮的 type 分类，
    /// 也不会被首页其它同名 label 干扰。锚点 identifier 见 TodayHomeView / EntrySheet / TransactionListView。
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func entryFab(in app: XCUIApplication) -> XCUIElement {
        element("today.entryFab", in: app)
    }

    /// SwiftUI 带 primaryAction 的 `Menu` 在 XCUITest 里可能报告 `isHittable == false`（框架层，不是被遮挡）。
    /// 只要 identifier 元素已存在且有可见 frame，就按其中心坐标发一次普通点击（不是长按，触发 primaryAction）。
    private func tapVisibleCenter(
        _ element: XCUIElement,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        waitForExist(element, timeout: 40, message, file: file, line: line)
        let frame = element.frame
        XCTAssertTrue(frame.width > 0 && frame.height > 0, "元素 frame 为空：\(message) \(frame)", file: file, line: line)
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    // MARK: - 1. 首次引导 → 点跳过 → 首页可交互
    func testOnboardingSkipReachesInteractiveToday() {
        let app = launch(forceFirstRun: true)

        let skip = app.buttons["跳过"]
        waitForExist(skip, timeout: 30, "引导页跳过按钮")
        waitForHittable(skip, timeout: 10, "引导页跳过按钮")
        skip.tap()
        // 等引导 cover 真正消失再操作首页：FAB 在 cover 下面也已存在，但此时不可交互。
        waitForDisappear(skip, timeout: 25, "引导页应关闭")

        // 底栏「设置」是普通 Button：可点即证明首页主界面已恢复交互，不是还压在引导 cover 下面。
        let settingsTab = app.buttons["设置"]
        waitForHittable(settingsTab, timeout: 30, "跳过引导后底栏设置 Tab")
        waitForExist(entryFab(in: app), timeout: 20, "跳过引导后的首页记一笔 FAB")
    }

    // MARK: - 2. 首页 FAB → 记一笔面板 → 取消（不保存）
    func testEntryOpensAndCancelsWithoutSaving() {
        let app = launch()
        let fab = entryFab(in: app)
        tapVisibleCenter(fab, "首页记一笔 FAB")

        let cancel = element("entry.cancel", in: app)
        waitForExist(cancel, timeout: 25, "记一笔取消按钮")
        waitForHittable(cancel, timeout: 15, "记一笔取消按钮")
        cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        waitForDisappear(cancel, timeout: 25, "记一笔面板应关闭")
        waitForExist(fab, timeout: 20, "取消后记一笔 FAB 仍存在")
    }

    // MARK: - 3. 底部 Tab → 设置 → 常用组合
    func testSettingsToQuickTemplates() {
        let app = launch()

        let settingsTab = app.buttons["设置"]
        waitForHittable(settingsTab, timeout: 30, "底栏设置 Tab")
        settingsTab.tap()

        let quickTemplates = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "常用组合")
        ).firstMatch
        waitForHittable(quickTemplates, timeout: 20, "设置页常用组合入口")
        quickTemplates.tap()

        waitForExist(app.navigationBars["常用组合"], timeout: 20, "常用组合页导航栏")
        let add = element("quickTemplates.add", in: app)
        waitForHittable(add, timeout: 15, "新建常用组合按钮")
    }
}
