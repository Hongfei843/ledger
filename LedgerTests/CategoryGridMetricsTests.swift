import XCTest
import CoreGraphics
@testable import Ledger

/// 记一笔分类格列宽：「常用」一行与「全部」网格必须用同一套公式，
/// 否则同一屏会出现两种格子宽度（真机反馈过的「6.5 个 vs 4 个」）。
final class CategoryGridMetricsTests: XCTestCase {
    private let inset: CGFloat = 16
    private let spacing: CGFloat = 4

    /// 390pt 宽的 iPhone：5 列，可用宽度 = 390 - 32 - 16 = 342，每列 68.4
    func testColumnWidthOnPhoneWidth() {
        let columns = CategoryGridMetrics.columns(for: 390)
        XCTAssertEqual(columns, 5, "常规 iPhone 每行 5 个")
        let width = CategoryGridMetrics.columnWidth(
            containerWidth: 390,
            horizontalInset: inset,
            spacing: spacing,
            columns: columns
        )
        XCTAssertNotNil(width)
        XCTAssertEqual(width ?? 0, (390 - 32 - 16) / 5, accuracy: 0.001)
    }

    /// 1.1 起固定 5 列：440pt 的 Pro Max 也只排 5 个，格子更宽、常用一行放得下
    func testWideScreenStillUsesFiveColumns() {
        XCTAssertEqual(CategoryGridMetrics.columns(for: 430), 5)
        XCTAssertEqual(CategoryGridMetrics.columns(for: 440), 5)
        XCTAssertEqual(CategoryGridMetrics.columns(for: 402), 5)
    }

    /// 「常用」一行必须整行放下：格数 × 列宽 + 间距 + 内边距 = 容器宽度，不溢出、不留缝
    func testFrequentRowFillsOneLineWithoutScrolling() {
        for container in [CGFloat(375), 390, 393, 402, 430, 440] {
            let columns = CategoryGridMetrics.columns(for: container)
            let width = CategoryGridMetrics.columnWidth(
                containerWidth: container,
                horizontalInset: inset,
                spacing: spacing,
                columns: columns
            ) ?? 0
            let used = width * CGFloat(columns)
                + spacing * CGFloat(columns - 1)
                + inset * 2
            XCTAssertEqual(used, container, accuracy: 0.001, "container=\(container)")
            XCTAssertLessThanOrEqual(used, container + 0.001, "一行不能超出容器")
        }
    }

    /// 容器太窄时返回 nil，调用方回退到弹性列而不是算出 0 宽
    func testTooNarrowReturnsNil() {
        XCTAssertNil(
            CategoryGridMetrics.columnWidth(
                containerWidth: 30,
                horizontalInset: inset,
                spacing: spacing,
                columns: 5
            )
        )
        XCTAssertNil(
            CategoryGridMetrics.columnWidth(
                containerWidth: 0,
                horizontalInset: inset,
                spacing: spacing,
                columns: 5
            )
        )
    }

    /// 列数非法时不能算出负数宽度
    func testZeroColumnsReturnsNil() {
        XCTAssertNil(
            CategoryGridMetrics.columnWidth(
                containerWidth: 390,
                horizontalInset: inset,
                spacing: spacing,
                columns: 0
            )
        )
    }
}
