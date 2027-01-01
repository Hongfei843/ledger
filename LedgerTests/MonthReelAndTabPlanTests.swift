import XCTest
@testable import Ledger

/// 月份胶片拨盘物理数学、Hero 横滑、底栏统一胶囊滑动/根层横滑禁用规则与 2.0 版本号防倒退规则单测。
final class MonthReelAndTabPlanTests: XCTestCase {
    private let calendar = AppCalendar.gregorian

    // MARK: - Month Reel 下拉橡皮筋与展开阈值

    func testPullRubberBandInsideAndBeyondLimit() {
        XCTAssertEqual(MonthReelMath.dampedPullHeight(rawTranslationY: 40), 40, accuracy: 0.001)
        XCTAssertEqual(MonthReelMath.dampedPullHeight(rawTranslationY: MonthReelMath.pullTravelLimit), MonthReelMath.pullTravelLimit, accuracy: 0.001)
        let beyond = MonthReelMath.dampedPullHeight(rawTranslationY: 200)
        let expected = MonthReelMath.pullTravelLimit + (200 - MonthReelMath.pullTravelLimit) * 0.28
        XCTAssertEqual(beyond, expected, accuracy: 0.001)
        XCTAssertEqual(MonthReelMath.rubberBandDamping, 0.28, accuracy: 0.0001)
    }

    func testOpenOnReleaseUsesVelocityInertiaPrediction() {
        // 纯位移不到阈值
        XCTAssertFalse(MonthReelMath.shouldExpandOnRelease(translationY: 30, velocityY: 0))
        XCTAssertTrue(MonthReelMath.shouldExpandOnRelease(translationY: 60, velocityY: 0))
        // 位移 20 + 速度 300 pt/s * 0.16s = 48 → 预估 68 ≥ 56 触发展开
        XCTAssertTrue(MonthReelMath.shouldExpandOnRelease(translationY: 20, velocityY: 300))
        // 往上甩（负速度）不展开
        XCTAssertFalse(MonthReelMath.shouldExpandOnRelease(translationY: 50, velocityY: -500))
        XCTAssertEqual(MonthReelMath.velocityPredictionSeconds, 0.16, accuracy: 0.0001)
    }

    // MARK: - 胶片搓动连续位置、边界橡皮筋与吸附

    func testHorizontalContinuousPositionFollowsFingerDirection() {
        // 手指向左搓 174pt（-174）→ 中心位置向更新月份（下标 +1）移动
        let pos = MonthReelMath.continuousPosition(selectedIndex: 5, translationX: -174, cardStep: 174, count: 10)
        XCTAssertEqual(pos, 6.0, accuracy: 0.0001)
        // 向右搓 → 向更早月份移动
        let posLeft = MonthReelMath.continuousPosition(selectedIndex: 5, translationX: 87, cardStep: 174, count: 10)
        XCTAssertEqual(posLeft, 4.5, accuracy: 0.0001)
        // 左边界外（index 0 还向右搓 1 格）施加 0.28 阻尼
        let edge = MonthReelMath.continuousPosition(selectedIndex: 0, translationX: 174, cardStep: 174, count: 10)
        XCTAssertEqual(edge, -0.28, accuracy: 0.0001)
    }

    func testSnapIndexUsesHalfCardAndVelocityPrediction() {
        XCTAssertEqual(MonthReelMath.snappedIndex(selectedIndex: 5, translationX: -100, velocityX: 0, cardStep: 174, count: 10), 6)
        XCTAssertEqual(MonthReelMath.snappedIndex(selectedIndex: 5, translationX: -20, velocityX: 0, cardStep: 174, count: 10), 5)
        // 轻拂（位移只有 10pt 但速度 1000 pt/s）惯性落点跨过半格 → 吸附到下一月
        XCTAssertEqual(MonthReelMath.snappedIndex(selectedIndex: 5, translationX: -10, velocityX: -1000, cardStep: 174, count: 10), 6)
        // 边界不越界
        XCTAssertEqual(MonthReelMath.snappedIndex(selectedIndex: 0, translationX: 500, velocityX: 0, cardStep: 174, count: 10), 0)
        XCTAssertEqual(MonthReelMath.snappedIndex(selectedIndex: 9, translationX: -900, velocityX: -3000, cardStep: 174, count: 10), 9)
    }

    func testHeroTwoPageHorizontalSwipeSnap() {
        XCTAssertEqual(MonthReelMath.heroPageOnRelease(currentPage: 0, translationX: -120, velocityX: 0, pageWidth: 360), 1)
        XCTAssertEqual(MonthReelMath.heroPageOnRelease(currentPage: 1, translationX: 120, velocityX: 0, pageWidth: 360), 0)
        XCTAssertEqual(MonthReelMath.heroPageOnRelease(currentPage: 0, translationX: -10, velocityX: 0, pageWidth: 360), 0)
        // 速度轻拂切到第 2 页
        XCTAssertEqual(MonthReelMath.heroPageOnRelease(currentPage: 0, translationX: -8, velocityX: -900, pageWidth: 360), 1)
    }

