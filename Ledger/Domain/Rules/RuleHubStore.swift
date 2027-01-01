import Foundation
import SwiftData

enum RuleHubStoreError: LocalizedError {
    case invalidKeyword
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .invalidKeyword:
            return "关键词太短或过于宽泛（如「支付」「转账」），不适合作为分类规则"
        case .saveFailed:
            return "保存规则失败，已自动回滚，请重试"
        }
    }
}

struct RuleReplayImpact: Equatable {
    /// 若启用该规则，会改变分类的「未手动锁定」历史流水笔数。
    var autoWouldChange: Int
    /// 命中关键词但「已手动确认锁定」且分类不同的历史流水笔数（仅提示，绝不改动）。
    var lockedConflicts: Int
}

struct RuleRememberOutcome: Equatable {
    var keyword: String
    var isNewRule: Bool
    var upgradedToUserConfirmed: Bool
    var impact: RuleReplayImpact
    var didWrite: Bool
}

/// 规则中枢的持久化与回放桥（读写 MerchantRule，统一走 PersistenceGuard.save）。
enum RuleHubStore {
    /// 不允许作为规则关键词的宽泛词（平台/动作词，会误伤一大片无关流水）。
    static let forbiddenKeywords: Set<String> = [
        "消费", "支付", "付款", "收款", "商户", "转账", "扫码", "订单", "交易",
        "微信支付", "支付宝", "财付通", "扫码支付", "网上购物", "其他"
    ]

