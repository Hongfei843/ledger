import Foundation

/// 银行表格导入：用户在手机银行/网银里把流水「复制」出来，粘贴进 App 就能记账。
///
/// 为什么走剪贴板而不是解析文件：建行导出的是 `.xls`（OLE2 + BIFF8），招行是 `.pdf`，
/// iOS 上要读到「能记账的表格」成本都很高；而银行 App 里长按表格复制出来的就是制表符分隔的纯文本，
/// 一行一笔、列名固定，解析成本最低，且对所有银行通用。
enum BankTableImporter {
    struct Record: Equatable {
        let occurredAt: Date
        let amountMinor: Int64
        let isIncome: Bool
        /// 摘要列（消费/缴费/还款/充值/跨行转出…）决定这笔钱算不算支出。
        let summary: String
        let payee: String
        let note: String
        let accountRaw: String
        let balanceText: String
        let externalId: String
    }

    /// 银行里「不算消费支出」的本人互转摘要关键词：账户之间搬钱或还本人信用卡/贷款。
    /// 注意：手续费是真实费用（归 `金融` 消费），结息/利息是利息收入，代扣/代缴多为生活缴费，均不属于互转。
    static let transferKeywords = [
        "还款", "充值", "提现", "转入", "转出", "汇兑", "跨行划转", "本人互转", "同名划转"
    ]

    static func isTransferSummary(_ summary: String) -> Bool {
        let text = summary.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        if text.contains("手续费") || text.contains("结息") || text.contains("利息") { return false }
        if text.contains("话费") || text.contains("流量") { return false }
        if text.contains("入账") && !text.contains("跨行") { return false }
        return transferKeywords.contains { text.contains($0) }
    }

    /// 银行流水表格 → 账单行（给「账单比对」复用）。
    /// 不是银行表格时返回 nil，交给 CSV 解析器；转账类不参与比对。
    static func billRows(from text: String) -> [BillRow]? {
        guard text.contains("\t"), text.contains("摘要") || text.contains("交易金额") else { return nil }
        let parsed = records(from: text)
        guard !parsed.isEmpty else { return nil }
        return parsed.compactMap { record in
            guard !isTransferSummary(record.summary) else { return nil }
            let subject = [record.summary, record.note].filter { !$0.isEmpty }.joined(separator: " · ")
            let refund = record.summary.contains("退货") || record.summary.contains("退款")
            return BillRow(
                occurredAt: record.occurredAt,
                amountMinor: record.amountMinor,
                isIncome: record.isIncome,
                counterparty: record.payee.isEmpty ? nil : record.payee,
                subject: subject.isEmpty ? nil : subject,
                externalId: record.externalId,
                rawLine: "\(record.summary) \(Money.formatPlain(record.amountMinor))",
                isRefund: refund
            )
        }
    }

    static func records(from text: String) -> [Record] {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }
        guard lines.count >= 2 else { return [] }
        guard let headerIndex = lines.firstIndex(where: { isHeader($0) }) else { return [] }
        let header = fields(in: lines[headerIndex])
        let columns = CSVHeaderResolver.resolve(header)
        guard columns.date >= 0, columns.amount >= 0 else { return [] }

