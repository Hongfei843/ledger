import Foundation
import SwiftData

// MARK: - 动作与纯值计划类型（不依赖 SwiftUI，不触碰 ModelContext）

/// 单条账户草稿的执行动作：新建 / 校准已有 / 跳过。
enum RowAction: Equatable {
    /// 新建账户：金额写 `openingBalanceMinor`，绝不产生 income/expense 流水。
    case createNew
    /// 校准已有账户：按账户 id 找账户，差额写 `.adjustment`（带符号 target - current）。
    case calibrateExisting(UUID)
    /// 跳过本条，不写任何数据。
    case skip
}

/// 列表展示与执行计划共用的账户草稿项（纯值结构）。
struct BatchDraftEntry: Identifiable, Equatable {
    var id: UUID
    var mode: LocalParseMode
    var setup: AccountSetupDraft
    /// setup 模式默认等于 `setup.openingBalanceMinor`；calibration 模式是目标带符号余额。
    var targetSignedBalanceMinor: Int64
    /// 是否识别/填写了明确目标余额；只听到信用额度时为 false，禁止按 0 校准。
    var hasExplicitTargetBalance: Bool
    var matchedAccountId: UUID?
    var action: RowAction
    var warnings: [String]

    init(
        id: UUID = UUID(),
        mode: LocalParseMode = .accountSetup,
        setup: AccountSetupDraft,
        targetSignedBalanceMinor: Int64? = nil,
        hasExplicitTargetBalance: Bool = true,
        matchedAccountId: UUID? = nil,
        action: RowAction? = nil,
        warnings: [String]? = nil
    ) {
        // 严格模式隔离：本功能只处理账户建账与账户校准，任何流水模式传入都归一到建账。
        let safeMode: LocalParseMode = mode == .accountCalibration ? .accountCalibration : .accountSetup
        let target = targetSignedBalanceMinor ?? setup.openingBalanceMinor
        self.id = id
        self.mode = safeMode
        self.setup = setup
        self.targetSignedBalanceMinor = target
        self.hasExplicitTargetBalance = hasExplicitTargetBalance
        self.matchedAccountId = matchedAccountId
        self.warnings = warnings ?? setup.warnings

        if let action {
            self.action = action
        } else if safeMode == .accountSetup {
            // 用户 2.2.1 拍板第 16 条：同名同卡号匹配到的已有账户默认「更新校准」（只写差额调整，不动期初）；
            // 但未识别到明确余额时绝不默认校准（防按 0 误清零），保守跳过；未匹配默认新建。
            if let matchedAccountId, hasExplicitTargetBalance {
                self.action = .calibrateExisting(matchedAccountId)
            } else {
                self.action = matchedAccountId == nil ? .createNew : .skip
            }
        } else {
            // 校准模式：匹配到已有账户且目标明确才默认校准；其余保守默认跳过。
            if let matchedAccountId, hasExplicitTargetBalance {
                self.action = .calibrateExisting(matchedAccountId)
            } else {
                self.action = .skip
            }
        }
    }

    init(
        id: UUID = UUID(),
        setupDraft draft: AccountSetupDraft,
        matchedAccountId: UUID? = nil,
        action: RowAction? = nil,
        warnings: [String]? = nil
    ) {
        self.init(
            id: id,
            mode: .accountSetup,
            setup: draft,
            targetSignedBalanceMinor: draft.openingBalanceMinor,
            hasExplicitTargetBalance: draft.hasExplicitTarget,
            matchedAccountId: matchedAccountId,
            action: action,
            warnings: warnings
        )
    }

    init(
        id: UUID = UUID(),
        calibrationDraft draft: AccountCalibrationDraft,
        matchedAccountId: UUID? = nil,
        action: RowAction? = nil,
        warnings: [String]? = nil
    ) {
        self.init(
            id: id,
            mode: .accountCalibration,
            setup: draft.setup,
            targetSignedBalanceMinor: draft.targetSignedBalanceMinor,
            hasExplicitTargetBalance: draft.hasExplicitTargetBalance,
            matchedAccountId: matchedAccountId,
            action: action,
            warnings: warnings ?? draft.warnings
        )
    }

    static func fromSetup(
        _ draft: AccountSetupDraft,
        matchedAccountId: UUID? = nil,
        action: RowAction? = nil
    ) -> BatchDraftEntry {
        BatchDraftEntry(setupDraft: draft, matchedAccountId: matchedAccountId, action: action)
    }

    static func fromCalibration(
        _ draft: AccountCalibrationDraft,
        matchedAccountId: UUID? = nil,
        action: RowAction? = nil
    ) -> BatchDraftEntry {
        BatchDraftEntry(calibrationDraft: draft, matchedAccountId: matchedAccountId, action: action)
    }

