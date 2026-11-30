import Foundation
import SwiftData

/// 分类预算：每月同一个上限，`categoryId == nil` 表示「全部支出」的总预算。
///
/// 只存上限，不存当月花费——花费永远按流水实时算，避免出现「预算表」和「明细」对不上。
@Model
final class Budget {
    // 业务索引（iOS 18 SwiftData `#Index`）：把 @Query 的全表扫描变成索引扫描，K9。
    #Index<Budget>([\.bookId, \.categoryId])

    @Attribute(.unique) var id: UUID
    var bookId: UUID
    /// nil = 全部支出
    var categoryId: UUID?
    var limitMinor: Int64
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    init(
        bookId: UUID,
        categoryId: UUID?,
        limitMinor: Int64
    ) {
        self.id = UUID()
        self.bookId = bookId
        self.categoryId = categoryId
        self.limitMinor = limitMinor
        self.createdAt = Date()
        self.updatedAt = Date()
        self.deletedAt = nil
    }
}
