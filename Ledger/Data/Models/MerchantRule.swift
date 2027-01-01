import Foundation
import SwiftData

/// 商户 → 分类 的学习表，用于 OCR 自动归类。
@Model
final class MerchantRule {
    @Attribute(.unique) var id: UUID
    var payeeKey: String
    var categoryId: UUID
    /// 规则归属账本；nil 表示旧版本遗留规则，读取时仍按分类归属当前账本过滤。
    var bookId: UUID?
    var hitCount: Int
    var lastUsedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
    /// 是否启用（规则管理页开关），默认 true 供 SwiftData 轻量迁移兼容旧行。
    var isEnabled: Bool = true
    /// 规则来源层：与 RuleLayer.rawValue 对应（userConfirmed / learned；内置词库不写本表）。
    var kindRaw: String = "learned"
    /// 同层内辅助优先级（默认 0；主排序先看分层、再看匹配词长）。
    var priority: Int = 0

    init(
        payeeKey: String,
        categoryId: UUID,
        bookId: UUID? = nil,
        kindRaw: String = "learned",
        isEnabled: Bool = true,
        priority: Int = 0
    ) {
        self.id = UUID()
        self.payeeKey = payeeKey
        self.categoryId = categoryId
        self.bookId = bookId
        self.hitCount = 1
        self.lastUsedAt = Date()
        self.createdAt = Date()
        self.updatedAt = Date()
        self.deletedAt = nil
        self.kindRaw = kindRaw
        self.isEnabled = isEnabled
        self.priority = priority
    }
}