    /// 用户手动修改目标余额（带符号，单位分）时同步维护各字段，保证建账/校准切换一致。
    mutating func applyManualTargetSignedBalance(_ newTarget: Int64) {
        targetSignedBalanceMinor = newTarget
        hasExplicitTargetBalance = true
        setup.hasExplicitTarget = true
        setup.balanceMinor = Money.absMinor(newTarget)
        setup.isDebtBalance = newTarget < 0
        if mode == .accountCalibration, case .skip = action, let matchedAccountId {
            action = .calibrateExisting(matchedAccountId)
        }
    }

    /// 相等比较忽略随机生成的 id，方便纯函数断言同一语义草稿。
    static func == (lhs: BatchDraftEntry, rhs: BatchDraftEntry) -> Bool {
        lhs.mode == rhs.mode
            && lhs.setup == rhs.setup
            && lhs.targetSignedBalanceMinor == rhs.targetSignedBalanceMinor
            && lhs.hasExplicitTargetBalance == rhs.hasExplicitTargetBalance
            && lhs.matchedAccountId == rhs.matchedAccountId
            && lhs.action == rhs.action
            && lhs.warnings == rhs.warnings
    }
}

/// 纯执行计划的一步：只描述将要写什么，不创建 SwiftData 模型对象、不触碰 ModelContext。
struct BatchWriteStep: Equatable {
    enum Kind: Equatable {
        case createNew
        case adjustment
        case unchanged
        case skip
    }

    var kind: Kind
    var entryId: UUID
    // 新建参数（kind == .createNew 时写入 Account）
    var name: String
    var type: AccountType
    var openingBalanceMinor: Int64
    var bankId: String?
    var cardTail: String?
    var colorHex: String
    var iconEmoji: String
    var institution: String?
    var sortOrder: Int
    var includeInNetWorth: Bool
    // 校准参数（kind == .adjustment 时写入一条 .adjustment Txn）
    var accountId: UUID?
    var accountName: String?
    var currentSignedBalanceMinor: Int64?
    var targetSignedBalanceMinor: Int64
    var adjustmentAmountMinor: Int64?
    var note: String
    var categoryId: UUID?
    var occurredAt: Date
    var reason: String?
    var dueDay: Int? = nil
    var billDay: Int? = nil

    init(
        kind: Kind,
        entryId: UUID,
        name: String = "",
        type: AccountType = .other,
        openingBalanceMinor: Int64 = 0,
        bankId: String? = nil,
        cardTail: String? = nil,
        colorHex: String = "5B7C99",
        iconEmoji: String = "🏦",
        institution: String? = nil,
        sortOrder: Int = 0,
        includeInNetWorth: Bool = true,
        accountId: UUID? = nil,
        accountName: String? = nil,
        currentSignedBalanceMinor: Int64? = nil,
        targetSignedBalanceMinor: Int64 = 0,
        adjustmentAmountMinor: Int64? = nil,
        note: String = "",
        categoryId: UUID? = nil,
        occurredAt: Date = Date(),
        reason: String? = nil,
        dueDay: Int? = nil,
        billDay: Int? = nil
    ) {
        self.kind = kind
        self.entryId = entryId
        self.name = name
        self.type = type
        self.openingBalanceMinor = openingBalanceMinor
        self.bankId = bankId
        self.cardTail = cardTail
        self.colorHex = colorHex
        self.iconEmoji = iconEmoji
        self.institution = institution
        self.sortOrder = sortOrder
        self.includeInNetWorth = includeInNetWorth
        self.accountId = accountId
        self.accountName = accountName
        self.currentSignedBalanceMinor = currentSignedBalanceMinor
        self.targetSignedBalanceMinor = targetSignedBalanceMinor
        self.adjustmentAmountMinor = adjustmentAmountMinor
        self.note = note
        self.categoryId = categoryId
        self.occurredAt = occurredAt
        self.reason = reason
        self.dueDay = dueDay
        self.billDay = billDay
    }
}

/// 批量写入结果汇总。
struct BatchApplyOutcome: Equatable {
    var createdCount: Int = 0
    var adjustedCount: Int = 0
    var unchangedCount: Int = 0
    var skippedCount: Int = 0
    var saved: Bool = false
    var errorMessage: String? = nil
    var createdAccountIds: [UUID] = []
    var adjustmentTxnIds: [UUID] = []

    var totalWrittenCount: Int { createdCount + adjustedCount }

    static let emptySuccess = BatchApplyOutcome(saved: true)
}

// MARK: - 领域匹配与写入器

enum AccountBatchApplier {
    static let calibrationNote = "余额校准"
    static let ambiguousWarning = "未唯一匹配已有账户，默认新建"

    // MARK: 类型映射

    static func accountType(for hint: AccountKindHint) -> AccountType {
        switch hint {
        case .cash: return .cash
        case .debit: return .debit
        case .credit: return .credit
        case .ewallet: return .ewallet
        case .bnpl: return .bnpl
        case .prepaid: return .prepaid
        case .other: return .other
        }
    }

