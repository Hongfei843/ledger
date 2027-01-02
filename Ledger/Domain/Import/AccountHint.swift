import Foundation

/// 从账单里的「支付方式 / 收付款方式」推出账户。
///
/// 真实账单里这一列花样很多（支付宝、微信各自的叫法）：
/// - `招商银行储蓄卡(0001)`、`建设银行储蓄卡(0004)`、`中信银行信用卡(0002)`
/// - `零钱`、`账户余额`、`余额宝`、`花呗`、`分付`
/// - `余额宝&立减 1.00`、`招商银行储蓄卡(0001)&立减`
///
/// 目标不是「猜准每一张卡」，而是**尽量别让用户手输**：
/// 能解析出「银行 + 卡种 + 尾号」就建同名储蓄卡/信用卡账户，解析不出就回落到钱包/默认账户，
/// 并把原始字符串留在 `raw` 里供界面显示「这条是从哪张卡扣的」。
struct AccountHint: Equatable {
    let raw: String
    var bankName: String?
    var cardKind: String?
    var tail: String?
    var walletName: String?
    var accountType: AccountType

    /// 建账户时用的名字：能定位到卡就用「银行 + 卡种 + (尾号)」，否则用钱包名或原名。
    var displayName: String {
        if let bankName, let tail {
            let kind = cardKind ?? "储蓄卡"
            return "\(bankName)\(kind)(\(tail))"
        }
        if let walletName { return walletName }
        return raw
    }

    /// 能否当作「独立账户」自动建立（银行/钱包才建，`/`、空串不建）。
    var isUsable: Bool {
        bankName != nil || walletName != nil
    }

    static func parse(_ raw: String) -> AccountHint? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "/", text != "-" else { return nil }

        // 「余额宝&立减 1.00」这类，取 & 前的本体
        if let amp = text.firstIndex(of: "&") {
            text = String(text[..<amp]).trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return nil }

        // 1) 钱包 / 先买后付 / 投资账户
        let wallets: [(keyword: String, name: String, type: AccountType)] = [
            ("花呗", "花呗", .bnpl),
            ("分付", "微信分付", .bnpl),
            ("余额宝", "余额宝", .investment),
            ("余利宝", "余利宝", .investment),
            ("零钱通", "微信零钱通", .investment),
            ("零钱", "微信零钱", .ewallet),
            ("账户余额", "支付宝余额", .ewallet)
        ]
        for wallet in wallets where text.contains(wallet.keyword) {
            return AccountHint(
                raw: raw,
                bankName: nil,
                cardKind: nil,
                tail: nil,
                walletName: wallet.name,
                accountType: wallet.type
            )
        }

        // 2) 银行 + 卡种 + 尾号，例如「招商银行储蓄卡(0001)」
        let pattern = #"^(.*?(?:银行|农商行|信用社|农信社))([^\d(（]*)(?:[(（](\d{2,6})[)）])?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }

        func group(_ index: Int) -> String? {
            guard index < match.numberOfRanges,
                  let r = Range(match.range(at: index), in: text) else { return nil }
            let value = String(text[r]).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }

        guard let bank = group(1) else { return nil }
        let kindText = group(2) ?? ""
        let tail = group(3)
        var kind: String?
        if kindText.contains("信用卡") {
            kind = "信用卡"
        } else if kindText.contains("储蓄卡") || kindText.contains("借记卡") || kindText.contains("工资卡") {
            kind = "储蓄卡"
        } else if kindText.isEmpty, tail == nil {
            // 「中国银行」这种只有银行名的，当作储蓄卡，尾号为空时 displayName 会是银行名
            kind = nil
        }

        return AccountHint(
            raw: raw,
            bankName: bank,
            cardKind: kind,
            tail: tail,
            walletName: nil,
            accountType: kind == "信用卡" ? .credit : .debit
        )
    }


    /// 钱包类账户的规范名：去掉平台前缀、把「账户余额」并到「余额」。
    ///
    /// 真实账单里同一张「卡」会写成「蚂蚁花呗 / 花呗」「支付宝余额 / 账户余额」，
    /// 不归一就会建出两个账户（1.0.287 用户实测就是这个现象）。
    static func canonical(_ name: String) -> String {
        var text = name.replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["蚂蚁", "微信", "支付宝"] where text.hasPrefix(prefix) && text.count > prefix.count {
            text = String(text.dropFirst(prefix.count))
        }
        if text == "账户余额" { text = "余额" }
        return text
    }

    /// 匹配用的键：与 `canonical` 同义，但忽略大小写。
    static func canonicalKey(_ name: String) -> String {
        canonical(name).lowercased()
    }
    /// 账户名归一：全角括号转半角、去空格、统一小写，用于导入时匹配已有账户。
    static func normalize(_ name: String) -> String {
        var text = name.replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.lowercased()
        return text
    }
}