    /// 规范化规则关键词：剥渠道前缀 + 全半角转半角 + 小写 + 去首尾空白；非法返回 nil。
    static func canonicalKeyword(_ raw: String) -> String? {
        let cleaned = RuleEngineHub.stripChannelPrefixes(raw)
        let norm = RuleEngineHub.normalizeText(cleaned)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        // 只剥结尾公司后缀，绝不全局删除「股份」二字截短正文关键词
        var stripped = norm
        let suffixes = ["有限责任公司", "股份有限公司", "有限公司", "分公司"]
        for _ in 0..<3 {
            var removed = false
            for suffix in suffixes where stripped.hasSuffix(suffix) && stripped.count > suffix.count {
                stripped = String(stripped.dropLast(suffix.count))
                removed = true
                break
            }
            if !removed { break }
        }
        let compact = stripped.trimmingCharacters(in: .whitespaces)
        guard compact.count >= 2 else { return nil }
        if forbiddenKeywords.contains(compact) { return nil }
        // 纯数字（卡号/单号/金额片段）不作商户关键词
        if compact.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) { return nil }
        return compact
    }

    /// 从库内读取规则并投影成中枢可匹配的值类型数组（保留 isEnabled 状态由中枢过滤）。
    /// 仅做匹配用只读查询：读取失败返回空数组降级到内置词库，绝不触发任何写库或 refreshAll。
    static func loadEntries(context: ModelContext, bookId: UUID?) -> [RuleHubEntry] {
        let allRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let allCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        var categoryKindById: [UUID: CategoryKind] = [:]
        var categoryBookById: [UUID: UUID] = [:]
        for c in allCategories where c.deletedAt == nil {
            categoryKindById[c.id] = c.kind
            categoryBookById[c.id] = c.bookId
        }
        var result: [RuleHubEntry] = []
        for rule in allRules where rule.deletedAt == nil {
            if let bid = bookId, let rb = rule.bookId, rb != bid { continue }
            // 分类必须属于当前账本（bookId 为 nil 时按规则自身 bookId 判断），防跨账本串分类
            let targetBook = rule.bookId ?? bookId
            if let cb = categoryBookById[rule.categoryId], let targetBook, cb != targetBook { continue }
            let layer: RuleLayer = rule.kindRaw == RuleLayer.userConfirmed.rawValue ? .userConfirmed : .learned
            result.append(
                RuleHubEntry(
                    id: rule.id,
                    keyword: rule.payeeKey,
                    categoryId: rule.categoryId,
                    layer: layer,
                    isEnabled: rule.isEnabled,
                    priority: rule.priority,
                    bookId: rule.bookId,
                    hitCount: rule.hitCount
                )
            )
        }
        return result
    }

    /// 预演一条候选规则的回放影响：不改库、不保存。
    static func previewImpact(
        context: ModelContext,
        keyword: String,
        targetCategoryId: UUID,
        kind: CategoryKind,
        bookId: UUID
    ) -> RuleReplayImpact {
        guard let key = canonicalKeyword(keyword) else {
            return RuleReplayImpact(autoWouldChange: 0, lockedConflicts: 0)
        }
        let txns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        var autoWouldChange = 0
        var lockedConflicts = 0
        for txn in txns where txn.deletedAt == nil && txn.bookId == bookId {
            guard txn.type == .expense || txn.type == .income else { continue }
            // 与 applyEnabledRulesToUnlockedHistory 保持完全一致口径，预告笔数不虚高
            guard txn.isReimbursable == false, txn.claimId == nil, txn.refundOfTxnId == nil else { continue }
            let txnKind: CategoryKind = txn.type == .income ? .income : .expense
            guard txnKind == kind, txn.categoryId != targetCategoryId else { continue }
            let text = [txn.payee, txn.note].compactMap { $0 }.joined(separator: " ")
            if RuleEngineHub.keywordMatches(key, in: text) {
                if txn.isCategoryLocked {
                    lockedConflicts += 1
                } else {
                    autoWouldChange += 1
                }
            }
        }
        return RuleReplayImpact(autoWouldChange: autoWouldChange, lockedConflicts: lockedConflicts)
    }

    /// 一键记住（或更新）分类规则：
    /// - asUserConfirmed = true：用户明确确认的规则（最高层），同关键词已有规则会被确认升级/改向；
    /// - asUserConfirmed = false：学习积累规则，绝不覆盖已存在的用户确认层规则（防长种子/弱学习压强用户）。
    /// save = true 时立即 PersistenceGuard.save（失败抛错，已自动 rollback）；save = false 时只改内存，随外层事务一起保存。
    @discardableResult
    static func rememberRule(
        context: ModelContext,
        keyword: String,
        categoryId: UUID,
        kind: CategoryKind,
        bookId: UUID,
        asUserConfirmed: Bool = true,
        save: Bool = true,
        now: Date = Date(),
        computeImpact: Bool = true
    ) throws -> RuleRememberOutcome {
        guard let key = canonicalKeyword(keyword) else {
            throw RuleHubStoreError.invalidKeyword
        }
        // 批量写规则时传 computeImpact: false 跳过每条一次的全表 Txn 回放扫描，大幅省主线程开销
        let impact = computeImpact
            ? previewImpact(context: context, keyword: key, targetCategoryId: categoryId, kind: kind, bookId: bookId)
            : RuleReplayImpact(autoWouldChange: 0, lockedConflicts: 0)
        let allRules = try context.fetch(FetchDescriptor<MerchantRule>())
        let allCategories = try context.fetch(FetchDescriptor<Category>())
        let categoryById = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0) })

        let candidates = allRules.filter { rule in
            guard rule.deletedAt == nil, rule.payeeKey.lowercased() == key.lowercased() else { return false }
            guard let rb = rule.bookId else { return true }
            return rb == bookId
        }
        let sameKindRules = candidates.filter { rule in
            categoryById[rule.categoryId]?.kind == kind
        }

        // 学习模式下若已有同关键词「用户确认层」规则，不改动它
        if !asUserConfirmed, sameKindRules.contains(where: { $0.kindRaw == RuleLayer.userConfirmed.rawValue }) {
            return RuleRememberOutcome(keyword: key, isNewRule: false, upgradedToUserConfirmed: false, impact: impact, didWrite: false)
        }

        var didWrite = false
        var isNew = false
        var upgraded = false
        if let existing = sameKindRules.sorted(by: { lhs, rhs in
            let lUser = lhs.kindRaw == RuleLayer.userConfirmed.rawValue
            let rUser = rhs.kindRaw == RuleLayer.userConfirmed.rawValue
            if lUser != rUser { return lUser }
            return (lhs.updatedAt > rhs.updatedAt)
        }).first {
            if existing.categoryId != categoryId || existing.deletedAt != nil || (!existing.isEnabled) {
                existing.categoryId = categoryId
                existing.isEnabled = true
                existing.hitCount = max(1, existing.hitCount)
                didWrite = true
            } else {
                existing.hitCount += 1
                didWrite = true
            }
            if asUserConfirmed && existing.kindRaw != RuleLayer.userConfirmed.rawValue {
                existing.kindRaw = RuleLayer.userConfirmed.rawValue
                upgraded = true
                didWrite = true
            }
            if existing.bookId == nil {
                existing.bookId = bookId
                didWrite = true
            }
            existing.updatedAt = now
            existing.lastUsedAt = now
        } else {
            let model = MerchantRule(
                payeeKey: key,
                categoryId: categoryId,
                bookId: bookId,
                kindRaw: asUserConfirmed ? RuleLayer.userConfirmed.rawValue : RuleLayer.learned.rawValue,
                isEnabled: true,
                priority: 0
            )
            model.createdAt = now
            model.updatedAt = now
            model.lastUsedAt = now
            context.insert(model)
            isNew = true
            didWrite = true
        }

        if save && didWrite {
            guard PersistenceGuard.save(context, "记住分类规则") else {
                throw RuleHubStoreError.saveFailed
            }
        }
        return RuleRememberOutcome(keyword: key, isNewRule: isNew, upgradedToUserConfirmed: upgraded, impact: impact, didWrite: didWrite)
    }

    /// 应用启用规则到「未锁定」历史流水（只在用户于规则管理页显式确认后调用；绝不碰 isCategoryLocked 流水与转账/调整流水）。
    /// 返回修改笔数；写库失败抛错（已整体 rollback）。
    @discardableResult
    static func applyEnabledRulesToUnlockedHistory(
        context: ModelContext,
        bookId: UUID,
        now: Date = Date()
    ) throws -> Int {
        let entries = loadEntries(context: context, bookId: bookId)
        let allCategories = try context.fetch(FetchDescriptor<Category>())
        let items = allCategories.map {
            RuleCategoryItem(id: $0.id, name: $0.name, kind: $0.kind, isAvailable: $0.deletedAt == nil && !$0.isArchived)
        }
        let txns = try context.fetch(FetchDescriptor<Txn>())
        var changed = 0
        for txn in txns where txn.deletedAt == nil && txn.bookId == bookId && !txn.isCategoryLocked {
            guard txn.type == .expense || txn.type == .income else { continue }
            guard txn.isReimbursable == false, txn.claimId == nil, txn.refundOfTxnId == nil else { continue }
            let kind: CategoryKind = txn.type == .income ? .income : .expense
            let text = txn.note ?? ""
            let match = RuleEngineHub.classify(
                kind: kind,
                payee: txn.payee,
                text: text,
                sourceCategoryName: nil,
                items: items,
                rules: entries,
                bookId: bookId
            )
            if let cid = match.categoryId, cid != txn.categoryId, match.layer != .builtin {
                txn.categoryId = cid
                txn.updatedAt = now
                changed += 1
            }
        }
        if changed > 0 {
            guard PersistenceGuard.save(context, "应用分类规则到未确认流水") else {
                throw RuleHubStoreError.saveFailed
            }
        }
        return changed
    }
}
