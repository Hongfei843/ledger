import XCTest
import SwiftUI
import SwiftData
import UIKit
@testable import Ledger

/// CI 截图管线：在模拟器里用 ImageRenderer 把 10 个关键页面渲染成 PNG，
/// 写到仓库根目录的 preview-shots/（由 workflow 上传为 artifact，供肉眼检查视觉迭代）。
/// 任何单页渲染失败都不应让测试套件崩掉——记入 manifest，只有「全部失败」才 XCTFail。
final class ScreenshotRendererTests: XCTestCase {

    private static let outputRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url.appendingPathComponent("preview-shots", isDirectory: true)
    }()

    // MARK: - 造数

    @MainActor
    private func makeSeededContainer() -> (container: ModelContainer, sampleTxn: Txn, credit: Account) {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        SeedData.bootstrapIfNeeded(context: context)

        let book = (try? context.fetch(FetchDescriptor<Book>()))?.first ?? {
            let b = Book()
            context.insert(b)
            return b
        }()
        BookScope.setCurrent(book.id)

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
                 category: String? = nil, note: String? = nil, counter: Account? = nil) -> Txn {
            let t = Txn(
                bookId: book.id,
                type: type,
                amountMinor: amount,
                accountId: account.id,
                occurredAt: day(dayOffset),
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
        _ = txn(.expense, 12_00, cash, -4, category: "交通", note: "地铁")
        _ = txn(.expense, 89_90, credit, -5, category: "购物", note: "优衣库 · 卫衣")
        _ = txn(.expense, 2_680_00, debit, -9, category: "房租", note: "11 月房租")
        _ = txn(.expense, 39_90, debit, -11, category: "订阅服务", note: "视频会员")
        _ = txn(.expense, 156_00, credit, -15, category: "医疗", note: "感冒药")
        _ = txn(.expense, 660_00, debit, -19, category: "旅行", note: "机票 · 上海")
        _ = txn(.expense, 245_00, debit, -21, category: "人情", note: "同事结婚")
        _ = txn(.expense, 35_00, cash, -25, category: "娱乐", note: "电影票")
        _ = txn(.transfer, 3_000_00, debit, -1, counter: credit)
        let refundSource = txn(.expense, 89_90, credit, -5, category: "购物", note: "优衣库 · 卫衣")
        let refund = txn(.income, 89_90, credit, -3, category: "退款", note: "退款 · 优衣库")
        refund.refundOfTxnId = refundSource.id

        let claim = Claim(bookId: book.id, title: "本月报销", periodMonth: AppCalendar.monthKey(now))
        context.insert(claim)
        let reimbursable1 = txn(.expense, 420_00, debit, -6, category: "交通", note: "打车 · 出差")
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
        recurring.categoryId = cat("房租")
        recurring.note = "每月房租"
        context.insert(recurring)

        let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        BalanceService.refreshAll(accounts: accounts, transactions: allTxns)
        try? context.save()

        let sampleTxn = allTxns.first { $0.type == .expense && $0.categoryId != nil && $0.refundOfTxnId == nil }!
        return (container, sampleTxn, credit)
    }

    // MARK: - 渲染

    /// ImageRenderer 无法渲染 List/Form（UIKit 支撑，产出黄色占位图）。
    /// 方案：把 SwiftUI 视图放进 UIHostingController，挂到真实 UIWindowScene 上再 drawHierarchy 快照。
    @MainActor
    private func render(_ name: String, scheme: ColorScheme, content: AnyView) -> Bool {
        let root = ZStack {
            Theme.pageBackground
            content
        }
        .environment(\.colorScheme, scheme)
        .environment(\.locale, Locale(identifier: "zh_CN"))

        let hosting = UIHostingController(rootView: root)
        hosting.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window: UIWindow
        if let scene = scenes.first(where: { $0.activationState != .background }) ?? scenes.first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        // 等布局与 @Query 数据就绪
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil

        guard let data = image.pngData() else { return false }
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
        let (container, sampleTxn, creditAccount) = makeSeededContainer()
        var results: [(String, Bool)] = []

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

            let pages: [(String, AnyView)] = [
                ("01-transactions-\(suffix)", withContainer(tabPage(.transactions, AnyView(TransactionListView())))),
                ("02-stats-\(suffix)", withContainer(tabPage(.stats, AnyView(StatsView())))),
                ("03-assets-\(suffix)", withContainer(tabPage(.assets, AnyView(AssetsHomeView())))),
                ("04-claims-\(suffix)", withContainer(tabPage(.claims, AnyView(ClaimListView())))),
                ("05-settings-\(suffix)", withContainer(tabPage(.settings, AnyView(SettingsView())))),
                ("06-entry-\(suffix)", withContainer(AnyView(EntrySheet()))),
                ("07-account-\(suffix)", withContainer(AnyView(AccountDetailView(account: creditAccount)))),
                ("08-txn-\(suffix)", withContainer(AnyView(TxnDetailView(txn: sampleTxn)))),
                // 备份与恢复页没有自己的 Tab，却常被吐槽「字号大小不一、排版乱」，
                // 放进截图管线才能每轮 CI 直接看，而不是等用户装完再发现。
                ("09-backup-\(suffix)", withContainer(AnyView(BackupRestoreView()))),
                ("10-categories-\(suffix)", withContainer(AnyView(CategoryManageView()))),
            ]
            for (name, view) in pages {
                results.append((name, render(name, scheme: scheme, content: view)))
            }
        }

        var manifest = "screenshot-renderer manifest (\(Date()))\n"
        for (name, ok) in results {
            manifest += "\(ok ? "OK" : "FAIL")  \(name)\n"
        }
        try? manifest.write(to: Self.outputRoot.appendingPathComponent("manifest.txt"), atomically: true, encoding: .utf8)

        let failed = results.filter { !$0.1 }.map(\.0)
        // 之前只断言「至少成功一张」，于是某页渲染挂了也照样绿。
        // 现在逐页要求成功：失败的名字会直接出现在 CI 日志里，截图管线才是真的守门。
        XCTAssertTrue(failed.isEmpty, "以下页面渲染失败：\(failed.joined(separator: ", "))")
        XCTAssertGreaterThan(results.count, 0, "截图管线跑空了")
    }
}
