import SwiftUI
import SwiftData
import PhotosUI
import Combine
import UIKit
import CoreData

enum LedgerTab: Int, Hashable, CaseIterable {
    case today, insights, assets, settings

    var title: String {
        switch self {
        case .today: "今天"
        case .insights: "洞察"
        case .assets: "资产"
        case .settings: "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .insights: "chart.bar"
        case .assets: "building.columns"
        case .settings: "gearshape"
        }
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Theme.accentHexKey) private var accentHex: String = Theme.defaultAccentHex
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
    @AppStorage("onboarding.completed") private var onboardingCompleted = false
    @AppStorage("security.lockEnabled") private var lockEnabled = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var unlocked = false
    @State private var showPrivacyShield = false
    /// 上一次的 scenePhase：用来判断这次 .inactive 是「要走后台」还是「刚从后台回来」。
    @State private var previousPhase: ScenePhase = .background
    /// 进程启动后是否已经真正到过前台。冷启动那次 .inactive 不需要遮罩。
    @State private var hasActivatedOnce = false

    @State private var showOnboarding = false
    @State private var showQuickEntry = false
    /// 锁屏期间来自 Siri / 桌面快捷方式的动作，解锁后再执行，避免余额与表单暴露在锁屏之上。
    @State private var pendingQuickEntry = false
    @State private var selectedTab: LedgerTab = .today
    @State private var visitedTabs: Set<LedgerTab> = [.today]
    /// 明细主卡点「净资产」要切到资产页，用这个信号源下发，避免再叠一层资产总览
    @StateObject private var tabRouter = TabRouter.shared
    /// 二级页 push 时收起自定义底栏（按 Tab 独立计数），由各 Tab 栈内二级页通过修饰器上报。
    @StateObject private var tabBarState = LedgerTabBarState()
    /// Hero 横滑 / 月份胶片搓动与根层切页手势的互斥协调器。
    @StateObject private var swipeArbiter = TabSwipeArbiter()
    /// 根层横滑速度采样（单位 pt/s）。
    @State private var rootSwipeVelocityX = PanVelocityEstimator()
    @State private var lastTabSwitchAdjacent = true
    /// 跨页撤销（软删 / 状态流转 / 编辑快照），由根视图统一显示 5 秒撤销条。
    @ObservedObject private var undoCenter = UndoCenter.shared

    /// 从系统「分享到本应用」或「用其他应用打开」传进来的文件
    @State private var sharedFile: SharedFile?
    /// 分享进来的备份文件走恢复页，不再被当成 CSV 去解析
    @State private var sharedBackup: SharedFile?
    /// 收到的文件先挂成顶部提示条，用户点一下才开弹窗。
    @State private var incomingFile: IncomingFile?
    @State private var pendingIncomingFile: IncomingFile?
    @State private var didScanDeliveredFiles = false
    /// 同一份文件在 30 秒内只处理一次：系统可能既走 delegate 又走 onOpenURL
    @State private var recentHandledFiles: [String: Date] = [:]
    /// 已经处理过的 Inbox 投递文件名，避免每次回前台都重复弹
    @State private var handledInboxFiles: Set<String> = []

    // MARK: - 阶段 1：统一采集与入口

    @State private var showImport = false
    @State private var showVoice = false
    @State private var showTextCapture = false
    @State private var showPhotoPicker = false
    @State private var photoSelection: PhotosPickerItem?
    /// 统一确认卡草稿（语音 / 文本 / 截图 / 快捷指令 / 链接）
    @State private var confirmDraft: CaptureDraft?
    /// 上次在确认卡点「保存，再记一笔」（确认卡收起后再打开空白记账面板）
    @State private var pendingContinueEntry = false
    /// 从语音 / 文本 sheet 里产出、等 sheet 收起后再呈现的草稿
    @State private var pendingSheetDraft: CaptureDraft?
    /// 入账后的 5 秒撤销条
    @State private var undoReceipt: AutoCommitReceipt?
    @State private var undoTimer: Task<Void, Never>?
    @State private var toast: String?
    @State private var toastTimer: Task<Void, Never>?
    /// 手动记一笔保存后的短消息，作为撤销条文案的一部分。
    @State private var entrySavedMessage = ""

    @State private var importHint: String?

