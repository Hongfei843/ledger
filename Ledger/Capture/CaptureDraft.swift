import Foundation

// MARK: - 来源

/// 所有输入方式的统一来源标记。决定确认卡文案、隐私说明与是否允许高置信直接入账。
enum CaptureSource: String, Codable, CaseIterable {
    case voice
    case screenshot
    case intent
    case url
    case clipboard
    case text
    case importBatch

    var displayName: String {
        switch self {
        case .voice: return "语音"
        case .screenshot: return "截图"
        case .intent: return "快捷指令"
        case .url: return "链接"
        case .clipboard: return "剪贴板"
        case .text: return "文字输入"
        case .importBatch: return "账单导入"
        }
    }

    /// 隐私口径：语音与截图只在本机处理，不保存原始素材。
    var privacyNote: String {
        switch self {
        case .voice: return "语音只在设备上转成文字，不上传、不保存录音。"
        case .screenshot: return "截图只在设备上识别，不上传、不保存原图。"
        default: return "数据只保存在本机。"
        }
    }

    /// 高置信直接入账只对「用户亲口说的 / 明确给出的文字」开放；截图一律先确认。
    var allowsAutoCommit: Bool {
        switch self {
        case .voice, .intent, .url, .clipboard, .text: return true
        case .screenshot, .importBatch: return false
        }
    }

    var txnSource: TxnSource {
        switch self {
        case .screenshot: return .ocr
        case .importBatch: return .imported
        default: return .manual
        }
    }
}

// MARK: - 字段级置信度

enum CaptureField: String, Codable, CaseIterable {
    case amount
    case payee
    case date
    case category
    case account

    var displayName: String {
        switch self {
        case .amount: return "金额"
        case .payee: return "商家"
        case .date: return "日期"
        case .category: return "分类"
        case .account: return "账户"
        }
    }
}

/// ≥0.9 直接接受、0.6–0.9 高亮待核、<0.6 留空并提示。
enum FieldConfidenceLevel: String {
    case high
    case medium
    case low

    var tint: String {
        switch self {
        case .high: return "high"
        case .medium: return "medium"
        case .low: return "low"
        }
    }
}

struct FieldConfidences: Codable, Equatable {
    var amount: Double = 0
    var payee: Double = 0
    var date: Double = 0
    var category: Double = 0
    var account: Double = 0

    func score(_ field: CaptureField) -> Double {
        switch field {
        case .amount: return amount
        case .payee: return payee
        case .date: return date
        case .category: return category
        case .account: return account
        }
    }

    mutating func set(_ field: CaptureField, _ value: Double) {
        let clamped = min(max(value, 0), 1)
        switch field {
        case .amount: amount = clamped
        case .payee: payee = clamped
        case .date: date = clamped
        case .category: category = clamped
        case .account: account = clamped
        }
    }
}

enum FieldConfidence {
    static let highThreshold = 0.9
    static let mediumThreshold = 0.6

    static func level(for score: Double) -> FieldConfidenceLevel {
        if score >= highThreshold { return .high }
        if score >= mediumThreshold { return .medium }
        return .low
    }
}

// MARK: - 统一草稿契约

/// 所有输入入口（语音 / 截图 / 快捷指令 / URL / 剪贴板 / 导入）共用的草稿。
/// 确认卡只认这一种结构；新增入口不允许新增表单。
struct CaptureDraft: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    /// 恒为正；方向由 type 决定（沿用金额不变式）
    var amountMinor: Int64?
    var type: TxnType = .expense
    var payee: String?
    var occurredAt: Date?
    var categoryId: UUID?
    var accountId: UUID?
    var note: String?
    var source: CaptureSource
    var confidence: FieldConfidences = FieldConfidences()
    /// 原文（语音文稿 / OCR 全文），供确认卡「查看原文」
    var rawText: String?
    /// 可解释提示（歧义金额、噪声词、推断依据等）
    var warnings: [String] = []
    /// 证据摘要（如「金额与原文数字一致（最低 OCR 95%）」）；Optional 兼容旧草稿解码。
    var evidenceSummary: String? = nil
    /// 是否为退款/退货（收入方向但应冲减原支出）；Optional 兼容旧版已存草稿解码。
    var isRefund: Bool? = nil
    /// 手工/自动关联的原支出 id；写入时兜底按同账本同额匹配。
    var refundOfTxnId: UUID? = nil
    var createdAt: Date = Date()

    var hasValidAmount: Bool { (amountMinor ?? 0) > 0 }

    func level(_ field: CaptureField) -> FieldConfidenceLevel {
        FieldConfidence.level(for: confidence.score(field))
    }

    /// 高置信（金额 ≥0.9 且分类 ≥0.8）且来源允许时可直接入账，不弹确认卡。
    var canAutoCommit: Bool {
        guard hasValidAmount else { return false }
        guard source.allowsAutoCommit else { return false }
        return confidence.amount >= 0.9 && confidence.category >= 0.8
    }

    /// 确认卡默认焦点：没认出金额先落金额；否则落置信度最低的字段。
    var focusField: CaptureField {
        if !hasValidAmount { return .amount }
        let fields: [CaptureField] = [.amount, .category, .payee, .date, .account]
        return fields.min { confidence.score($0) < confidence.score($1) } ?? .amount
    }

    /// 用户手动改过的字段视为已确认。
    mutating func markEdited(_ field: CaptureField) {
        confidence.set(field, 1.0)
    }
}

