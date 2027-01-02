import XCTest
import SwiftUI
import SwiftData
import UIKit
@testable import Ledger

/// CI 截图管线：在模拟器里把全部预览页（2.2 M3 起 43 个业务/专项页 + 2 个诊断页 = 45 页，light/dark 共 90 张）渲染成 PNG，
/// 写到仓库根目录的 preview-shots/（由 workflow 上传为 artifact，供肉眼检查视觉迭代）。
/// 任何单页渲染失败都不应让测试套件崩掉——记入 manifest，只有「全部失败」才 XCTFail。
final class ScreenshotRendererTests: XCTestCase {

    private var previewBookIdForRender: UUID?

    private static let outputRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url.appendingPathComponent("preview-shots", isDirectory: true)
    }()

    // MARK: - 造数

    @MainActor
    private func makeSeededContainer() -> (container: ModelContainer, sampleTxn: Txn, credit: Account, category: Ledger.Category) {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        SeedData.bootstrapIfNeeded(context: context)

        let book = (try? context.fetch(FetchDescriptor<Book>()))?.first ?? {
            let b = Book()
            context.insert(b)
            return b
        }()
        BookScope.setCurrent(book.id)
        self.previewBookIdForRender = book.id

        let calendar = AppCalendar.gregorian
        let now = Date()

        func day(_ offset: Int, hour: Int = 12) -> Date {
            let base = calendar.date(byAdding: .day, value: offset, to: now) ?? now
            return calendar.date(bySettingHour: hour, minute: 30, second: 0, of: base) ?? base
        }

        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let debit = accounts.first { $0.type == .debit }!
        let credit = accounts.first { $0.type == .credit }!
        let cash = accounts.first { $0.type == .cash }!
        debit.openingBalanceMinor = 52_680_00
        credit.openingBalanceMinor = -3_204_50
        cash.openingBalanceMinor = 1_250_00

        let categories = (try? context.fetch(FetchDescriptor<Ledger.Category>())) ?? []
        func cat(_ name: String) -> UUID? {
            categories.first { $0.name == name }?.id
        }

        func txn(_ type: TxnType, _ amount: Int64, _ account: Account, _ dayOffset: Int,
                 category: String? = nil, note: String? = nil, counter: Account? = nil,
                 at: Date? = nil) -> Txn {
            let t = Txn(
                bookId: book.id,
                type: type,
                amountMinor: amount,
                accountId: account.id,
                occurredAt: at ?? day(dayOffset),
                categoryId: category.flatMap { cat($0) },
                counterAccountId: counter?.id,
                payee: nil,
                note: note
            )
            context.insert(t)
            return t
        }

        _ = txn(.income, 18_500_00, debit, -38, category: "工资", note: "月度工资")
        _ = txn(.income, 2_300_00, debit, -8, category: "兼职", note: "外快")
        _ = txn(.expense, 45_50, debit, -2, category: "餐饮", note: "午餐 · 兰州拉面")
        _ = txn(.expense, 128_00, debit, -3, category: "餐饮", note: "聚餐 · 海底捞")
        _ = txn(.expense, 12_00, cash, -4, category: "交通出行", note: "地铁")
        _ = txn(.expense, 89_90, credit, -5, category: "购物", note: "优衣库 · 卫衣")
        _ = txn(.expense, 2_680_00, debit, -9, category: "居住", note: "11 月房租")
        _ = txn(.expense, 39_90, debit, -11, category: "娱乐", note: "电影会员")
        _ = txn(.expense, 156_00, credit, -15, category: "医疗", note: "感冒药")
        _ = txn(.expense, 660_00, debit, -19, category: "旅行", note: "机票 · 上海")
        _ = txn(.expense, 245_00, debit, -21, category: "人情往来", note: "同事结婚")
        _ = txn(.expense, 35_00, cash, -25, category: "娱乐", note: "电影票")

        // 分类下钻页（20-category）的「近 6 个月」趋势要看到 6 根柱子：
        // 给「餐饮」补前 5 个自然月的支出。定位用「月初 + 固定日」而不是「now 减 N 天」，
        // 否则跨月边界跑测试时会有月份落到 6 个月窗口之外，柱子缺一根。
        let monthStart = AppCalendar.startOfMonth(now)
        func monthDate(monthsAgo: Int, dayOfMonth: Int) -> Date {
            let base = calendar.date(byAdding: .month, value: -monthsAgo, to: monthStart) ?? monthStart
            return calendar.date(byAdding: .day, value: dayOfMonth - 1, to: base) ?? base
        }
        _ = txn(.expense, 43_80, debit, 0, category: "餐饮", note: "午餐 · 兰州拉面",
                at: monthDate(monthsAgo: 1, dayOfMonth: 12))
        _ = txn(.expense, 131_50, debit, 0, category: "餐饮", note: "聚餐 · 海底捞",
                at: monthDate(monthsAgo: 2, dayOfMonth: 9))
        _ = txn(.expense, 38_00, debit, 0, category: "餐饮", note: "午餐 · 兰州拉面",
                at: monthDate(monthsAgo: 3, dayOfMonth: 15))
        _ = txn(.expense, 96_00, debit, 0, category: "餐饮", note: "聚餐 · 海底捞",
                at: monthDate(monthsAgo: 4, dayOfMonth: 8))
        _ = txn(.expense, 52_50, debit, 0, category: "餐饮", note: "午餐 · 兰州拉面",
                at: monthDate(monthsAgo: 5, dayOfMonth: 18))
        _ = txn(.transfer, 3_000_00, debit, -1, counter: credit)
        let refundSource = txn(.expense, 89_90, credit, -5, category: "购物", note: "优衣库 · 卫衣")
        let refund = txn(.income, 89_90, credit, -3, category: "退款", note: "退款 · 优衣库")
        refund.refundOfTxnId = refundSource.id
        // 25-import-preview 的重复检测样本：库里已有一笔「瑞幸咖啡」，导入预览里同订单号的行会标重复
        let importExisting = Txn(
            bookId: book.id,
            type: .expense,
            amountMinor: 18_90,
            accountId: debit.id,
            occurredAt: day(-1),
            categoryId: cat("餐饮"),
            payee: "瑞幸咖啡",
            note: "生椰拿铁",
            source: .imported
        )
        importExisting.externalId = "demo-dup-001"
        context.insert(importExisting)

        // 42-rule-hub-list 预览用：4 条启用/1 条停用的合成规则（全虚构关键词，不涉真实商户）
        func seedRule(_ key: String, categoryName: String, layer: RuleLayer, enabled: Bool, hits: Int) {
            guard let cid = cat(categoryName) else { return }
            let rule = MerchantRule(
                payeeKey: key,
                categoryId: cid,
                bookId: book.id,
                kindRaw: layer.rawValue,
                isEnabled: enabled
            )
            rule.hitCount = hits
            context.insert(rule)
        }
        seedRule("示例咖啡连锁", categoryName: "餐饮", layer: .userConfirmed, enabled: true, hits: 12)
        seedRule("示例出行平台", categoryName: "交通出行", layer: .userConfirmed, enabled: true, hits: 8)
        seedRule("示例生活超市", categoryName: "日用", layer: .learned, enabled: true, hits: 4)
        seedRule("示例云服务", categoryName: "软件订阅", layer: .learned, enabled: true, hits: 3)
        seedRule("示例大药房", categoryName: "医疗", layer: .userConfirmed, enabled: false, hits: 2)

        let claim = Claim(bookId: book.id, title: "本月报销", periodMonth: AppCalendar.monthKey(now))
        context.insert(claim)
        let reimbursable1 = txn(.expense, 420_00, debit, -6, category: "交通出行", note: "打车 · 出差")
        reimbursable1.isReimbursable = true
        reimbursable1.claimId = claim.id
        let reimbursable2 = txn(.expense, 88_00, debit, -7, category: "餐饮", note: "客户午餐")
        reimbursable2.isReimbursable = true
        reimbursable2.claimId = claim.id

        let statement = Statement(
            accountId: credit.id,
            periodMonth: AppCalendar.monthKey(now),
            billAmountMinor: 2_736_40,
            minimumPaymentMinor: 273_64,
            dueDate: day(12)
        )
        context.insert(statement)
        credit.billDay = 5
        credit.dueDay = 20
        credit.creditLimitMinor = 30_000_00

        let loan = Loan(
            bookId: book.id,
            name: "装修贷",
            type: .consumerInstallment,
            principalMinor: 60_000_00,
            annualRateBp: 680,
            termMonths: 12,
            startDate: day(-60),
            firstDueDate: day(-30),
            dueDay: 15,
            repaymentMethod: .equalInstallment,
            paymentAccountId: debit.id
        )
        context.insert(loan)
        // 严格资产负债表口径 B：贷款系统负债账户是总负债的组成部分，种子贷款也补齐对应的 .loan 负债账户，
        // 保证资产页顶部「总负债 / 净资产」与下方「贷款 未还本金」行同源一致。
        let loanLiability = Account(
            bookId: book.id,
            name: loan.name,
            type: .loan,
            openingBalanceMinor: -loan.outstandingPrincipalMinor,
            iconEmoji: "🏦",
            colorHex: "C2410C",
            sortOrder: 100
        )
        loanLiability.isSystem = true
        loanLiability.linkedLoanId = loan.id
        context.insert(loanLiability)
        let installments: [(Int64, Int64)] = [(5_170_00, 340_00), (5_189_00, 321_00), (5_209_00, 301_00)]
        for (index, amount) in installments.enumerated() {
            let item = LoanScheduleItem(
                loanId: loan.id,
                periodIndex: index + 1,
                dueDate: day(index * 30),
                principalMinor: amount.0,
                interestMinor: amount.1,
                feeMinor: 0
            )
            context.insert(item)
        }

        let recurring = RecurringRule(
            bookId: book.id,
            title: "房租",
            templateType: .expense,
            amountMinor: 2_680_00,
            accountId: debit.id,
            frequency: .monthly,
            startDate: day(-9)
        )
        recurring.categoryId = cat("居住")
        recurring.note = "每月房租"
        context.insert(recurring)

        // 2.0 首页 Hero 第 2 页「本月预算剩余与日均可用」样本：播种一条本月总预算。
        context.insert(Budget(bookId: book.id, categoryId: nil, limitMinor: 80_000_00))

        let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        BalanceService.refreshAll(accounts: accounts, transactions: allTxns)
        try? context.save()

        // 样本固定取「餐饮 · 午餐」里最近的一笔：08-txn 与 20-category 两页每次渲染结果稳定，
        // 20-category 的「近 6 个月」趋势也一定看得到（上面补了前 5 个自然月的餐饮支出）。
        let lunchTxns = allTxns.filter { $0.note == "午餐 · 兰州拉面" }
        let sampleTxn = lunchTxns.max(by: { $0.occurredAt < $1.occurredAt })
            ?? allTxns.first { $0.type == .expense && $0.categoryId != nil && $0.refundOfTxnId == nil }!
        let allCategories = (try? context.fetch(FetchDescriptor<Ledger.Category>())) ?? []
        let sampleCategory = allCategories.first { $0.id == sampleTxn.categoryId } ?? allCategories[0]
        return (container, sampleTxn, credit, sampleCategory)
    }

    // MARK: - 渲染

    /// 复用同一个 UIWindow：每页都新建窗口再 makeKeyAndVisible 时，模拟器上
    /// drawHierarchy(afterScreenUpdates:) 偶发卡死（CI 275/277/285/290/291 都是它），
    /// 把整套测试晾在「Run unit tests」里。现在窗口只建一次、逐页换 rootViewController。
    @MainActor
    private static var captureWindow: UIWindow?

    @MainActor
    private func windowForCapture() -> UIWindow {
        if let existing = Self.captureWindow { return existing }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window: UIWindow
        if let scene = scenes.first(where: { $0.activationState != .background }) ?? scenes.first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        Self.captureWindow = window
        return window
    }

    /// 上一张截图的 PNG 数据。`drawHierarchy(afterScreenUpdates: false)` 画的是窗口
    /// 当前已提交的内容，某页没在等待时间内提交完就会画到上一页（run 451 的
    /// 04-claims-dark 就是 03-assets-dark 的旧帧），所以记下来用于发现并重试。
    @MainActor
    private static var lastCapture: (name: String, data: Data)?

    /// 重试后仍与上一张逐字节相同的页面，写进 manifest 供人工核对。
    @MainActor
    private static var staleNotes: [String] = []

    @MainActor
    private func render(_ name: String, scheme: ColorScheme, content: AnyView) -> Bool {
        // 防止测试宿主 App 自身的 RootTabView 磁盘库启动自检把全局 BookScope 覆盖成磁盘库账本 id
        if let bid = previewBookIdForRender {
            BookScope.setCurrent(bid)
        }
        let root = ZStack {
            Theme.pageBackground
            content
        }
        .environment(\.colorScheme, scheme)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .tint(Theme.accent)

        let hosting = UIHostingController(rootView: root)
        hosting.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light

        let window = windowForCapture()
        window.rootViewController = hosting
        window.isHidden = false
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }

        // 等布局与 @Query 数据就绪；先 layout 一次触发 onAppear，再给异步状态一个短窗口提交。
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        // 首轮 RunLoop 期间宿主异步 boot 若写入了磁盘库 BookScope，这里再纠正回预览账本并让 @AppStorage 完成刷新
        if let bid = previewBookIdForRender {
            BookScope.setCurrent(bid)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()

        func captureFrame() -> (image: UIImage, data: Data)? {
            let image = autoreleasepool {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
                return renderer.image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                }
            }
            guard let data = image.pngData() else { return nil }
            return (image, data)
        }

        // 单帧可能是动画/焦点尚未提交的中间态：要求「连续两帧一致」且不等于上一页才落盘。
        // 若始终等于上一页，最多重试 3 次后仍记录 staleNotes（与原逻辑一致）。
        var image: UIImage?
        var data: Data?
        var previousData: Data?
        for attempt in 0..<4 {
            if attempt > 0 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.25 * Double(attempt)))
                hosting.view.setNeedsLayout()
                hosting.view.layoutIfNeeded()
            }
            guard let shot = captureFrame() else { return false }
            image = shot.image
            data = shot.data
            let isPreviousPage = Self.lastCapture?.data == shot.data
            if let previousData, previousData == shot.data, !isPreviousPage {
                break
            }
            previousData = isPreviousPage ? nil : shot.data
        }
        guard let captured = image, let data else { return false }
        if let last = Self.lastCapture, last.data == data {
            Self.staleNotes.append("\(name) 与 \(last.name) 逐字节相同（疑似陈旧帧）")
        }
        Self.lastCapture = (name: name, data: data)
        do {
            try FileManager.default.createDirectory(at: Self.outputRoot, withIntermediateDirectories: true)
            try data.write(to: Self.outputRoot.appendingPathComponent("\(name).png"))
            return true
        } catch {
            return false
        }
    }

    @MainActor
    func testRenderPreviewScreens() {
        Self.lastCapture = nil
        Self.staleNotes = []
        // 预览是静态取证：关闭 UIKit 动画，避免系统 toolbar / 弹层转场在不同 run 停在中间帧。
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        // 剪贴板是外部态：预览统一置空，保证「粘贴剪贴板」chip 是否出现只由代码决定。
        UIPasteboard.general.string = nil
        // 预览默认固定为 Theme.defaultSkin + 默认强调色，防止本机模拟器残留的 UserDefaults 污染常规预览；
        // 37–39 皮肤专项页在各自渲染闭包内临时切换并立即还原。
        let priorSkin = UserDefaults.standard.string(forKey: Theme.skinIDKey)
        let priorAccent = UserDefaults.standard.string(forKey: Theme.accentHexKey)
        UserDefaults.standard.set(Theme.defaultSkin.rawValue, forKey: Theme.skinIDKey)
        UserDefaults.standard.set(Theme.defaultAccentHex, forKey: Theme.accentHexKey)
        defer {
            if let priorSkin { UserDefaults.standard.set(priorSkin, forKey: Theme.skinIDKey) } else { UserDefaults.standard.removeObject(forKey: Theme.skinIDKey) }
            if let priorAccent { UserDefaults.standard.set(priorAccent, forKey: Theme.accentHexKey) } else { UserDefaults.standard.removeObject(forKey: Theme.accentHexKey) }
        }
        let (container, sampleTxn, creditAccount, sampleCategory) = makeSeededContainer()
        var results: [(String, Bool)] = []

        // 1.0.539 新增预览页的样本：分类选择列表 / 常用组合编辑 / 明细两行顶栏。
        // 常用组合样本不插入 context，避免改变记一笔等既有页面的快捷模板列表。
        let previewCategories = ((try? container.mainContext.fetch(FetchDescriptor<Ledger.Category>())) ?? [])
            .filter { $0.deletedAt == nil && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
        let previewExpenseCategories = previewCategories.filter { $0.kind == .expense }
        let previewIncomeCategories = previewCategories.filter { $0.kind == .income }
        let previewPickerCategories = previewExpenseCategories + previewIncomeCategories
        let sampleTemplate = QuickTemplate(
            bookId: sampleTxn.bookId,
            name: "工作日午餐",
            type: .expense,
            amountMinor: 3_500,
            accountId: sampleTxn.accountId,
            categoryId: sampleCategory.id,
            payee: "示例食堂",
            note: "工作日",
            sortOrder: 1
        )
        let priorIconStyle = UserDefaults.standard.string(forKey: CategoryIcon.styleKey)

        // 页面样本日期（与 makeSeededContainer 里的 day(_:hour:) 同口径）
        let sampleCalendar = AppCalendar.gregorian
        let sampleNow = Date()
        func day(_ offset: Int, hour: Int = 12) -> Date {
            let base = sampleCalendar.date(byAdding: .day, value: offset, to: sampleNow) ?? sampleNow
            return sampleCalendar.date(bySettingHour: hour, minute: 30, second: 0, of: base) ?? base
        }

        func tabPage(_ tab: LedgerTab, _ content: AnyView) -> AnyView {
            AnyView(
                VStack(spacing: 0) {
                    content
                    LedgerFloatingTabBar(selection: .constant(tab))
                }
            )
        }

        func withContainer(_ content: AnyView) -> AnyView {
            AnyView(content.modelContainer(container))
        }

        func makeToday(initialReelOpen: Bool = false, initialHeroPage: Int = 0) -> TodayHomeView {
            TodayHomeView(
                onQuickEntry: {},
                onVoice: {},
                onText: {},
                onScreenshot: {},
                onImport: {},
                onSwitchTab: { _ in },
                initialReelOpen: initialReelOpen,
                initialHeroPage: initialHeroPage
            )
        }

        func renderSkinPreview(_ skin: ThemeSkin, name: String, scheme: ColorScheme, content: AnyView) -> Bool {
            let defaults = UserDefaults.standard
            let savedSkin = defaults.string(forKey: Theme.skinIDKey)
            let savedAccent = defaults.string(forKey: Theme.accentHexKey)
            defaults.set(skin.rawValue, forKey: Theme.skinIDKey)
            defaults.set(skin.defaultAccentHex, forKey: Theme.accentHexKey)
            defer {
                if let savedSkin { defaults.set(savedSkin, forKey: Theme.skinIDKey) } else { defaults.removeObject(forKey: Theme.skinIDKey) }
                if let savedAccent { defaults.set(savedAccent, forKey: Theme.accentHexKey) } else { defaults.removeObject(forKey: Theme.accentHexKey) }
            }
            return render(name, scheme: scheme, content: content)
        }

        // —— 诊断组：验证快照管线（纯色 + 纯 List）——
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            let diags: [(String, AnyView)] = [
                ("diag-1-solid-blue-\(suffix)", AnyView(
                    ZStack {
                        Color(red: 0.16, green: 0.32, blue: 0.60)
                        Text("诊断 OK 123").font(.largeTitle).foregroundStyle(.white)
                    }
                )),
                ("diag-5-plain-list-\(suffix)", AnyView(
                    List {
                        Text("第一行").font(.subheadline)
                        Text("第二行").font(.subheadline)
                        Text("第三行").font(.subheadline)
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(Theme.pageBackground)
                )),
            ]
            for (name, view) in diags {
                results.append((name, render(name, scheme: scheme, content: view)))
            }

            let todayView = TodayHomeView(
                onQuickEntry: {},
                onVoice: {},
                onText: {},
                onScreenshot: {},
                onImport: {},
                onSwitchTab: { _ in }
            )
            let confirmDraft = CaptureDraft(
                amountMinor: 3250,
                type: .expense,
                payee: "星巴克",
                occurredAt: Date(),
                categoryId: sampleCategory.id,
                accountId: creditAccount.id,
                note: "拿铁",
                source: .screenshot,
                confidence: FieldConfidences(amount: 0.95, payee: 0.9, date: 0.88, category: 0.86, account: 0.5),
                rawText: "付款成功\n星巴克\n¥32.50",
                warnings: ["截图识别结果请核对后入账。"]
            )
            let pages: [(String, AnyView)] = [
                ("01-today-\(suffix)", withContainer(tabPage(.today, AnyView(todayView)))),
                ("02-insights-\(suffix)", withContainer(tabPage(.insights, AnyView(StatsView())))),
                ("03-assets-\(suffix)", withContainer(tabPage(.assets, AnyView(AssetsHomeView())))),
                // 报销与预算现在是「被 push 的二级页」，自身不再包 NavigationStack（真机栈里套栈会闪退），
                // 截图预览里补一个外层 NavigationStack 还原真实导航栏标题。
                ("04-claims-\(suffix)", withContainer(tabPage(.today, AnyView(NavigationStack { ClaimListView() })))),
                ("05-settings-\(suffix)", withContainer(tabPage(.settings, AnyView(SettingsView())))),
                ("06-entry-\(suffix)", withContainer(AnyView(EntrySheet()))),
                ("07-account-\(suffix)", withContainer(AnyView(AccountDetailView(account: creditAccount)))),
                ("08-txn-\(suffix)", withContainer(AnyView(TxnDetailView(txn: sampleTxn)))),
                ("09-backup-\(suffix)", withContainer(AnyView(BackupRestoreView()))),
                ("11-budget-\(suffix)", withContainer(AnyView(NavigationStack { BudgetView() }))),
                ("12-monthly-report-\(suffix)", withContainer(AnyView(MonthlyReportView(month: Date())))),
                ("13-recurring-\(suffix)", withContainer(AnyView(RecurringListView()))),
                ("14-accounts-\(suffix)", withContainer(AnyView(AccountsView()))),
                ("15-reconciliation-\(suffix)", withContainer(AnyView(ReconciliationView()))),
                ("16-bill-compare-\(suffix)", withContainer(AnyView(BillCompareView()))),
                ("10-categories-\(suffix)", withContainer(AnyView(CategoryManageView()))),
                ("17-search-\(suffix)", withContainer(AnyView(SearchView()))),
                ("18-debts-\(suffix)", withContainer(AnyView(DebtListView()))),
                ("19-year-\(suffix)", withContainer(AnyView(YearOverviewView(year: 2026)))),
                ("20-category-\(suffix)", withContainer(AnyView(CategoryTxnListView(categoryId: sampleCategory.id, range: AppCalendar.monthInterval(containing: sampleTxn.occurredAt), title: sampleCategory.name, caliber: .cashFlow)))),
                ("21-capture-confirm-\(suffix)", withContainer(AnyView(CaptureConfirmSheet(draft: confirmDraft, onCommitted: { _ in }, onCommittedAndContinue: { _ in })))),
                ("22-voice-capture-\(suffix)", withContainer(AnyView(VoiceCaptureSheet(catalog: CaptureCatalog.load(context: container.mainContext, bookId: nil), onDraft: { _ in })))),
                ("23-trash-\(suffix)", withContainer(AnyView(TrashView()))),
                ("24-text-capture-\(suffix)", withContainer(AnyView(TextCaptureSheet(catalog: CaptureCatalog(), onDraft: { _ in }, autoFocus: false)))),
                ("25-import-preview-\(suffix)", withContainer(AnyView(ImportView(previewSeed: ImportPreviewSeed(
                    rows: [
                        ImportService.ExternalBillRow(occurredAt: day(-1), externalId: "demo-dup-001", amountMinor: 18_90, kind: .expense, categoryHint: "餐饮美食", payee: "瑞幸咖啡", note: "生椰拿铁", accountRaw: "招商银行储蓄卡(0001)"),
                        ImportService.ExternalBillRow(occurredAt: day(0), externalId: "demo-new-002", amountMinor: 32_50, kind: .expense, categoryHint: "餐饮美食", payee: "星巴克", note: "拿铁", accountRaw: "支付宝余额"),
                        ImportService.ExternalBillRow(occurredAt: day(-2), externalId: "demo-new-003", amountMinor: 5_000, kind: .income, categoryHint: "工资", payee: "兼职补贴", note: "补贴", accountRaw: "招商银行储蓄卡(0001)")
                    ],
                    sourceName: "微信支付 XLSX",
                    batches: [
                        ImportBatch(createdAt: day(-1), sourceName: "微信支付 XLSX", txnIds: [UUID(), UUID(), UUID()]),
                        ImportBatch(createdAt: day(-4), sourceName: "支付宝 CSV", txnIds: [UUID(), UUID()])
                    ],
                    fileName: "示例微信账单.xlsx"
                ))))),
                // 26–29：1.0.538 新增/收口的交互面进入预览管线，浅色 + 深色共 8 张。
                ("26-search-category-\(suffix)", withContainer(AnyView(NavigationStack {
                    CategorySelectionList(
                        title: "筛选分类",
                        categories: previewPickerCategories,
                        selection: Binding.constant(Optional(sampleCategory.id)),
                        noneTitle: "全部分类",
                        headerMode: .sheet
                    )
                }))),
                ("27-quick-template-\(suffix)", withContainer(AnyView(QuickTemplateEditView(template: sampleTemplate)))),
                ("28-all-txns-\(suffix)", withContainer(AnyView(NavigationStack { TransactionListView(showsBackButton: true) }))),
                ("29-category-picker-emoji-\(suffix)", withContainer(AnyView(NavigationStack {
                    CategorySelectionList(
                        title: "选择分类",
                        categories: previewExpenseCategories,
                        selection: Binding.constant(Optional(sampleCategory.id)),
                        noneTitle: "不指定"
                    )
                }))),
                // 30–31：Dynamic Type 大字号抽查（主题字体语义化后必须真的随系统放大且不截断）。
                ("30-today-xxxl-\(suffix)", withContainer(tabPage(.today, AnyView(todayView.environment(\.dynamicTypeSize, .xxxLarge))))),
                ("31-entry-xxxl-\(suffix)", withContainer(AnyView(EntrySheet().environment(\.dynamicTypeSize, .xxxLarge)))),
                // 32–33：.accessibility2 极限字号检查（docs41 §4.3 / docs43 DEF-04）。
                ("32-today-a11y2-\(suffix)", withContainer(tabPage(.today, AnyView(todayView.environment(\.dynamicTypeSize, .accessibility2))))),
                ("33-entry-a11y2-\(suffix)", withContainer(AnyView(EntrySheet().environment(\.dynamicTypeSize, .accessibility2)))),
                // 34–39：2.0 M1 新增交互与皮肤预览（月份胶片展开 / 预算 Hero 第 2 页 / 洞察日历热力 / 三套非默认皮肤），各浅深共 12 张。
                ("34-today-reel-open-\(suffix)", withContainer(tabPage(.today, AnyView(makeToday(initialReelOpen: true))))),
                ("35-today-budget-hero-\(suffix)", withContainer(tabPage(.today, AnyView(makeToday(initialHeroPage: 1))))),
                ("36-insights-calendar-\(suffix)", withContainer(tabPage(.insights, AnyView(StatsView(initialTrendModeIsCalendar: true, initialSelectedDay: AppCalendar.startOfDay(Date())))))),
                ("37-skin-silver-\(suffix)", withContainer(tabPage(.insights, AnyView(StatsView())))),
                ("38-skin-pine-\(suffix)", withContainer(tabPage(.insights, AnyView(StatsView())))),
                ("39-skin-lilac-\(suffix)", withContainer(tabPage(.insights, AnyView(StatsView())))),
                // 40–43：2.2 M3 两步导入第 1 步 / 第 2 步批量多选 / 规则中枢管理 / 导入后流水批量编辑，各浅深共 8 张，总预览 90 张（只增不减）。
                ("40-import-step1-\(suffix)", withContainer(AnyView(ImportView(previewSeed: ImportPreviewSeed(
                    rows: [
                        ImportService.ExternalBillRow(occurredAt: day(-1), externalId: "demo-step1-001", amountMinor: 32_50, kind: .expense, categoryHint: "餐饮美食", payee: "示例咖啡", note: "拿铁", accountRaw: "招商银行储蓄卡(0001)")
                    ],
                    sourceName: "微信支付 XLSX",
                    batches: [
                        ImportBatch(createdAt: day(-1), sourceName: "微信支付 XLSX", txnIds: [UUID(), UUID()]),
                        ImportBatch(createdAt: day(-4), sourceName: "支付宝 CSV", txnIds: [UUID()])
                    ],
                    fileName: "示例微信账单.xlsx",
                    initialStep: 1
                ))))),
                ("41-import-step2-batch-\(suffix)", withContainer(AnyView(ImportView(previewSeed: ImportPreviewSeed(
                    rows: [
                        ImportService.ExternalBillRow(occurredAt: day(0), externalId: "demo-b-101", amountMinor: 28_00, kind: .expense, categoryHint: "餐饮美食", payee: "示例面馆", note: "午餐", accountRaw: "微信零钱"),
                        ImportService.ExternalBillRow(occurredAt: day(0), externalId: "demo-b-102", amountMinor: 15_00, kind: .expense, categoryHint: "交通", payee: "示例地铁", note: "乘车", accountRaw: "微信零钱"),
                        ImportService.ExternalBillRow(occurredAt: day(-1), externalId: "demo-b-103", amountMinor: 88_00, kind: .expense, categoryHint: "日用百货", payee: "示例超市", note: "纸巾洗护", accountRaw: "支付宝余额"),
                        ImportService.ExternalBillRow(occurredAt: day(-1), externalId: "demo-b-104", amountMinor: 46_00, kind: .expense, categoryHint: "医疗健康", payee: "示例药房", note: "维生素", accountRaw: "储蓄卡(0001)"),
                        ImportService.ExternalBillRow(occurredAt: day(-2), externalId: "demo-b-105", amountMinor: 1_200_00, kind: nil, categoryHint: "提现", payee: "零钱提现", note: "提现到储蓄卡", accountRaw: "储蓄卡(0001)", isBankTransfer: true, bankTransferIncoming: true, isTransferLike: true),
                        ImportService.ExternalBillRow(occurredAt: day(-2), externalId: "demo-b-106", amountMinor: 59_00, kind: .expense, categoryHint: "其他", payee: "未识别商户", note: "杂项", accountRaw: "微信零钱")
                    ],
                    sourceName: "微信支付 XLSX",
                    batches: [],
                    fileName: "示例微信账单.xlsx",
                    initialStep: 2,
                    previewSelectionMode: true
                ))))),
                ("42-rule-hub-list-\(suffix)", withContainer(AnyView(MerchantRuleListView()))),
                ("43-txn-batch-edit-\(suffix)", withContainer(AnyView(NavigationStack {
                    TransactionListView(
                        showsBackButton: true,
                        initialPeriod: PeriodRange(kind: .month, anchor: AppCalendar.startOfMonth(AppCalendar.gregorian.date(byAdding: .month, value: -1, to: Date()) ?? Date())),
                        previewBatchSeedCount: 3
                    )
                }))),
            ]
            // 深色全页覆盖：主路径与全部次级页面都要进看门，不再只抽查 12 页。
            let darkSubset: Set<String> = Set(pages.map { $0.0.replacingOccurrences(of: "-\(suffix)", with: "") })
            for (name, view) in pages {
                if scheme == .dark {
                    let baseName = name.replacingOccurrences(of: "-dark", with: "")
                    if !darkSubset.contains(baseName) { continue }
                }
                // 29 页临时切到 Emoji 图标风格，验证分类选择列表跟随 `ui.iconStyle`；渲染完立刻还原。
                let forceEmoji = name.hasPrefix("29-category-picker-emoji")
                if forceEmoji {
                    UserDefaults.standard.set(IconStyle.emoji.rawValue, forKey: CategoryIcon.styleKey)
                }
                if name.hasPrefix("37-skin-silver") {
                    results.append((name, renderSkinPreview(.silverSky, name: name, scheme: scheme, content: view)))
                } else if name.hasPrefix("38-skin-pine") {
                    results.append((name, renderSkinPreview(.pinePaper, name: name, scheme: scheme, content: view)))
                } else if name.hasPrefix("39-skin-lilac") {
                    results.append((name, renderSkinPreview(.lilacMist, name: name, scheme: scheme, content: view)))
                } else {
                    results.append((name, render(name, scheme: scheme, content: view)))
                }
                if forceEmoji {
                    if let priorIconStyle {
                        UserDefaults.standard.set(priorIconStyle, forKey: CategoryIcon.styleKey)
                    } else {
                        UserDefaults.standard.removeObject(forKey: CategoryIcon.styleKey)
                    }
                }
            }
        }

        var manifest = "screenshot-renderer manifest (\(Date()))\n"
        for (name, ok) in results {
            manifest += "\(ok ? "OK" : "FAIL")  \(name)\n"
        }
        if !Self.staleNotes.isEmpty {
            manifest += "\n—— 疑似陈旧帧（与上一张逐字节相同，重试后仍相同）——\n"
            for note in Self.staleNotes {
                manifest += "WARN  \(note)\n"
            }
        }
        try? manifest.write(to: Self.outputRoot.appendingPathComponent("manifest.txt"), atomically: true, encoding: .utf8)

        let failed = results.filter { !$0.1 }.map(\.0)
        // 之前只断言「至少成功一张」，于是某页渲染挂了也照样绿。
        // 现在逐页要求成功：失败的名字会直接出现在 CI 日志里，截图管线才是真的守门。
        XCTAssertTrue(failed.isEmpty, "以下页面渲染失败：\(failed.joined(separator: ", "))")
        XCTAssertGreaterThan(results.count, 0, "截图管线跑空了")
        // 陈旧帧（重试后仍与上一张逐字节相同）同样判红：run 451 的 04-claims-dark
        // 其实是 03-assets-dark 的旧帧、17-search-light 是 10-categories-light 的旧帧，
        // 页面「看起来正常」但内容是错的，光靠 manifest 里的 WARN 行容易被忽略。
        // 截图步骤在 build.yml 里是 continue-on-error，所以这里失败不会挡住 IPA。
        XCTAssertTrue(Self.staleNotes.isEmpty, "以下页面疑似陈旧帧（重试后仍与上一张逐字节相同）：\(Self.staleNotes.joined(separator: ", "))")
    }
}
