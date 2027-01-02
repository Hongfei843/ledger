import Foundation

enum StatsCaliber: String, CaseIterable, Identifiable {
    case cashFlow
    case personal
    case advance

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cashFlow: return "现金流"
        case .personal: return "个人消费"
        case .advance: return "垫付"
        }
    }
}

struct StatsSummary {
    let incomeMinor: Int64
    let expenseMinor: Int64
    let pendingMinor: Int64

    var balanceMinor: Int64 { incomeMinor - expenseMinor }

    var savingRate: Double {
        guard incomeMinor > 0 else { return 0 }
        return Double(balanceMinor) / Double(incomeMinor)
    }
}

/// 三个口径的同期汇总。
/// 统计页一帧里要用到「个人消费」和「现金流」两份，洞察里还要再要一份「现金流」；
/// 分开调三次 `summary(_:caliber:)` 会把同一批流水扫三遍（1 万笔 debug 下就是三次完整遍历 + 三次建索引）。
struct StatsSummaries {
    let personal: StatsSummary
    let cashFlow: StatsSummary
    let advance: StatsSummary

    subscript(caliber: StatsCaliber) -> StatsSummary {
        switch caliber {
        case .personal: return personal
        case .cashFlow: return cashFlow
        case .advance: return advance
        }
    }
}

struct CategorySlice: Identifiable {
    let id: UUID
    let name: String
    let emoji: String
    let colorHex: String
    let amountMinor: Int64
    let count: Int
}

/// 环形图点选：把「落在环上的累计金额」换算成分类下标。
/// 抽成纯函数是为了能单测——不然这段逻辑只能靠肉眼看图。
enum StatsChartMath {
    /// 环上点按：把屏幕坐标换算成「12 点为 0、顺时针」的角度（0..<2π）。
    static func clockwiseAngle(dx: Double, dy: Double) -> Double {
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return angle
    }

    /// 按顺时针角度找扇区下标：`values` 顺序与图上扇区一致。
    static func sliceIndex(atClockwise angle: Double, values: [Int64]) -> Int? {
        let total = values.reduce(0.0) { $0 + Double(max($1, 0)) }
        guard total > 0, angle >= 0, angle < 2 * .pi else { return nil }
        let target = angle / (2 * .pi) * total
        var running = 0.0
        for (index, value) in values.enumerated() {
            running += Double(max(value, 0))
            if target < running { return index }
        }
        return values.count - 1
    }
    /// - Parameters:
    ///   - angle: Chart 的 `chartAngleSelection` 给出的累计值（与 `.value("金额", …)` 同单位）
    ///   - values: 各分类的金额，顺序与图上扇区一致
    static func sliceIndex(at angle: Double?, values: [Int64]) -> Int? {
        guard let angle, !values.isEmpty, angle > 0 else { return nil }
        var running: Double = 0
        for (index, value) in values.enumerated() {
            running += Double(max(value, 0))
            if angle <= running { return index }
        }
        return values.count - 1
    }
}

struct MonthBucket: Identifiable {
    let id: String
    let monthStart: Date
    let incomeMinor: Int64
    let expenseMinor: Int64
}

/// 分类构成 + 与主卡净支出的差额。
/// 不变式：`slices` 合计 + `refundOffsetMinor` == 当期净支出（`StatsSummary.expenseMinor`）。
struct CategoryBreakdown {
    let slices: [CategorySlice]
    /// 负数表示有退款已冲减主卡、但冲减后该分类为负，无法落到具体分类上。
    /// 正数表示有支出因分类缺失未能归入（正常应为 0）。
    let refundOffsetMinor: Int64

    var sliceTotalMinor: Int64 { slices.reduce(Int64(0)) { $0 + $1.amountMinor } }
}