protocol DraftParser {
    func parse(_ text: String) -> CaptureDraft
}

// MARK: - 草稿队列（快捷指令 / URL 冷启动兜底）

extension Notification.Name {
    /// 快捷指令 / URL / 剪贴板产出了待确认草稿
    static let captureDraftReady = Notification.Name("ledger.capture.draftReady")
    /// 有新的草稿写入（语音 / 文本一句话）等待确认卡展示
    static let captureDraftPresented = Notification.Name("ledger.capture.draftPresented")
}

enum CaptureDraftStore {
    static let storageKey = "capture.pendingDrafts"
    static let maxAge: TimeInterval = 10 * 60

    /// 草稿队列：多个入口连续产出草稿时不互相覆盖，按产出时间先进先出。
    static func save(_ draft: CaptureDraft, defaults: UserDefaults = .standard) {
        var queue = loadQueue(defaults: defaults)
        queue.append(draft)
        // 只保留相对最新草稿 10 分钟内的条目，避免队列无限增长。
        let newest = queue.map(\.createdAt).max() ?? draft.createdAt
        queue = queue.filter { newest.timeIntervalSince($0.createdAt) <= maxAge }
        guard let data = try? JSONEncoder().encode(queue) else { return }
        defaults.set(data, forKey: storageKey)
        NotificationCenter.default.post(name: .captureDraftReady, object: nil)
    }

    static func pending(defaults: UserDefaults = .standard, now: Date = Date()) -> CaptureDraft? {
        var queue = loadQueue(defaults: defaults)
        let valid = queue.filter { now.timeIntervalSince($0.createdAt) <= maxAge }
        if valid.count != queue.count {
            if let data = try? JSONEncoder().encode(valid) {
                defaults.set(data, forKey: storageKey)
            } else {
                defaults.removeObject(forKey: storageKey)
            }
        }
        return valid.min { $0.createdAt < $1.createdAt }
    }

    /// 取一次就清掉，避免重复弹确认卡；队列里还有下一条时保留给下一次消费。
    @discardableResult
    static func take(defaults: UserDefaults = .standard, now: Date = Date()) -> CaptureDraft? {
        var queue = loadQueue(defaults: defaults)
        queue = queue.filter { now.timeIntervalSince($0.createdAt) <= maxAge }
        guard let index = queue.enumerated().min(by: { $0.element.createdAt < $1.element.createdAt })?.offset else {
            defaults.removeObject(forKey: storageKey)
            return nil
        }
        let draft = queue.remove(at: index)
        if queue.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: storageKey)
        }
        return draft
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }

    private static func loadQueue(defaults: UserDefaults) -> [CaptureDraft] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        if let queue = try? JSONDecoder().decode([CaptureDraft].self, from: data) {
            return queue
        }
        // 兼容旧版单槽位格式：顺势迁移成单元素队列。
        if let single = try? JSONDecoder().decode(CaptureDraft.self, from: data) {
            return [single]
        }
        return []
    }
}

/// 意图幂等：同一句话在 60 秒滑动窗口内重复触发（Siri 重试 / 快捷指令连点）只记一笔。
enum CaptureIdempotency {
    static let storageKey = "capture.recentKeys"
    static let window: TimeInterval = 60

    static func token(source: CaptureSource, text: String, now: Date = Date()) -> String {
        _ = now
        return "\(source.rawValue)|\(text)"
    }

    /// 第一次出现返回 true；窗口内重复返回 false（按上次时间戳滑动判断，不受分钟边界影响）。
    static func shouldAccept(_ token: String, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        var recent = recentMap(defaults: defaults, now: now)
        if let stamp = recent[token], now.timeIntervalSince1970 - stamp < window {
            return false
        }
        recent[token] = now.timeIntervalSince1970
        defaults.set(recent, forKey: storageKey)
        return true
    }

    private static func recentMap(defaults: UserDefaults, now: Date) -> [String: Double] {
        let raw = defaults.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
        var result: [String: Double] = [:]
        for (key, stamp) in raw where now.timeIntervalSince1970 - stamp < window {
            result[key] = stamp
        }
        return result
    }
}