    /// 四个常驻页面：今天 / 洞察 / 资产 / 设置。
    private var tabsView: some View {
        ZStack {
            tabLayer(.today) {
                TodayHomeView(
                    onQuickEntry: { presentEntry() },
                    onVoice: { showVoice = true },
                    onText: { showTextCapture = true },
                    onScreenshot: { showPhotoPicker = true },
                    onImport: { showImport = true },
                    onSwitchTab: { tab in switchToTab(tab) },
                    swipeArbiter: swipeArbiter
                )
            }
            .environment(\.ledgerOwnerTab, .today)
            .environment(\.ledgerTabBarState, tabBarState)
            .environment(\.ledgerIsActiveTab, selectedTab == .today)

            tabLayer(.insights) { StatsView() }
                .environment(\.ledgerOwnerTab, .insights)
                .environment(\.ledgerTabBarState, tabBarState)
                .environment(\.ledgerIsActiveTab, selectedTab == .insights)

            tabLayer(.assets) { AssetsHomeView() }
                .environment(\.ledgerOwnerTab, .assets)
                .environment(\.ledgerTabBarState, tabBarState)
                .environment(\.ledgerIsActiveTab, selectedTab == .assets)

            tabLayer(.settings) { SettingsView() }
                .environment(\.ledgerOwnerTab, .settings)
                .environment(\.ledgerTabBarState, tabBarState)
                .environment(\.ledgerIsActiveTab, selectedTab == .settings)
        }
        .simultaneousGesture(rootTabSwipeGesture)
    }