    func testMonthStartsOrderedAndBounded() {
        let now = date(2026, 12, 20)
        let months = MonthReelMath.monthStarts(earliestTxnDate: nil, now: now, defaultMonthsBack: 24, calendar: calendar)
        XCTAssertEqual(months.count, 24)
        XCTAssertEqual(months.last, date(2026, 12, 1, hour: 0))
        for i in 1..<months.count {
            XCTAssertLessThan(months[i - 1], months[i], "月份序列必须 oldest → newest 严格升序")
        }

        let earliest = date(2024, 2, 10)
        let extended = MonthReelMath.monthStarts(earliestTxnDate: earliest, now: now, defaultMonthsBack: 24, calendar: calendar)
        XCTAssertEqual(extended.first, date(2024, 2, 1, hour: 0), "有超出默认窗口的更早记账月份时自动向前延伸到最早记账月")
        XCTAssertGreaterThan(extended.count, months.count)

        let hugeGap = MonthReelMath.monthStarts(earliestTxnDate: date(2010, 1, 1), now: now, defaultMonthsBack: 24, maxMonths: 60, calendar: calendar)
        XCTAssertLessThanOrEqual(hugeGap.count, 60, "超长历史最多保留 maxMonths 格胶片，防止无限拉长")
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour)) ?? Date()
    }

    // MARK: - PanVelocityEstimator

    func testVelocityEstimatorComputesPointsPerSecondAndResets() {
        var estimator = PanVelocityEstimator()
        estimator.record(time: 100.00, value: 0)
        estimator.record(time: 100.05, value: 50)
        estimator.record(time: 100.10, value: 100)
        XCTAssertEqual(estimator.velocityPerSecond, 1_000, accuracy: 5)
        estimator.reset()
        XCTAssertEqual(estimator.velocityPerSecond, 0)
    }

    // MARK: - TabTransitionPlan 底栏规则

    func testTabPhysicalAdjacencyAndUnifiedPillAnimation() {
        // 物理相邻语义保留：今天↔洞察（槽 0↔1）、资产↔设置（槽 3↔4）
        XCTAssertTrue(TabTransitionPlan.isAdjacent(.today, .insights))
        XCTAssertTrue(TabTransitionPlan.isAdjacent(.insights, .today))
        XCTAssertTrue(TabTransitionPlan.isAdjacent(.assets, .settings))
        XCTAssertTrue(TabTransitionPlan.isAdjacent(.settings, .assets))
        XCTAssertFalse(TabTransitionPlan.isAdjacent(.today, .settings))
        XCTAssertFalse(TabTransitionPlan.isAdjacent(.insights, .assets), "物理相邻仍指胶囊槽位紧邻（隔中央键不物理相邻）")
        XCTAssertFalse(TabTransitionPlan.isAdjacent(.today, .today))

        // 胶囊动画不再局限于物理相邻：所有 12 个有序不同 Tab 对均滑动，reduceMotion 全部不滑，同 Tab 不滑
        var crossPairsChecked = 0
        for from in LedgerTab.allCases {
            for to in LedgerTab.allCases {
                if from == to {
                    XCTAssertFalse(TabTransitionPlan.animatesPill(from: from, to: to, reduceMotion: false), "同一 Tab 不播放胶囊滑动")
                    XCTAssertFalse(TabTransitionPlan.animatesPill(from: from, to: to, reduceMotion: true))
                } else {
                    crossPairsChecked += 1
                    XCTAssertTrue(TabTransitionPlan.animatesPill(from: from, to: to, reduceMotion: false), "\(from) → \(to) 胶囊必须滑动")
                    XCTAssertFalse(TabTransitionPlan.animatesPill(from: from, to: to, reduceMotion: true), "reduceMotion 下 \(from) → \(to) 必须关闭动画")
                }
            }
        }
        XCTAssertEqual(crossPairsChecked, 12)
        XCTAssertTrue(TabTransitionPlan.animatesPill(from: .insights, to: .assets, reduceMotion: false), "洞察↔资产跨中央键也滑动")
        XCTAssertTrue(TabTransitionPlan.animatesPill(from: .today, to: .settings, reduceMotion: false), "今天↔设置跨中央键也滑动")
    }

    func testRootSwipeTabsAlwaysDisabledRegardlessOfGuards() {
        // 3 个布尔参数的全部 8 组真值组合 + 额外全 false 复核（≥9 组断言）恒为 false
        var combinationsChecked = 0
        for detailOpen in [false, true] {
            for sheetOpen in [false, true] {
                for childHorizontalDragActive in [false, true] {
                    combinationsChecked += 1
                    XCTAssertFalse(
                        TabTransitionPlan.canSwipeTabs(
                            detailOpen: detailOpen,
                            sheetOpen: sheetOpen,
                            childHorizontalDragActive: childHorizontalDragActive
                        ),
                        "根层横滑切 Tab 已移除，任意参数组合都必须返回 false"
                    )
                }
            }
        }
        XCTAssertFalse(TabTransitionPlan.canSwipeTabs(detailOpen: false, sheetOpen: false, childHorizontalDragActive: false))
        XCTAssertEqual(combinationsChecked, 8)
    }

    func testTargetTabOnSwipeAlwaysReturnsNil() {
        let translations: [Double] = [-200, -120, -100, -48, -10, 0, 10, 48, 100, 120, 200]
        let velocities: [Double] = [-1000, -300, 0, 300, 1000]
        for current in LedgerTab.allCases {
            for translationX in translations {
                for velocityX in velocities {
                    XCTAssertNil(
                        TabTransitionPlan.targetTabOnSwipe(current: current, translationX: translationX, velocityX: velocityX),
                        "根层横滑禁用后 targetTabOnSwipe 对任意输入必须恒返回 nil"
                    )
                }
            }
        }
        XCTAssertNil(TabTransitionPlan.targetTabOnSwipe(current: .today, translationX: -200, velocityX: 0))
        XCTAssertNil(TabTransitionPlan.targetTabOnSwipe(current: .insights, translationX: -100, velocityX: 0))
        XCTAssertNil(TabTransitionPlan.targetTabOnSwipe(current: .settings, translationX: 120, velocityX: 0))
    }

    func testContentIndexAndPageDirection() {
        XCTAssertEqual(TabTransitionPlan.contentOrder, [.today, .insights, .assets, .settings])
        XCTAssertEqual(TabTransitionPlan.contentIndex(of: .today), 0)
        XCTAssertEqual(TabTransitionPlan.contentIndex(of: .insights), 1)
        XCTAssertEqual(TabTransitionPlan.contentIndex(of: .assets), 2)
        XCTAssertEqual(TabTransitionPlan.contentIndex(of: .settings), 3)

        XCTAssertEqual(TabTransitionPlan.pageDirection(from: .today, to: .settings), 1)
        XCTAssertEqual(TabTransitionPlan.pageDirection(from: .settings, to: .today), -1)
        XCTAssertEqual(TabTransitionPlan.pageDirection(from: .insights, to: .assets), 1)
        XCTAssertEqual(TabTransitionPlan.pageDirection(from: .assets, to: .insights), -1)
        XCTAssertEqual(TabTransitionPlan.pageDirection(from: .today, to: .today), 0)

        for from in LedgerTab.allCases {
            for to in LedgerTab.allCases {
                let delta = TabTransitionPlan.contentIndex(of: to) - TabTransitionPlan.contentIndex(of: from)
                let expected: CGFloat = delta > 0 ? 1 : (delta < 0 ? -1 : 0)
                XCTAssertEqual(TabTransitionPlan.pageDirection(from: from, to: to), expected)
            }
        }
    }

    // MARK: - 2.0 版本号与构建号防倒退（M0 / S-4）

    func testVersioningRulesBuildNumberNeverRegresses() {
        XCTAssertEqual(VersioningRules.buildNumber(runNumber: 586), 586)
        XCTAssertEqual(VersioningRules.buildNumber(runNumber: 700), 700)
        XCTAssertEqual(VersioningRules.buildNumber(runNumber: 1), 586)
        XCTAssertEqual(VersioningRules.buildNumber(runNumber: 2), 587)
        // 删库重建区间 (1..<586) 内严格递增且全部 ≥586
        var previous = VersioningRules.minimumBuildNumber - 1
        for run in 1..<586 {
            let build = VersioningRules.buildNumber(runNumber: run)
            XCTAssertGreaterThanOrEqual(build, 586)
            XCTAssertGreaterThan(build, previous)
            previous = build
        }
        // 正常区间 (586...) 内严格递增
        previous = 585
        for run in 586...700 {
            let build = VersioningRules.buildNumber(runNumber: run)
            XCTAssertGreaterThan(build, previous)
            previous = build
        }
    }

    func testVersioningRulesMarketingDefaultAndMilestoneOverride() {
        XCTAssertEqual(VersioningRules.marketingVersion(runNumber: 586), "2.0.586")
        XCTAssertEqual(VersioningRules.marketingVersion(runNumber: 587, override: "2.0.0"), "2.0.0")
        XCTAssertEqual(VersioningRules.marketingVersion(runNumber: 587, override: "   "), "2.0.587")
        XCTAssertEqual(VersioningRules.marketingVersion(runNumber: 587, override: " 2.0.1 "), "2.0.1")
    }

    func testBuildWorkflowUses20PrefixAndMonotonicBuildStep() {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        url.appendPathComponent(".github/workflows/build.yml")
        let yaml = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        XCTAssertFalse(yaml.isEmpty, "应能读取 .github/workflows/build.yml")
        XCTAssertTrue(yaml.contains("2.0.${RUN}"), "build.yml 日常默认版本模板应为 2.0.<run>")
        XCTAssertTrue(yaml.contains("585 + RUN"), "build.yml 应含删库重建时 585 + run 防倒退计算")
        XCTAssertTrue(yaml.contains("\"$RUN\" -lt 586"))
        XCTAssertFalse(yaml.contains("format('1.0."), "不应再残留 1.0.<run> 默认模板")
        XCTAssertTrue(yaml.contains("steps.version.outputs.marketing"))
        XCTAssertTrue(yaml.contains("steps.version.outputs.build"))
        XCTAssertTrue(yaml.contains("--expect 90"))
    }
}
