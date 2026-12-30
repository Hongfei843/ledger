import AppIntents
import Foundation
import SwiftData
import UniformTypeIdentifiers

extension Notification.Name {
    static let intentOpenEntry = Notification.Name("ledger.intent.openEntry")
    static let intentImportScreenshot = Notification.Name("ledger.intent.importScreenshot")
}

enum IntentAction: String {
    case entry
    case screenshot
}

/// App Intent 与 App UI 之间的桥：通知 + UserDefaults 兜底（冷启动时通知可能来不及被接收）
enum IntentBridge {
    static let pendingKey = "intent.pendingAction"

    static func request(_ action: IntentAction) {
        UserDefaults.standard.set(action.rawValue, forKey: pendingKey)
        switch action {
        case .entry:
            NotificationCenter.default.post(name: .intentOpenEntry, object: nil)
        case .screenshot:
            NotificationCenter.default.post(name: .intentImportScreenshot, object: nil)
        }
    }

    static func takePending() -> IntentAction? {
        guard let raw = UserDefaults.standard.string(forKey: pendingKey) else { return nil }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        return IntentAction(rawValue: raw)
    }

    static func clearPending() {
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }
}

// MARK: - 打开记账

struct OpenEntryIntent: AppIntent {
    static var title: LocalizedStringResource = "记一笔"
    static var description = IntentDescription("打开轻账的记账面板，记一笔支出或收入。")
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentBridge.request(.entry)
        return .result()
    }
}

// MARK: - 截图记账

struct ScreenshotImportIntent: AppIntent {
    static var title: LocalizedStringResource = "截图记账"
    static var description = IntentDescription("把「轻账」文件夹里最新一张截图识别成记账草稿。")
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentBridge.request(.screenshot)
        return .result()
    }
}

/// 快捷指令直接传图（无 App Group 时的内存优先通道）：不写临时文件、不上传原图。
struct RecognizeScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "识别截图记账"
    static var description = IntentDescription("把传入的截图在本机识别成记账草稿，核对后入账。")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "截图", supportedContentTypes: [UTType.image])
    var image: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard IntentImageBridge.enqueue(image.data) else {
            return .result(dialog: IntentDialog(stringLiteral: "这张截图读不出来，换一张图片试试。"))
        }
        IntentBridge.request(.screenshot)
        return .result(dialog: IntentDialog(stringLiteral: "已在本机识别截图，打开轻账核对后入账。"))
    }
}

// MARK: - 记一笔（金额 / 分类 / 日期 / 备注 / 一句话 → CaptureDraft）

enum TransactionKindOption: String, AppEnum {
    case expense
    case income

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "收支类型"
    static var caseDisplayRepresentations: [TransactionKindOption: DisplayRepresentation] = [
        .expense: "支出",
        .income: "收入"
    ]
}

struct LogTransactionIntent: AppIntent {
    static var title: LocalizedStringResource = "记一笔（一句话或字段）"
    static var description = IntentDescription("用一句话或金额、分类、日期、备注记一笔，例如「记一笔 午饭 32」。")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "一句话", description: "例如：午饭 32 块，招行")
    var sentence: String?

    @Parameter(title: "金额", description: "钱数（元），例如 32.5")
    var amount: Double?

    @Parameter(title: "分类", description: "与轻账里的分类同名，例如 餐饮")
    var categoryName: String?

    @Parameter(title: "日期")
    var occurredAt: Date?

    @Parameter(title: "备注")
    var note: String?

    @Parameter(title: "商家", description: "商户或对方名称，例如 星巴克")
    var payee: String?

    @Parameter(title: "类型")
    var kind: TransactionKindOption?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let isIncome: Bool? = kind.map { $0 == .income }
        let form = CaptureForm(
            sentence: sentence,
            amountYuan: nil,
            amountMinor: amount.flatMap { Money.parse(String($0)) },
            categoryName: categoryName,
            date: occurredAt,
            dateString: nil,
            note: note,
            payee: payee,
            isIncome: isIncome,
            sourceText: nil
        )
        return await LogIntentRunner.run(form: form)
    }
}

/// 只带一个「一句话」参数：供快捷指令 / Siri 调用（参数在快捷指令里填写，或在 App 内用文字/语音入口）。
struct LogSentenceIntent: AppIntent {
    static var title: LocalizedStringResource = "一句话记一笔"
    static var description = IntentDescription("说一句话记一笔，例如「午饭 32 块，招行」。")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "一句话", description: "例如：午饭 32 块，招行")
    var sentence: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let sentence, !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .result(dialog: IntentDialog(stringLiteral: "请告诉我要记什么，例如：午饭 32。"))
        }
        let form = CaptureForm(sentence: sentence, sourceText: nil)
        return await LogIntentRunner.run(form: form)
    }
}