    /// `hint == .other` 时可用 `BankPreset.suggestedType` 细化类型（如平台预设钱包/信用付）。
    static func resolvedAccountType(hint: AccountKindHint, bankId: String? = nil) -> AccountType {
        if hint == .other, let preset = BankPreset.find(bankId), preset.id != "other" {
            return preset.suggestedType
        }
        return accountType(for: hint)
    }

    // MARK: 候选池与名称工具

    /// 普通可匹配账户统一口径：同账本、未删、未归档、非系统、非贷款类型。
    static func isEligibleExistingAccount(_ account: Account, bookId: UUID) -> Bool {
        account.bookId == bookId
            && account.deletedAt == nil
            && !account.isArchived
            && !account.isSystem
            && account.type != .loan
    }

    static func isSpecificBank(_ id: String?) -> Bool {
        guard let id, !id.isEmpty, id != "other" else { return false }
        return true
    }

    private static func hasBankConflict(_ lhs: String?, _ rhs: String?) -> Bool {
        isSpecificBank(lhs) && isSpecificBank(rhs) && lhs != rhs
    }

    private static let bankAliases: [String: [String]] = [
        "cmb": ["招行"],
        "icbc": ["工行"],
        "ccb": ["建行"],
        "abc": ["农行"],
        "boc": ["中行"],
        "bocom": ["交行"],
        "psbc": ["邮储"],
        "citic": ["中信"],
        "spdb": ["浦发"],
        "cmbc": ["民生"],
        "cib": ["兴业"],
        "ceb": ["光大"],
        "hxb": ["华夏"],
        "cgb": ["广发"],
        "pab": ["平安"],
        "wechat": ["微信零钱"],
        "alipay": ["支付宝余额"],
        "mybank": ["网商", "网商银行"],
        "webank": ["微众", "微众银行"],
        "nbcb": ["宁波", "宁波银行"]
    ]

    private static let genericNames: Set<String> = [
        "储蓄卡", "借记卡", "信用卡", "贷记卡", "银行卡", "电子钱包", "钱包",
        "储值卡", "其他账户", "其他", "信用付", "预付卡"
    ]

    static func isPurelyGenericName(_ name: String) -> Bool {
        genericNames.contains(normalizedName(name))
    }

    /// 规范化账户名：全角转半角、去空白、统一小写，并去掉末尾的 `(1234)` / `••1234` 尾号标注。
    static func normalizedName(_ raw: String) -> String {
        var text = SpokenAmountParser.normalize(raw)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        if let r = LedgerRegex.firstRange(#"(\(\d{2,6}\)|••\d{2,6})$"#, in: text) {
            text.removeSubrange(r)
        }
        return text
    }

    private static func canonicalKeySafe(_ raw: String) -> String {
        AccountHint.canonicalKey(normalizedName(raw))
    }

