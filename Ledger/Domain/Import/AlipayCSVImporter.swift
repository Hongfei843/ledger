import Foundation

/// 支付宝账单 CSV（「交易明细」导出）解析器。
///
/// 真实文件（2026-11 实测）：
/// - 编码是 **GB18030**（不是 UTF-8），`ImportTextDecoder` 已覆盖；
/// - 前 7 行是「支付宝（中国）网络技术有限公司」等说明块，第 8 行才是表头；
/// - 表头：交易时间 / 交易分类 / 交易对方 / 对方账号 / 商品说明 / 收/支 / 金额 / 收/付款方式 / 交易状态 / 交易订单号 / 商家订单号 / 备注；
/// - `收/支` 有三种值：`支出`、`收入`、`不计收支`（转账、还款、余额宝申购等，不能算消费）；
/// - 金额形如 `¥12.00`，`Money.parse` 会剥掉货币符号；
/// - `收/付款方式` 形如 `招商银行储蓄卡(4163)`，可交给 `AccountHint` 反推账户。
enum AlipayCSVImporter {
    enum Direction: String {
        case expense
        case income
        case neutral
    }

    struct Record: Equatable {
        let occurredAt: Date
        let category: String
        let counterparty: String
        let product: String
        let direction: Direction
        let amountMinor: Int64
        let accountRaw: String
        let status: String
        let externalId: String
        let merchantId: String
        let note: String
    }

    enum ParseError: LocalizedError, Equatable {
        case notAlipayFile
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notAlipayFile: return "这不是支付宝导出的交易明细（找不到「交易时间 / 交易对方」表头）"
            case .unreadable: return "账单文件不是有效的支付宝 CSV（编码或格式不对）"
            }
        }
    }

    private static let headerKeywords = ["交易时间", "交易对方"]
    private static let dateFormats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"]

    /// 从原始字节解析（自动处理 GB18030 / UTF-8 / 带 BOM）。
    static func parse(data: Data) throws -> [Record] {
        guard let text = ImportTextDecoder.decode(data) else { throw ParseError.unreadable }
        return try parse(text: text)
    }

    static func parse(text: String) throws -> [Record] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let headerIndex = lines.firstIndex(where: { line in
            headerKeywords.allSatisfy { line.contains($0) }
        }) else {
            throw ParseError.notAlipayFile
        }

        let header = CookieCSVImporter.splitFields(lines[headerIndex])
        func column(_ name: String) -> Int? {
            header.firstIndex { $0.trimmingCharacters(in: .whitespaces) == name }
        }

        guard let timeColumn = column("交易时间"),
              let amountColumn = column("金额"),
              let directionColumn = column("收/支") else {
            throw ParseError.notAlipayFile
        }
        let categoryColumn = column("交易分类")
        let counterpartyColumn = column("交易对方")
        let productColumn = column("商品说明")
        let accountColumn = column("收/付款方式")
        let statusColumn = column("交易状态")
        let orderColumn = column("交易订单号")
        let merchantColumn = column("商家订单号")
        let noteColumn = column("备注")

        var records: [Record] = []
        records.reserveCapacity(max(0, lines.count - headerIndex - 1))

        for line in lines[(headerIndex + 1)...] {
            let fields = CookieCSVImporter.splitFields(line)
            guard fields.count > max(timeColumn, max(amountColumn, directionColumn)) else { continue }
            guard let occurredAt = parseDate(fields[timeColumn]) else { continue }
            guard let amountMinor = Money.parse(fields[amountColumn]), amountMinor != 0 else { continue }

            let direction = parseDirection(fields[directionColumn])
            func field(_ index: Int?) -> String {
                guard let index, index < fields.count else { return "" }
                return fields[index].trimmingCharacters(in: .whitespaces)
            }

            let externalId = field(orderColumn)
            guard !externalId.isEmpty else { continue }

            records.append(
                Record(
                    occurredAt: occurredAt,
                    category: field(categoryColumn),
                    counterparty: field(counterpartyColumn),
                    product: field(productColumn),
                    direction: direction,
                    amountMinor: abs(amountMinor),
                    accountRaw: field(accountColumn),
                    status: field(statusColumn),
                    externalId: externalId,
                    merchantId: field(merchantColumn),
                    note: field(noteColumn)
                )
            )
        }

        // 账单是倒序（最新在前），按时间正序排，导入后明细页的顺序才正常。
        return records.sorted { $0.occurredAt < $1.occurredAt }
    }

    private static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    private static func parseDirection(_ raw: String) -> Direction {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.contains("收入") { return .income }
        if text.contains("不计") { return .neutral }
        return .expense
    }
}
