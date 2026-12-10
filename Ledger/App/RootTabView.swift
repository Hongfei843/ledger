import SwiftUI
import SwiftData
import Combine
import UIKit

enum LedgerTab: Int, Hashable {
    case transactions, stats, claims, assets, settings

    var title: String {
        switch self {
        case .transactions: "明细"
        case .stats: "统计"
        case .claims: "报销"
        case .assets: "资产"
        case .settings: "我的"
        }
    }

    var systemImage: String {
        switch self {
        case .transactions: "list.bullet.rectangle"
        case .stats: "chart.pie"
        case .claims: "doc.text"
        case .assets: "building.columns"
        case .settings: "person"
        }
    }
}

struct LedgerFloatingTabBar: View {
    @Binding var selection: LedgerTab
    /// 选中胶囊用同一份几何在五个位置之间滑动，而不是每个位置各画一个。
    @Namespace private var pill

    private let tabs: [LedgerTab] = [.transactions, .stats, .claims, .assets, .settings]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    guard selection != tab else { return }
                    Haptics.selection()
                    // 只在赋值自身做计时；动画只交给下方胶囊，避免整棵树进入动画事务。
                    // 标签带上目标页：设置页据此告诉用户「慢的是哪一页」，否则只知道一个总数没法定位。
                    let started = CACurrentMediaTime()
                    PerfMetrics.measureFrameCommit("tabSwitch:\(tab.title)") {
                        selection = tab
                    }
                    // 同步构建耗时：不含胶囊动画，用来区分「真的卡」与「动画本来就这么长」。
                    DispatchQueue.main.async {
                        PerfMetrics.record("tabBuild:\(tab.title)", seconds: CACurrentMediaTime() - started)
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 17, weight: selection == tab ? .semibold : .regular))
                            .frame(height: 20)
                        Text(tab.title)
                            .font(.system(size: 11, weight: selection == tab ? .semibold : .medium, design: .rounded))
                    }
                    .foregroundStyle(selection == tab ? Theme.accent : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: Theme.Layout.tabBarHeight - 16)
                    .background {
                        if selection == tab {
                            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                .fill(Theme.accent.opacity(0.13))
                                .matchedGeometryEffect(id: "tabPill", in: pill)
                                // 动画只挂在胶囊几何上：页面切换本身不再有过渡，
                                // 否则五页全屏内容都要进动画事务，切换就会「等一下才出来」。
                                .animation(.spring(response: 0.22, dampingFraction: 0.9), value: selection)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .padding(6)
        // 玻璃底：材质负责模糊；浅色叠更透的页面底色保留材质感，深色更实保证文字对比。
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.tabBar, style: .continuous)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: Theme.Radius.tabBar, style: .continuous)
                    .fill(Theme.tabBarFill)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.tabBar, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.055), lineWidth: 0.5)
        )
        // 顶部一线高光，深色下能看出「一片玻璃」而不是一块灰矩形。
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: Theme.Radius.tabBar, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.14), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.05), radius: 16, x: 0, y: 6)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.bottom, 4)
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(Theme.accentHexKey) private var accentHex: String = Theme.defaultAccentHex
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
    @State private var selectedTab: LedgerTab = .transactions
    @State private var visitedTabs: Set<LedgerTab> = [.transactions]
    /// 明细主卡点「净资产」要切到资产页，用这个信号源下发，避免再叠一层资产总览
    @StateObject private var tabRouter = TabRouter.shared

    /// 从系统「分享到本应用」或「用其他应用打开」传进来的文件
    @State private var sharedFile: SharedFile?
    /// 分享进来的备份文件走恢复页，不再被当成 CSV 去解析
    @State private var sharedBackup: SharedFile?
    /// 收到的文件先挂成顶部提示条，用户点一下才开弹窗。
    /// 直接自动弹 sheet 时，如果 App 正在被系统拉起，弹窗会被吞掉——现象就是「毫无反应」。
    @State private var incomingFile: IncomingFile?
    @State private var pendingIncomingFile: IncomingFile?
    @State private var didScanDeliveredFiles = false
    /// 同一份文件在 30 秒内只处理一次：系统可能既走 delegate 又走 onOpenURL
    @State private var recentHandledFiles: [String: Date] = [:]
    /// 已经处理过的 Inbox 投递文件名，避免每次回前台都重复弹
    @State private var handledInboxFiles: Set<String> = []

    /// 截图识别待确认的草稿（快捷指令 / 相册 / 文件导入）
    @State private var importDraft: ScreenshotImportDraft?
    @State private var importHint: String?

    /// 五个常驻页面。拆出来是为了把单个表达式拆小，避免类型检查超时。
    private var tabsView: some View {
        ZStack {
            tabLayer(.transactions) { TransactionListView() }
            tabLayer(.stats) { StatsView() }
            tabLayer(.claims) { ClaimListView() }
            tabLayer(.assets) { AssetsHomeView() }
            tabLayer(.settings) { SettingsView() }
        }
    }

    var body: some View { bodyStage2 }

    /// 第一段：Tab 骨架与文件分享壳。
    private var bodyStage1: some View {
        // 不再使用系统 TabView，避免 iOS 26 即使隐藏 tabItem 仍残留空白胶囊背景。
        // 五页常驻可保留各自的导航与滚动状态，非当前页不接收触摸和辅助功能焦点。
        // 五页单独拆成 tabsView：整串修饰符放在一个表达式里会让类型检查超时（CI 225 实测）。
        tabsView
            .tint(Theme.accent)
            // 系统字号放到极大时会撑坏固定字号的卡片；夹到 accessibility2 为止，既尊重设置又不会散架。
            .dynamicTypeSize(.xSmall ... .accessibility2)
            // 明细页主卡的「净资产」不再压一层资产总览，直接切到资产 Tab。
            .onChange(of: tabRouter.pending) { _, pending in
                guard let pending else { return }
                selectedTab = pending
                tabRouter.consume()
            }
        // 自定义 Tab 栏占据底部安全区；子页面悬浮按钮据此避让，不再依赖系统 TabView。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            LedgerFloatingTabBar(selection: $selectedTab)
        }
        // 主题色变化只触发重绘，不重建根视图；否则导航栈、周期选择与滚动位置会全部复位。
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

    /// 第二段：弹窗、锁屏、生命周期。拆两段避免单个表达式类型检查超时（CI 226 实测）。
    private var bodyStage2: some View {
        bodyStage1
        .sheet(item: $importDraft) { draft in
            EntrySheet(prefill: EntrySheetPrefill(draft: draft))
                .presentationDetents([.large])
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
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView()
        }
        .sheet(isPresented: $showQuickEntry) {
            EntrySheet()
                .presentationDetents([.large])
        }
        .overlay {
            if lockEnabled && !unlocked {
                LockScreenView { unlocked = true }
                    .transition(.identity)
            }
        }
        .animation(nil, value: unlocked)
        .overlay {
            if showPrivacyShield {
                PrivacyShieldView()
            }
        }
        .persistenceFailureBanner()
        .onChange(of: selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: showOnboarding) { _, showing in
            if !showing { takePendingScreenshotDraft() }
        }
        .onChange(of: unlocked) { _, didUnlock in
            guard didUnlock else { return }
            takePendingScreenshotDraft()
            if pendingQuickEntry {
                pendingQuickEntry = false
                showQuickEntry = true
            }
            if let file = pendingIncomingFile {
                pendingIncomingFile = nil
                incomingFile = file
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenshotImportReady)) { _ in
            takePendingScreenshotDraft()
        }
        // 系统在窗口真正显示之前就发这个通知：此刻撤掉遮罩，用户看不到「内容已隐藏」的那一帧；
        // 后台期间遮罩一直盖着，任务切换器的快照仍然受保护。
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            showPrivacyShield = false
        }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.quickActionNotification)) { note in
            if let type = note.object as? String {
                handleQuickAction(type)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .intentOpenEntry)) { _ in
            IntentBridge.clearPending()
            presentEntry()
        }
        .onReceive(NotificationCenter.default.publisher(for: .intentImportScreenshot)) { _ in
            IntentBridge.clearPending()
            importScreenshotFromInbox()
        }
        // 「文件」App 点文件 / 分享面板走的是 delegate 的 openURL，不一定触发 onOpenURL，
        // 两条通道都收，接到再统一去重
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openFileNotification)) { note in
            if let url = note.object as? URL {
                handleIncomingFileURL(url)
            }
        }
        .task {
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
            // 启动兜底：跨天后过期提醒滚动，以及历史上 CRUD 后未重排的提醒在这里统一重建。
            let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
            let loanItems = (try? context.fetch(FetchDescriptor<LoanScheduleItem>())) ?? []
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
            takePendingScreenshotDraft()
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
            takePendingScreenshotDraft()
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
    ///
    /// 不再直接弹 sheet：把文件挂成顶部提示条，用户点一下才开弹窗。
    /// 系统拉起 App 时自动弹的模态经常被吞掉，表现就是「分享过去一点反应也没有」；
    /// 提示条是普通视图，只要 App 起来了就一定会出现。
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

    /// 只有进过的页才真正建视图树：首次启动不再一次性渲染五个 Tab 的全部 List。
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
            // 页面瞬时切换：不再改动 zIndex（改层级会让五页都重建图层），
            // 非当前页透明且不接收触摸，叠放顺序固定即可。
            // 0.12s 交叉淡入：之前改成 nil，切页是硬切，看起来像「没动画还卡」。
            // 只给「正在显示的页」挂动画：离开的那页直接消失，
            // 否则每次切页都要给五个图层各算一次透明度动画，真机上就是那 200ms 的浪费。
            .animation(selectedTab == tab ? .easeInOut(duration: 0.12) : nil, value: selectedTab)
            .allowsHitTesting(selectedTab == tab)
            .accessibilityHidden(selectedTab != tab)
    }

    private func handleIncomingURL(_ url: URL) {
        if url.scheme == "ledger" {
            if url.host == "import-screenshot" {
                importScreenshotFromInbox()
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
    ///
    /// 两个关键点：
    /// 1) 先复制进自己的容器——外部 URL 的安全作用域只在这个回调里有效，
    ///    直接拿去读，遇到 iCloud 未下载或别的 App 容器就会静默失败（「点了没反应」）；
    /// 2) 按扩展名分流——备份文件以前被塞给 CSV 解析器，必然报错，看起来也像「没反应」。
    private func handleIncomingFileURL(_ url: URL) {
        guard !isDuplicateDelivery(url) else { return }
        let kind = FileInbox.kind(of: url)

        // 先落进自己的容器：文件系统复制优先，失败再退回「读出字节另写一份」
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

    /// 快捷指令把截图存进「轻账」目录后，用 ledger://import-screenshot 触发
    private func importScreenshotFromInbox() {
        Task {
            guard let found = ScreenshotInbox.latestImage() else {
                importHint = "没找到刚保存的截图。\n在快捷指令里把截图「存储文件」到「我的 iPhone → 轻账」，再打开本应用。"
                return
            }
            let draft = await ScreenshotImportService.makeDraft(from: found.image)
            ScreenshotInbox.consume(found.url)
            present(draft)
        }
    }

    private func importScreenshot(fromFileURL url: URL) {
        Task {
            guard let draft = await ScreenshotImportService.makeDraft(fromFileURL: url) else {
                importHint = "这张文件读不出来，换一张图片试试。"
                return
            }
            present(draft)
        }
    }

    private func present(_ draft: ScreenshotImportDraft) {
        // 应用锁未解锁时不弹表单，先存起来，解锁后再弹，避免金额露在锁屏上
        if lockEnabled && !unlocked {
            ScreenshotImportStore.save(draft)
            return
        }
        ScreenshotImportStore.clear()
        importDraft = draft
    }

    private func takePendingScreenshotDraft() {
        guard importDraft == nil, !showOnboarding, !(lockEnabled && !unlocked) else { return }
        if let draft = ScreenshotImportStore.take() {
            importDraft = draft
        }
    }
}

/// 隐私遮罩：切后台时盖住内容，防止任务切换器里看到账目
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            Theme.pageBackground
                .ignoresSafeArea()
            VStack(spacing: Theme.Spacing.s) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("轻账")
                    .font(.headline)
                Text("内容已隐藏")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 分享进来的文件（Identifiable 以便用 sheet(item:) 呈现）
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 应用锁
struct LockScreenView: View {
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: Theme.Spacing.m) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Theme.accent)
                Text("轻账已锁定")
                    .font(.headline)
                Text("用面容 ID 或设备密码解锁")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("解锁") {
                    unlock()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
        }
        .task {
            if await BiometricLock.authenticate() {
                onUnlock()
            }
        }
    }

    private func unlock() {
        Task {
            if await BiometricLock.authenticate() {
                onUnlock()
            }
        }
    }
}

/// 常驻页面在父视图重建时跳过 body 重算。
///
/// 五个 Tab 都常驻（保留各自滚动位置与导航栈），切页只改 opacity；只要选中态一变，
/// 父视图重建会让五棵视图树一起 diff，真机上曾测到每页 ~120ms 的切换耗时。
/// 这里用「相等即复用」把子树从父级重算里摘出去：页面内部的 @State / @Query 变化照常刷新，
/// 只是不再被别的 Tab 的切换带着重算。
private struct TabContentHost<Content: View>: View, Equatable {
    let content: Content

    static func == (lhs: TabContentHost<Content>, rhs: TabContentHost<Content>) -> Bool { true }

    var body: some View { content }
}