    private static func nameMatchesBank(_ name: String, setup: AccountSetupDraft) -> Bool {
        let normalized = normalizedName(name)
        guard !normalized.isEmpty else { return false }
        if let keyword = setup.bankKeyword, !keyword.isEmpty, normalized.contains(normalizedName(keyword)) {
            return true
        }
        if let bankId = setup.bankId, bankId != "other", let preset = BankPreset.find(bankId) {
            if !preset.name.isEmpty, normalized.contains(normalizedName(preset.name)) {
                return true
            }
            if preset.name.hasSuffix("银行") {
                let core = String(preset.name.dropLast(2))
                if !core.isEmpty, normalized.contains(normalizedName(core)) {
                    return true
                }
            }
            if let aliases = bankAliases[bankId] {
                for alias in aliases where normalized.contains(normalizedName(alias)) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: 账户匹配（确定性优先级 + 歧义拒配）

    private struct MatchResult {
        let account: Account?
        let ambiguous: Bool
    }

    static func matchExistingAccount(setup: AccountSetupDraft, in accounts: [Account], bookId: UUID) -> Account? {
        matchInternal(setup: setup, in: accounts, bookId: bookId).account
    }

    private static func matchInternal(setup: AccountSetupDraft, in accounts: [Account], bookId: UUID) -> MatchResult {
        let pool = accounts
            .filter { isEligibleExistingAccount($0, bookId: bookId) }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.name < rhs.name
            }

        func preferKind(_ list: [Account]) -> [Account] {
            switch setup.accountKindHint {
            case .credit, .bnpl:
                let credit = list.filter { $0.type.isCreditLike }
                return credit.isEmpty ? list : credit
            case .debit:
                let nonCredit = list.filter { !$0.type.isCreditLike }
                return nonCredit.isEmpty ? list : nonCredit
            default:
                return list
            }
        }

        // 1) 卡尾优先：同卡尾 + 同 bankId 最严格；卡尾明确但全冲突时直接返回 nil，绝不退化为按名误配其它卡。
        let tail = (setup.cardTail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            let tailPool = pool.filter {
                guard let t = $0.cardTail else { return false }
                return t.trimmingCharacters(in: .whitespacesAndNewlines) == tail
            }
            guard !tailPool.isEmpty else { return MatchResult(account: nil, ambiguous: false) }

            // 1A. cardTail + bankId 均严格相等：卡种偏好过滤后按 sortOrder 首个返回。
            if isSpecificBank(setup.bankId) {
                let strict = tailPool.filter { $0.bankId == setup.bankId }
                if !strict.isEmpty {
                    return MatchResult(account: preferKind(strict).first, ambiguous: false)
                }
            }

            // 1B. cardTail 相等且账户名含银行提示（双方明确 bankId 冲突时排除）。
            let named = tailPool.filter {
                !hasBankConflict($0.bankId, setup.bankId) && nameMatchesBank($0.name, setup: setup)
            }
            if !named.isEmpty {
                return MatchResult(account: preferKind(named).first, ambiguous: false)
            }

            // 1C. 仅在无 bank 冲突且同卡尾全局唯一时才允许兜底返回，避免同尾号不同行误配。
            let unconflicted = tailPool.filter { !hasBankConflict($0.bankId, setup.bankId) }
            if tailPool.count == 1, let only = tailPool.first, unconflicted.count == 1 {
                return MatchResult(account: only, ambiguous: false)
            }
            return MatchResult(account: nil, ambiguous: tailPool.count > 1)
        }

        // 2) 无卡尾：同 bankId + 类型一致 + 名称含银行短名/关键词（排除通用名误撞）。
        if let bankId = setup.bankId, isSpecificBank(bankId) {
            let hintType = accountType(for: setup.accountKindHint)
            let walletLoose = setup.accountKindHint == .ewallet || setup.accountKindHint == .prepaid
            let presetType = BankPreset.find(bankId)?.suggestedType ?? .other
            let candidates = pool.filter { acc in
                guard acc.bankId == bankId else { return false }
                let typeOK = acc.type == hintType
                    || (walletLoose && acc.type == .ewallet)
                    || (setup.accountKindHint == .other && acc.type == presetType)
                guard typeOK else { return false }
                return nameMatchesBank(acc.name, setup: setup) && !isPurelyGenericName(acc.name)
            }
            if !candidates.isEmpty {
                let scored: [(account: Account, score: Int)] = candidates.map { acc in
                    var score = 50
                    if acc.type == hintType { score += 20 }
                    if let preset = BankPreset.find(bankId), acc.name.contains(preset.name) { score += 12 }
                    if let kw = setup.bankKeyword, !kw.isEmpty, acc.name.contains(kw) { score += 8 }
                    if normalizedName(acc.name) == normalizedName(setup.suggestedName) { score += 15 }
                    if (setup.accountKindHint == .credit || setup.accountKindHint == .bnpl) && acc.type.isCreditLike { score += 8 }
                    if setup.accountKindHint == .debit && !acc.type.isCreditLike { score += 8 }
                    return (acc, score)
                }
                return uniqueBest(scored)
            }
        }

        // 3) 名称精确/归一兜底（含「微信零钱」↔「零钱」归一，排除跨平台冲突与跨行通用名误撞）。
        var searchNames = [setup.suggestedName]
        if let kw = setup.bankKeyword, !kw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchNames.append(kw)
        }
        let normalizedSearch = Set(searchNames.map { normalizedName($0) }.filter { !$0.isEmpty })
        let primaryNormalized = normalizedName(setup.suggestedName)
        let canonicalSearch = Set(
            searchNames.map { canonicalKeySafe($0) }.filter { !$0.isEmpty && $0 != "余额" }
        )
        let hintType = accountType(for: setup.accountKindHint)
        let walletLoose = setup.accountKindHint == .ewallet || setup.accountKindHint == .prepaid

        let nameCandidates: [(account: Account, score: Int)] = pool.compactMap { acc in
            guard !hasBankConflict(acc.bankId, setup.bankId) else { return nil }
            let accNorm = normalizedName(acc.name)
            guard !accNorm.isEmpty else { return nil }
            if isPurelyGenericName(acc.name) {
                guard setup.bankId == nil || setup.bankId == "other" || acc.bankId == setup.bankId else { return nil }
            }
            let exact = normalizedSearch.contains(accNorm)
            let accCanonical = canonicalKeySafe(acc.name)
            let canonicalHit = !accCanonical.isEmpty && accCanonical != "余额" && canonicalSearch.contains(accCanonical)
            guard exact || canonicalHit else { return nil }

            var score = 40
            if !primaryNormalized.isEmpty && accNorm == primaryNormalized {
                score += 30
            } else if exact {
                score += 18
            }
            if acc.type == hintType || (walletLoose && acc.type == .ewallet) { score += 15 }
            if isSpecificBank(setup.bankId), acc.bankId == setup.bankId { score += 12 }
            if nameMatchesBank(acc.name, setup: setup) { score += 8 }
            return (acc, score)
        }
        return uniqueBest(nameCandidates)
    }

    /// 只有最高分唯一时才选中；并列最高分视为不确定返回 nil。
    private static func uniqueBest(_ scored: [(account: Account, score: Int)]) -> MatchResult {
        guard let maxScore = scored.map(\.score).max() else {
            return MatchResult(account: nil, ambiguous: false)
        }
        let best = scored.filter { $0.score == maxScore }
        if best.count == 1 {
            return MatchResult(account: best[0].account, ambiguous: false)
        }
        return MatchResult(account: nil, ambiguous: true)
    }

    // MARK: 解析 + 匹配入口（严格模式隔离，供 UI 与单测共用）

    /// 解析输入文本并按当前账本已有账户做匹配。只调用账户建账/校准入口，绝不产生消费或收入草稿。
    static func parseEntries(
        text: String,
        mode: LocalParseMode,
        accounts: [Account],
        transactions: [Txn],
        bookId: UUID,
        now: Date = Date()
    ) -> [BatchDraftEntry] {
        let context = makeParseContext(accounts: accounts, transactions: transactions, bookId: bookId, now: now)
        if mode == .accountCalibration {
            let drafts = LocalLanguageKernel.parseAccountCalibrations(text, context: context)
            return drafts.map { draft in
                let match = matchInternal(setup: draft.setup, in: accounts, bookId: bookId)
                var warnings = draft.warnings
                if match.ambiguous, !warnings.contains(where: { $0.contains("未唯一匹配") }) {
                    warnings.append("未唯一匹配到已有账户，已默认跳过，请确认后手动选择。")
                }
                return BatchDraftEntry(
                    mode: .accountCalibration,
                    setup: draft.setup,
                    targetSignedBalanceMinor: draft.targetSignedBalanceMinor,
                    hasExplicitTargetBalance: draft.hasExplicitTargetBalance,
                    matchedAccountId: match.account?.id,
                    action: nil,
                    warnings: warnings
                )
            }
        }

        let drafts = LocalLanguageKernel.parseAccountSetups(text, context: context)
        return drafts.map { draft in
            let match = matchInternal(setup: draft, in: accounts, bookId: bookId)
            var warnings = draft.warnings
            if match.ambiguous {
                warnings.append(ambiguousWarning)
            }
            return BatchDraftEntry(
                mode: .accountSetup,
                setup: draft,
                targetSignedBalanceMinor: draft.openingBalanceMinor,
                hasExplicitTargetBalance: draft.hasExplicitTarget,
                matchedAccountId: match.account?.id,
                action: nil,
                warnings: warnings
            )
        }
    }

    private static func makeParseContext(
        accounts: [Account],
        transactions: [Txn],
        bookId: UUID,
        now: Date
    ) -> LocalParseContext {
        let pool = accounts.filter { isEligibleExistingAccount($0, bookId: bookId) }
        var balancesByKey: [String: Int64] = [:]
        var countByBank: [String: Int] = [:]
        for acc in pool {
            if let bid = acc.bankId, isSpecificBank(bid) {
                countByBank[bid, default: 0] += 1
            }
        }

        for acc in pool {
            let balance = BalanceService.balance(
                of: acc,
                transactions: transactions,
                openingBalanceMinor: acc.openingBalanceMinor
            )
            balancesByKey[acc.name] = balance
            balancesByKey[acc.displayName] = balance
            if let tail = acc.cardTail, !tail.isEmpty {
                // 卡尾只有在本账本内唯一时才放进字典，避免同尾号覆盖。
                let sameTail = pool.filter { $0.cardTail == tail }.count
                if sameTail == 1 { balancesByKey[tail] = balance }
            }
            if let bid = acc.bankId, countByBank[bid] == 1 {
                balancesByKey[bid] = balance
                if let preset = BankPreset.find(bid) {
                    balancesByKey[preset.name] = balance
                }
            }
        }

        return LocalParseContext(
            categoryNames: [],
            accountNames: pool.map(\.name),
            currentBalancesMinor: balancesByKey,
            now: now
        )
    }

    // MARK: 名称与外观解析（新建账户用）

    /// 新建账户的干净名称（不含卡尾，卡尾存独立 `cardTail` 字段，由 `displayName` 拼出 `••尾号`）。
    static func resolvedCreateName(for setup: AccountSetupDraft) -> String {
        let trimmed = setup.suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !isPurelyGenericName(trimmed) {
            return trimmed
        }
        if let bankId = setup.bankId, bankId != "other", let preset = BankPreset.find(bankId) {
            let kind = resolvedAccountType(hint: setup.accountKindHint, bankId: bankId)
            let isBank = preset.name.hasSuffix("银行") || preset.suggestedType == .debit
            switch kind {
            case .cash:
                return "现金"
            case .debit:
                return isBank ? preset.name + "储蓄卡" : preset.name
            case .credit:
                return (isBank || preset.suggestedType == .credit) && !preset.name.contains("信用卡")
                    ? preset.name + "信用卡"
                    : preset.name
            case .ewallet:
                return bankId == "wechat" ? "微信零钱" : preset.name
            default:
                return preset.name.isEmpty ? kind.displayName : preset.name
            }
        }
        return trimmed.isEmpty ? accountType(for: setup.accountKindHint).displayName : trimmed
    }

    static func createColorHex(for setup: AccountSetupDraft) -> String {
        BankPreset.find(setup.bankId)?.colorHex ?? "5B7C99"
    }

    static func createIconEmoji(for setup: AccountSetupDraft, type: AccountType) -> String {
        switch type {
        case .cash: return "💵"
        case .debit: return "🏦"
        case .credit: return "💳"
        case .bnpl:
            if let short = BankPreset.find(setup.bankId)?.short, !short.isEmpty { return short }
            return "🌸"
        case .ewallet, .prepaid:
            if let short = BankPreset.find(setup.bankId)?.short, !short.isEmpty { return short }
            return "👛"
        default:
            return "🏦"
        }
    }

    static func createInstitution(for setup: AccountSetupDraft) -> String? {
        if let preset = BankPreset.find(setup.bankId), preset.id != "other", preset.id != "cash" {
            return preset.name
        }
        return setup.bankKeyword
    }

    // MARK: 纯执行计划计算（不碰 ModelContext）

    static func currentSignedBalance(of account: Account, transactions: [Txn]) -> Int64 {
        BalanceService.balance(
            of: account,
            transactions: transactions,
            openingBalanceMinor: account.openingBalanceMinor
        )
    }

    /// UI 预览差额（仅用于展示；真正写库时仍以执行时的实时流水重算）。
    static func previewAdjustmentDelta(
        for entry: BatchDraftEntry,
        account: Account?,
        transactions: [Txn]
    ) -> Int64? {
        guard entry.hasExplicitTargetBalance, let account else { return nil }
        let current = currentSignedBalance(of: account, transactions: transactions)
        return LocalLanguageKernel.calibrationAdjustmentMinor(
            targetSignedMinor: entry.targetSignedBalanceMinor,
            currentSignedMinor: current
        )
    }

    static func plan(
        for entry: BatchDraftEntry,
        accounts: [Account],
        transactions: [Txn],
        bookId: UUID,
        sortOrder: Int? = nil,
        occurredAt: Date = Date()
    ) -> BatchWriteStep {
        planAll(
            entries: [entry],
            accounts: accounts,
            transactions: transactions,
            bookId: bookId,
            startSortOrder: sortOrder,
            occurredAt: occurredAt
        ).first ?? BatchWriteStep(
            kind: .skip,
            entryId: entry.id,
            targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
            occurredAt: occurredAt,
            reason: "无有效执行步骤"
        )
    }

    static func planAll(
        entries: [BatchDraftEntry],
        accounts: [Account],
        transactions: [Txn],
        bookId: UUID,
        startSortOrder: Int? = nil,
        occurredAt: Date = Date()
    ) -> [BatchWriteStep] {
        var nextSortOrder = startSortOrder ?? ((accounts.map(\.sortOrder).max() ?? -1) + 1)
        var pendingDeltaByAccount: [UUID: Int64] = [:]
        var steps: [BatchWriteStep] = []

        for entry in entries {
            switch entry.action {
            case .skip:
                steps.append(BatchWriteStep(
                    kind: .skip,
                    entryId: entry.id,
                    accountId: entry.matchedAccountId,
                    targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                    occurredAt: occurredAt,
                    reason: "用户选择跳过本条"
                ))

            case .createNew:
                let rawType = resolvedAccountType(hint: entry.setup.accountKindHint, bankId: entry.setup.bankId)
                let safeType: AccountType = rawType == .loan ? .other : rawType
                let trimmedTail = (entry.setup.cardTail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                steps.append(BatchWriteStep(
                    kind: .createNew,
                    entryId: entry.id,
                    name: resolvedCreateName(for: entry.setup),
                    type: safeType,
                    openingBalanceMinor: entry.targetSignedBalanceMinor,
                    bankId: entry.setup.bankId,
                    cardTail: trimmedTail.isEmpty ? nil : trimmedTail,
                    colorHex: createColorHex(for: entry.setup),
                    iconEmoji: createIconEmoji(for: entry.setup, type: safeType),
                    institution: createInstitution(for: entry.setup),
                    sortOrder: nextSortOrder,
                    includeInNetWorth: true,
                    targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                    occurredAt: occurredAt,
                    dueDay: entry.setup.dueDay,
                    billDay: entry.setup.billDay
                ))
                nextSortOrder += 1

            case .calibrateExisting(let accountId):
                guard entry.hasExplicitTargetBalance else {
                    steps.append(BatchWriteStep(
                        kind: .skip,
                        entryId: entry.id,
                        accountId: accountId,
                        targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                        occurredAt: occurredAt,
                        reason: "未听到明确目标余额（可能只听到信用额度），已强制跳过，不写调整"
                    ))
                    continue
                }
                guard let account = accounts.first(where: {
                    $0.id == accountId
                        && $0.bookId == bookId
                        && $0.deletedAt == nil
                        && !$0.isSystem
                        && $0.type != .loan
                }) else {
                    steps.append(BatchWriteStep(
                        kind: .skip,
                        entryId: entry.id,
                        accountId: accountId,
                        targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                        occurredAt: occurredAt,
                        reason: "未找到可校准的目标账户（可能已删除、非普通账户或不在当前账本）"
                    ))
                    continue
                }

                let baseCurrent = currentSignedBalance(of: account, transactions: transactions)
                let currentSigned = baseCurrent + (pendingDeltaByAccount[accountId] ?? 0)
                guard let delta = LocalLanguageKernel.calibrationAdjustmentMinor(
                    targetSignedMinor: entry.targetSignedBalanceMinor,
                    currentSignedMinor: currentSigned
                ) else {
                    steps.append(BatchWriteStep(
                        kind: .unchanged,
                        entryId: entry.id,
                        accountId: account.id,
                        accountName: account.displayName,
                        currentSignedBalanceMinor: currentSigned,
                        targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                        note: calibrationNote,
                        occurredAt: occurredAt,
                        reason: "当前余额已与目标一致，无需调整",
                        dueDay: entry.setup.dueDay,
                        billDay: entry.setup.billDay
                    ))
                    continue
                }

                pendingDeltaByAccount[accountId, default: 0] += delta
                steps.append(BatchWriteStep(
                    kind: .adjustment,
                    entryId: entry.id,
                    accountId: account.id,
                    accountName: account.displayName,
                    currentSignedBalanceMinor: currentSigned,
                    targetSignedBalanceMinor: entry.targetSignedBalanceMinor,
                    adjustmentAmountMinor: delta,
                    note: calibrationNote,
                    categoryId: nil,
                    occurredAt: occurredAt,
                    dueDay: entry.setup.dueDay,
                    billDay: entry.setup.billDay
                ))
            }
        }
        return steps
    }

    /// 写库前幂等兜底：判断当前库是否已存在等价的同名/同卡账户，防止用户重复点击执行或对旧草稿重复执行建出双胞胎账户。
    static func hasEquivalentExistingAccount(
        setup: AccountSetupDraft,
        in accounts: [Account],
        bookId: UUID
    ) -> Bool {
        let pool = accounts.filter { isEligibleExistingAccount($0, bookId: bookId) }
        let tail = (setup.cardTail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedType = resolvedAccountType(hint: setup.accountKindHint, bankId: setup.bankId)
        if !tail.isEmpty {
            return pool.contains { acc in
                let accTail = (acc.cardTail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return accTail == tail && !hasBankConflict(acc.bankId, setup.bankId)
            }
        }
        if isSpecificBank(setup.bankId), let bid = setup.bankId {
            // 无尾号时改严格全名匹配（不因含同一品牌词就把用户想另建的第二张同行卡跳掉），仍保留银行冲突排除
            let targetName = normalizedName(setup.suggestedName)
            guard !targetName.isEmpty else { return false }
            return pool.contains { acc in
                !hasBankConflict(acc.bankId, bid)
                    && acc.type == resolvedType
                    && normalizedName(acc.name) == targetName
            }
        }
        let targetName = normalizedName(setup.suggestedName)
        guard !targetName.isEmpty else { return false }
        return pool.contains { acc in
            !hasBankConflict(acc.bankId, setup.bankId)
                && normalizedName(acc.name) == targetName
                && acc.type == resolvedType
        }
    }

    // MARK: ModelContext 执行（PersistenceGuard 纪律）

    @MainActor
    static func apply(
        entries: [BatchDraftEntry],
        bookId: UUID,
        context: ModelContext,
        occurredAt: Date = Date(),
        refreshNotifications: Bool = true
    ) -> BatchApplyOutcome {
        guard !entries.isEmpty else { return .emptySuccess }

        // 1. 先安全读取全量账户与全量流水；读失败立即中止，绝不写库、绝不传空数组重算余额。
        let allAccounts: [Account]
        let allTxns: [Txn]
        do {
            allAccounts = try context.fetch(FetchDescriptor<Account>())
            allTxns = try context.fetch(FetchDescriptor<Txn>())
        } catch {
            return BatchApplyOutcome(
                saved: false,
                errorMessage: "读取账户或流水失败，已取消本次批量操作，未写入任何数据。"
            )
        }

        // 2. 纯函数计划（顺序考虑同批内前序调整对后续差额的影响）。
        // 写库前重查实时账户做幂等过滤：只拦「未匹配已有账户（matchedAccountId == nil）的旧 .createNew 草稿」跨次重击建重复卡；
        // 用户手动显式把已匹配行改为 .createNew（「另建一个」）时尊重用户意图不拦，也绝不碰校准项（兼容同批 [entry, entry] 校准测试）。
        let effectiveEntries: [BatchDraftEntry] = entries.map { entry in
            var copy = entry
            if case .createNew = entry.action,
               entry.matchedAccountId == nil,
               hasEquivalentExistingAccount(setup: entry.setup, in: allAccounts, bookId: bookId) {
                copy.action = .skip
            }
            return copy
        }
        let existingById = Dictionary(allAccounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let steps = planAll(
            entries: effectiveEntries,
            accounts: allAccounts,
            transactions: allTxns,
            bookId: bookId,
            occurredAt: occurredAt
        )

        var outcome = BatchApplyOutcome(saved: false)
        var insertedAccounts: [Account] = []
        var insertedTxns: [Txn] = []

        for step in steps {
            switch step.kind {
            case .createNew:
                let account = Account(
                    bookId: bookId,
                    name: step.name,
                    type: step.type,
                    openingBalanceMinor: step.openingBalanceMinor,
                    iconEmoji: step.iconEmoji,
                    colorHex: step.colorHex,
                    sortOrder: step.sortOrder
                )
                account.bankId = step.bankId
                account.cardTail = step.cardTail
                account.institution = step.institution
                account.includeInNetWorth = step.includeInNetWorth
                if let due = step.dueDay { account.dueDay = due }
                if let bill = step.billDay { account.billDay = bill }
                account.createdAt = step.occurredAt
                account.updatedAt = step.occurredAt
                context.insert(account)
                insertedAccounts.append(account)
                outcome.createdCount += 1
                outcome.createdAccountIds.append(account.id)

            case .adjustment:
                guard let accountId = step.accountId, let delta = step.adjustmentAmountMinor, delta != 0 else {
                    outcome.unchangedCount += 1
                    continue
                }
                let txn = Txn(
                    bookId: bookId,
                    type: .adjustment,
                    amountMinor: delta,
                    accountId: accountId,
                    occurredAt: step.occurredAt,
                    categoryId: nil,
                    counterAccountId: nil,
                    payee: nil,
                    note: calibrationNote,
                    source: .manual
                )
                context.insert(txn)
                insertedTxns.append(txn)
                outcome.adjustedCount += 1
                outcome.adjustmentTxnIds.append(txn.id)
                if let target = existingById[accountId] {
                    if let due = step.dueDay { target.dueDay = due }
                    if let bill = step.billDay { target.billDay = bill }
                    target.updatedAt = step.occurredAt
                }

            case .unchanged:
                outcome.unchangedCount += 1
                if let accountId = step.accountId, let target = existingById[accountId] {
                    if let due = step.dueDay { target.dueDay = due }
                    if let bill = step.billDay { target.billDay = bill }
                    target.updatedAt = step.occurredAt
                }

            case .skip:
                outcome.skippedCount += 1
            }
        }

        // 3. 先在内存按完整集合（原有 + 本批插入）刷新缓存余额，再只做一次原子落盘：
        // 保存失败时 PersistenceGuard 统一 rollback，新建账户、调整流水与缓存余额改动一起撤回，不留半截状态。
        let mergedAccounts = allAccounts + insertedAccounts
        let mergedTxns = allTxns + insertedTxns
        BalanceService.refreshAll(accounts: mergedAccounts, transactions: mergedTxns)
        guard PersistenceGuard.save(context, "批量账户建账与校准") else {
            return BatchApplyOutcome(
                saved: false,
                errorMessage: "保存失败，已回滚本次批量操作，未写入任何数据。请稍后重试。"
            )
        }

        if refreshNotifications {
            NotificationService.reschedule(context: context)
        }
        outcome.saved = true
        return outcome
    }

    // MARK: 撤销（只动本批次返回的 UUID，软删可恢复）

    @MainActor
    static func undoBatch(
        createdAccountIds: [UUID],
        adjustmentTxnIds: [UUID],
        context: ModelContext,
        undoneAt: Date = Date(),
        refreshNotifications: Bool = true
    ) -> Bool {
        guard !createdAccountIds.isEmpty || !adjustmentTxnIds.isEmpty else { return true }

        let allAccounts: [Account]
        let allTxns: [Txn]
        do {
            allAccounts = try context.fetch(FetchDescriptor<Account>())
            allTxns = try context.fetch(FetchDescriptor<Txn>())
        } catch {
            return false
        }

        let accountIdSet = Set(createdAccountIds)
        let txnIdSet = Set(adjustmentTxnIds)
        var touched = false

        for account in allAccounts where accountIdSet.contains(account.id) && account.deletedAt == nil {
            account.deletedAt = undoneAt
            account.updatedAt = undoneAt
            touched = true
        }
        for txn in allTxns where txnIdSet.contains(txn.id) && txn.type == .adjustment && txn.deletedAt == nil {
            txn.deletedAt = undoneAt
            txn.updatedAt = undoneAt
            touched = true
        }

        guard PersistenceGuard.save(context, "撤销批量账户设置") else { return false }
        BalanceService.refreshAll(accounts: allAccounts, transactions: allTxns)
        guard PersistenceGuard.save(context, "撤销后刷新账户余额") else { return false }
        if touched, refreshNotifications {
            NotificationService.reschedule(context: context)
        }
        return true
    }
}