/// 统计引擎：所有口径由同一个入口按参数切换，不写多套查询。
enum StatsEngine {
    /// 某个自然年的区间：1 月 1 日 00:00 到次年 1 月 1 日 00:00。
    /// 抽到引擎里是为了能单测——闰年、跨年边界这类错，界面上只表现为「数字差一点」。
    static func yearInterval(_ year: Int, calendar: Calendar = AppCalendar.gregorian) -> DateInterval {
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date()
        let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? start
        return DateInterval(start: start, end: end)
    }

    /// 日均支出：本期支出 ÷ 已经过去的天数。
    /// 过去的月份按整月天数算；未来月份按 1 天算（避免除零）。
    static func dailyAverage(
        expenseMinor: Int64,
        monthStart: Date,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> Double {
        guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            return Double(expenseMinor)
        }
        let end = min(now, monthEnd)
        let days = calendar.dateComponents([.day], from: monthStart, to: end).day ?? 0
        return Double(expenseMinor) / Double(max(days, 1))
    }

    /// 未分类聚合用的稳定 id，保证视图 diff 稳定
    static let uncategorizedId = UUID(uuidString: "00000000-0000-0000-0000-0000000F0F0F") ?? UUID()

    static func openClaimIds(claims: [Claim]) -> Set<UUID> {
        var result: Set<UUID> = []
        for claim in claims where claim.deletedAt == nil {
            if claim.status == .draft || claim.status == .submitted {
                result.insert(claim.id)
            }
        }
        return result
    }

    static func includesExpense(
        _ txn: Txn,
        caliber: StatsCaliber,
        openClaims: Set<UUID>,
        claimsById: [UUID: Claim] = [:]
    ) -> Bool {
        guard txn.type == .expense else { return false }
        // 报销到账时补记的差额是个人消费，不是新的现金支出，也不是新的垫付。
        if txn.source == .reimbursement { return caliber == .personal }
        switch caliber {
        case .cashFlow:
            return true
        case .personal:
            guard txn.isReimbursable, let claimId = txn.claimId else { return true }
            // 待报销与已到账的原始垫付都不算个人消费；报不掉而关闭的才重新计入。
            if openClaims.contains(claimId) || claimsById[claimId]?.status == .reimbursed {
                return false
            }
            return true
        case .advance:
            return txn.isReimbursable
        }
    }

    /// 以 id 建索引，供退款反查原支出。
    /// 之前用 `allTxns.first(where:)` 线性查找，退款多时是「退款数 × 流水数」的二次开销
    /// （1 万笔、5% 退款实测会多花几十毫秒，且随数据量平方增长）。
    static func indexById(_ txns: [Txn]) -> [UUID: Txn] {
        var result: [UUID: Txn] = [:]
        result.reserveCapacity(txns.count)
        for txn in txns { result[txn.id] = txn }
        return result
    }

    /// 只有原支出本身计入当前口径时，退款才应冲减该口径。
    static func includesRefund(
        _ txn: Txn,
        caliber: StatsCaliber,
        txnsById: [UUID: Txn],
        openClaims: Set<UUID>,
        claimsById: [UUID: Claim] = [:]
    ) -> Bool {
        guard RefundService.isRefund(txn), let originalId = txn.refundOfTxnId else { return false }
        guard let original = txnsById[originalId], original.deletedAt == nil else { return false }
        return includesExpense(original, caliber: caliber, openClaims: openClaims, claimsById: claimsById)
    }

    static func includesIncome(_ txn: Txn, caliber: StatsCaliber) -> Bool {
        // 退款不算收入：它是原支出的冲减
        guard txn.type == .income, !RefundService.isRefund(txn) else { return false }
        switch caliber {
        case .cashFlow:
            return true
        case .personal:
            // 报销到账不是个人收入
            return txn.claimId == nil
        case .advance:
            return txn.claimId != nil
        }
    }

