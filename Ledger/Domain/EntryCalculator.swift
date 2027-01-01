import Foundation

/// 记一笔 K-5 键盘的四则运算符标识（用枚举传递，避免 `-` 与 `−` 字符串混淆）。
enum CalcOp: String, CaseIterable, Equatable {
    case plus
    case minus
    case multiply
    case divide

    var symbol: String {
        switch self {
        case .plus: return "+"
        case .minus: return "−"
        case .multiply: return "×"
        case .divide: return "÷"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .plus: return "加"
        case .minus: return "减"
        case .multiply: return "乘"
        case .divide: return "除以"
        }
    }

    var isAdditive: Bool { self == .plus || self == .minus }
    var isMultiplicative: Bool { self == .multiply || self == .divide }
}

enum EntryCalcError: Equatable {
    case divisionByZero
    case overflow

    var message: String {
        switch self {
        case .divisionByZero: return "不能除以 0"
        case .overflow: return "结果超出可保存范围"
        }
    }
}

enum EntryCalcOutcome: Equatable {
    case success(Int64)
    case divisionByZero
    case overflow

    var minorValue: Int64? {
        if case .success(let minor) = self { return minor }
        return nil
    }

    var isSuccess: Bool { minorValue != nil }

    var error: EntryCalcError? {
        switch self {
        case .success: return nil
        case .divisionByZero: return .divisionByZero
        case .overflow: return .overflow
        }
    }
}

/// 精确「从左到右」四则计算器（纯 Foundation，不依赖 SwiftUI / SwiftData）。
///
/// 口径约定：
/// - 存储单位一律 Int64「分」，加减走 `MoneyArithmetic` 精确防溢出；
/// - 乘除先把「分」换算成「元」Decimal（除以 100）做元运算，再把结果换算回分并用 `NSDecimalRound(.plain)` 四舍五入到分，
///   每一步都结算到分（例如 `10 ÷ 3` = ¥3.33 = 333 分），越界返回 `.overflow` 绝不 trap；
/// - 实体计算器交互：按运算符后屏幕显示当前累计值并进入 `waitingForOperand`，下一颗数字「替换」而非拼接；
///   连按运算符只切换运算符不重复结算；有未按 `=` 的算式时 `effectiveMinor` 给出左到右结算结果供直接保存。
struct EntryCalculator: Equatable {
    static let leftToRightHint = "从左到右计算"
    static let maxIntegerDigits = 12
    static let maxFractionDigits = 2

    /// 当前屏幕输入文本（单位：元），如 `"0"`、`"12.5"`、`"120.00"`。
    private(set) var displayText: String
    private(set) var accumulatorMinor: Int64?
    private(set) var pendingOp: CalcOp?
    private(set) var waitingForOperand: Bool
    private(set) var lastError: EntryCalcError?
    private(set) var chainPrefix: String
    private(set) var lastResultPreview: String?
    private var justEvaluated: Bool

    init(initialMinor: Int64 = 0) {
        self.displayText = initialMinor == 0 ? "0" : Money.rawText(initialMinor)
        self.accumulatorMinor = nil
        self.pendingOp = nil
        self.waitingForOperand = false
        self.lastError = nil
        self.chainPrefix = ""
        self.lastResultPreview = nil
        self.justEvaluated = false
    }

    // MARK: - 派生值

    /// 当前屏幕操作数（分）。输入规则保证文本恒为合法金额，兜底为 0。
    var currentMinor: Int64 {
        Self.parseMinor(displayText)
    }

    /// 供保存与保存按钮文案使用：有未结算算式时按从左到右给出结果；除零/溢出返回 nil。
    /// 刚按完运算符还没输入下一个数（`waitingForOperand`）时取已累计的结果 acc。
    var effectiveMinor: Int64? {
        if let acc = accumulatorMinor, let op = pendingOp {
            if waitingForOperand { return acc }
            return Self.calculate(lhs: acc, op: op, rhs: currentMinor).minorValue
        }
        return currentMinor
    }

    var hasError: Bool {
        errorMessage != nil || effectiveMinor == nil
    }

    var errorMessage: String? {
        if let acc = accumulatorMinor, let op = pendingOp, !waitingForOperand {
            if let error = Self.calculate(lhs: acc, op: op, rhs: currentMinor).error {
                return error.message
            }
            return nil
        }
        return lastError?.message
    }

