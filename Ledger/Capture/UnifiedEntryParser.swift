import Foundation

/// 统一记账入口解析结果（语音 / 文字一句话 / 快速填入共用）。
struct UnifiedEntryParseResult {
    /// 主草稿：优先第一条有有效金额的切句草稿；全部无有效金额时取第一条非空草稿。
    var primary: CaptureDraft
    /// 切句识别出的全部非空段草稿（含无金额或余额陈述段，UI 可提示用户核对，绝不跨句求和）。
    var items: [CaptureDraft]
    /// 整段话术都在陈述账户余额/额度而非消费流水时给出的提示文案。
    var rejectedAccountBalanceNotice: String?

    init(primary: CaptureDraft, items: [CaptureDraft], rejectedAccountBalanceNotice: String? = nil) {
        self.primary = primary
        self.items = items
        self.rejectedAccountBalanceNotice = rejectedAccountBalanceNotice
    }
}

/// 统一记账入口桥：把本地语言内核（`LocalLanguageKernel` / `SpokenAmountParser`）的口语金额与切句能力，
/// 叠加到旧解析器 `TextDraftParser` 已打磨成熟的商家别名、已学规则分类、账户卡尾匹配、退款方向与时段日期之上。
///
/// 只做 `.ledgerEntry` 语义的流水草稿合成：不调用账户建账/校准入口，不产任何期初余额写入字段。
enum UnifiedEntryParser {
    /// 余额陈述提示（草稿 warnings 中携带，供 UI 与单测稳定识别）。
    static let accountBalanceWarning = "这句像是在说账户余额，不是一笔消费流水；如需录入账户余额请到「管理账户 → 批量语音/文字建账与校准」"

    /// 整句都是余额陈述时的 `rejectedAccountBalanceNotice` 文案。
    static let accountBalanceNotice = "这句像是在说账户余额，不是一笔消费流水；如需录入账户余额请到「管理账户 → 批量语音/文字建账与校准」。"

    // MARK: - 公开入口

