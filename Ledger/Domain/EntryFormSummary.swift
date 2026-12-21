import Foundation

/// 记一笔「次要字段」收起时的一行摘要（纯逻辑，方便单测）。
/// 优先展示商家与备注；细分类单独传入且备注里还没写时才补上，避免重复。
enum EntryFormSummary {
    static let placeholder = "备注 / 商家 / 标签 / 报销"

    static func text(payee: String, note: String, subcategory: String?) -> String {
        var parts: [String] = []
        if !payee.isEmpty { parts.append(payee) }
        if !note.isEmpty { parts.append(note) }
        if let subcategory, !subcategory.isEmpty, !note.contains(subcategory) {
            parts.append(subcategory)
        }
        return parts.isEmpty ? placeholder : parts.joined(separator: " · ")
    }
}