import Foundation

/// M3-B 规则中枢薄壳包装：分类匹配 100% 透传 `RuleEngineHub.classify`，绝不维护第二套补充词覆盖逻辑，
/// 确保文字/语音、OCR、导入四路与中枢结果完全一致（口语词已由中枢内置词库统一收录）。
/// 仅保留 `allSupplementKeywords()` 供 `TextDraftParser` 提取商家残余词时剥离口语分类词（如「午饭」不当商户名）。
enum RuleHubClassifier {
    struct SupplementRule {
        let target: String
        let keywords: [String]
    }

    static let builtinSupplementRules: [SupplementRule] = [
        SupplementRule(target: "餐饮", keywords: [
            "午饭", "晚饭", "早饭", "宵夜", "聚餐", "下馆子", "面馆", "粉店"
        ]),
        SupplementRule(target: "服饰鞋包", keywords: [
            "买鞋"
        ]),
        SupplementRule(target: "话费", keywords: [
            "手机充值"
        ])
    ]

    /// 仅供 `CaptureTextParser` 商家残余词剥离使用；分类匹配一律由 `RuleEngineHub` 内置词库负责。
    static func allSupplementKeywords() -> [String] {
        builtinSupplementRules.flatMap(\.keywords)
    }

    static func classify(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String? = nil,
        categories: [Category],
        rules: [RuleHubEntry] = [],
        bookId: UUID? = nil,
        exactMerchantRules: [String: UUID] = [:]
    ) -> RuleHubMatch {
        RuleEngineHub.classify(
            kind: kind,
            payee: payee,
            text: text,
            sourceCategoryName: sourceCategoryName,
            categories: categories,
            rules: rules,
            bookId: bookId,
            exactMerchantRules: exactMerchantRules
        )
    }

    static func classify(
        kind: CategoryKind,
        payee: String?,
        text: String,
        sourceCategoryName: String? = nil,
        items: [RuleCategoryItem],
        rules: [RuleHubEntry] = [],
        bookId: UUID? = nil,
        exactMerchantRules: [String: UUID] = [:]
    ) -> RuleHubMatch {
        RuleEngineHub.classify(
            kind: kind,
            payee: payee,
            text: text,
            sourceCategoryName: sourceCategoryName,
            items: items,
            rules: rules,
            bookId: bookId,
            exactMerchantRules: exactMerchantRules
        )
    }
}