    /// 一次遍历同时算出三个口径。
    /// 口径规则必须与 `summary(_:caliber:)` 完全一致——测试 `testSummariesMatchSingleCaliberSummary`
    /// 会在 1 万笔素材上逐项比对两套实现的收入/支出/待报销，任何口径漂移都会当场失败。
    static func summaries(
        range: DateInterval,
        txns: [Txn],
        claims: [Claim]
    ) -> StatsSummaries {
        let open = openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let txnsById = indexById(txns)

        var personal = Partial()
        var cashFlow = Partial()
        var advance = Partial()
        var pending: Int64 = 0

        for txn in txns where txn.deletedAt == nil && range.contains(txn.occurredAt) {
            let amount = txn.amountMinor
            let isRefund = RefundService.isRefund(txn)

            // 收入：退款不算收入，它是原支出的冲减。
            if txn.type == .income, !isRefund {
                cashFlow.income += amount
                if txn.claimId == nil {
                    personal.income += amount
                } else {
                    advance.income += amount
                }
            }

            // 支出：复用同一个判定函数，避免三份实现各自漂移。
            if includesExpense(txn, caliber: .cashFlow, openClaims: open, claimsById: claimsById) {
                cashFlow.expense += amount
            }
            if includesExpense(txn, caliber: .personal, openClaims: open, claimsById: claimsById) {
                personal.expense += amount
            }
            if includesExpense(txn, caliber: .advance, openClaims: open, claimsById: claimsById) {
                advance.expense += amount
            }

            if txn.type == .expense, txn.isReimbursable,
               let claimId = txn.claimId, open.contains(claimId) {
                pending += amount
            }

            guard isRefund, let originalId = txn.refundOfTxnId,
                  let original = txnsById[originalId], original.deletedAt == nil else { continue }

            if includesExpense(original, caliber: .cashFlow, openClaims: open, claimsById: claimsById) {
                cashFlow.refunded += amount
            }
            if includesExpense(original, caliber: .personal, openClaims: open, claimsById: claimsById) {
                personal.refunded += amount
            }
            if includesExpense(original, caliber: .advance, openClaims: open, claimsById: claimsById) {
                advance.refunded += amount
            }
            // 待报销只看当期已发生的退款，与单口径实现同一条注释里的规则。
            if range.contains(original.occurredAt), original.isReimbursable,
               let claimId = original.claimId, open.contains(claimId) {
                pending -= amount
            }
        }

        let pendingMinor = max(0, pending)
        return StatsSummaries(
            personal: personal.summary(pendingMinor: pendingMinor),
            cashFlow: cashFlow.summary(pendingMinor: pendingMinor),
            advance: advance.summary(pendingMinor: pendingMinor)
        )
    }

    /// 单口径累加器，只给 `summaries(_:txns:claims:)` 用。
    private struct Partial {
        var income: Int64 = 0
        var expense: Int64 = 0
        var refunded: Int64 = 0

        func summary(pendingMinor: Int64) -> StatsSummary {
            StatsSummary(
                incomeMinor: income,
                expenseMinor: RefundService.netExpense(expenseMinor: expense, refundMinor: refunded),
                pendingMinor: pendingMinor
            )
        }
    }

    static func summary(
        range: DateInterval,
        caliber: StatsCaliber,
        txns: [Txn],
        claims: [Claim]
    ) -> StatsSummary {
        let open = openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let txnsById = indexById(txns)
        let scoped = txns.filter { $0.deletedAt == nil && range.contains($0.occurredAt) }
        return summary(
            range: range,
            caliber: caliber,
            scopedTxns: scoped,
            txnsById: txnsById,
            openClaims: open,
            claimsById: claimsById
        )
    }

