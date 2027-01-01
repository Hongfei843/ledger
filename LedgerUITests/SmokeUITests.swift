import XCTest

/// 真导航链路的黑盒 smoke：经过 LedgerApp 场景 → RootTabView → 真实 NavigationStack / sheet / fullScreenCover。
/// 只做只读操作（打开/返回/取消），不保存、不删除、不输入，不依赖流水条数，避免模拟器数据残留影响。
/// 2.0 起记一笔入口改为底栏正中央「记一笔」（identifier `tabbar.entry`，点开弹面板不切 Tab），右下 FAB 已取消。
final class SmokeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(forceFirstRun: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        // NSArgumentDomain 优先级高于持久域且不写盘：稳定控制引导/应用锁/主题皮肤，不污染容器数据。
        app.launchArguments += [
            "-onboarding.completed", forceFirstRun ? "NO" : "YES",
            "-security.lockEnabled", "NO",
            "-ui.skinID", "pinePaper"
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
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("等待消失超时：\(message)", file: file, line: line)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func centerEntryButton(in app: XCUIApplication) -> XCUIElement {
        element("tabbar.entry", in: app)
    }

    // MARK: - 1. 首次引导 → 点跳过 → 首页可交互且底栏中央记一笔可见
    func testOnboardingSkipReachesInteractiveToday() {
        let app = launch(forceFirstRun: true)

        let skip = app.buttons["跳过"]
        waitForExist(skip, timeout: 30, "引导页跳过按钮")
        waitForHittable(skip, timeout: 10, "引导页跳过按钮")
        skip.tap()
        waitForDisappear(skip, timeout: 25, "引导页应关闭")

        let settingsTab = app.buttons["设置"]
        waitForHittable(settingsTab, timeout: 30, "跳过引导后底栏设置 Tab")
        waitForExist(centerEntryButton(in: app), timeout: 20, "底栏正中央记一笔入口应存在")
        // 右下 FAB 在 2.0 已取消，确认旧 FAB identifier 不再出现在底栏底栏之上（FAB 若残留属于回归）。
        XCTAssertFalse(element("today.entryFab", in: app).exists, "2.0 不应再出现右下角 today.entryFab")
    }

    // MARK: - 2. 底栏中央记一笔 → 弹面板且不切换当前 Tab → 取消（不保存）
    func testEntryOpensAndCancelsWithoutSaving() {
        let app = launch()

        // 先切到「洞察」Tab，验证中央记一笔动作键不会把当前 Tab 切走。
        let insightsTab = app.buttons["洞察"]
        waitForHittable(insightsTab, timeout: 30, "底栏洞察 Tab")
        insightsTab.tap()
        XCTAssertTrue(insightsTab.waitForExistence(timeout: 10))

        let entry = centerEntryButton(in: app)
        waitForHittable(entry, timeout: 25, "底栏中央记一笔按钮")
        entry.tap()

        let cancel = element("entry.cancel", in: app)
        waitForExist(cancel, timeout: 25, "记一笔取消按钮")
        waitForHittable(cancel, timeout: 15, "记一笔取消按钮")
        cancel.tap()

        waitForDisappear(cancel, timeout: 25, "记一笔面板应关闭")
        waitForExist(entry, timeout: 20, "取消后底栏记一笔按钮仍存在")
        // 不切 Tab 断言：洞察 Tab 仍处于选中态。
        XCTAssertTrue(insightsTab.isSelected, "点开/取消中央记一笔后不应切走当前 Tab（应仍在洞察）")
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

        waitForExist(app.staticTexts["常用组合"].firstMatch, timeout: 20, "常用组合页自绘顶栏标题")
        let add = element("quickTemplates.add", in: app)
        waitForHittable(add, timeout: 15, "新建常用组合按钮")
    }

    // MARK: - 4. 底部 Tab → 设置 → 导入账单 → 选择文件按钮可点（防导入入口回归，不实际弹系统选择器）
    func testSettingsToImportEntryChooseFileHittable() {
        let app = launch()

        let settingsTab = app.buttons["设置"]
        waitForHittable(settingsTab, timeout: 30, "底栏设置 Tab")
        settingsTab.tap()

        // 设置页顶部有 4 套皮肤卡后「导入账单」位于首屏下方折叠区外：先按需下滑直到进入可点击视野。
        let importRow = element("settings.importEntry", in: app)
        var swipes = 0
        while (!importRow.exists || !importRow.isHittable) && swipes < 5 {
            app.swipeUp()
            swipes += 1
        }
        waitForHittable(importRow, timeout: 20, "设置页导入账单入口（下滑后）")
        importRow.tap()

        waitForExist(app.staticTexts["导入账单"].firstMatch, timeout: 20, "导入账单页自绘顶栏标题")
        let chooseFile = element("import.chooseFile", in: app)
        waitForHittable(chooseFile, timeout: 25, "导入页选择文件按钮")
        XCTAssertTrue(chooseFile.isHittable, "导入页「选择文件」按钮必须真实可点击")
    }
}
