import XCTest
@testable import Ledger

/// 首页 Hero 横滑去死区、方向锁轴、胶片跟手与首页 insight 短尾注纯函数及源码守门测试。
final class HeroMotionTests: XCTestCase {

    // MARK: - 方向锁轴纯函数

    func testLockDragAxisReturnsNilWithinMinimumThreshold() {
        XCTAssertNil(MonthReelMath.lockDragAxis(dx: 0, dy: 0))
        XCTAssertNil(MonthReelMath.lockDragAxis(dx: 1.9, dy: 1.9))
        XCTAssertNil(MonthReelMath.lockDragAxis(dx: -1.99, dy: 0))
        XCTAssertNil(MonthReelMath.lockDragAxis(dx: 0, dy: -1.5))
        XCTAssertNil(MonthReelMath.lockDragAxis(dx: 5, dy: 0, minimumThreshold: 6))
    }

    func testLockDragAxisHorizontalDominantLocksHorizontalAtTwoPoints() {
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 2, dy: 0), .horizontal)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: -3, dy: 1), .horizontal)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: -12, dy: 4), .horizontal)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 8, dy: -3), .horizontal)
    }

    func testLockDragAxisVerticalDominantLocksVertical() {
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 0, dy: 2), .vertical)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 1, dy: -5), .vertical)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: -3, dy: 12), .vertical)
    }

    func testLockDragAxisDiagonalBoundaryLocksVerticalToProtectPullDown() {
        // 约定规则：|dx| == |dy| 对角等距归纵向，防止斜向下拉胶片误判为横滑。
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 2, dy: 2), .vertical)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: -10, dy: 10), .vertical)
        XCTAssertEqual(MonthReelMath.lockDragAxis(dx: 10, dy: -10), .vertical)
    }

    // MARK: - Hero 第 1pt 跟手与边界橡皮筋

    func testHeroDragPositionFirstPointHasZeroDeadZone() {
        let posLeft = MonthReelMath.heroDragPosition(basePage: 0, translationX: -1, pageWidth: 360)
        XCTAssertGreaterThan(posLeft, 0, "左滑第 1pt 位置必须立即向右页移动，不再吞前 10pt")
        XCTAssertEqual(posLeft, 1.0 / 360.0, accuracy: 0.000001)

        let posRight = MonthReelMath.heroDragPosition(basePage: 1, translationX: 1, pageWidth: 360)
        XCTAssertLessThan(posRight, 1, "第 2 页向右滑第 1pt 也必须立即回移")
        XCTAssertEqual(posRight, 1.0 - 1.0 / 360.0, accuracy: 0.000001)
    }

    func testHeroDragPositionIsLinearAndContinuousAcrossOldTenPointThreshold() {
        let p1 = MonthReelMath.heroDragPosition(basePage: 0, translationX: -1, pageWidth: 360)
        let p2 = MonthReelMath.heroDragPosition(basePage: 0, translationX: -2, pageWidth: 360)
        let p10 = MonthReelMath.heroDragPosition(basePage: 0, translationX: -10, pageWidth: 360)
        let p11 = MonthReelMath.heroDragPosition(basePage: 0, translationX: -11, pageWidth: 360)
        XCTAssertLessThan(p1, p2)
        XCTAssertLessThan(p2, p10)
        XCTAssertLessThan(p10, p11)
        XCTAssertEqual(p10, 10.0 / 360.0, accuracy: 0.000001)
        XCTAssertEqual(p11 - p10, p2 - p1, accuracy: 0.000001, "跨过旧 10pt 阈值处位移增量必须连续，无突跳")
        XCTAssertEqual(MonthReelMath.heroDragPosition(basePage: 0, translationX: -360, pageWidth: 360), 1.0, accuracy: 0.000001)
    }

    func testHeroDragPositionEdgeRubberBandStillDampsBeyondTwoPages() {
        let overLeft = MonthReelMath.heroDragPosition(basePage: 0, translationX: 100, pageWidth: 360)
        XCTAssertLessThan(overLeft, 0)
        XCTAssertLessThan(abs(overLeft), 100.0 / 360.0, "首页再向右拉必须被橡皮筋阻尼缩小")
        XCTAssertEqual(overLeft, -100.0 / 360.0 * MonthReelMath.rubberBandDamping, accuracy: 0.000001)

        let overRight = MonthReelMath.heroDragPosition(basePage: 1, translationX: -100, pageWidth: 360)
        XCTAssertGreaterThan(overRight, 1)
        XCTAssertLessThan(overRight - 1, 100.0 / 360.0)
        XCTAssertEqual(overRight, 1.0 + 100.0 / 360.0 * MonthReelMath.rubberBandDamping, accuracy: 0.000001)
    }

    func testHeroDragPositionGuardsNonPositivePageWidth() {
        let pos = MonthReelMath.heroDragPosition(basePage: 0, translationX: -1, pageWidth: 0)
        XCTAssertTrue(pos.isFinite)
        XCTAssertEqual(pos, 1.0, accuracy: 0.000001, "宽度异常为 0 时回退最小步长 1，不除零崩溃")
    }

    func testMonthReelMathDomainModelRemainsPureFoundation() throws {
        let source = try readSource("Ledger/Domain/MonthReelModel.swift")
        XCTAssertFalse(source.contains("import SwiftUI"), "锁轴助手使用纯 Foundation ReelDragAxis，Domain 数学文件不引入 SwiftUI")
    }

    // MARK: - 首页 insight 专属短尾注

    func testHomeHeroInsightStripsRankingGuidanceAndReturnsCleanTitle() {
        let line = InsightCopy.homeHeroInsightLine(
            title: "餐饮比上月多花 ¥236.60",
            detail: "点下方分类排行可以看明细"
        )
        XCTAssertEqual(line, "餐饮比上月多花 ¥236.60")
        XCTAssertFalse(line.contains("下方分类排行"))
        XCTAssertFalse(line.contains("："), "detail 被清空后不得留下多余冒号")
    }

    func testHomeHeroInsightDeduplicatesRepeatedDifferenceAmount() {
        let repeatedPhrase = InsightCopy.homeHeroInsightLine(
            title: "多花 ¥236.60",
            detail: "比上月多 ¥236.60"
        )
        XCTAssertEqual(repeatedPhrase, "多花 ¥236.60")

        let withGuidanceTail = InsightCopy.homeHeroInsightLine(
            title: "餐饮比上月多花 ¥236.60",
            detail: "比上月多 ¥236.60，点下方分类排行可以看明细"
        )
        XCTAssertEqual(withGuidanceTail, "餐饮比上月多花 ¥236.60")

        let containsFullTitle = InsightCopy.homeHeroInsightLine(
            title: "本月支出略超收入",
            detail: "本月支出略超收入，请留意"
        )
        XCTAssertEqual(containsFullTitle, "本月支出略超收入")
    }

    func testHomeHeroInsightKeepsIndependentDetailAndStripsOnlyGuidanceClause() {
        let outlier = InsightCopy.homeHeroInsightLine(
            title: "有一笔餐饮金额较高",
            detail: "这一笔 ¥1,200.00，近 90 天同类单笔均值 ¥300.00"
        )
        XCTAssertEqual(outlier, "有一笔餐饮金额较高：这一笔 ¥1,200.00，近 90 天同类单笔均值 ¥300.00")

        let partialGuidance = InsightCopy.homeHeroInsightLine(
            title: "有一笔餐饮金额较高",
            detail: "这一笔 ¥1,200.00，点下方分类排行可以看明细"
        )
        XCTAssertEqual(partialGuidance, "有一笔餐饮金额较高：这一笔 ¥1,200.00")
        XCTAssertFalse(partialGuidance.contains("下方分类排行"))

        let noCommaPrefix = InsightCopy.homeHeroInsightLine(
            title: "餐饮比上月多花 ¥236.60",
            detail: "比上月少花 ¥10.00 查看下方分类排行"
        )
        XCTAssertFalse(noCommaPrefix.contains("下方分类排行"), "任何分支都绝不能泄漏「下方分类排行」")
    }

    func testHomeHeroInsightEmptyOrWhitespaceDetailHasNoTrailingColon() {
        XCTAssertEqual(InsightCopy.homeHeroInsightLine(title: "本月收支刚好持平", detail: ""), "本月收支刚好持平")
        let blank = InsightCopy.homeHeroInsightLine(title: "本月收支刚好持平", detail: "  \n，。 ")
        XCTAssertEqual(blank, "本月收支刚好持平")
        XCTAssertFalse(blank.hasSuffix("："))
        XCTAssertFalse(blank.hasSuffix(":"))
    }

    // MARK: - 源码守门

    func testTodayHeroSectionSourceUsesHeroCardSharedStripEquatableAndZeroDistanceSpring() throws {
        let source = try readSource("Ledger/Features/Today/TodayHeroSection.swift")
        XCTAssertTrue(source.contains("HeroCard {"), "两页必须各自包进 HeroCard 纸面主卡")
        XCTAssertTrue(source.contains("LedgerMetricStrip("), "必须复用共享 LedgerMetricStrip")
        XCTAssertTrue(source.contains("minimumDistance: 0"), "横滑 DragGesture 必须 minimumDistance: 0")
        XCTAssertTrue(source.contains(".equatable()"), "两页必须使用 Equatable 跳过拖动帧 body 重算")
        XCTAssertTrue(source.contains(".spring(response: 0.34, dampingFraction: 0.88)"), "松手吸附必须用利落少回弹弹簧")

        XCTAssertFalse(source.contains("private func metricsStrip"))
        XCTAssertFalse(source.contains("private func stripMetric"))
        XCTAssertFalse(source.contains("springStandard"))
        XCTAssertFalse(source.contains("spacing: 3"))
        XCTAssertTrue(source.contains("today.monthPicker"), "月份选择器 identifier 必须保留")
        XCTAssertTrue(source.contains("today.backToCurrentMonth"))
    }

    func testMonthReelViewSourceKeepsCanvasAndUsesEquatableZeroDistanceSpring() throws {
        let source = try readSource("Ledger/Features/Today/MonthReelView.swift")
        XCTAssertTrue(source.contains("Canvas {"))
        XCTAssertTrue(source.contains(".frame(maxWidth: .infinity)"))
        XCTAssertTrue(source.contains(".equatable()"))
        XCTAssertTrue(source.contains("minimumDistance: 0"))
        XCTAssertTrue(source.contains(".spring(response: 0.34, dampingFraction: 0.88)"))
        XCTAssertTrue(source.contains("today.monthReel"))
        XCTAssertTrue(source.contains("monthReel.card."))

        XCTAssertFalse(source.contains("ForEach(0..<30"))
        XCTAssertFalse(source.contains("springStandard"))
    }

    func testHeroAndReelSourcesObeyZeroShadowAndNumericCornerRadiusRedLines() throws {
        let forbidden = [".shadow(", "glassEffect", "SectorMark", ".fileImporter("]
        for path in [
            "Ledger/Features/Today/TodayHeroSection.swift",
            "Ledger/Features/Today/MonthReelView.swift"
        ] {
            let source = try readSource(path)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "\(path) 不得含禁用子串 \(token)")
            }
            for chunk in source.components(separatedBy: "cornerRadius(").dropFirst() {
                let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
                XCTAssertNotEqual(trimmed.first?.isNumber, true, "\(path) 禁止数字字面量 cornerRadius(")
            }
        }
    }

    func testTodayHomeViewKeepsFixedHeroOrderAndUsesHomeInsightLine() throws {
        let source = try readSource("Ledger/Features/Today/TodayHomeView.swift")
        XCTAssertTrue(source.contains("InsightCopy.homeHeroInsightLine("))
        XCTAssertFalse(source.contains("entryFAB"))
        XCTAssertFalse(source.contains("today.entryFab"))
        if let heroRange = source.range(of: "TodayHeroSection("), let scrollRange = source.range(of: "ScrollView {") {
            XCTAssertLessThan(heroRange.lowerBound, scrollRange.lowerBound)
        } else {
            XCTFail("TodayHomeView 必须保留固定 TodayHeroSection 且位于 ScrollView 之前")
        }
    }

    // MARK: - Helpers

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
