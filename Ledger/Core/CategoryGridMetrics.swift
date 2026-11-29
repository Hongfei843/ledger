import CoreGraphics

/// 记一笔分类格的列宽计算。
///
/// 「常用」横条与「全部」网格共用同一套公式，保证两边格子一样大——之前常用条写死 62pt、
/// 全部网格用 `.flexible()`，同一屏里出现两种格子宽度，看起来像没对齐。
enum CategoryGridMetrics {
    /// 全部区固定 4 列
    static let columns = 4

    /// 单列宽度：容器宽度减去左右内边距与列间距后四等分。
    /// - Parameters:
    ///   - containerWidth: 分类区可用的总宽度
    ///   - horizontalInset: 左右内边距（与分区标题对齐用）
    ///   - spacing: 列间距
    /// - Returns: 列宽；宽度不够时返回 nil，调用方退回弹性列。
    static func columnWidth(
        containerWidth: CGFloat,
        horizontalInset: CGFloat,
        spacing: CGFloat
    ) -> CGFloat? {
        let available = containerWidth
            - horizontalInset * 2
            - spacing * CGFloat(columns - 1)
        guard available > 0 else { return nil }
        return available / CGFloat(columns)
    }
}
