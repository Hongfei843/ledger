import Foundation

/// 快速填入的中性输入（与解析器解耦，便于纯函数单测与后续替换口语金额内核）。
struct EntryQuickFillInput: Equatable {
    var amountMinor: Int64?
    var typeRaw: String
    var payee: String?
    var note: String?
    var occurredAt: Date?
    var categoryId: UUID?
    var accountId: UUID?
    var categoryNameHint: String?
    var accountNameHint: String?
    var isRefund: Bool

    init(
        amountMinor: Int64? = nil,
        typeRaw: String = TxnType.expense.rawValue,
        payee: String? = nil,
        note: String? = nil,
        occurredAt: Date? = nil,
        categoryId: UUID? = nil,
        accountId: UUID? = nil,
        categoryNameHint: String? = nil,
        accountNameHint: String? = nil,
        isRefund: Bool = false
    ) {
        self.amountMinor = amountMinor
        self.typeRaw = typeRaw
        self.payee = payee
        self.note = note
        self.occurredAt = occurredAt
        self.categoryId = categoryId
        self.accountId = accountId
        self.categoryNameHint = categoryNameHint
        self.accountNameHint = accountNameHint
        self.isRefund = isRefund
    }

    init(draft: CaptureDraft) {
        self.init(
            amountMinor: draft.amountMinor,
            typeRaw: draft.type.rawValue,
            payee: draft.payee,
            note: draft.note,
            occurredAt: draft.occurredAt,
            categoryId: draft.categoryId,
            accountId: draft.accountId,
            categoryNameHint: nil,
            accountNameHint: nil,
            isRefund: draft.isRefund ?? false
        )
    }
}

/// 可选分类 / 账户候选（调用方保证只传当前账本、目标类型下可用的候选）。
struct EntryQuickFillCandidate: Equatable {
    let id: UUID
    let name: String

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// 应用到 EntrySheet 表单上的字段补丁（nil 字段保持表单原值不动）。
struct EntryQuickFillPatch: Equatable {
    var type: TxnType
    var amountMinor: Int64?
    var payee: String?
    var note: String?
    var occurredAt: Date?
    var categoryId: UUID?
    var accountId: UUID?
    var hint: String
}

/// 语音 / 文字快速填入补丁映射纯函数。
/// 红线：只产出表单字段补丁，绝不直接入账、绝不改余额、绝不建账户；候选 id 白名单天然拦截跨账本旧 id。
enum EntryQuickFillPlan {

    /// 只支持记一笔面板的支出 / 收入 / 转账三种基础类型；其余类型归一为支出。
    static func resolvedType(for raw: String) -> TxnType {
        switch TxnType(rawValue: raw) {
        case .income: return .income
        case .transfer: return .transfer
        case .expense, .adjustment, .loanPayment, .none:
            return .expense
        }
    }

    static func makePatch(
        input: EntryQuickFillInput,
        candidateCategories: [EntryQuickFillCandidate],
        candidateAccounts: [EntryQuickFillCandidate]
    ) -> EntryQuickFillPatch {
        let type = resolvedType(for: input.typeRaw)
        let amount = (input.amountMinor ?? 0) > 0 ? input.amountMinor : nil

        let categoryId: UUID?
        if type == .transfer {
            categoryId = nil
        } else {
            categoryId = matchCandidate(
                id: input.categoryId,
                nameHint: input.categoryNameHint,
                in: candidateCategories
            )
        }

        let accountId = matchCandidate(
            id: input.accountId,
            nameHint: input.accountNameHint,
            in: candidateAccounts
        )

        let trimmedPayee = input.payee?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedNote = input.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return EntryQuickFillPatch(
            type: type,
            amountMinor: amount,
            payee: trimmedPayee.isEmpty ? nil : trimmedPayee,
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            occurredAt: input.occurredAt,
            categoryId: categoryId,
            accountId: accountId,
            hint: amount != nil ? "已填入，请核对" : "已填入部分信息，请补充金额"
        )
    }

    /// 先按白名单 id 精确命中，再按名称提示匹配；候选之外的 id（如旧账本 UUID）一律拒绝。
    static func matchCandidate(
        id: UUID?,
        nameHint: String?,
        in candidates: [EntryQuickFillCandidate]
    ) -> UUID? {
        if let id, candidates.contains(where: { $0.id == id }) {
            return id
        }
        guard let rawHint = nameHint else { return nil }
        let hint = rawHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hint.isEmpty else { return nil }

        if let exact = candidates.first(where: {
            $0.name.localizedCaseInsensitiveCompare(hint) == .orderedSame
        }) {
            return exact.id
        }
        return candidates.first(where: {
            ($0.name.count >= 2 && hint.localizedCaseInsensitiveContains($0.name))
                || (hint.count >= 2 && $0.name.localizedCaseInsensitiveContains(hint))
        })?.id
    }
}