    static func parse(
        _ text: String,
        catalog: CaptureCatalog,
        source: CaptureSource = .voice,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> UnifiedEntryParseResult {
        let parser = TextDraftParser(catalog: catalog, source: source, now: now, calendar: calendar)
        let context = LocalParseContext(
            categoryNames: catalog.categories.map { $0.name },
            accountNames: catalog.accounts.map { $0.displayName },
            now: now,
            calendar: calendar
        )

        let utterances = LocalLanguageKernel.splitUtterances(text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        guard !utterances.isEmpty else {
            // 空文本兜底：返回带原提示的空草稿，hasValidAmount == false，不崩溃。
            let emptyDraft = parser.parse(text)
            return UnifiedEntryParseResult(primary: emptyDraft, items: [], rejectedAccountBalanceNotice: nil)
        }

        // `parseLedgerEntries` 内部就是对 `splitUtterances(text)` 逐句 `makeLedgerItem`，索引一一对应；
        // 极端情况下若两边数量不一致，再对单句 `u` 重取 `first`，保证每个切句恰好对齐一个 kernelItem。
        let fullKernelItems = LocalLanguageKernel.parseLedgerEntries(text, context: context)
        let alignedKernelItems: [LedgerItemDraft?] = utterances.enumerated().map { index, utterance in
            if fullKernelItems.count == utterances.count, fullKernelItems.indices.contains(index) {
                return fullKernelItems[index]
            }
            return LocalLanguageKernel.parseLedgerEntries(utterance, context: context).first
        }

        var items: [CaptureDraft] = []
        var balanceFlags: [Bool] = []
        items.reserveCapacity(utterances.count)

        for (index, utterance) in utterances.enumerated() {
            let base = parser.parse(utterance)
            let kernelItem = index < alignedKernelItems.count ? alignedKernelItems[index] : nil
            let draft = fuse(utterance: utterance, base: base, kernelItem: kernelItem)
            let raw = (draft.rawText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            items.append(draft)
            balanceFlags.append(isBalanceStatement(utterance, kernelItem: kernelItem))
        }

        guard !items.isEmpty else {
            let fallback = parser.parse(text)
            return UnifiedEntryParseResult(primary: fallback, items: [], rejectedAccountBalanceNotice: nil)
        }

        // primary：第一条有有效金额的草稿；全部没有有效金额则取第一段（hasValidAmount == false 走确认卡补金额）。
        let primary = items.first(where: { $0.hasValidAmount }) ?? items[0]

        // 整段没有任何有效金额、且至少有一段被识别为余额陈述 → 给整体余额提示。
        let hasAnyValidAmount = items.contains(where: { $0.hasValidAmount })
        let rejectedNotice: String? = (!hasAnyValidAmount && balanceFlags.contains(true)) ? accountBalanceNotice : nil

        return UnifiedEntryParseResult(
            primary: primary,
            items: items,
            rejectedAccountBalanceNotice: rejectedNotice
        )
    }

    /// 单条便捷入口（`VoiceCaptureController.makeDraft` 与单句快速填入复用），与 `parse` 的 `primary` 完全一致。
    static func parseDraft(
        _ text: String,
        catalog: CaptureCatalog,
        source: CaptureSource = .voice,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> CaptureDraft {
        parse(text, catalog: catalog, source: source, now: now, calendar: calendar).primary
    }

    // MARK: - 余额陈述识别（排除「余额宝 / 余额支付」等支付工具语境）

    /// 判断一句话是否在说账户余额/可用额度，而不是真实发生了一笔消费或收支。
    ///
    /// - 返回 `true`：如「招行卡余额五千」「余额还剩八百」「招行信用卡可用额度八千」。
    /// - 返回 `false`：如「余额宝消费 32 块」「零钱余额支付 32 元」「用余额宝支付 32」「余额宝花 32」——
    ///   这里的「余额」属于「余额宝」产品名或扣款渠道名，且句子有明确交易动作。
    static func isBalanceStatement(_ utterance: String, kernelItem: LedgerItemDraft? = nil) -> Bool {
        _ = kernelItem
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        // 1) 明确的交易动作/收支语义词：只要出现就不算纯余额陈述
        let transactionCues = [
            "花了", "花掉", "消费", "支付", "实付", "付了", "付款", "买单", "买了", "买入", "购买",
            "吃饭", "午饭", "晚饭", "早饭", "早餐", "午餐", "晚餐", "夜宵", "宵夜", "奶茶", "咖啡",
            "打车", "购物", "还了", "交了", "缴纳", "转账", "转给", "转了", "汇款",
            "退款", "退回", "报销", "工资", "奖金", "收入", "到账", "进账", "收款", "收到", "赚了",
            "充值", "提现", "收益", "利息", "房租", "水费", "电费", "燃气费", "话费", "支出"
        ]
        if transactionCues.contains(where: { text.contains($0) }) {
            return false
        }

        // 2) 花/买/付/刷 动词紧邻金额（如「余额宝花 32」「余额付 50」）：是一笔流水，不拦截
        if text.range(
            of: #"(?:花|买|付|刷)\s*(?:了\s*)?(?:¥\s*)?(?:\d|[零〇一二两三四五六七八九十百千万亿])"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        // 3) 支付渠道扣款语境（如「余额宝代扣」「余额扣款」）：「余额」指扣款来源而非报余额
        if text.range(
            of: #"(?:余额宝|账户余额|余额|零钱)\s*(?:扣|付|刷|代扣)"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        // 4) 含余额/欠款/可用额度等锚点，且前面没有任何交易动作 → 余额陈述
        return text.contains("余额")
            || text.contains("欠款")
            || text.contains("可用额度")
            || text.contains("信用额度")
            || text.contains("额度还剩")
            || text.contains("额度剩余")
    }

    // MARK: - 单句合成

    private static func fuse(utterance: String, base: CaptureDraft, kernelItem: LedgerItemDraft?) -> CaptureDraft {
        var draft = base

        // 日期：默认保留 base（带中午/晚上等时段小时）；仅当 base 日期为 nil 且内核有日期提示时补齐
        if draft.occurredAt == nil, let dateHint = kernelItem?.dateHint {
            draft.occurredAt = dateHint
            draft.confidence.set(.date, 0.85)
        }

        // 商家：默认保留 base.payee（别名库与置信度）；base 为空而内核有 payee 时兜底填入
        if (draft.payee == nil || draft.payee?.isEmpty == true), let kernelPayee = kernelItem?.payee, !kernelPayee.isEmpty {
            draft.payee = kernelPayee
            draft.confidence.set(.payee, 0.75)
        }

        // 方向与退款：100% 保留 base.type 与 base.isRefund（收入关键词、退款关联与自动入账门槛完全沿用旧逻辑）。

        // 余额陈述拦截：金额置 nil、金额置信度置 0，并给出明确指引
        if isBalanceStatement(utterance, kernelItem: kernelItem) {
            draft.amountMinor = nil
            draft.confidence.set(.amount, 0)
            draft.warnings.removeAll { isAmountWarning($0) }
            if !draft.warnings.contains(accountBalanceWarning) {
                draft.warnings.append(accountBalanceWarning)
            }
            return draft
        }

        // 正常流水：金额融合
        let outcome = resolveAmount(utterance: utterance, base: base, kernelItem: kernelItem)
        draft.amountMinor = outcome.amount
        draft.confidence.set(.amount, outcome.confidence)
        if outcome.amount != nil {
            draft.warnings.removeAll { $0.contains("没听出金额") }
        }
        if outcome.replacedAmount {
            draft.warnings.removeAll { isAmountWarning($0) }
            if let warning = outcome.warning {
                draft.warnings.append(warning)
            }
        }
        return draft
    }

    private static func isAmountWarning(_ warning: String) -> Bool {
        warning.contains("没听出金额")
            || warning.contains("听到多个金额")
            || warning.contains("只听到标价")
            || warning.contains("已校准为")
    }

    /// 金额融合规则：
    /// 1. `base` 与 `kernel` 金额相等 → 完全保留 `base`（置信度 0.95 等原值不动）。
    /// 2. `base` 无金额、`kernel` 有正金额 → 采用 `kernel`（拦截 ≥10 位连续超长数字被回退截断的假金额），置信度夹在 `[0.65, 0.95]`。
    /// 3. 两者冲突：
    ///    - `base` 高置信（≥0.9）且带明确「实付/块/元/圆」、自身无歧义告警，或 `kernel` 无有效金额 → 保留 `base` 防回归。
    ///    - `SpokenAmountParser` 最优匹配与 `kernel` 一致，且（`base` 有歧义/扣分 或 命中中文口语数字短语）→ 采用 `kernel`：
    ///      - 带明确块/元/毛/角/分单位：置信度取高值并夹在 `[0.9, 0.96]`，替换旧的金额歧义告警并附一条简短核对提示；
    ///      - 纯无单位中文数字串（如「一千二」）：保守给 `0.75` 请用户核对。
    /// 4. 其余冲突一律保守保留 `base`。
    private static func resolveAmount(
        utterance: String,
        base: CaptureDraft,
        kernelItem: LedgerItemDraft?
    ) -> (amount: Int64?, confidence: Double, replacedAmount: Bool, warning: String?) {
        let baseMinor = base.amountMinor
        let baseConf = base.confidence.amount
        let kernelMinor = kernelItem?.amountMinor
        let kernelConf = kernelItem?.confidence ?? 0

        if let b = baseMinor, let k = kernelMinor, b == k {
            return (b, baseConf, false, nil)
        }

        if baseMinor == nil {
            let hasOverlongDigits = utterance.range(of: #"\d{10,}"#, options: .regularExpression) != nil
            if !hasOverlongDigits, let k = kernelMinor, k > 0 {
                let conf = min(max(kernelConf, 0.65), 0.95)
                return (k, conf, true, nil)
            }
            return (baseMinor, baseConf, false, nil)
        }

        let b = baseMinor!

        guard let k = kernelMinor, k > 0 else {
            return (b, baseConf, false, nil)
        }

        let baseHasDoubt = baseConf < 0.85 || base.warnings.contains(where: {
            $0.contains("听到多个金额") || $0.contains("只听到标价")
        })
        let hasExplicitUnitInUtterance = utterance.range(
            of: #"实付|实际支付|块钱|块|元|圆"#,
            options: .regularExpression
        ) != nil

        if baseConf >= 0.9, hasExplicitUnitInUtterance, !baseHasDoubt {
            return (b, baseConf, false, nil)
        }

        let preferredPhrase = SpokenAmountParser.preferredAmountText(in: utterance)
        let matchSource = preferredPhrase.isEmpty ? utterance : preferredPhrase
        let spokenMatch = SpokenAmountParser.bestAmountMatch(in: matchSource)
        let spokenConfirmsKernel = spokenMatch.map { $0.minor == k } ?? false
        let matchText = spokenMatch?.matchedText ?? preferredPhrase
        let matchedHasChineseDigit = matchText.range(
            of: #"[零〇一二两三四五六七八九十百千万亿]"#,
            options: .regularExpression
        ) != nil

        if spokenConfirmsKernel, baseHasDoubt || matchedHasChineseDigit {
            let spokenConf = spokenMatch?.confidence ?? 0.8
            let matchedHasUnit = matchText.range(
                of: #"块|元|圆|毛|角|分|¥"#,
                options: .regularExpression
            ) != nil
            if matchedHasUnit {
                let targetConf = min(0.96, max(0.9, max(kernelConf, spokenConf * 0.95)))
                return (k, targetConf, true, "口语金额已按「\(matchText)」校准为 \(Money.format(k))，请核对。")
            } else {
                return (k, 0.75, true, "金额已参考口语数字「\(matchText)」校准为 \(Money.format(k))，请核对。")
            }
        }

        return (b, baseConf, false, nil)
    }
}