    /// 实时算式预览：始终展示真实从左到右的中间结果，跨优先级折叠处自动加括号消歧（如 `(100 + 20) × 2 = 240`）。
    var previewText: String {
        if let op = pendingOp, accumulatorMinor != nil {
            if waitingForOperand {
                return "\(chainPrefix) \(op.symbol) …"
            }
            let acc = accumulatorMinor ?? 0
            let rhs = currentMinor
            switch Self.calculate(lhs: acc, op: op, rhs: rhs) {
            case .success(let result):
                return "\(chainPrefix) \(op.symbol) \(Self.plainText(rhs)) = \(Self.plainText(result))"
            case .divisionByZero:
                return "\(chainPrefix) \(op.symbol) \(Self.plainText(rhs))（不能除以 0）"
            case .overflow:
                return "\(chainPrefix) \(op.symbol) \(Self.plainText(rhs))（超出范围）"
            }
        }
        return lastResultPreview ?? ""
    }

    // MARK: - 输入操作

    mutating func inputDigit(_ d: Character) {
        inputDigit(String(d))
    }

    mutating func inputDigit(_ s: String) {
        guard s.count == 1, let ch = s.first, ("0"..."9").contains(s), ch.isNumber else { return }
        lastError = nil
        lastResultPreview = nil

        if justEvaluated && pendingOp == nil {
            // 按完 `=` 后直接按数字：开启一笔全新算式
            accumulatorMinor = nil
            chainPrefix = ""
            justEvaluated = false
            waitingForOperand = true
        }

        if waitingForOperand {
            displayText = s
            waitingForOperand = false
            return
        }

        if let dotIndex = displayText.firstIndex(of: ".") {
            let fractionCount = displayText.distance(from: displayText.index(after: dotIndex), to: displayText.endIndex)
            guard fractionCount < Self.maxFractionDigits else { return }
            displayText.append(ch)
            return
        }

        let integerPart = displayText.hasPrefix("-") ? String(displayText.dropFirst()) : displayText
        if integerPart != "0" {
            guard integerPart.count < Self.maxIntegerDigits else { return }
        }
        displayText = displayText == "0" ? s : displayText + s
    }

    mutating func inputDecimalPoint() {
        lastError = nil
        if justEvaluated && pendingOp == nil {
            accumulatorMinor = nil
            chainPrefix = ""
            justEvaluated = false
            waitingForOperand = true
        }
        if waitingForOperand {
            displayText = "0."
            waitingForOperand = false
            return
        }
        guard !displayText.contains(".") else { return }
        displayText += "."
    }

    mutating func backspace() {
        lastError = nil
        // 刚按完运算符尚未输入下一数时按退格：撤销待执行运算符，保留当前累计值继续编辑。
        if pendingOp != nil && waitingForOperand && !justEvaluated {
            pendingOp = nil
            accumulatorMinor = nil
            chainPrefix = ""
            waitingForOperand = false
            return
        }
        if justEvaluated {
            accumulatorMinor = nil
            chainPrefix = ""
            justEvaluated = false
            waitingForOperand = false
        }
        lastResultPreview = nil
        var text = displayText
        text.removeLast()
        if text.isEmpty || text == "-" { text = "0" }
        displayText = text
    }

    mutating func clearAll() {
        displayText = "0"
        accumulatorMinor = nil
        pendingOp = nil
        waitingForOperand = false
        lastError = nil
        chainPrefix = ""
        lastResultPreview = nil
        justEvaluated = false
    }

    /// 供模板 / OCR / 预填 / 快速填入写入外部金额：清空算式链与错误，屏幕显示该金额元文本。
    mutating func setAmountMinor(_ minor: Int64) {
        displayText = Money.rawText(minor)
        accumulatorMinor = nil
        pendingOp = nil
        waitingForOperand = false
        lastError = nil
        chainPrefix = ""
        lastResultPreview = nil
        justEvaluated = false
    }

    /// 供「再记一笔 / 连续记账」重置金额但保留外部表单选择。
    mutating func resetForNextEntry() {
        clearAll()
    }

    // MARK: - 运算

