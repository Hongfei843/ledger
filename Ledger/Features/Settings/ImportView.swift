import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

/// 两步导入第 1 步（设置页）：选文件、显式选来源、选账户/账本、其他选项 → 解析并预览。
/// 批次撤销、轻账文件夹、剪贴板粘贴、下载标准模板收进纸面二级入口，首屏清爽且「选择文件」首屏可点。
struct ImportView: View {
    /// 从首页快捷入口以 sheet 打开时显示「关闭」
    var showsCloseButton: Bool = false

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var books: [Book]
    @Query private var allTxns: [Txn]

    @State private var batches: [ImportBatch]
    @State private var batchMessages: [UUID: String] = [:]
    @State private var showPicker = false
    @State private var showRecordsSheet = false
    @State private var showSourceSheet = false
    @State private var showBookSheet = false
    @State private var showAccountSheet = false
    @State private var showHelpSheet = false

    @State private var selectedSource: ImportSourceChoice?
    @State private var sourceExplicitlyPicked = false
    @State private var selectedFileData: Data?
    @State private var fileName: String
    @State private var selectedBookId: UUID?
    @State private var defaultAccountId: UUID?
    @State private var matchByCardTail: Bool = true
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var pendingInboxFile: URL?
    @State private var inboxFiles: [InboxFile] = []
    @State private var lastReceipt: ImportReceipt? = ImportReceipt.load()

    @State private var templateShareItem: TemplateShareItem?
    @State private var showTemplateAlert = false
    @State private var pendingAutoParseAfterSheet = false

    @State private var showPreviewStep = false
    @State private var previewRows: [ImportService.ExternalBillRow] = []
    @State private var previewSkippedNeutral = 0
    @State private var previewSourceName = ""
    @State private var previewParseNotice: String?

    /// 从系统分享面板 / 「用其他应用打开」传进来的文件
    private let initialFileURL: URL?
    private let previewSeed: ImportPreviewSeed?

    private struct TemplateShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    private enum IngestFailure: LocalizedError {
        case mismatch(String)
        case empty(String)

        var errorDescription: String? {
            switch self {
            case .mismatch(let text), .empty(let text): return text
            }
        }
    }

    init(initialFileURL: URL? = nil, showsCloseButton: Bool = false, previewSeed: ImportPreviewSeed? = nil) {
        self.initialFileURL = initialFileURL
        self.showsCloseButton = showsCloseButton
        self.previewSeed = previewSeed
        _batches = State(initialValue: previewSeed?.batches ?? ImportBatchStore.load())
        _fileName = State(initialValue: previewSeed?.fileName ?? "")
        if let seed = previewSeed {
            let source = ImportSourceChoice.from(name: seed.previewSourceRaw) ?? ImportSourceChoice.from(name: seed.sourceName)
            _selectedSource = State(initialValue: source)
            if source != nil { _sourceExplicitlyPicked = State(initialValue: seed.initialStep == 1) }
            // 仅预览截图用：让第 1 步预览展示「文件与来源已就绪、可点解析」的亮色按钮态；真机路径 previewSeed 恒为 nil 不受影响。
            if seed.initialStep == 1, !seed.fileName.isEmpty {
                _selectedFileData = State(initialValue: Data("preview-seed".utf8))
            }
        }
    }

    // MARK: - 账本与账户

    private var activeBooks: [Book] {
        books.filter { $0.deletedAt == nil && !$0.isArchived }.sorted { $0.sortOrder < $1.sortOrder }
    }

    private var targetBookId: UUID? {
        if let selectedBookId, activeBooks.contains(where: { $0.id == selectedBookId }) {
            return selectedBookId
        }
        return BookScope.currentId
            ?? activeBooks.first(where: { $0.isDefault })?.id
            ?? activeBooks.first?.id
    }

    private var selectedBook: Book? {
        guard let id = targetBookId else { return nil }
        return activeBooks.first { $0.id == id }
    }

