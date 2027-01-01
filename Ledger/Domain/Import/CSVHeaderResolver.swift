import Foundation

/// 通用表格两轮精确表头识别（docs39 §2.6 / docs43 DEF-15）：
/// 第一轮完全一致，第二轮包含匹配；`usedCols` 防复用，余额/额度列绝不抢金额列。
struct CSVColumnMap: Equatable {
    var date = -1
    var amount = -1
    var summary = -1
    var payee = -1
    var note = -1
    var account = -1
    var balance = -1
    var direction = -1
}

enum CSVHeaderResolver {
    /// 金额列黑名单（余额/额度/可用/积分不是交易金额）。
    static let amountBlacklist = ["余额", "额度", "可用", "积分", "限额"]

    private struct Spec {
        let exact: [String]
        let contains: [String]
    }

    /// 顺序决定包含阶段的优先级：对方户名先于账号，避免「对方账号与户名」被 account 抢走。
    private static let specs: [(key: String, spec: Spec)] = [
        ("date", Spec(exact: ["交易日期", "日期", "交易时间", "时间"], contains: ["交易日期", "交易时间", "日期"])),
        ("amount", Spec(exact: ["交易金额", "金额", "金额(元)", "发生额", "交易额"], contains: ["交易金额", "发生额", "金额"])),
        ("summary", Spec(exact: ["摘要", "交易摘要", "交易类型"], contains: ["摘要", "交易类型"])),
        ("balance", Spec(exact: ["余额", "账户余额", "交易后余额", "可用余额"], contains: ["余额"])),
        ("payee", Spec(exact: ["对方户名", "商户名称", "商户全称", "收款方", "对方", "商户"], contains: ["对方", "商户", "收款方", "户名"])),
        ("note", Spec(exact: ["备注", "附言", "商品说明", "交易地点/附言"], contains: ["附言", "备注", "商品", "交易地点"])),
        ("direction", Spec(exact: ["收/支", "收支", "借贷标志"], contains: ["收/支", "借贷标志"])),
        ("account", Spec(exact: ["卡号", "账号", "支付方式", "收/付款方式"], contains: ["卡号", "账号", "支付方式"]))
    ]

    static func resolve(_ header: [String], maxColumns: Int = 12, maxTitleLength: Int = 12) -> CSVColumnMap {
        let titles = header.prefix(maxColumns).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .filter { !$0.isWhitespace }
        }
        var map = CSVColumnMap()
        var used: Set<Int> = []

        // 第一轮：完全一致（忽略空白与大小写），最稳。
        for (key, spec) in specs {
            if let index = titles.indices.first(where: { idx in
                !used.contains(idx) && spec.exact.contains { candidate in
                    candidate.count <= maxTitleLength &&
                    candidate.caseInsensitiveCompare(titles[idx]) == .orderedSame
                }
            }) {
                assign(&map, key: key, index: index)
                used.insert(index)
            }
        }

        // 第二轮：包含匹配；金额列额外排除余额/额度黑名单，且已用列不复用。
        for (key, spec) in specs {
            guard value(of: map, key: key) < 0 else { continue }
            if let index = titles.indices.first(where: { index in
                guard !used.contains(index) else { return false }
                let title = titles[index]
                guard title.count <= maxTitleLength else { return false }
                if key == "amount", amountBlacklist.contains(where: { title.contains($0) }) { return false }
                return spec.contains.contains(where: { title.contains($0) })
            }) {
                assign(&map, key: key, index: index)
                used.insert(index)
            }
        }
        return map
    }

    private static func value(of map: CSVColumnMap, key: String) -> Int {
        switch key {
        case "date": return map.date
        case "amount": return map.amount
        case "summary": return map.summary
        case "payee": return map.payee
        case "note": return map.note
        case "account": return map.account
        case "balance": return map.balance
        case "direction": return map.direction
        default: return -1
        }
    }

    private static func assign(_ map: inout CSVColumnMap, key: String, index: Int) {
        switch key {
        case "date": map.date = index
        case "amount": map.amount = index
        case "summary": map.summary = index
        case "payee": map.payee = index
        case "note": map.note = index
        case "account": map.account = index
        case "balance": map.balance = index
        case "direction": map.direction = index
        default: break
        }
    }
}

/// App「下载模板」生成的标准导入模板 CSV 解析器（纯函数，可直接单测）。
/// 表头：`时间,收支,一级分类,金额,备注,账户,交易单号`（首格兼容带 UTF-8 BOM）。
enum StandardTemplateCSVImporter {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let headerTitles = ["时间", "收支", "一级分类", "金额", "备注", "账户", "交易单号"]

    static func makeTemplateCSV() -> String {
        let header = headerTitles.joined(separator: ",")
        // 全虚构示例：日期在 2027 年，示例单号带字母前缀与分段（不含 16–19 位连续数字，且三行互异不被去重）
        let samples = [
            "2027-01-01 12:00:00,支出,餐饮,35.50,示例午餐,示例储蓄卡,DEMO-2027-0001",
            "2027-01-02 08:30:00,支出,交通出行,8.00,示例地铁,示例储蓄卡,DEMO-2027-0002",
            "2027-01-05 10:00:00,收入,工资,8000.00,示例月薪,示例储蓄卡,DEMO-2027-0003"
        ]
        return "\u{FEFF}" + ([header] + samples).joined(separator: "\r\n") + "\r\n"
    }

    static func parse(text: String) throws -> [ImportService.ExternalBillRow] {
        var raw = text
        if raw.hasPrefix("\u{FEFF}") { raw.removeFirst() }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let headerIndex = lines.firstIndex(where: { $0.contains("时间") && $0.contains("金额") }) else {
            throw Failure(message: "找不到标准模板表头（需要包含「时间」和「金额」列）")
        }
        let headers = CookieCSVImporter.splitFields(lines[headerIndex]).map { $0.trimmingCharacters(in: .whitespaces) }
        func column(_ row: [String], _ name: String) -> String? {
            guard let idx = headers.firstIndex(of: name), idx < row.count else { return nil }
            let value = row[idx].trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }

        var result: [ImportService.ExternalBillRow] = []
        for line in lines[(headerIndex + 1)...] {
            let fields = CookieCSVImporter.splitFields(line)
            guard fields.count >= 2 else { continue }
            guard let timeText = column(fields, "时间"), let date = BankTableImporter.parseDate(timeText) else { continue }
            guard let amountText = column(fields, "金额"), let amount = Money.parse(amountText), amount != 0 else { continue }
            let direction = column(fields, "收支") ?? "支出"
            let primary = column(fields, "一级分类") ?? "其他"
            let note = column(fields, "备注")
            let account = column(fields, "账户")
            let externalId = column(fields, "交易单号")

            let isIncome = direction.contains("收入")
            let isTransfer = direction.contains("转账") || direction.contains("互转")
            result.append(ImportService.ExternalBillRow(
                occurredAt: date,
                externalId: externalId,
                amountMinor: Money.absMinor(amount),
                kind: isTransfer ? nil : (isIncome ? .income : .expense),
                categoryHint: primary,
                payee: nil,
                note: note,
                accountRaw: account,
                isTransferLike: isTransfer
            ))
        }
        return result
    }
}