    mutating func applyOperator(_ op: CalcOp) -> EntryCalcOutcome {
        lastError = nil

        // 刚按过运算符、还没输入新操作数：只切换运算符，不重复折叠。
        if waitingForOperand, pendingOp != nil {
            pendingOp = op
            return .success(accumulatorMinor ?? currentMinor)
        }

        let rhs = currentMinor
        if let acc = accumulatorMinor, let oldOp = pendingOp {
            let outcome = Self.calculate(lhs: acc, op: oldOp, rhs: rhs)
            guard let result = outcome.minorValue else {
                lastError = outcome.error
                return outcome
            }
            let foldedExpr = chainPrefix.contains("(")
                ? Self.plainText(result)
                : "\(chainPrefix) \(oldOp.symbol) \(Self.plainText(rhs))"
            chainPrefix = foldedExpr.contains(" ") ? "(\(foldedExpr))" : foldedExpr
            accumulatorMinor = result
            displayText = Money.rawText(result)
            pendingOp = op
            waitingForOperand = true
            justEvaluated = false
            lastResultPreview = nil
            return .success(result)
        }

        accumulatorMinor = rhs
        chainPrefix = Self.plainText(rhs)
        pendingOp = op
        displayText = Money.rawText(rhs)
        waitingForOperand = true
        justEvaluated = false
        lastResultPreview = nil
        return .success(rhs)
    }

    mutating func equals() -> EntryCalcOutcome {
        lastError = nil
        guard let acc = accumulatorMinor, let op = pendingOp else {
            let value = currentMinor
            waitingForOperand = true
            justEvaluated = true
            return .success(value)
        }

        let rhs = currentMinor
        let outcome = Self.calculate(lhs: acc, op: op, rhs: rhs)
        guard let result = outcome.minorValue else {
            // 除零 / 溢出时不破坏已有算式状态，仅记录错误供界面提示。
            lastError = outcome.error
            return outcome
        }

        lastResultPreview = "\(chainPrefix) \(op.symbol) \(Self.plainText(rhs)) = \(Self.plainText(result))"
        displayText = Money.rawText(result)
        accumulatorMinor = nil
        pendingOp = nil
        chainPrefix = ""
        waitingForOperand = true
        justEvaluated = true
        return .success(result)
    }

    // MARK: - 纯计算内核

    /// 单步结算：lhs、rhs 与结果均以「分」为单位。
    static func calculate(lhs: Int64, op: CalcOp, rhs: Int64) -> EntryCalcOutcome {
        switch op {
        case .plus:
            guard let sum = MoneyArithmetic.checkedAdd(lhs, rhs) else { return .overflow }
            return .success(sum)
        case .minus:
            guard let diff = MoneyArithmetic.checkedSub(lhs, rhs) else { return .overflow }
            return .success(diff)
        case .multiply:
            // 分 → 元：lhs/100 元 × rhs/100 元 = 元；乘 100 换回分再四舍五入。
            let lhsYuan = Decimal(lhs) / Decimal(100)
            let rhsYuan = Decimal(rhs) / Decimal(100)
            return roundedMinor(fromYuan: lhsYuan * rhsYuan)
        case .divide:
            guard rhs != 0 else { return .divisionByZero }
            // 除数是「元」数值（如输入 2 表示除以 2 元）：100 元 ÷ 2 = 50 元 = 5000 分。
            let lhsYuan = Decimal(lhs) / Decimal(100)
            let rhsYuan = Decimal(rhs) / Decimal(100)
            return roundedMinor(fromYuan: lhsYuan / rhsYuan)
        }
    }

    private static func roundedMinor(fromYuan yuan: Decimal) -> EntryCalcOutcome {
        guard !yuan.isNaN else { return .overflow }
        var scaled = yuan * Decimal(100)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard !rounded.isNaN,
              rounded <= Decimal(Int64.max),
              rounded >= Decimal(Int64.min) else {
            return .overflow
        }
        return .success(Money.minor(yuan))
    }

    static func plainText(_ minor: Int64) -> String {
        let raw = Money.formatPlain(minor)
        return raw.hasSuffix(".00") ? String(raw.dropLast(3)) : raw
    }

    private static func parseMinor(_ text: String) -> Int64 {
        if text.hasSuffix(".") {
            return Money.parse(String(text.dropLast())) ?? 0
        }
        return Money.parse(text) ?? 0
    }
}

// MARK: - 表单脏检查（纯函数，供取消确认与单测共用）

/// 与 SwiftData 解耦的记一笔表单快照：金额以「有效结算分」参与比较。
struct EntryFormSnapshot: Equatable {
    var type: TxnType
    var amountMinor: Int64
    var hasPendingCalculation: Bool
    var categoryId: UUID?
    var accountId: UUID?
    var counterAccountId: UUID?
    var occurredAt: Date
    var isReimbursable: Bool
    var payee: String
    var note: String