    /// 计算主体：只遍历传入的 `scopedTxns`（已按区间筛过），但退款反查用全量 `txnsById`。
    /// 拆出来是为了 `byMonth` 能一次建索引、按月分桶，而不是每个月都重新扫一遍全量。
    private static func summary(
        range: DateInterval,
        caliber: StatsCaliber,
        scopedTxns: [Txn],
        txnsById: [UUID: Txn],
        openClaims open: Set<UUID>,
        claimsById: [UUID: Claim]
    ) -> StatsSummary {
        var income: Int64 = 0
        var expense: Int64 = 0
        var refunded: Int64 = 0
        var pending: Int64 = 0

        for txn in scopedTxns {
            if includesIncome(txn, caliber: caliber) {
                income += txn.amountMinor
            }
            if includesExpense(txn, caliber: caliber, openClaims: open, claimsById: claimsById) {
                expense += txn.amountMinor
            }
            if includesRefund(txn, caliber: caliber, txnsById: txnsById, openClaims: open, claimsById: claimsById) {
                refunded += txn.amountMinor
            }
            if txn.type == .expense, txn.isReimbursable,
               let claimId = txn.claimId, open.contains(claimId) {
                pending += txn.amountMinor
            }
        }

        // 待报销金额是「当期时点」的净额概念：只扣当期已发生的退款。
        // 次月才退的款不能倒回去改写上月仍待报销的金额。
        for txn in scopedTxns where RefundService.isRefund(txn) {
            guard let originalId = txn.refundOfTxnId,
                  let original = txnsById[originalId], original.deletedAt == nil,
                  range.contains(original.occurredAt),
                  original.isReimbursable,
                  let claimId = original.claimId,
                  open.contains(claimId) else { continue }
            pending -= txn.amountMinor
        }
        pending = max(0, pending)

        // 退款是否冲减取决于原支出是否属于当前口径，跨期退款仍在到账月冲减。
        // 垫付口径也要扣：被退掉的那部分不再需要报销，否则主卡「垫付」与「待报销」会互相矛盾。
        expense = RefundService.netExpense(expenseMinor: expense, refundMinor: refunded)

        return StatsSummary(incomeMinor: income, expenseMinor: expense, pendingMinor: pending)
    }

    static func byCategory(
        range: DateInterval,
        caliber: StatsCaliber,
        txns: [Txn],
        claims: [Claim],
        categories: [Category]
    ) -> [CategorySlice] {
        breakdown(range: range, caliber: caliber, txns: txns, claims: claims, categories: categories).slices
    }

