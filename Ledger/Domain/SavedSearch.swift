import Foundation

/// 保存下来的搜索条件：把「筛选 + 关键词」打包成一个可点回的入口。
///
/// 只认 id 不认名字——分类和账户改名后，存下来的筛选仍然指向同一条记录。
struct SavedSearch: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var keyword: String
    var types: [String]
    var accountId: UUID?
    var categoryId: UUID?
    var onlyReimbursable: Bool
    var onlyRefunds: Bool
    var minAmountMinor: Int64?
    var maxAmountMinor: Int64?
    var dateScope: String

    init(id: UUID = UUID(), name: String, keyword: String, types: [String], accountId: UUID?, categoryId: UUID?, onlyReimbursable: Bool, onlyRefunds: Bool, minAmountMinor: Int64?, maxAmountMinor: Int64?, dateScope: String) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.types = types
        self.accountId = accountId
        self.categoryId = categoryId
        self.onlyReimbursable = onlyReimbursable
        self.onlyRefunds = onlyRefunds
        self.minAmountMinor = minAmountMinor
        self.maxAmountMinor = maxAmountMinor
        self.dateScope = dateScope
    }

    /// 从当前筛选生成一条（名字留空时按内容自动起名）。
    init(criteria: TxnSearchCriteria, name: String? = nil) {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(
            name: trimmedName.isEmpty ? Self.autoName(criteria) : trimmedName,
            keyword: criteria.keyword.trimmingCharacters(in: .whitespacesAndNewlines),
            types: criteria.types.map(\.rawValue).sorted(),
            accountId: criteria.accountId,
            categoryId: criteria.categoryId,
            onlyReimbursable: criteria.onlyReimbursable,
            onlyRefunds: criteria.onlyRefunds,
            minAmountMinor: criteria.minAmountMinor,
            maxAmountMinor: criteria.maxAmountMinor,
            dateScope: criteria.dateScope.rawValue
        )
    }

    /// 把保存的条件写回当前筛选（关键词也一起恢复，符合「我上次就是这么搜的」）。
    func apply(to criteria: inout TxnSearchCriteria) {
        criteria.keyword = keyword
        criteria.types = Set(types.compactMap { TxnType(rawValue: $0) })
        criteria.accountId = accountId
        criteria.categoryId = categoryId
        criteria.onlyReimbursable = onlyReimbursable
        criteria.onlyRefunds = onlyRefunds
        criteria.minAmountMinor = minAmountMinor
        criteria.maxAmountMinor = maxAmountMinor
        criteria.dateScope = SearchDateScope(rawValue: dateScope) ?? .all
    }

    /// 自动起名：关键词优先，其次类型，再次时间范围，都没有就叫「全部记录」。
    private static func autoName(_ criteria: TxnSearchCriteria) -> String {
        let keyword = criteria.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty { return keyword }
        if let type = criteria.types.first, criteria.types.count == 1 { return type.displayName }
        if criteria.onlyReimbursable { return "待报销" }
        if criteria.onlyRefunds { return "退款" }
        if criteria.dateScope != .all { return criteria.dateScope.displayName }
        return "全部记录"
    }
}

/// 保存的搜索（本机 UserDefaults，最多 8 条，按保存顺序）。
enum SavedSearchStore {
    private static let key = "search.saved"
    static let limit = 8

    static func load() -> [SavedSearch] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([SavedSearch].self, from: data) else { return [] }
        return list
    }

    static func save(_ searches: [SavedSearch]) {
        let trimmed = Array(searches.prefix(limit))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func adding(_ search: SavedSearch, to searches: [SavedSearch]) -> [SavedSearch] {
        var next = searches.filter { $0.name != search.name }
        next.insert(search, at: 0)
        return Array(next.prefix(limit))
    }

    static func remove(_ id: UUID, from searches: [SavedSearch]) -> [SavedSearch] {
        searches.filter { $0.id != id }
    }
}
