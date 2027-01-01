import Foundation

/// 商家规则学习沙盒（docs39 §2.3 / docs43 §4.1 R6）：冻结提案 + 回放零误伤 + 引擎词边界。
/// 纯逻辑，不直接写 MerchantRule 表；未拍板数据模型变更前，只输出可解释的候选提案。
enum MerchantRuleSandbox {
    static let stopWords: Set<String> = [
        "支付", "付款", "收款", "交易", "成功", "失败", "账单", "订单", "商户", "商家",
        "支付成功", "付款成功", "交易成功", "收款成功", "消费成功", "退款成功",
        "消费", "支出", "收入", "退款", "转账", "余额", "银行卡", "信用卡", "公司", "有限",
        "平台", "钱包", "快捷", "服务", "注意", "请", "的", "了", "和", "与"
    ]

    /// 学习前去噪：剥支付渠道前缀、标点/数字/空白，避免把平台词和订单号学进规则。
    static func cleanRawTextForLearning(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<3 {
            if let dash = text.firstIndex(of: "-") {
                let head = String(text[..<dash])
                if (2...8).contains(head.count), head.hasSuffix("支付") {
                    text = String(text[text.index(after: dash)...])
                    continue
                }
            }
            break
        }
        // 中文汉字保留，ASCII 字母数字保留，其余标点/空白变空格
        var words: [String] = []
        var current = ""
        for ch in text {
            if ch.isHan || (ch.isASCII && (ch.isLetter || ch.isNumber)) {
                current.append(ch)
            } else {
                if !current.isEmpty { words.append(current); current = "" }
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.filter { !stopWords.contains($0) && $0.count >= 2 }.joined(separator: " ")
    }

    struct LearningRecord {
        let payee: String
        let categoryID: UUID
    }

    struct Candidate: Identifiable, Equatable {
        let key: String
        let categoryID: UUID
        let hits: Int
        let distinctMerchants: Int
        let precision: Double
        let thinking: [String]
        var id: String { "\(key)|\(categoryID.uuidString)" }
    }

    /// 中文连续词按 2–6 字滑窗切候选片段；ASCII 词保持整词并要求词边界，避免把平台/停用词学进规则。
    private static func candidateKeys(from cleaned: String) -> [String] {
        var keys: Set<String> = []
        for token in cleaned.split(separator: " ") {
            let word = String(token)
            guard (2...12).contains(word.count) else { continue }
            let isHan = word.unicodeScalars.allSatisfy { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            if isHan {
                let maxLen = min(6, word.count)
                for length in 2...maxLen {
                    for offset in 0...(word.count - length) {
                        let start = word.index(word.startIndex, offsetBy: offset)
                        let end = word.index(start, offsetBy: length)
                        keys.insert(String(word[start..<end]))
                    }
                }
            } else {
                keys.insert(word)
            }
        }
        return Array(keys)
    }

    /// 从用户确认过的商户→分类历史中统计候选；同一 key 指向多个分类会按精确率降权，避免学出歧义规则。
    static func propose(
        from records: [LearningRecord],
        existingKeys: Set<String> = [],
        minHits: Int = 3,
        maxCandidates: Int = 3
    ) -> [Candidate] {
        struct Stats {
            var total = 0
            var byCategory: [UUID: Int] = [:]
            var merchants: Set<String> = []
        }
        var buckets: [String: Stats] = [:]
        for record in records {
            let cleaned = cleanRawTextForLearning(record.payee)
            guard !cleaned.isEmpty else { continue }
            for key in candidateKeys(from: cleaned) {
                if stopWords.contains(key) || existingKeys.contains(key) { continue }
                var stats = buckets[key, default: Stats()]
                stats.total += 1
                stats.byCategory[record.categoryID, default: 0] += 1
                stats.merchants.insert(record.payee)
                buckets[key] = stats
            }
        }

        let candidates: [Candidate] = buckets.compactMap { key, stats in
            guard stats.total >= minHits,
                  let (categoryID, hits) = stats.byCategory.max(by: { $0.value < $1.value }),
                  hits >= minHits else { return nil }
            let distinct = stats.merchants.count
            let precision = Double(hits) / Double(stats.total)
            let score = min(Double(hits) / 5.0, 1.0) * precision * (1.0 / Double(max(1, distinct)))
            guard score >= 0.08 else { return nil }
            return Candidate(
                key: key,
                categoryID: categoryID,
                hits: hits,
                distinctMerchants: distinct,
                precision: precision,
                thinking: [
                    "「\(key)」在 \(hits)/\(stats.total) 笔中属于同一分类",
                    "覆盖 \(distinct) 个不同商户，精确率 \(Int(precision * 100))%",
                    "仅作提案，需回放零误伤后才可启用"
                ]
            )
        }
        let sorted = candidates.sorted {
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            if $0.precision != $1.precision { return $0.precision > $1.precision }
            if $0.key.count != $1.key.count { return $0.key.count > $1.key.count }
            return $0.key < $1.key
        }
        // 同一分类下互相包含的滑窗片段只留最短、命中最多的那个，避免 3 个名额被「星巴克 / 星巴克咖 / 星巴克咖啡」占满。
        var selected: [Candidate] = []
        for candidate in sorted {
            if selected.contains(where: {
                $0.categoryID == candidate.categoryID &&
                ($0.key.contains(candidate.key) || candidate.key.contains($0.key))
            }) { continue }
            selected.append(candidate)
            if selected.count >= maxCandidates { break }
        }
        return selected
    }
}

private extension Character {
    var isHan: Bool {
        guard let scalar = unicodeScalars.first, scalar.value >= 0x4E00, scalar.value <= 0x9FFF else { return false }
        return unicodeScalars.count == 1
    }
}

/// 规则回放：只在用户已确认、非互转、同方向的样本上验证；任一原本正确的流水被改错即拒（would-hurt）。
enum MerchantRuleReplay {
    enum Verdict: Equatable {
        case safe(newlyCorrect: Int, newlyWrong: Int)
        case wouldHurt(newlyWrong: Int)
    }

    struct Sample {
        let id: UUID
        let payee: String
        let categoryID: UUID?
        let isConfirmed: Bool
        let isInterAccount: Bool
        /// 与提案同方向才参与回放（支出/收入不交叉）。
        let isSameDirection: Bool
        /// 目标分类是否来自确定性口径（如已确认人工分类）。
        let expectedCategoryID: UUID?
    }

    static func evaluate(candidate: MerchantRuleSandbox.Candidate, samples: [Sample]) -> Verdict {
        var newlyCorrect = 0
        var newlyWrong = 0
        for sample in samples {
            guard sample.isConfirmed, !sample.isInterAccount, sample.isSameDirection else { continue }
            guard MerchantRuleEngine.containsKeyword(candidate.key, in: sample.payee) else { continue }
            guard let expected = sample.expectedCategoryID else { continue }
            if expected == candidate.categoryID {
                if sample.categoryID != candidate.categoryID { newlyCorrect += 1 }
            } else if sample.categoryID == expected || sample.categoryID == nil {
                // 原分类本来正确（或空但不该被这条规则命中），新规则会把它改错。
                newlyWrong += 1
            }
        }
        return newlyWrong > 0 ? .wouldHurt(newlyWrong: newlyWrong) : .safe(newlyCorrect: newlyCorrect, newlyWrong: 0)
    }
}

/// 规则命中引擎：分层匹配（用户确认层 > 学习层 > 内置层）→ 同层关键词长度降序 → priority 降序 → 词边界归一匹配。
/// 彻底废除 `字数*100 + priority` 跨层混池（短的用户确认词也能压过长的学习词）。
enum MerchantRuleEngine {
    struct Rule {
        let key: String
        let categoryID: UUID
        let priority: Int
        let isDisabled: Bool
        /// 规则所属层（RuleLayer.rawValue），默认用户确认层以保持旧构造调用同层长词优先行为不变。
        var layerRaw: String = RuleLayer.userConfirmed.rawValue
    }

    static func containsKeyword(_ keyword: String, in text: String) -> Bool {
        let kw = RuleEngineHub.normalizeText(keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return false }
        let normalizedText = RuleEngineHub.normalizeText(text)
        // keywordMatchesNormalized 内部已对含 ASCII 字母数字的词做词边界保护，纯中文走归一包含且不设 ≥2 门槛
        return RuleEngineHub.keywordMatchesNormalized(kw, in: normalizedText)
    }

    private static func layerRank(_ layerRaw: String) -> Int {
        switch RuleLayer(rawValue: layerRaw) ?? .userConfirmed {
        case .userConfirmed: return 0
        case .learned: return 1
        case .builtin: return 2
        }
    }

    private static func normalizedLength(_ keyword: String) -> Int {
        RuleEngineHub.normalizeText(keyword).trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    static func match(payee: String, rules: [Rule]) -> Rule? {
        rules.filter { !$0.isDisabled && containsKeyword($0.key, in: payee) }
            .sorted { a, b in
                let ra = layerRank(a.layerRaw)
                let rb = layerRank(b.layerRaw)
                if ra != rb { return ra < rb }
                let la = normalizedLength(a.key)
                let lb = normalizedLength(b.key)
                if la != lb { return la > lb }
                if a.priority != b.priority { return a.priority > b.priority }
                return a.key < b.key
            }
            .first
    }
}
