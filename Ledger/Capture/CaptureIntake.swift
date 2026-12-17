import Foundation

// MARK: - 记录上次使用的账户 / 分类（免确认时的默认值）

enum CaptureDefaults {
    static let lastAccountKey = "capture.lastAccountId"
    static let lastCategoryKey = "capture.lastCategoryId"

    static var lastAccountId: UUID? {
        get { UserDefaults.standard.string(forKey: lastAccountKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue { UserDefaults.standard.set(newValue.uuidString, forKey: lastAccountKey) }
            else { UserDefaults.standard.removeObject(forKey: lastAccountKey) }
        }
    }

    static var lastCategoryId: UUID? {
        get { UserDefaults.standard.string(forKey: lastCategoryKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue { UserDefaults.standard.set(newValue.uuidString, forKey: lastCategoryKey) }
            else { UserDefaults.standard.removeObject(forKey: lastCategoryKey) }
        }
    }
}

// MARK: - 免确认入账回执（回到 App 后展示 5 秒撤销条）

struct AutoCommitReceipt: Codable, Equatable {
    var txnId: UUID
    var message: String
    var createdAt: Date
}

extension CaptureDraftStore {
    static let autoCommitKey = "capture.lastAutoCommit"

    static func saveAutoCommit(_ receipt: AutoCommitReceipt, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(receipt) else { return }
        defaults.set(data, forKey: autoCommitKey)
    }

    /// 30 秒内有效；取一次即清。
    static func takeAutoCommit(defaults: UserDefaults = .standard, now: Date = Date()) -> AutoCommitReceipt? {
        guard let data = defaults.data(forKey: autoCommitKey),
              let receipt = try? JSONDecoder().decode(AutoCommitReceipt.self, from: data) else { return nil }
        defaults.removeObject(forKey: autoCommitKey)
        guard now.timeIntervalSince(receipt.createdAt) <= 30 else { return nil }
        return receipt
    }
}

// MARK: - 结构化字段 → CaptureDraft（快捷指令 / URL 共用）

/// 用户显式给出的字段（金额 / 分类 / 日期 / 备注 / 商家 / 类型）与一句话文本合并成草稿。
struct CaptureForm {
    var sentence: String? = nil
    var amountYuan: Double? = nil
    var categoryName: String? = nil
    var date: Date? = nil
    var dateString: String? = nil
    var note: String? = nil
    var payee: String? = nil
    var isIncome: Bool? = nil
    var sourceText: String? = nil

    var composedText: String {
        var parts: [String] = []
        if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
            parts.append(sentence)
        }
        if let amountYuan, amountYuan > 0 {
            let text = amountYuan == amountYuan.rounded() ? String(format: "%.0f", amountYuan) : String(format: "%.2f", amountYuan)
            if let sentence = sentence, sentence.contains(text) {
                // 一句话里已经带了金额
            } else {
                parts.append("\(text)元")
            }
        }
        if let payee = payee?.trimmingCharacters(in: .whitespacesAndNewlines), !payee.isEmpty,
           !(sentence ?? "").contains(payee) {
            parts.append(payee)
        }
        if let categoryName = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines), !categoryName.isEmpty,
           !(sentence ?? "").contains(categoryName) {
            parts.append(categoryName)
        }
        if let dateString, !dateString.isEmpty, !(sentence ?? "").contains(dateString) {
            parts.append(dateString)
        }
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            parts.append("备注：\(note)")
        }
        return parts.joined(separator: " ")
    }

    func makeDraft(catalog: CaptureCatalog, source: CaptureSource, now: Date = Date()) -> CaptureDraft {
        var draft = TextDraftParser(catalog: catalog, source: source, now: now).parse(composedText)
        draft.source = source

        if let amountYuan, amountYuan > 0 {
            draft.amountMinor = Int64((amountYuan * 100).rounded())
            draft.confidence.amount = 1.0
            draft.warnings.removeAll { $0.contains("没听出金额") || $0.contains("听到多个金额") }
        }
        if let date = date {
            draft.occurredAt = date
            draft.confidence.date = 1.0
        }
        if let isIncome {
            let type: TxnType = isIncome ? .income : .expense
            draft.type = type
            if let existing = draft.categoryId,
               let ref = catalog.category(id: existing),
               ref.kind != (isIncome ? .income : .expense) {
                draft.categoryId = nil
                draft.confidence.category = 0
            }
        }
        if let payee = payee?.trimmingCharacters(in: .whitespacesAndNewlines), !payee.isEmpty {
            draft.payee = payee
            draft.confidence.payee = 1.0
        }
        if let categoryName = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines), !categoryName.isEmpty {
            let kind: CategoryKind = draft.type == .income ? .income : .expense
            if let ref = catalog.category(named: categoryName, kind: kind) {
                draft.categoryId = ref.id
                draft.confidence.category = 1.0
            }
        }
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            draft.note = note
        }
        return draft
    }
}

// MARK: - ledger://add 链接

/// `ledger://add?sentence=午饭32&amount=32&category=餐饮&date=2026-12-17&note=...&type=expense&id=abc`
enum CaptureURLParser {
    static func handle(
        _ url: URL,
        catalog: CaptureCatalog,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> CaptureDraft? {
        guard url.scheme?.lowercased() == "ledger" else { return nil }
        let host = (url.host ?? "").lowercased()
        guard host == "add" || url.path.lowercased().hasPrefix("/add") else { return nil }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var params: [String: String] = [:]
        for item in items {
            if let value = item.value, !value.isEmpty {
                params[item.name.lowercased()] = value.removingPercentEncoding ?? value
            }
        }

        let sentence = params["sentence"] ?? params["text"] ?? params["q"]
        let amount = params["amount"].flatMap { Double($0.replacingOccurrences(of: ",", with: "")) }
        let typeRaw = (params["type"] ?? params["kind"] ?? "").lowercased()
        let isIncome: Bool? = typeRaw == "income" || typeRaw == "收入" ? true
            : (typeRaw == "expense" || typeRaw == "支出" ? false : nil)
        let dateString = params["date"]
        let form = CaptureForm(
            sentence: sentence,
            amountYuan: amount,
            categoryName: params["category"],
            date: nil,
            dateString: dateString,
            note: params["note"] ?? params["memo"],
            payee: params["payee"] ?? params["merchant"],
            isIncome: isIncome,
            sourceText: params["id"] ?? params["sourceid"]
        )

        // 幂等键：优先外部 id；没有就用「链接内容 + 分钟桶」
        let idPart = form.sourceText ?? url.absoluteString
        let token = CaptureIdempotency.token(source: .url, text: idPart, now: now)
        guard CaptureIdempotency.shouldAccept(token, defaults: defaults, now: now) else { return nil }

        var draft = form.makeDraft(catalog: catalog, source: .url, now: now)
        draft.rawText = url.absoluteString
        return draft
    }
}