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

    /// 银行里「不算支出」的摘要关键词：这些是账户之间搬钱或还负债。
    static let transferKeywords = [
        "还款", "充值", "提现", "转入", "转出", "汇兑", "结息", "利息", "手续费",
        "跨行", "银联入账", "支付机构", "代扣", "代缴"
    ]

    static func isTransferSummary(_ summary: String) -> Bool {
        let text = summary.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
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
        let columns = ColumnMap(header: header)
        guard columns.date >= 0, columns.amount >= 0 else { return [] }

        var result: [Record] = []
        for line in lines[(headerIndex + 1)...] {
            let values = fields(in: line)
            if values.count <= columns.amount { continue }
            guard let date = parseDate(values[columns.date]) else { continue }
            guard let amountMinor = parseAmount(values[columns.amount]) else { continue }
            let summary = columns.summary >= 0 ? value(values, columns.summary) : ""
            let payee = columns.payee >= 0 ? value(values, columns.payee) : ""
            let note = columns.note >= 0 ? value(values, columns.note) : ""
            let account = columns.account >= 0 ? value(values, columns.account) : ""
            let balance = columns.balance >= 0 ? value(values, columns.balance) : ""
            let key = [formatted(date), String(amountMinor), summary, payee, note].joined(separator: "|")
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

    // MARK: 列识别

    private struct ColumnMap {
        var date = -1
        var amount = -1
        var summary = -1
        var payee = -1
        var note = -1
        var account = -1
        var balance = -1
        var direction = -1

        init(header: [String]) {
            for (index, title) in header.enumerated() {
                let text = title.trimmingCharacters(in: .whitespaces)
                if date < 0, text.contains("交易日期") || text == "日期" || text.contains("交易时间") || text == "时间" {
                    date = index
                } else if summary < 0, text == "摘要" || text.contains("摘要") {
                    summary = index
                } else if amount < 0, text.contains("交易金额") || text == "金额" || text.contains("金额(元)") || text == "发生额" {
                    amount = index
                } else if balance < 0, text.contains("账户余额") || text == "余额" || text.contains("交易后余额") {
                    balance = index
                } else if note < 0, text.contains("交易地点") || text.contains("附言") || text.contains("备注") || text.contains("商品") {
                    note = index
                } else if payee < 0, text.contains("对方") || text.contains("商户") || text.contains("户名") {
                    payee = index
                } else if account < 0, text.contains("卡号") || text.contains("账号") || text.contains("支付方式") || text.contains("收/付款方式") {
                    account = index
                } else if direction < 0, text == "收/支" || text == "收支" || text.contains("借贷标志") {
                    direction = index
                }
            }
            // 金额列既要能取到值，也要知道正负号；有的银行把收/支拆成一列「借贷标志」。
        }
    }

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