    private var selectableAccounts: [Account] {
        AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && $0.bookId == targetBookId
        })
    }

    private var selectedDefaultAccount: Account? {
        guard let id = defaultAccountId else { return selectableAccounts.first }
        return selectableAccounts.first { $0.id == id } ?? selectableAccounts.first
    }

    private var canParse: Bool {
        selectedFileData != nil && selectedSource != nil && !isWorking
            && targetBookId != nil && defaultAccountId != nil
    }

    // MARK: - 主体（全文件只有 1 个 LedgerPushHeader 与 1 个隐藏导航栏修饰器）

    var body: some View {
        Group {
            if let seed = previewSeed, seed.initialStep == 2 {
                NavigationStack {
                    ImportPreviewStepView(
                        rows: seed.rows,
                        sourceName: seed.sourceName,
                        bookId: BookScope.currentId,
                        matchByCardTail: true,
                        previewSeed: seed,
                        isPreviewRendering: true,
                        initialSelectionMode: seed.previewSelectionMode
                    )
                }
            } else {
                step1Content
            }
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var step1Content: some View {
        VStack(spacing: 0) {
            LedgerPushHeader(
                "导入账单",
                mode: (initialFileURL != nil || showsCloseButton) ? .sheet : .push,
                closeIdentifier: (initialFileURL != nil || showsCloseButton) ? "import.close" : nil
            ) {
                LedgerIconButton(systemName: "questionmark", label: "导入说明") {
                    showHelpSheet = true
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    recordAndTemplateSection

                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        Text("请按步骤顺序操作")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.primary)

                        chooseFileCard
                        chooseSourceCard
                        chooseBookAndAccountCard
                    }

                    otherOptionsSection

                    if let errorMessage {
                        Text(errorMessage)
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Theme.Spacing.xs)
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.l)
            }
            .background(Theme.pageBackground)
            .contentMargins(.bottom, Theme.Layout.tabBarHeight + 12, for: .scrollContent)
        }
        .background(Theme.pageBackground)
        .safeAreaInset(edge: .bottom) {
            bottomParseButton
        }
        .sheet(isPresented: $showPicker) {
            DocumentPicker(allowedTypes: [.item]) { url in
                showPicker = false
                handlePickedFile(url: url)
            } onCancel: {
                showPicker = false
            }
        }
        .sheet(isPresented: $showRecordsSheet, onDismiss: {
            if pendingAutoParseAfterSheet {
                pendingAutoParseAfterSheet = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    parseAndPreview()
                }
            }
        }) {
            ImportRecordsSheetView(
                batches: batches,
                batchMessages: $batchMessages,
                isWorking: isWorking,
                inboxFiles: inboxFiles,
                onUndo: { batch in undoBatch(batch) },
                onRefreshInbox: { refreshInbox() },
                onPickInboxFile: { file in handleInboxFile(file) },
                onPasteClipboard: { handleClipboardText() }
            )
        }
        .sheet(isPresented: $showSourceSheet) {
            ImportSourcePickerSheet(selected: selectedSource) { choice in
                selectedSource = choice
                sourceExplicitlyPicked = true
                errorMessage = nil
            }
        }
        .sheet(isPresented: $showBookSheet) {
            ImportBookPickerSheet(books: activeBooks, selectedId: targetBookId) { bookId in
                selectedBookId = bookId
                // 切账本后重置默认账户选择（只选新账本内账户）
                let pool = accounts.filter {
                    $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                }
                defaultAccountId = AccountOrdering.forPicker(pool).first?.id
            }
        }
        .sheet(isPresented: $showAccountSheet) {
            ImportAccountPickerSheet(
                title: "默认账户",
                accounts: selectableAccounts,
                selectedId: defaultAccountId
            ) { accountId in
                defaultAccountId = accountId
            }
        }
        .sheet(isPresented: $showHelpSheet) {
            ImportHelpSheet()
        }
        .sheet(item: $templateShareItem, onDismiss: {
            showTemplateAlert = true
        }) { item in
            LedgerShareSheet(activityItems: [item.url])
        }
        .alert("已生成标准模板 CSV", isPresented: $showTemplateAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("标准模板包含「时间,收支,一级分类,金额,备注,账户,交易单号」表头与 3 行虚构示例。按模板填写后在第 1 步选择「标准模板 CSV」即可导入。")
        }
        .onAppear {
            if defaultAccountId == nil {
                defaultAccountId = selectableAccounts.first?.id
            }
            lastReceipt = ImportReceipt.load()
            if previewSeed == nil {
                batches = ImportBatchStore.load()
            }
            refreshInbox()
        }
        .task {
            if previewSeed == nil, let url = initialFileURL {
                pendingInboxFile = url
                handlePickedFile(url: url)
            }
        }
        .navigationDestination(isPresented: $showPreviewStep) {
            ImportPreviewStepView(
                rows: previewRows,
                sourceName: previewSourceName,
                skippedNeutral: previewSkippedNeutral,
                defaultAccountId: defaultAccountId,
                bookId: targetBookId,
                matchByCardTail: matchByCardTail,
                parseNotice: previewParseNotice,
                onImportCompleted: { _ in handleImportCompleted() }
            )
            .hidesLedgerTabBarOnPush()
        }
    }

    // MARK: - 第 1 步卡片区块

    private var recordAndTemplateSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("记录与模板")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
            HStack(spacing: Theme.Spacing.m) {
                topCapsuleButton(title: "导入记录", icon: "clock.arrow.circlepath") {
                    batches = ImportBatchStore.load()
                    refreshInbox()
                    showRecordsSheet = true
                }
                topCapsuleButton(title: "下载模板", icon: "arrow.down.doc") {
                    downloadTemplateCSV()
                }
            }
        }
    }

    private func topCapsuleButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(Theme.Fonts.rowTitleStrong)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var chooseFileCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("选择数据文件（csv / xlsx / xls / pdf）")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
            Button {
                showPicker = true
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Text("选择文件")
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: Theme.Spacing.s)
                    Text(fileName.isEmpty ? "请选择账单文件" : fileName)
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(fileName.isEmpty ? Theme.accent : Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("import.chooseFile")
            .cardStyle(padding: 0)
        }
    }

    private var chooseSourceCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("选择导入来源")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
            VStack(spacing: 0) {
                Button {
                    showSourceSheet = true
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Text("导入来源")
                            .font(Theme.Fonts.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: Theme.Spacing.s)
                        Text(selectedSource?.displayName ?? "请选择来源")
                            .font(selectedSource == nil ? Theme.Fonts.rowTitleStrong : Theme.Fonts.rowTitle)
                            .foregroundStyle(selectedSource == nil ? Theme.accent : .primary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let source = selectedSource {
                    LedgerHairline(leading: Theme.Spacing.l)
                    Text(source.supportedDescription)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.Spacing.l)
                        .padding(.vertical, Theme.Spacing.s)
                }
            }
            .cardStyle(padding: 0)
        }
    }

    private var chooseBookAndAccountCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("选择账户或账本")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
            VStack(spacing: 0) {
                Button {
                    showBookSheet = true
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Text("关联账本")
                            .font(Theme.Fonts.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: Theme.Spacing.s)
                        Text(selectedBook?.name ?? "默认账本")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                LedgerHairline(leading: Theme.Spacing.l)

                Button {
                    showAccountSheet = true
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Text("默认账户")
                            .font(Theme.Fonts.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: Theme.Spacing.s)
                        Text(selectedDefaultAccount?.displayName ?? "请选择")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .cardStyle(padding: 0)
        }
    }

    private var otherOptionsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("其他选项")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
            Toggle("根据尾号识别账户", isOn: $matchByCardTail)
                .font(Theme.Fonts.rowTitle)
                .tint(Theme.accent)
                .padding(.horizontal, Theme.Spacing.l)
                .frame(minHeight: 48)
                .cardStyle(padding: 0)
        }
    }

    private var bottomParseButton: some View {
        VStack(spacing: 4) {
            if selectedFileData != nil && selectedSource == nil {
                Text("请先选择导入来源后再解析")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }
            Button {
                parseAndPreview()
            } label: {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(isWorking ? "解析中…" : "解析并预览")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    canParse ? Theme.accentSolid : Color.gray.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canParse)
            .accessibilityIdentifier("import.parseAndPreview")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
        .background(Theme.pageBackground)
    }

    // MARK: - 模板与导入记录动作

    private func downloadTemplateCSV() {
        do {
            let text = StandardTemplateCSVImporter.makeTemplateCSV()
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("轻账标准导入模板.csv")
            try Data(text.utf8).write(to: url, options: .atomic)
            templateShareItem = TemplateShareItem(url: url)
        } catch {
            errorMessage = "生成模板文件失败：\(error.localizedDescription)"
        }
    }

    private func undoBatch(_ batch: ImportBatch) {
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: context, accounts: allAccounts)
        batches = ImportBatchStore.load()
        if outcome.revoked > 0 {
            let base = "已撤销 \(outcome.revoked) 条，流水已移入回收站，30 天内可恢复。"
            batchMessages[batch.id] = outcome.skippedEdited > 0
                ? base + "另有 \(outcome.skippedEdited) 条已手工编辑，已保留。"
                : base
            Haptics.success()
        } else if outcome.skippedEdited > 0 {
            batchMessages[batch.id] = "这 \(outcome.skippedEdited) 条已手工编辑，未撤回；如需删除请到明细里逐笔处理。"
        } else {
            batchMessages[batch.id] = "这批流水已经不在或已撤销。"
        }
    }

    private func refreshInbox() {
        // FileInbox.candidates() 返回容器内所有非内部文件；这里筛出账单常见扩展名（含 xls/pdf/xlsx）
        let billExts: Set<String> = ["csv", "tsv", "txt", "xlsx", "xls", "pdf"]
        inboxFiles = FileInbox.candidates()
            .filter { billExts.contains($0.url.pathExtension.lowercased()) }
    }

    // MARK: - 文件读取与来源预选

    private func handlePickedFile(url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            selectedFileData = data
            fileName = url.lastPathComponent
            errorMessage = nil
            applyPreselectedSourceIfNeeded(data: data, fileName: url.lastPathComponent)
        } catch {
            errorMessage = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private func applyPreselectedSourceIfNeeded(data: Data, fileName: String) {
        guard !sourceExplicitlyPicked else { return }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "xlsx":
            selectedSource = .wechat
        case "xls":
            selectedSource = .ccb
        case "pdf":
            selectedSource = .cmb
        default:
            if let sniffed = sniffSource(fromTextData: data) {
                selectedSource = sniffed
            } else {
                selectedSource = nil
            }
        }
    }

    private func sniffSource(fromTextData data: Data) -> ImportSourceChoice? {
        guard let text = ImportTextDecoder.decode(data) else { return nil }
        return detectSource(inText: text)
    }

    private func detectSource(inText text: String) -> ImportSourceChoice? {
        if text.contains("支付宝") && text.contains("交易时间") { return .alipay }
        if text.contains("交易时间") && text.contains("交易单号") { return .wechat }
        if text.contains("一级分类") && text.contains("交易单号") && text.contains("收支") { return .standard }
        if text.contains("\t") && text.contains("摘要") && text.contains("交易金额") { return .ccb }
        if text.contains("一级分类") && text.contains("时间") { return .cookie }
        return nil
    }

    private func handleInboxFile(_ file: InboxFile) {
        pendingInboxFile = file.url
        let accessing = file.url.startAccessingSecurityScopedResource()
        defer { if accessing { file.url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: file.url)
            selectedFileData = data
            fileName = file.name
            errorMessage = nil
            // Inbox 文件来源明确按扩展名/内容预选并直接进入第 2 步预览（不直接写库）
            applyPreselectedSourceIfNeeded(data: data, fileName: file.name)
            if selectedSource == nil, let sniffed = sniffSource(fromTextData: data) {
                selectedSource = sniffed
            }
            pendingAutoParseAfterSheet = true
            showRecordsSheet = false
        } catch {
            errorMessage = "读取文件失败：\(error.localizedDescription)"
            showRecordsSheet = false
        }
    }

    private func handleClipboardText() {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "剪贴板里没有文本"
            showRecordsSheet = false
            return
        }
        selectedFileData = Data(text.utf8)
        fileName = "剪贴板文本"
        pendingInboxFile = nil
        selectedSource = detectSource(inText: text) ?? selectedSource
        errorMessage = nil
        if selectedSource == nil {
            // 让状态机先走到第 1 步给出「请选择来源」提示
            showRecordsSheet = false
            pendingAutoParseAfterSheet = false
            errorMessage = "未能自动判断剪贴板文本来源，请在第 1 步手动选择来源后再点「解析并预览」"
            return
        }
        pendingAutoParseAfterSheet = true
        showRecordsSheet = false
    }

    private func handleImportCompleted() {
        if let pendingInboxFile {
            FileInbox.consume(pendingInboxFile)
            self.pendingInboxFile = nil
            refreshInbox()
        }
        lastReceipt = ImportReceipt.load()
        batches = ImportBatchStore.load()
    }

    // MARK: - 按显式来源解析（绝不盲猜塞给 CookieCSVImporter）

    private func parseAndPreview() {
        guard let source = selectedSource else {
            errorMessage = "请先选择导入来源"
            return
        }
        guard let data = selectedFileData else {
            errorMessage = "请先选择账单文件"
            return
        }
        isWorking = true
        defer { isWorking = false }
        errorMessage = nil

        do {
            switch source {
            case .wechat:
                try parseWeChat(data: data)
            case .alipay:
                guard let parsed = try? AlipayCSVImporter.parse(data: data) else {
                    throw IngestFailure.mismatch("所选文件不是有效的支付宝 CSV 账单，请核对来源或重新选择")
                }
                let converted = ImportService.rows(fromAlipay: parsed)
                finishParse(rows: converted.rows, skipped: converted.skippedNeutral, name: "支付宝 CSV")
            case .cookie:
                guard let text = ImportTextDecoder.decode(data) else {
                    throw IngestFailure.mismatch("Cookie 文件编码无法识别，请核对文件")
                }
                let cleanText = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
                let parsed = try CookieCSVImporter.parse(text: cleanText)
                guard !parsed.isEmpty else {
                    throw IngestFailure.empty("Cookie 账单里没有解析到收支记录")
                }
                finishParse(rows: ImportService.externalRows(fromCookie: parsed), skipped: 0, name: "Cookie 记账")
            case .ccb:
                try parseCCB(data: data)
            case .cmb:
                try parseCMB(data: data)
            case .standard:
                guard let text = ImportTextDecoder.decode(data) else {
                    throw IngestFailure.mismatch("模板 CSV 编码无法识别")
                }
                let parsed = try StandardTemplateCSVImporter.parse(text: text)
                guard !parsed.isEmpty else {
                    throw IngestFailure.empty("标准模板 CSV 里没有解析到有效记录")
                }
                finishParse(rows: parsed, skipped: 0, name: "标准模板 CSV")
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
        }
    }

    private func parseWeChat(data: Data) throws {
        if data.starts(with: [0x50, 0x4B]) {
            guard let parsed = try? WeChatXLSXImporter.parse(data: data) else {
                throw IngestFailure.mismatch("所选文件不是有效的微信 xlsx 账单，请核对来源或重新选择")
            }
            let converted = ImportService.rows(fromWeChat: parsed)
            guard !converted.rows.isEmpty else {
                throw IngestFailure.empty("微信账单里没有解析到有效记录")
            }
            finishParse(rows: converted.rows, skipped: converted.skippedNeutral, name: "微信支付 XLSX")
            return
        }
        // 兼容微信文本 CSV 复制内容：切成网格交给同一解析器；不符合表头则明确报错，不塞给 Cookie
        if let text = ImportTextDecoder.decode(data) {
            let lines = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { CookieCSVImporter.splitFields($0) }
            if let parsed = try? WeChatXLSXImporter.parse(grid: lines), !parsed.isEmpty {
                let converted = ImportService.rows(fromWeChat: parsed)
                finishParse(rows: converted.rows, skipped: converted.skippedNeutral, name: "微信支付 CSV")
                return
            }
        }
        throw IngestFailure.mismatch("所选文件不是有效的微信 xlsx 账单，请核对来源或重新选择")
    }

    private func parseCCB(data: Data) throws {
        let isOLE2 = data.count >= 8 && Array(data.prefix(8)) == BIFF8XLSReader.ole2Magic
        if isOLE2 {
            let grid: [[String]]
            do {
                grid = try BIFF8XLSReader.rows(data: data)
            } catch {
                throw IngestFailure.mismatch("建行 .xls 读取失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
            let bankRecords = BankTableImporter.records(grid: grid)
            guard !bankRecords.isEmpty else {
                throw IngestFailure.empty("建行 .xls 中没有解析到交易明细（请确认含「序号/摘要/交易日期/交易金额」表头）")
            }
            let converted = ImportService.rows(fromBankTable: bankRecords)
            finishParse(rows: converted.rows, skipped: converted.skippedNeutral, name: "建设银行 .xls")
            return
        }
        guard let text = ImportTextDecoder.decode(data) else {
            throw IngestFailure.mismatch("文件既不是建行 .xls，也不是可识别的银行表格文本")
        }
        let bankRecords = BankTableImporter.records(from: text)
        guard !bankRecords.isEmpty else {
            throw IngestFailure.mismatch("所选文件不是有效的建行/银行表格（需要「摘要 / 交易日期 / 交易金额」列）")
        }
        let converted = ImportService.rows(fromBankTable: bankRecords)
        finishParse(rows: converted.rows, skipped: converted.skippedNeutral, name: "银行表格")
    }

    private func parseCMB(data: Data) throws {
        let isPDF = data.count >= 4 && Array(data.prefix(4)) == Array("%PDF".utf8)
        guard isPDF else {
            throw IngestFailure.mismatch("所选文件不是有效的招行 PDF（缺少 %PDF 文件头），请核对来源或重新选择")
        }
        do {
            let output = try CMBPDFImporter.extractRows(from: data)
            var notice: String? = nil
            if output.balanceChainMismatchCount > 0 {
                notice = "余额勾稽有 \(output.balanceChainMismatchCount) 处不连续（共核对 \(output.checkedPairCount) 对），导入前请核对是否有漏行。"
            } else if output.totalsMatched == false {
                notice = "解析交易合计与 PDF 底部汇总金额不一致，建议核对后再导入。"
            }
            finishParse(rows: output.externalRows, skipped: 0, name: "招商银行 PDF", notice: notice)
        } catch {
            throw IngestFailure.mismatch((error as? LocalizedError)?.errorDescription ?? "招行 PDF 解析失败")
        }
    }

    private func finishParse(
        rows: [ImportService.ExternalBillRow],
        skipped: Int,
        name: String,
        notice: String? = nil
    ) {
        guard !rows.isEmpty else {
            errorMessage = "没有解析到可预览的记录"
            return
        }
        previewRows = rows
        previewSkippedNeutral = skipped
        previewSourceName = name
        previewParseNotice = notice
        errorMessage = nil
        Haptics.success()
        showPreviewStep = true
    }
}