/// 快捷指令 / Siri 共用的执行流程：解析 → 幂等 → 锁边界 → 高置信直接入账 / 否则存草稿。
@MainActor
enum LogIntentRunner {
    /// 显式写出 `.result(dialog:)` 的底层具体类型：避免在外层 perform 里与 opaque 返回混用。
    static func run(form: CaptureForm) async -> IntentResultContainer<Never, Never, Never, IntentDialog> {
        // 幂等：同一句话同一分钟内只处理一次（Siri 重试 / 快捷指令连点）
        let token = CaptureIdempotency.token(source: .intent, text: form.composedText, now: Date())
        guard CaptureIdempotency.shouldAccept(token) else {
            return .result(dialog: IntentDialog(stringLiteral: "刚才这句已经记过了。"))
        }

        guard let loaded = IntentCaptureLoader.load() else {
            return .result(dialog: IntentDialog(stringLiteral: "轻账的数据还没准备好，请先打开一次 App。"))
        }

        let draft = form.makeDraft(catalog: loaded.catalog, source: .intent, now: Date())

        // 锁边界：开启应用锁时，解锁前绝不直接落库，也不在 Siri 里回显金额。
        let locked = UserDefaults.standard.bool(forKey: "security.lockEnabled")
        if locked {
            CaptureDraftStore.save(draft)
            return .result(dialog: IntentDialog(stringLiteral: "轻账已锁定，已把这句话存为待确认草稿，解锁后核对入账。"))
        }

        // 高置信（金额 ≥0.9 且分类 ≥0.8）→ 直接入账，0 额外点击；回到 App 后展示 5 秒撤销条。
        if draft.canAutoCommit, let bookId = loaded.bookId {
            do {
                let outcome = try CaptureWriter.commit(
                    draft,
                    context: loaded.context,
                    bookId: bookId,
                    accounts: loaded.accounts,
                    categories: loaded.categories,
                    fallbackAccountId: CaptureDefaults.lastAccountId
                )
                CaptureDefaults.lastAccountId = draft.accountId
                if let categoryId = draft.categoryId, draft.type != .income {
                    CaptureDefaults.lastCategoryId = categoryId
                }
                CaptureDraftStore.saveAutoCommit(
                    AutoCommitReceipt(txnId: outcome.txnId, message: outcome.message, createdAt: Date())
                )
                return .result(dialog: IntentDialog(stringLiteral: outcome.message + "，5 秒内可在轻账里撤销。"))
            } catch {
                // 红线：保存失败不能吞。明确告知写入失败并落草稿，解锁/打开后核对再入账。
                CaptureDraftStore.save(draft)
                return .result(dialog: IntentDialog(stringLiteral: "写入没有成功，已把这句话存为待确认草稿，打开轻账核对后再入账。"))
            }
        }

        // 低置信 / 无法直接写入 → 存成待确认草稿，打开 App 后由确认卡处理
        CaptureDraftStore.save(draft)
        return .result(dialog: IntentDialog(stringLiteral: "已打开轻账，请确认后入账。"))
    }
}

/// 意图里的同步读写：容器 + 当前账本 + 词法目录。
@MainActor
enum IntentCaptureLoader {
    struct Loaded {
        let container: ModelContainer
        let context: ModelContext
        let bookId: UUID?
        let accounts: [Account]
        let categories: [Category]
        let catalog: CaptureCatalog
    }

    @MainActor
    static func load() -> Loaded? {
        guard let container = ModelContainerFactory.make() else { return nil }
        let context = ModelContext(container)
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let bookId = BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        var catalog = CaptureCatalog.make(categories: categories, accounts: accounts, rules: rules, bookId: bookId)
        catalog.lastAccountId = CaptureDefaults.lastAccountId
        catalog.lastCategoryId = CaptureDefaults.lastCategoryId
        return Loaded(
            container: container,
            context: context,
            bookId: bookId,
            accounts: accounts,
            categories: categories,
            catalog: catalog
        )
    }
}

// MARK: - 本月支出（不打开 App，直接播报）

struct MonthlySpendingIntent: AppIntent {
    static var title: LocalizedStringResource = "本月支出"
    static var description = IntentDescription("播报本月支出、收入和结余，不用打开 App。")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Siri 不需要打开 App 也能播报，但开启应用锁时不能绕过锁暴露金额。
        guard !UserDefaults.standard.bool(forKey: "security.lockEnabled") else {
            return .result(dialog: "轻账已锁定，请先解锁 App 后再查询。")
        }
        guard let container = ModelContainerFactory.make() else {
            return .result(dialog: "轻账的数据还没准备好。")
        }
        let context = ModelContext(container)
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let currentBookId = BookScope.currentId ?? books.first(where: { $0.isDefault })?.id ?? books.first?.id
        let txns = ((try? context.fetch(FetchDescriptor<Txn>())) ?? []).filter {
            $0.deletedAt == nil && (currentBookId == nil || $0.bookId == currentBookId)
        }
        let claims = (try? context.fetch(FetchDescriptor<Claim>())) ?? []
        let summary = StatsEngine.summary(
            range: AppCalendar.monthInterval(containing: Date()),
            caliber: .cashFlow,
            txns: txns,
            claims: claims
        )
        let text = "本月支出 \(Money.formatPlain(summary.expenseMinor)) 元，收入 \(Money.formatPlain(summary.incomeMinor)) 元，结余 \(Money.formatPlain(summary.balanceMinor)) 元。"
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

// MARK: - 快捷指令/Spotlight 自动注册

struct LedgerAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogSentenceIntent(),
            phrases: [
                "用\(.applicationName)记一笔",
                "\(.applicationName)记一笔"
            ],
            shortTitle: "一句话记账",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenEntryIntent(),
            phrases: [
                "\(.applicationName)打开记账",
                "\(.applicationName)手动记一笔"
            ],
            shortTitle: "打开记账面板",
            systemImageName: "keyboard"
        )
        AppShortcut(
            intent: ScreenshotImportIntent(),
            phrases: [
                "\(.applicationName)截图记账"
            ],
            shortTitle: "截图记账",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: RecognizeScreenshotIntent(),
            phrases: [
                "\(.applicationName)识别截图"
            ],
            shortTitle: "识别截图记账",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: MonthlySpendingIntent(),
            phrases: [
                "\(.applicationName)本月支出",
                "\(.applicationName)这个月花了多少"
            ],
            shortTitle: "本月支出",
            systemImageName: "chart.pie"
        )
    }
}