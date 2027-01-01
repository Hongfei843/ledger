import Foundation

/// 把导入数据里的分类名映射到本地已有分类（M3-B 起统一走本地规则中枢 `RuleEngineHub`）。
///
/// v14 一级分类口径（30 支出 + 11 收入）：
/// - 原「交通」拆为 `交通出行`（公交地铁打车高铁）与 `养车用车`（加油停车过路洗车保养）；
/// - 原「通讯」拆为 `话费`（话费流量月租）与 `宽带网络`（家庭宽带光纤）；
/// - 美妆从服饰拆为 `美妆护肤`，家电独立 `家用电器`；「报销」改为流水属性开关、个人转账消费归 `人情往来`，
///   内置词库不再产出「报销」「转账」分类 target；
/// - 20 个中文单字裸词已从中枢内置词库清除，英文统一小写 + ASCII 词边界保护，全角自动归一。
///
/// 匹配顺序（由 `RuleEngineHub` 内置层统一实现）：
/// 源分类精确同名（粗分类除外）→ 剥渠道前缀后的明细最长词 → 粗源分类名再跑原文 →
/// 平台电商兜底「购物」→ 源分类名关键词 → 兜底「其他 / 其他收入」。
enum CategoryMatcher {
    /// 兼容薄壳：保持原签名不变，内部直接调规则中枢内置词库层。
    /// - Parameters:
    ///   - name: 外部账单的分类名（支付宝交易分类 / 微信交易类型或商户拼接文本 / 银行摘要）
    ///   - kind: 分类方向（支出 / 收入）
    ///   - categories: 本地候选分类池
    ///   - detail: 交易对方、商品说明、附言等补充线索，可空
    static func match(name: String, kind: CategoryKind, categories: [Category], detail: String? = nil) -> Category? {
        let match = RuleEngineHub.classifyBuiltinOnly(
            kind: kind,
            payee: nil,
            text: detail ?? "",
            sourceCategoryName: name,
            categories: categories
        )
        guard let categoryId = match.categoryId else { return nil }
        return categories.first { $0.id == categoryId }
    }

    /// 带分层规则（用户确认 > 学习 > 内置词库）的完整匹配入口，供导入管线或单测直接取得 `RuleHubMatch` 详情
    /// （含 `layer`、`isFallbackOther`、`confidence` 等，便于导入预览如实统计预计落「其他」笔数）。
    static func matchWithRules(
        name: String,
        kind: CategoryKind,
        categories: [Category],
        detail: String? = nil,
        rules: [RuleHubEntry] = [],
        bookId: UUID? = nil
    ) -> RuleHubMatch {
        RuleEngineHub.classify(
            kind: kind,
            payee: nil,
            text: detail ?? "",
            sourceCategoryName: name,
            categories: categories,
            rules: rules,
            bookId: bookId,
            exactMerchantRules: [:]
        )
    }
}