    /// 收入来源：按分类汇总本期收入（退款不计入收入来源，它冲减的是支出）。
    /// 与支出口径无关，三个口径下的收入都是同一份，所以不接收 caliber。
    static func incomeByCategory(
        range: DateInterval,
        txns: [Txn],
        categories: [Category]
    ) -> [CategorySlice] {
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var buckets: [UUID: (minor: Int64, count: Int)] = [:]
        for txn in txns {
            guard txn.deletedAt == nil,
                  txn.type == .income,
                  !RefundService.isRefund(txn),
                  range.contains(txn.occurredAt) else { continue }
            let key = txn.categoryId ?? uncategorizedId
            let current = buckets[key] ?? (0, 0)
            buckets[key] = (current.minor + txn.amountMinor, current.count + 1)
        }
        return buckets
            .map { id, value in
                CategorySlice(
                    id: id,
                    name: categoryById[id]?.name ?? "未分类收入",
                    emoji: categoryById[id]?.iconEmoji ?? "💰",
                    colorHex: categoryById[id]?.colorHex ?? "6F757F",
                    amountMinor: value.minor,
                    count: value.count
                )
            }
            .filter { $0.amountMinor > 0 }
            .sorted { lhs, rhs in
                if lhs.amountMinor != rhs.amountMinor { return lhs.amountMinor > rhs.amountMinor }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }
    /// 分类构成。退款一律冲减「原支出」的分类（原支出不在本期时，冲减额进差额，不凭空消失）；
    /// 分类合计 + 差额 恒等于主卡净支出，避免环形图、排行、下钻三处各算一套。
    static func breakdown(
        range: DateInterval,
        caliber: StatsCaliber,
        txns: [Txn],
        claims: [Claim],
        categories: [Category]
    ) -> CategoryBreakdown {
        let open = openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let knownCategoryIds = Set(categories.map { $0.id })

        // 原支出/分类都先建字典：退款冲减时不再做线性扫描，避免 O(n²) 拖慢 Tab 切换。
        let txnById = indexById(txns)
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func originalCategoryId(of refund: Txn) -> UUID {
            if let originalId = refund.refundOfTxnId,
               let original = txnById[originalId], original.deletedAt == nil {
                return original.categoryId ?? uncategorizedId
            }
            return refund.categoryId ?? uncategorizedId
        }

        var buckets: [UUID: (amount: Int64, count: Int)] = [:]
        var gross: Int64 = 0
        var refunded: Int64 = 0

        for txn in txns where txn.deletedAt == nil && range.contains(txn.occurredAt) {
            guard includesExpense(txn, caliber: caliber, openClaims: open, claimsById: claimsById) else { continue }
            let key = txn.categoryId ?? uncategorizedId
            let current = buckets[key] ?? (amount: 0, count: 0)
            buckets[key] = (current.amount + txn.amountMinor, current.count + 1)
            gross += txn.amountMinor
        }

        for txn in txns where txn.deletedAt == nil && range.contains(txn.occurredAt)
            && includesRefund(txn, caliber: caliber, txnsById: txnById, openClaims: open, claimsById: claimsById) {
            let key = originalCategoryId(of: txn)
            let current = buckets[key] ?? (amount: 0, count: 0)
            buckets[key] = (current.amount - txn.amountMinor, current.count)
            refunded += txn.amountMinor
        }

        // 分类缺失（被归档/删除）的金额并入「未分类」，保证不丢钱。
        var merged: [UUID: (amount: Int64, count: Int)] = [:]
        for (key, value) in buckets {
            let displayId = knownCategoryIds.contains(key) ? key : uncategorizedId
            let current = merged[displayId] ?? (amount: 0, count: 0)
            merged[displayId] = (current.amount + value.amount, current.count + value.count)
        }

        var slices: [CategorySlice] = []
        for (categoryId, value) in merged where value.amount > 0 {
            if categoryId == uncategorizedId {
                slices.append(
                    CategorySlice(
                        id: uncategorizedId,
                        name: "未分类",
                        emoji: "❓",
                        colorHex: "999999",
                        amountMinor: value.amount,
                        count: max(0, value.count)
                    )
                )
            } else if let category = categoryById[categoryId] {
                slices.append(
                    CategorySlice(
                        id: categoryId,
                        name: category.name,
                        emoji: category.iconEmoji,
                        colorHex: category.colorHex,
                        amountMinor: value.amount,
                        count: max(0, value.count)
                    )
                )
            }
        }
        slices.sort { lhs, rhs in
            if lhs.amountMinor != rhs.amountMinor { return lhs.amountMinor > rhs.amountMinor }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        let net = RefundService.netExpense(expenseMinor: gross, refundMinor: refunded)
        let sliceTotal = slices.reduce(Int64(0)) { $0 + $1.amountMinor }
        return CategoryBreakdown(slices: slices, refundOffsetMinor: net - sliceTotal)
    }

    /// 最近 N 个月的收支趋势，与当前统计页选择的口径保持一致。
    /// 去年同月：用于「比去年同月」卡片。
    /// 用 `calendar.date(byAdding:)` 而不是手算，闰日（2 月 29 日）会自动落到 2 月 28 日。
    static func previousYearInterval(
        containing date: Date,
        calendar: Calendar = AppCalendar.gregorian
    ) -> DateInterval {
        let lastYear = calendar.date(byAdding: .year, value: -1, to: date) ?? date
        return AppCalendar.monthInterval(containing: lastYear)
    }

    /// 同比变化率；去年同月为 0 时返回 nil（「无基数」不等于 ∞，也不等于 0%）。
    static func yearOverYearRatio(current: Int64, previous: Int64) -> Double? {
        guard previous != 0 else { return nil }
        return Double(current - previous) / Double(abs(previous))
    }
    /// 把已经按口径过滤好的流水按自然月分桶，返回与 months 一一对应的合计。
    /// 视图侧先决定哪些流水算这个分类，这里只负责分桶，避免两边各写一份月份算术。
    static func bucketByMonth(
        _ txns: [Txn],
        months: [Date],
        calendar: Calendar = AppCalendar.gregorian
    ) -> [Int64] {
        guard !months.isEmpty else { return [] }
        var indexByKey: [String: Int] = [:]
        for (index, month) in months.enumerated() {
            indexByKey[AppCalendar.monthKey(month)] = index
        }
        var out = Array(repeating: Int64(0), count: months.count)
        for txn in txns {
            guard let index = indexByKey[AppCalendar.monthKey(txn.occurredAt)] else { continue }
            out[index] += txn.amountMinor
        }
        return out
    }
    static func byMonth(
        months: Int,
        endingAt: Date,
        txns: [Txn],
        claims: [Claim] = [],
        caliber: StatsCaliber = .cashFlow
    ) -> [MonthBucket] {
        guard months > 0 else { return [] }
        var buckets: [MonthBucket] = []
        let calendar = AppCalendar.gregorian
        let anchor = AppCalendar.startOfMonth(endingAt)

        // 一次建索引 + 按月分桶：原来是「每个月都重扫全量、重建 refund 索引」，
        // 6 个月 = 6 × 1 万笔（debug 下实测 1.4 秒），数据越多越明显。
        let open = openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let txnsById = indexById(txns)
        var byMonthKey: [String: [Txn]] = [:]
        for txn in txns where txn.deletedAt == nil {
            byMonthKey[AppCalendar.monthKey(txn.occurredAt), default: []].append(txn)
        }

        for offset in stride(from: months - 1, through: 0, by: -1) {
            guard let monthStart = calendar.date(byAdding: .month, value: -offset, to: anchor) else { continue }
            let key = AppCalendar.monthKey(monthStart)
            let summary = summary(
                range: AppCalendar.monthInterval(containing: monthStart),
                caliber: caliber,
                scopedTxns: byMonthKey[key] ?? [],
                txnsById: txnsById,
                openClaims: open,
                claimsById: claimsById
            )
            buckets.append(
                MonthBucket(
                    id: AppCalendar.monthKey(monthStart),
                    monthStart: monthStart,
                    incomeMinor: summary.incomeMinor,
                    expenseMinor: summary.expenseMinor
                )
            )
        }
        return buckets
    }

    /// 指定月份序列的现金流微摘要：一次建全库索引与报销集合、一次 O(N) 按月分桶，
    /// 避免月份胶片对每个月都全量重扫一遍流水（O(月数 × 流水数) 主线程热点）。
    /// 内部调用与单月 `summary` 完全相同的私有计算函数，口径逐分不差。
    static func summariesByMonthKey(
        monthStarts: [Date],
        txns: [Txn],
        claims: [Claim],
        caliber: StatsCaliber = .cashFlow
    ) -> [String: StatsSummary] {
        let open = openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let txnsById = indexById(txns)
        let wantedKeys = Set(monthStarts.map { AppCalendar.monthKey($0) })
        var byMonthKey: [String: [Txn]] = [:]
        for txn in txns where txn.deletedAt == nil {
            let key = AppCalendar.monthKey(txn.occurredAt)
            guard wantedKeys.contains(key) else { continue }
            byMonthKey[key, default: []].append(txn)
        }
        var out: [String: StatsSummary] = [:]
        for monthStart in monthStarts {
            let key = AppCalendar.monthKey(monthStart)
            out[key] = summary(
                range: AppCalendar.monthInterval(containing: monthStart),
                caliber: caliber,
                scopedTxns: byMonthKey[key] ?? [],
                txnsById: txnsById,
                openClaims: open,
                claimsById: claimsById
            )
        }
        return out
    }
}