    /// 根层横滑切页手势：只在根页（无 push 详情页）、无弹层、无子视图横滑时响应，且要求明显横向偏置不抢竖滑。
    private var rootTabSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                rootSwipeVelocityX.record(time: value.time.timeIntervalSince1970, value: value.translation.width)
            }
            .onEnded { value in
                let vx = rootSwipeVelocityX.velocityPerSecond
                rootSwipeVelocityX.reset()
                let dx = Double(value.translation.width)
                let dy = Double(value.translation.height)
                guard abs(dx) > abs(dy) * 1.4 else { return }
                let sheetOpen = showQuickEntry || showImport || showVoice || showTextCapture || showOnboarding || confirmDraft != nil
                guard TabTransitionPlan.canSwipeTabs(
                    detailOpen: tabBarState.hiddenTabs.contains(selectedTab),
                    sheetOpen: sheetOpen,
                    childHorizontalDragActive: swipeArbiter.childHorizontalActive
                ) else { return }
                if let target = TabTransitionPlan.targetTabOnSwipe(current: selectedTab, translationX: dx, velocityX: vx) {
                    switchToTab(target)
                }
            }
    }

    /// 统一跨页切换：相邻走短弹簧过渡，跨多页直接瞬移不横扫中间页；支持 TabRouter / 页内关联按钮共用。
    private func switchToTab(_ tab: LedgerTab) {
        guard tab != selectedTab else { return }
        let adjacent = TabTransitionPlan.isAdjacent(selectedTab, to: tab)
        lastTabSwitchAdjacent = adjacent
        visitedTabs.insert(tab)
        if adjacent && !reduceMotion {
            withAnimation(Theme.Motion.springStandard) {
                selectedTab = tab
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedTab = tab
            }
        }
    }

    var body: some View { bodyStage2 }

    /// 第一段：Tab 骨架与文件分享壳。
    private var bodyStage1: some View {
        tabsView
            .tint(Theme.accent)
            .dynamicTypeSize(.xSmall ... .accessibility2)
            .onChange(of: tabRouter.pending) { _, pending in
                guard let pending else { return }
                switchToTab(pending)
                tabRouter.consume()
            }
        // 自定义 5 槽 Tab 栏占据底部安全区；子页面 push 二级页底栏收起时自动把这段安全区还给内容。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !tabBarState.hiddenTabs.contains(selectedTab) {
                LedgerFloatingTabBar(
                    selection: Binding(
                        get: { selectedTab },
                        set: { newTab in switchToTab(newTab) }
                    ),
                    onEntry: { presentEntry() }
                )
            }
        }
        .onChange(of: accentHex) { _, _ in Haptics.selection() }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .sharedFileSheets(csv: $sharedFile, backup: $sharedBackup)
        .overlay(alignment: .top) {
            if let incomingFile {
                IncomingFileBanner(
                    fileName: incomingFile.url.lastPathComponent,
                    subtitle: incomingFile.kind == .backup
                        ? "备份已放进「轻账 → 导入」，点这里开始恢复"
                        : "账单已放进「轻账 → 导入」，点这里开始导入",
                    actionTitle: incomingFile.kind == .backup ? "去恢复" : "去导入",
                    onAction: { openIncoming() },
                    onDismiss: { self.incomingFile = nil }
                )
                .padding(.top, 6)
            }
        }
    }

    /// 第二段：四个采集/设置 sheet + 相册选择 + 提示 alert。
    /// 表达式拆成多个小组，避免单个 View 链类型检查超时（CI 226 / 464 实测）。
    private var bodyStage2: some View {
        bodyStage3
            .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openFileNotification)) { note in
                if let url = note.object as? URL { handleIncomingFileURL(url) }
            }
            .task { await boot() }
    }

    private var bodyStage3: some View {
        bodyStage4
            .onReceive(NotificationCenter.default.publisher(for: .captureDraftReady)) { _ in
                takePendingCaptureDrafts()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                // 系统在窗口真正显示之前就发这个通知：此刻撤掉遮罩，用户看不到「内容已隐藏」的那一帧；
                // 后台期间遮罩一直盖着，任务切换器的快照仍然受保护。
                showPrivacyShield = false
                // 回前台补一次修订号：后台期间 CloudKit/自动保存的变化不会留在旧快照上。
                LedgerDataRevision.shared.bump()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave).receive(on: RunLoop.main)) { _ in
                // SwiftData 底层保存（含自动保存与外部存储变更）统一刷新快照修订号。
                LedgerDataRevision.shared.bump()
            }
            .onReceive(NotificationCenter.default.publisher(for: AppDelegate.quickActionNotification)) { note in
                if let type = note.object as? String { handleQuickAction(type) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .intentOpenEntry)) { _ in
                IntentBridge.clearPending()
                presentEntry()
            }
            .onReceive(NotificationCenter.default.publisher(for: .intentImportScreenshot)) { _ in
                IntentBridge.clearPending()
                importScreenshotFromInbox()
            }
    }

    private var bodyStage4: some View {
        overlayStage
            .onChange(of: selectedTab) { _, newTab in
                visitedTabs.insert(newTab)
            }
            .onChange(of: showOnboarding) { _, showing in
                if !showing { takePendingCaptureDrafts() }
            }
            .onChange(of: unlocked) { _, didUnlock in
                guard didUnlock else { return }
                takePendingCaptureDrafts()
                if pendingQuickEntry {
                    pendingQuickEntry = false
                    showQuickEntry = true
                }
                if let file = pendingIncomingFile {
                    pendingIncomingFile = nil
                    incomingFile = file
                }
            }
    }

    private var overlayStage: some View {
        coverStage
            .overlay {
                if lockEnabled && !unlocked {
                    LockScreenView { unlocked = true }
                }
            }
            .animation(nil, value: unlocked)
            .overlay {
                if showPrivacyShield {
                    PrivacyShieldView()
                }
            }
            .overlay(alignment: .bottom) {
                undoOverlay
            }
            .persistenceFailureBanner()
            .onChange(of: scenePhase) { _, phase in
                handleScenePhase(phase)
            }
    }

    private var coverStage: some View {
        sheetsStage
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView()
            }
            // 中央记一笔：圆角底部弹窗（不切 Tab），M2 再做面板内布局完全重做。
            .sheet(isPresented: $showQuickEntry, onDismiss: {
                extendUndoWindow()
                takePendingCaptureDrafts()
            }) {
                EntrySheet(
                    onSaved: { entrySavedMessage = $0 },
                    onSavedTxn: { txn in
                        let detail = entrySavedMessage.isEmpty ? "已记一笔" : "已记一笔 · \(entrySavedMessage)"
                        handleCommitted(AutoCommitReceipt(txnId: txn.id, message: detail, createdAt: Date()))
                    }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
            }
    }

    private var sheetsStage: some View {
        bodyStage1
            .sheet(isPresented: $showImport) {
                NavigationStack {
                    ImportView(showsCloseButton: true)
                }
            }
            .sheet(isPresented: $showVoice, onDismiss: { deliverPendingSheetDraft() }) {
                VoiceCaptureSheet(catalog: makeCatalog(), onDraft: { draft in
                    pendingSheetDraft = draft
                })
            }
            .sheet(isPresented: $showTextCapture, onDismiss: { deliverPendingSheetDraft() }) {
                TextCaptureSheet(catalog: makeCatalog(), onDraft: { draft in
                    pendingSheetDraft = draft
                })
            }
            .sheet(item: $confirmDraft, onDismiss: {
                if pendingContinueEntry {
                    pendingContinueEntry = false
                    // 等确认卡完全收起后再打开记账面板，避免 sheet 与 fullScreenCover 同一帧切换被吞。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showQuickEntry = true
                    }
                } else {
                    // 队列里还有下一条草稿（连续快捷指令 / URL）时，等当前确认卡收起后再弹下一张。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        takePendingCaptureDrafts()
                    }
                }
            }) { draft in
                CaptureConfirmSheet(
                    draft: draft,
                    onCommitted: { outcome in
                        handleCommitted(AutoCommitReceipt(txnId: outcome.txnId, message: outcome.message, createdAt: Date()))
                    },
                    onCommittedAndContinue: { outcome in
                        pendingContinueEntry = true
                        handleCommitted(AutoCommitReceipt(txnId: outcome.txnId, message: outcome.message, createdAt: Date()))
                    }
                )
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoSelection, matching: .images)
            .onChange(of: photoSelection) { _, item in
                handlePhotoSelection(item)
            }
            .alert(
                "截图导入",
                isPresented: Binding(
                    get: { importHint != nil },
                    set: { if !$0 { importHint = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importHint ?? "")
            }
    }

    /// 启动自检（原 `.task` 内联体抽出，降低视图表达式的类型检查负担）。
    private func boot() async {
        SeedData.bootstrapIfNeeded(context: context)
        ReimbursementSettlementService.backfillMissingShortfalls(context: context)
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let statements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
        let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        for account in accounts where account.type.isCreditLike && account.deletedAt == nil {
            StatementSettlementService.rebuild(
                accountId: account.id,
                transactions: allTxns,
                statements: statements
            )
        }
        PersistenceGuard.save(context, "启动自检重建账单")
        // 回收站：超过 30 天的软删除流水在启动时清理
        _ = TrashService.purgeExpired(context: context)
        NotificationService.reschedule(context: context)
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let liveBooks = books.filter { $0.deletedAt == nil }
        if let current = BookScope.currentId, liveBooks.contains(where: { $0.id == current }) {
            // 当前账本有效
        } else if let book = liveBooks.first(where: { $0.isDefault }) ?? liveBooks.first {
            BookScope.setCurrent(book.id)
        }
        if let pending = UserDefaults.standard.string(forKey: AppDelegate.pendingQuickActionKey) {
            handleQuickAction(pending)
        }
        if let action = IntentBridge.takePending() {
            switch action {
            case .entry: presentEntry()
            case .screenshot: importScreenshotFromInbox()
            }
        }
        // 补记周期交易（房租、订阅等），失败不影响启动
        _ = RecurringService.run(context: context)
        if !onboardingCompleted {
            showOnboarding = true
        }
        // 冷启动兜底：从「文件」分享进来时偶尔会先走启动流程、onOpenURL 被吞掉，
        // 系统投递到 Documents/Inbox 的那份还留着，这里补一次分流。
        if !didScanDeliveredFiles {
            didScanDeliveredFiles = true
            processDeliveredFiles()
        }
        // 快捷指令拉起 App 时，识别结果可能比 UI 晚一点点
        try? await Task.sleep(nanoseconds: 600_000_000)
        takePendingCaptureDrafts()
    }

    // MARK: - 撤销条 / 轻提示

    private func undoBar(
        message: String,
        actionTitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(message)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.warning)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 52)
        .background(Theme.cardBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
        .padding(.horizontal, Theme.Spacing.l)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var undoOverlay: some View {
        VStack(spacing: 8) {
            if let action = undoCenter.action {
                undoBar(
                    message: action.message,
                    actionTitle: action.undoTitle,
                    icon: "arrow.uturn.backward.circle.fill",
                    tint: Theme.warning
                ) {
                    performUndoAction()
                }
            } else if let undoReceipt {
                undoBar(
                    message: undoReceipt.message,
                    actionTitle: "撤销",
                    icon: "checkmark.circle.fill",
                    tint: Theme.income
                ) {
                    undoLastCommit()
                }
            }
            if let toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    // 2.0 实色纸面胶囊：单层细边、零阴影零底唇，文字零重影。
                    .background(Theme.cardBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityLabel(toast)
            }
        }
        // 二级页底栏已收起时贴近底部 16pt；根页则抬到底栏上方，避免压住 Tab。
        .padding(.bottom, tabBarState.hiddenTabs.contains(selectedTab) ? 16 : Theme.Layout.tabBarHeight + 14)
        .animation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion), value: undoReceipt)
        .animation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion), value: undoCenter.action?.id)
        .animation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion), value: toast)
    }

    /// 执行跨页撤销条上的动作：先取走再执行，防止连点执行两次。
    private func performUndoAction() {
        guard let entry = undoCenter.consumeAction() else { return }
        entry.action()
        Haptics.tap()
        showToast("已撤销")
    }

    private func handleCommitted(_ receipt: AutoCommitReceipt) {
        showUndo(receipt)
    }

    private func showUndo(_ receipt: AutoCommitReceipt) {
        Haptics.success()
        toast = nil
        // 最新的保存动作优先：如果 5 秒内还挂着上一笔编辑/软删的撤销条，先让位给新保存。
        undoCenter.clearAction()
        undoReceipt = receipt
        undoTimer?.cancel()
        undoTimer = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if undoReceipt?.txnId == receipt.txnId { undoReceipt = nil }
            }
        }
    }

    /// 打开空白记账面板期间撤销条被盖住；面板收起后重新给满 5 秒，避免连续记账时错过撤销。
    private func extendUndoWindow() {
        guard let receipt = undoReceipt else { return }
        undoTimer?.cancel()
        undoTimer = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if undoReceipt?.txnId == receipt.txnId { undoReceipt = nil }
            }
        }
    }

    private func undoLastCommit() {
        guard let receipt = undoReceipt else { return }
        undoTimer?.cancel()
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        if CaptureWriter.softDelete(txnId: receipt.txnId, context: context, accounts: accounts) {
            undoReceipt = nil
            Haptics.tap()
            showToast("已撤销，可在「回收站」30 天内恢复")
        }
    }

    private func showToast(_ message: String) {
        toast = message
        UIAccessibility.post(notification: .announcement, argument: message)
        toastTimer?.cancel()
        toastTimer = Task {
            try? await Task.sleep(nanoseconds: 1_650_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if toast == message { toast = nil }
            }
        }
    }

    // MARK: - 采集入口

    private func makeCatalog() -> CaptureCatalog {
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let bookId = BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
        return CaptureCatalog.load(
            context: context,
            bookId: bookId,
            lastAccountId: CaptureDefaults.lastAccountId,
            lastCategoryId: CaptureDefaults.lastCategoryId
        )
    }

    private func commitDraft(_ draft: CaptureDraft) throws -> CaptureWriter.CommitOutcome {
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
        let bookId = BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
        guard let bookId else { throw CaptureWriter.CommitError.noAccount }
        let outcome = try CaptureWriter.commit(
            draft,
            context: context,
            bookId: bookId,
            accounts: accounts,
            categories: categories,
            fallbackAccountId: CaptureDefaults.lastAccountId
        )
        CaptureDefaults.lastAccountId = draft.accountId
        if let categoryId = draft.categoryId, draft.type != .income {
            CaptureDefaults.lastCategoryId = categoryId
        }
        return outcome
    }

    /// 统一呈现草稿：能免确认且来自可信来源时直接入账并弹 5 秒撤销条；否则弹确认卡；锁定/引导中先存队列。
    private func presentDraft(_ draft: CaptureDraft, autoCommitIfPossible: Bool) {
        if showOnboarding || (lockEnabled && !unlocked) {
            CaptureDraftStore.save(draft)
            return
        }
        if autoCommitIfPossible && draft.canAutoCommit {
            do {
                let outcome = try commitDraft(draft)
                showUndo(AutoCommitReceipt(txnId: outcome.txnId, message: outcome.message, createdAt: Date()))
                return
            } catch {
                // 写路径不吞错：告诉用户为什么没自动入账，并落回确认卡让他们核对后重试。
                importHint = "自动入账没成功：\(error.localizedDescription) 请在确认卡核对后再点保存。"
            }
        }
        confirmDraft = draft
    }

    /// 语音 / 文本 sheet 收起后，把待处理的草稿交出去（避免 sheet 叠 sheet 被吞）。
    private func deliverPendingSheetDraft() {
        guard let draft = pendingSheetDraft else { return }
        pendingSheetDraft = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            presentDraft(draft, autoCommitIfPossible: true)
        }
    }

    private func handlePhotoSelection(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            defer { photoSelection = nil }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                importHint = "这张照片读不出来，换一张试试。"
                return
            }
            guard let draft = await ScreenshotImportService.makeCaptureDraft(fromImageData: data, catalog: makeCatalog()) else {
                importHint = "这张照片识别不了，换一张支付截图试试。"
                return
            }
            presentDraft(draft, autoCommitIfPossible: false)
        }
    }

    private func takePendingCaptureDrafts() {
        guard !showOnboarding, !(lockEnabled && !unlocked) else { return }
        if let receipt = CaptureDraftStore.takeAutoCommit() {
            showUndo(receipt)
        }
        if confirmDraft == nil, !showVoice, !showTextCapture, let draft = CaptureDraftStore.take() {
            presentDraft(draft, autoCommitIfPossible: true)
        }
    }

    // MARK: - 前后台与隐私遮罩

    /// 隐私遮罩只在「确实要离开前台」时出现：
    /// 1) 冷启动时系统会先给一次 .inactive，这时屏幕上还没有账目，不再弹遮罩（消除开机闪一下「内容已隐藏」）；
    /// 2) 从后台回来时，系统同样先给一次 .inactive，但此时隐私快照已经拍完，直接撤掉遮罩，不再多留半秒。
    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            hasActivatedOnce = true
            showPrivacyShield = false
            takePendingCaptureDrafts()
            // 从「文件」App 直接点开文件时，App 往往是被拉到前台而不是新启动，
            // 这时 onOpenURL 与 delegate 都可能漏，回前台补一次
            processDeliveredFiles()
        case .inactive:
            if previousPhase == .background {
                showPrivacyShield = false
            } else if hasActivatedOnce {
                // 正在被系统盖住（任务切换器 / 通知中心 / 锁屏），先遮住再让系统截图
                showPrivacyShield = true
            }
        case .background:
            showPrivacyShield = true
            unlocked = false
        @unknown default:
            break
        }
        previousPhase = phase
    }

    // MARK: - 快速启动（长按桌面图标）

    /// 记账面板统一入口：应用锁未解除时暂存动作，解锁后再弹出。
    private func presentEntry() {
        if lockEnabled && !unlocked {
            pendingQuickEntry = true
            return
        }
        pendingQuickEntry = false
        showQuickEntry = true
    }

    /// 分享进来的文件同样受应用锁保护。
    private func queueIncoming(_ file: IncomingFile) {
        if lockEnabled && !unlocked {
            pendingIncomingFile = file
            return
        }
        incomingFile = file
        Haptics.tap()
    }

    /// 用户点「去恢复 / 去导入」时才开对应的弹窗
    private func openIncoming() {
        guard let file = incomingFile else { return }
        incomingFile = nil
        switch file.kind {
        case .backup:
            sharedBackup = SharedFile(url: file.url)
        default:
            sharedFile = SharedFile(url: file.url)
        }
    }

    private func handleQuickAction(_ type: String) {
        UserDefaults.standard.removeObject(forKey: AppDelegate.pendingQuickActionKey)
        switch type {
        case AppDelegate.entryAction:
            presentEntry()
        case AppDelegate.screenshotAction:
            importScreenshotFromInbox()
        default:
            break
        }
    }

    // MARK: - 截图 / 文件入口

    /// 只有进过的页才真正建视图树：首次启动不再一次性渲染全部 Tab 的 List。
    /// 未进过的页先占一个等大的透明层，打开时再补上。
    private func tabLayer<Content: View>(_ tab: LedgerTab, @ViewBuilder content: () -> Content) -> some View {
        ZStack {
            if visitedTabs.contains(tab) {
                TabContentHost(content: content())
            } else {
                Color.clear
            }
        }
            .opacity(selectedTab == tab ? 1 : 0)
            .animation(Theme.Motion.resolved(lastTabSwitchAdjacent ? Theme.Motion.quick : nil, reduceMotion: reduceMotion), value: selectedTab)
            .allowsHitTesting(selectedTab == tab)
            // 不整层隐藏：切 Tab 后 VoiceOver 仍能进入当前页；不可见层由透明度与命中测试隔离。
            .accessibilityElement(children: selectedTab == tab ? .contain : .ignore)
    }

    private func handleIncomingURL(_ url: URL) {
        if url.scheme == "ledger" {
            if url.host == "import-screenshot" {
                importScreenshotFromInbox()
            } else if url.host == "add" || url.path.lowercased().hasPrefix("/add") {
                if let draft = CaptureURLParser.handle(url, catalog: makeCatalog()) {
                    presentDraft(draft, autoCommitIfPossible: true)
                }
            }
            return
        }

        if url.isFileURL {
            if ScreenshotInbox.isImageFile(url) {
                importScreenshot(fromFileURL: url)
                return
            }
            handleIncomingFileURL(url)
            return
        }

        // 非 file URL 不该被当成 CSV 文件读取（Info.plist 收敛后也不应再出现），直接忽略。
    }

    /// 把系统递进来的文件补上：先吃 delegate 缓存的 URL，再扫一遍 Inbox 里没处理过的投递。
    private func processDeliveredFiles() {
        if let pending = AppDelegate.takePendingFileURL() {
            handleIncomingFileURL(pending)
            return
        }
        let delivered = FileInbox.candidates()
            .first { $0.url.path.hasPrefix(FileInbox.systemInbox.path) && !handledInboxFiles.contains($0.name) }
        if let delivered {
            handledInboxFiles.insert(delivered.name)
            handleIncomingFileURL(delivered.url)
        }
    }

    /// 同一份文件 30 秒内只处理一次
    private func isDuplicateDelivery(_ url: URL) -> Bool {
        let now = Date()
        recentHandledFiles = recentHandledFiles.filter { now.timeIntervalSince($0.value) < 30 }
        guard recentHandledFiles[url.path] != nil else {
            recentHandledFiles[url.path] = now
            return false
        }
        return true
    }

    /// 分享 / 「用其他应用打开」的统一下游。
    private func handleIncomingFileURL(_ url: URL) {
        guard !isDuplicateDelivery(url) else { return }
        let kind = FileInbox.kind(of: url)

        let resolved = (try? FileInbox.importableCopy(of: url))
            ?? (try? FileInbox.importableDataCopy(of: url))
        guard let copy = resolved else {
            importHint = "文件读不出来。\n把它放进「文件 App → 我的 iPhone → 轻账 → 导入」，再从应用内导入。"
            return
        }

        switch kind {
        case .backup:
            queueIncoming(IncomingFile(url: copy, kind: .backup))
        case .image:
            importScreenshot(fromFileURL: copy)
        default:
            queueIncoming(IncomingFile(url: copy, kind: kind))
        }
    }

    /// 快捷指令截图草稿：内存 IntentFile 优先，缺失时才回退「轻账」目录最新图。
    private func importScreenshotFromInbox() {
        Task {
            if let payload = IntentImageBridge.take(),
               let image = UIImage(data: payload.data) {
                let draft = await ScreenshotImportService.makeCaptureDraft(from: image, catalog: makeCatalog())
                presentDraft(draft, autoCommitIfPossible: false)
                return
            }
            guard let found = ScreenshotInbox.latestImage() else {
                importHint = "没找到刚保存的截图。\n在快捷指令里把截图「存储文件」到「我的 iPhone → 轻账」，再打开本应用。"
                return
            }
            let draft = await ScreenshotImportService.makeCaptureDraft(from: found.image, catalog: makeCatalog())
            ScreenshotInbox.consume(found.url)
            presentDraft(draft, autoCommitIfPossible: false)
        }
    }

    private func importScreenshot(fromFileURL url: URL) {
        Task {
            guard let draft = await ScreenshotImportService.makeCaptureDraft(fromFileURL: url, catalog: makeCatalog()) else {
                importHint = "这张文件读不出来，换一张图片试试。"
                return
            }
            presentDraft(draft, autoCommitIfPossible: false)
        }
    }
}

/// 常驻页面在父视图重建时跳过 body 重算。
private struct TabContentHost<Content: View>: View, Equatable {
    let content: Content

    static func == (lhs: TabContentHost<Content>, rhs: TabContentHost<Content>) -> Bool { true }

    var body: some View { content }
}
