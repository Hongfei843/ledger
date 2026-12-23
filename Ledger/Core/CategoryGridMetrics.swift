import CoreGraphics

/// 记一笔分类格的列宽计算。
///
/// 1.0.527 起分类只保留一块完整网格（不再有单独的「常用」一行），每行固定 5 个：
/// 常规 iPhone（约 393pt）一格约 66pt，「日用买菜」「软件订阅」这类四字名也放得下；
/// 大屏仍保持 5 个，格子随宽度等分放大，不把图标挤小、也不和常规屏产生两套节奏。
enum CategoryGridMetrics {
    /// 常规 iPhone（如 15/16 的 393pt）每行 5 个
    static let compactColumns = 5
    /// 大屏（Pro Max / Plus，≥ 430pt）每行 5 个——与 compact 相同，格子在大屏上按宽度等分放大
    static let wideColumns = 5
    /// 走 wide 分支的容器宽度阈值
    static let wideThreshold: CGFloat = 430

    /// 按容器宽度决定每行格数
    static func columns(for containerWidth: CGFloat) -> Int {
        containerWidth >= wideThreshold ? wideColumns : compactColumns
    }

    /// 单列宽度：容器宽度减去左右内边距与列间距后等分。
    /// - Parameters:
    ///   - containerWidth: 分类区可用的总宽度
    ///   - horizontalInset: 左右内边距（与分区标题对齐用）
    ///   - spacing: 列间距
    ///   - columns: 每行格数（见 `columns(for:)`）
    /// - Returns: 列宽；宽度不够时返回 nil，调用方退回弹性列。
    static func columnWidth(
        containerWidth: CGFloat,
        horizontalInset: CGFloat,
        spacing: CGFloat,
        columns: Int
    ) -> CGFloat? {
        guard columns > 0 else { return nil }
        let available = containerWidth
            - horizontalInset * 2
            - spacing * CGFloat(columns - 1)
        guard available > 0 else { return nil }
        return available / CGFloat(columns)
    }
}
