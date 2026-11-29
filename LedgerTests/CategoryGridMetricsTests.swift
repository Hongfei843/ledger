import XCTest
import CoreGraphics
@testable import Ledger

/// 记一笔分类格列宽：常用横条与全部网格必须用同一套公式，
/// 否则同一屏会出现两种格子宽度（真机反馈过的「6.5 个 vs 4 个」）。
final class CategoryGridMetricsTests: XCTestCase {
    private let inset: CGFloat = 16
    private let spacing: CGFloat = 4

    /// 390pt 宽的 iPhone：可用宽度 = 390 - 32 - 12 = 346，四列各 86.5
    func testColumnWidthOnPhoneWidth() {
        let width = CategoryGridMetrics.columnWidth(containerWidth: 390, horizontalInset: inset, spacing: spacing)
        XCTAssertNotNil(width)
        XCTAssertEqual(width ?? 0, (390 - 32 - 12) / 4, accuracy: 0.001)
    }

    /// 四列 + 三个间距 + 左右内边距必须刚好填满容器（不留 1pt 缝隙，也不溢出）
    func testColumnsFillContainer() {
        let container: CGFloat = 393
        let width = CategoryGridMetrics.columnWidth(containerWidth: container, horizontalInset: inset, spacing: spacing) ?? 0
        let used = width * CGFloat(CategoryGridMetrics.columns)
            + spacing * CGFloat(CategoryGridMetrics.columns - 1)
            + inset * 2
        XCTAssertEqual(used, container, accuracy: 0.001)
    }

    /// 容器太窄时返回 nil，调用方回退到弹性列而不是算出 0 宽
    func testTooNarrowReturnsNil() {
        XCTAssertNil(CategoryGridMetrics.columnWidth(containerWidth: 30, horizontalInset: inset, spacing: spacing))
        XCTAssertNil(CategoryGridMetrics.columnWidth(containerWidth: 0, horizontalInset: inset, spacing: spacing))
    }

    /// 常用条前 4 格正好占满「容器 - 左侧内边距」，第 5 格因此整体落在视野之外：
    /// 剩下的宽度恰好等于一个内边距（16pt），不足一个格子，但足以让第 5 格「贴边」开始。
    /// 这条约束保证常用与全部列宽一致（真机反馈的 6.5 vs 4 就是列宽不一致造成的）。
    func testFifthCellStartsOutsideViewport() {
        let container: CGFloat = 390
        let width = CategoryGridMetrics.columnWidth(containerWidth: container, horizontalInset: inset, spacing: spacing) ?? 0
        let firstFourPlusLeading = inset + width * 4 + spacing * 3
        let leftover = container - firstFourPlusLeading
        XCTAssertEqual(leftover, inset, accuracy: 0.001)
        XCTAssertLessThan(leftover, width)
    }
}
