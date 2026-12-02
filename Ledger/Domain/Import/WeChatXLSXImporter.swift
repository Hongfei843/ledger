import Foundation

/// 微信支付账单（XLSX 导出）解析器。
///
/// 真实文件（2026-11 实测）：
/// - 是 XLSX：`xl/worksheets/sheet1.xml` + `xl/sharedStrings.xml`，用零依赖的 `XLSXReader` 读；
/// - 前 17 行是说明与统计（收入 / 支出 / 中性交易的笔数与金额），表头在第 18 行；
/// - 表头：交易时间 / 交易类型 / 交易对方 / 商品 / 收/支 / 金额(元) / 支付方式 / 当前状态 / 交易单号 / 商户单号 / 备注；
/// - `收/支` 有三种：`支出`、`收入`、`/`（转账、提现等中性交易，不算消费）；
/// - `当前状态` 常见 `支付成功`、`已全额退款`、`对方已收钱`；
/// - `支付方式` 形如 `中信银行信用卡(5173)`、`零钱`、`分付`，交给 `AccountHint` 反推账户。
enum WeChatXLSXImporter {
    enum Direction: String {
        case expense
        case income
        case neutral
    }

    struct Record: Equatable {
        let occurredAt: Date
        let tradeType: String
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
        case notWeChatFile
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notWeChatFile: return "这不是微信导出的账单（找不到「交易时间 / 交易单号」表头）"
            case .unreadable: return "账单文件读不出来（不是有效的 XLSX）"
            }
        }
    }

    private static let dateFormats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/M/d HH:mm:ss"]

    static func parse(data: Data) throws -> [Record] {
        let grid: [[String]]
        do {
            grid = try XLSXReader.rows(data: data)
        } catch {
            throw ParseError.unreadable
        }
        return try parse(grid: grid)
    }

    static func parse(grid: [[String]]) throws -> [Record] {
        guard let headerIndex = grid.firstIndex(where: { row in
            row.contains("交易时间") && row.contains("交易单号")
        }) else {
            throw ParseError.notWeChatFile
        }

        let header = grid[headerIndex].map { $0.trimmingCharacters(in: .whitespaces) }
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }

        guard let timeColumn = column("交易时间"),
              let amountColumn = column("金额(元)"),
              let directionColumn = column("收/支") else {
            throw ParseError.notWeChatFile
        }
        let typeColumn = column("交易类型")
        let counterpartyColumn = column("交易对方")
        let productColumn = column("商品")
        let accountColumn = column("支付方式")
        let statusColumn = column("当前状态")
        let orderColumn = column("交易单号")
        let merchantColumn = column("商户单号")
        let noteColumn = column("备注")

        var records: [Record] = []
        for row in grid[(headerIndex + 1)...] {
            func field(_ index: Int?) -> String {
                guard let index, index < row.count else { return "" }
                return row[index].trimmingCharacters(in: .whitespaces)
            }
            guard let occurredAt = parseDate(field(timeColumn)) else { continue }
            guard let amountMinor = Money.parse(field(amountColumn)), amountMinor != 0 else { continue }

            let externalId = field(orderColumn)
            guard !externalId.isEmpty else { continue }

            records.append(
                Record(
                    occurredAt: occurredAt,
                    tradeType: field(typeColumn),
                    counterparty: field(counterpartyColumn),
                    product: field(productColumn),
                    direction: parseDirection(field(directionColumn)),
                    amountMinor: abs(amountMinor),
                    accountRaw: field(accountColumn),
                    status: field(statusColumn),
                    externalId: externalId,
                    merchantId: field(merchantColumn),
                    note: field(noteColumn)
                )
            )
        }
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
        // 微信导出的「交易时间」是 Excel 序列日期（46266.88…），不是字符串日期。
        // 1899-12-30 是 Excel 的零日；按上海时区的墙上时间还原。
        if let serial = Double(text), serial > 20_000 {
            let days = floor(serial)
            let fraction = serial - days
            var components = DateComponents()
            components.year = 1899
            components.month = 12
            components.day = 30
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
            if let base = calendar.date(from: components) {
                let seconds = days * 86_400 + (fraction * 86_400).rounded()
                return base.addingTimeInterval(seconds)
            }
        }
        return nil
    }

    private static func parseDirection(_ raw: String) -> Direction {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.contains("收入") { return .income }
        if text == "/" || text.isEmpty || text.contains("不计") { return .neutral }
        return .expense
    }
}