        let preambleAccount = ownAccountHint(fromPreambleRows: Array(lines.prefix(headerIndex)).map { [$0] })
        var result: [Record] = []
        for line in lines[(headerIndex + 1)...] {
            let values = fields(in: line)
            if values.count <= columns.amount { continue }
            guard let date = parseDate(values[columns.date]) else { continue }
            guard let amountMinor = parseAmount(values[columns.amount]) else { continue }
            let summary = columns.summary >= 0 ? value(values, columns.summary) : ""
            let rawPayee = columns.payee >= 0 ? value(values, columns.payee) : ""
            let payee = cleanCounterpartyPayee(rawPayee)
            let note = columns.note >= 0 ? value(values, columns.note) : ""
            let rawAccount = columns.account >= 0 ? value(values, columns.account) : ""
            let account = rawAccount.isEmpty ? preambleAccount : rawAccount
            let balance = columns.balance >= 0 ? value(values, columns.balance) : ""
            let key = [formatted(date), String(amountMinor), balance, summary, payee, note].joined(separator: "|")
            result.append(Record(
                occurredAt: date,
                amountMinor: amountMinor,
                isIncome: amountMinor > 0 || (columns.direction >= 0 && value(values, columns.direction).contains("收")),
                summary: summary,
                payee: payee,
                note: note,
                accountRaw: account,
                balanceText: balance,
                externalId: "bank-" + hash(key)
            ))
        }
        return result.sorted { $0.occurredAt < $1.occurredAt }
    }

    /// 从二维网格解析建行 `.xls` 表格（由 `BIFF8XLSReader.rows(data:)` 读出的 `[[String]]`）。
    ///
    /// - 保持表头之后原始文件行序（绝不按日期非稳定排序，保证余额逐行连续勾稽）；
    /// - 本行 `accountRaw` 取自表头之前 `卡号/账号` 行的**本行卡尾后 4 位**（绝不拿 `对方账号与户名` 建本行账户）；
    /// - `payee` 取 `对方账号与户名` 按 `/` 切开后的**户名段**；
    /// - `Record.amountMinor` 保留银行原始带符号值（负=支出、正=收入），写库由 `ImportService` 统一取 `abs` 配 `kind`。
    static func records(grid: [[String]]) -> [Record] {
        guard !grid.isEmpty else { return [] }
        guard let headerIndex = grid.firstIndex(where: { row in
            let joined = row.joined(separator: "|")
            return (joined.contains("交易日期") || joined.contains("日期") || joined.contains("交易时间"))
                && (joined.contains("交易金额") || joined.contains("金额") || joined.contains("发生额"))
                && joined.contains("摘要")
        }) else {
            return []
        }
        let header = grid[headerIndex].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let columns = CSVHeaderResolver.resolve(header)
        guard columns.date >= 0, columns.amount >= 0 else { return [] }

        let preambleAccount = ownAccountHint(fromPreambleRows: Array(grid.prefix(headerIndex)))
        var result: [Record] = []
        for row in grid[(headerIndex + 1)...] {
            let values = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard values.count > columns.amount else { continue }
            guard let date = parseDate(values[columns.date]) else { continue }
            guard let amountMinor = parseAmount(values[columns.amount]) else { continue }
            let summary = columns.summary >= 0 ? value(values, columns.summary) : ""
            let rawPayee = columns.payee >= 0 ? value(values, columns.payee) : ""
            let payee = cleanCounterpartyPayee(rawPayee)
            let note = columns.note >= 0 ? value(values, columns.note) : ""
            let fallbackAccount = columns.account >= 0 ? value(values, columns.account) : ""
            let account = preambleAccount.isEmpty ? fallbackAccount : preambleAccount
            let balance = columns.balance >= 0 ? value(values, columns.balance) : ""
            let key = [formatted(date), String(amountMinor), balance, summary, payee, note].joined(separator: "|")
            result.append(Record(
                occurredAt: date,
                amountMinor: amountMinor,
                isIncome: amountMinor > 0 || (columns.direction >= 0 && value(values, columns.direction).contains("收")),
                summary: summary,
                payee: payee,
                note: note,
                accountRaw: account,
                balanceText: balance,
                externalId: "bank-" + hash(key)
            ))
        }
        return result
    }

    /// 从表头前的说明区找本行卡号尾号（如 `卡号/账号：6227...`），只保留纯数字后 4 位拼成账户提示。
    private static func ownAccountHint(fromPreambleRows rows: [[String]]) -> String {
        var detectedBank: String? = nil
        for row in rows {
            for cell in row where cell.contains("银行") {
                if cell.contains("建设银行") { detectedBank = "中国建设银行" }
                else if cell.contains("招商银行") { detectedBank = "招商银行" }
            }
        }
        for row in rows {
            for (index, cell) in row.enumerated() {
                let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.contains("卡号") || trimmed.contains("账号") else { continue }
                var sourceText: String = ""
                if let colon = trimmed.range(of: "：") ?? trimmed.range(of: ":") {
                    sourceText = String(trimmed[colon.upperBound...])
                }
                if sourceText.filter({ $0.isNumber }).count < 4 {
                    // 「卡号/账号」标签单独一格时，取同一行后面第一个含 ≥4 位数字的格
                    for nextCell in row.dropFirst(index + 1) {
                        if nextCell.filter({ $0.isNumber }).count >= 4 {
                            sourceText = nextCell
                            break
                        }
                    }
                }
                let digits = sourceText.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map { Character($0) }
                guard digits.count >= 4 else { continue }
                let tail = String(digits.suffix(4))
                // AccountHint.parse 从圆括号内数字提取 tail，这里格式化为「银行储蓄卡(尾号)」，绝不含全号
                return "\(detectedBank ?? "银行")储蓄卡(\(tail))"
            }
        }
        return detectedBank.map { "\($0)储蓄卡" } ?? ""
    }

    /// 「对方账号与户名」清理：有 `/` 取户名段；纯数字、纯星号或占位符段清空；连续 `*` 收敛。
    static func cleanCounterpartyPayee(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return "" }
        let candidate: String
        if trimmed.contains("/") {
            let parts = trimmed.components(separatedBy: "/")
            candidate = parts.count >= 2 ? parts.dropFirst().joined(separator: "/") : parts[0]
        } else {
            candidate = trimmed
        }
        var cleaned = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.contains("**") {
            cleaned = cleaned.replacingOccurrences(of: "**", with: "*")
        }
        let stripped = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " *·"))
        if stripped.isEmpty { return "" }
        if stripped.allSatisfy({ $0.isNumber }) { return "" }
        if BillText.isPlaceholder(cleaned) { return "" }
        return cleaned
    }

    // MARK: 列识别（统一由 CSVHeaderResolver 两轮精确表头处理）

    private static func isHeader(_ line: String) -> Bool {
        let text = line.replacingOccurrences(of: "\t", with: "|")
        let hasDate = text.contains("日期") || text.contains("时间")
        let hasAmount = text.contains("金额") || text.contains("发生额")
        return hasDate && hasAmount && line.contains("\t")
    }

    private static func fields(in line: String) -> [String] {
        let separators: [Character] = ["\t"]
        if line.contains("\t") {
            return line.split(separator: "\t", omittingEmptySubsequences: false).map { String($0) }
        }
        // 有些 App 复制出来是多个空格对齐，退一步按两个以上空格切。
        return line.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func value(_ values: [String], _ index: Int) -> String {
        guard index >= 0, index < values.count else { return "" }
        return values[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 解析

    private static let dateFormats = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
        "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd",
        "yyyyMMdd HH:mm:ss", "yyyyMMdd", "MM/dd/yyyy", "yyyy年MM月dd日"
    ]

    static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func parseAmount(_ raw: String) -> Int64? {
        let text = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let negative = text.hasPrefix("-") || text.hasPrefix("−")
        let digits = text.replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "−", with: "")
        guard let value = Money.parse(digits) else { return nil }
        return negative ? -value : value
    }

    private static let outputFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func formatted(_ date: Date) -> String { outputFormatter.string(from: date) }

    private static func hash(_ text: String) -> String {
        // FNV-1a：只为稳定去重键，不需要加密强度，也就不必引入 CryptoKit。
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01B3
        }
        return String(value, radix: 16)
    }
}