    init(
        type: TxnType,
        amountMinor: Int64,
        hasPendingCalculation: Bool = false,
        categoryId: UUID?,
        accountId: UUID?,
        counterAccountId: UUID? = nil,
        occurredAt: Date,
        isReimbursable: Bool = false,
        payee: String = "",
        note: String = ""
    ) {
        self.type = type
        self.amountMinor = amountMinor
        self.hasPendingCalculation = hasPendingCalculation
        self.categoryId = categoryId
        self.accountId = accountId
        self.counterAccountId = counterAccountId
        self.occurredAt = occurredAt
        self.isReimbursable = isReimbursable
        self.payee = payee
        self.note = note
    }

    /// 与基线快照对比：自动预填的账户/分类只要与打开面板时一致就不算脏；日期容差默认 1 秒避免 tick 微差误判。
    static func isFormDirty(
        current: EntryFormSnapshot,
        baseline: EntryFormSnapshot,
        dateTolerance: TimeInterval = 1.0
    ) -> Bool {
        if current.type != baseline.type { return true }
        if current.amountMinor != baseline.amountMinor { return true }
        if current.hasPendingCalculation != baseline.hasPendingCalculation { return true }
        if current.categoryId != baseline.categoryId { return true }
        if current.accountId != baseline.accountId { return true }
        if current.counterAccountId != baseline.counterAccountId { return true }
        if current.isReimbursable != baseline.isReimbursable { return true }
        if current.payee != baseline.payee { return true }
        if current.note != baseline.note { return true }
        if abs(current.occurredAt.timeIntervalSince(baseline.occurredAt)) > dateTolerance { return true }
        return false
    }

    /// 基线尚未捕获时的兜底判定：只看用户主动输入（金额/商家/备注），绝不把自动带入的账户/分类误判为脏。
    static func fallbackNewFormIsDirty(amountMinor: Int64, payee: String, note: String) -> Bool {
        amountMinor > 0 || !payee.isEmpty || !note.isEmpty
    }
}

// MARK: - 新建一级分类纯校验与外观规则

struct EntryCategoryCandidate: Equatable {
    let id: UUID
    let name: String

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

enum EntryCategoryRules {
    static let paletteHexes = ["5B7C99", "4F7C6B", "B4644A", "6E7FA8", "8A6FA8", "B9855E"]

    static func sanitizedName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(12))
    }

    static func canCreate(name rawName: String, existingNames: [String]) -> Bool {
        let clean = sanitizedName(rawName)
        guard !clean.isEmpty else { return false }
        return !existingNames.contains(clean)
    }

    /// 同 kind、同账本下已有同名活跃分类时返回其 id，调用方直接选中而不重复插入。
    static func existingCategoryId(for rawName: String, in candidates: [EntryCategoryCandidate]) -> UUID? {
        let clean = sanitizedName(rawName)
        guard !clean.isEmpty else { return nil }
        return candidates.first { $0.name == clean }?.id
    }

    static func colorHex(forExistingCount count: Int) -> String {
        let mod = count % paletteHexes.count
        let index = mod >= 0 ? mod : 0
        return paletteHexes[index]
    }

    static func suggestedEmoji(for rawName: String) -> String {
        let clean = rawName
        let table: [(String, String)] = [
            ("咖啡", "☕"), ("奶茶", "🧋"), ("饭", "🍜"), ("餐", "🍜"), ("吃", "🍜"),
            ("菜", "🥬"), ("水果", "🍎"), ("车", "🚗"), ("交通", "🚇"), ("油", "⛽"),
            ("房", "🏠"), ("租", "🏠"), ("水电", "💡"), ("电", "⚡"), ("话", "📱"),
            ("衣", "👕"), ("鞋", "👟"), ("买", "🛍️"), ("购", "🛍️"), ("医", "💊"), ("药", "💊"),
            ("书", "📚"), ("学", "📚"), ("影", "🎬"), ("游", "🎮"), ("玩", "🎮"),
            ("宠", "🐱"), ("猫", "🐱"), ("狗", "🐶"), ("旅", "✈️"), ("工资", "💰"), ("薪", "💰"),
            ("奖金", "🏆"), ("红包", "🧧"), ("礼", "🎁"), ("健身", "🏃"), ("运动", "🏃")
        ]
        for (keyword, emoji) in table where clean.contains(keyword) {
            return emoji
        }
        return "🏷️"
    }
}
