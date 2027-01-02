import SwiftUI
import SwiftData

/// 账户批量语音 / 文字建账与校准面板。
///
/// 严格入口模式隔离：
/// - 批量建账 tab 只调用账户建账解析入口，新建金额写期初余额（`Account.openingBalanceMinor`），绝不产生收入/消费流水；
/// - 余额校准 tab 只调用账户校准解析入口，差额写 `.adjustment`（`TxnType.adjustment` 余额调整，不计消费收入）；
/// - 任何 `.ledgerEntry` 传入都会被兜底映射成建账模式，本面板永远不会走记账流水解析。
struct AccountBatchSetupSheet: View {
    /// 本地分段 tab（`LocalParseMode` 只声明了 Equatable，本地 Hashable 枚举更稳，不与内核类型耦合）。
    private enum BatchModeTab: String, Hashable {
        case setup
        case calibration

        var parseMode: LocalParseMode {
            self == .calibration ? .accountCalibration : .accountSetup
        }
    }

    init(initialMode: LocalParseMode = .accountSetup) {
        let initialTab: BatchModeTab = Self.normalizedMode(initialMode) == .accountCalibration ? .calibration : .setup
        _tab = State(initialValue: initialTab)
    }

    static func normalizedMode(_ mode: LocalParseMode) -> LocalParseMode {
        mode == .accountCalibration ? .accountCalibration : .accountSetup
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var txns: [Txn]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var tab: BatchModeTab
    @State private var inputText = ""
    @State private var parsedInputSnapshot = ""
    @State private var entries: [BatchDraftEntry] = []
    @State private var hasParsedOnce = false
    @State private var isApplying = false

    @State private var showAmountEditor = false
    @State private var amountEditEntryId: UUID? = nil
    @State private var amountInputText = ""

    @State private var resultOutcome: BatchApplyOutcome? = nil
    @State private var showResultAlert = false
    @State private var errorAlertMessage: String? = nil
    @State private var showErrorAlert = false

    @State private var textBeforeRecording = ""
    @StateObject private var voice = VoiceCaptureController()
    @FocusState private var inputFocused: Bool

    // MARK: - 派生状态

    private var targetBookId: UUID? {
        if let id = UUID(uuidString: currentBookRaw) { return id }
        if let id = BookScope.currentId { return id }
        if let defaultBook = books.first(where: { $0.isDefault && $0.deletedAt == nil }) { return defaultBook.id }
        return books.first(where: { $0.deletedAt == nil })?.id ?? books.first?.id
    }

    private var isTextDirty: Bool {
        hasParsedOnce && inputText != parsedInputSnapshot
    }

    private var createIntentCount: Int {
        entries.filter { $0.effectiveIntentKind == .create }.count
    }

    private var calibrateIntentCount: Int {
        entries.filter { $0.effectiveIntentKind == .calibrate }.count
    }

    private var skipIntentCount: Int {
        entries.count - createIntentCount - calibrateIntentCount
    }

    private var canApply: Bool {
        (createIntentCount + calibrateIntentCount) > 0 && !isApplying && targetBookId != nil
    }

    private var inputPlaceholder: String {
        switch tab {
        case .setup:
            return "例如：招行储蓄卡尾号1234余额三万二；微信零钱还有八百五；花呗欠一千二"
        case .calibration:
            return "例如：招行卡余额两万八；建行信用卡欠四千六"
        }
    }

    private var sampleTexts: [String] {
        switch tab {
        case .setup:
            return [
                "招行储蓄卡尾号0000余额三千二",
                "微信零钱还有八百五",
                "花呗欠一千二百五",
                "建行信用卡尾号1234欠款两千八"
            ]
        case .calibration:
            return [
                "招行储蓄卡尾号0000余额三千二",
                "建行信用卡欠一千八",
                "微信零钱余额五百二十",
                "花呗欠一千二"
            ]
        }
    }

    private var modeHintText: String {
        switch tab {
        case .setup:
            return "建账模式：只产账户建账草稿；新建金额写期初余额，欠款记负期初，绝不虚增收入或消费。"
        case .calibration:
            return "校准模式：只产账户校准草稿；按「目标 − 当前」带符号差额写余额调整，不计消费或收入。"
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("批量账户设置", mode: .sheet, closeIdentifier: "accountBatch.close")

                VStack(spacing: 0) {
                    LedgerSegmentedControl(
                        options: [
                            LedgerSegmentedOption(
                                value: BatchModeTab.setup,
                                title: "批量建账",
                                accessibilityIdentifier: "accountBatch.tab.setup"
                            ),
                            LedgerSegmentedOption(
                                value: BatchModeTab.calibration,
                                title: "余额校准",
                                accessibilityIdentifier: "accountBatch.tab.calibration"
                            )
                        ],
                        selection: $tab,
                        onSelect: { newTab in handleTabChange(newTab) }
                    )
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.vertical, Theme.Spacing.s)
                    LedgerHairline()
                }
                .background(Theme.pageBackground)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        inputCard
                        previewSection
                    }
                    .padding(Theme.Spacing.l)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(Theme.pageBackground)

                bottomBar
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .presentationDetents([.large])
            .onDisappear {
                voice.finish()
            }
            .onChange(of: voice.transcript) { _, newValue in
                guard voice.isRecording else { return }
                let base = textBeforeRecording.trimmingCharacters(in: .whitespacesAndNewlines)
                inputText = base.isEmpty ? newValue : base + "，" + newValue
            }
            .onChange(of: voice.isRecording) { wasRecording, isRecording in
                if wasRecording && !isRecording {
                    let spoken = voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !spoken.isEmpty {
                        let base = textBeforeRecording.trimmingCharacters(in: .whitespacesAndNewlines)
                        inputText = base.isEmpty ? spoken : base + "，" + spoken
                    }
                }
            }
            .sheet(isPresented: $showAmountEditor) {
                amountEditorSheet
            }
            .alert("批量设置结果", isPresented: $showResultAlert, presenting: resultOutcome) { outcome in
                Button("完成") {
                    dismiss()
                }
                if !outcome.createdAccountIds.isEmpty || !outcome.adjustmentTxnIds.isEmpty {
                    Button("撤销本次批量操作", role: .destructive) {
                        undoLastBatch(outcome)
                    }
                }
            } message: { outcome in
                Text(resultSummaryText(outcome))
            }
            .alert("操作未完成", isPresented: $showErrorAlert) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(errorAlertMessage ?? "操作未完成，请稍后重试。")
            }
        }
    }

    // MARK: - 输入区

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(tab == .setup ? "说出或粘贴账户与余额" : "说出或粘贴要对齐的账户余额")
                    .font(Theme.Fonts.cardTitle)
                Spacer(minLength: 0)
                if inputFocused {
                    Button("收起键盘") {
                        inputFocused = false
                    }
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 32)
                    .buttonStyle(.plain)
                }
            }

            Text(modeHintText)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(inputPlaceholder, text: $inputText, axis: .vertical)
                .font(Theme.Fonts.body)
                .lineLimit(4...10)
                .padding(Theme.Spacing.m)
                .background(
                    Theme.subtleBackground,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(inputFocused ? Theme.accent : Theme.hairline, lineWidth: inputFocused ? 1 : 0.5)
                )
                .focused($inputFocused)
                .accessibilityIdentifier("accountBatch.input")

            if isTextDirty {
                Label("文本已修改，点更新草稿刷新预览", systemImage: "arrow.triangle.2.circlepath")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.warning)
            }

            HStack(spacing: Theme.Spacing.m) {
                Button {
                    inputFocused = false
                    parseCurrentInput()
                    Haptics.tap()
                } label: {
                    Label(hasParsedOnce ? "更新草稿" : "解析草稿", systemImage: "list.bullet.rectangle")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(
                            Theme.accentSoft,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountBatch.parse")

                Button {
                    startVoiceInput()
                } label: {
                    Label(voice.isRecording ? "正在聆听" : "开始说话", systemImage: "mic.fill")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(voice.isRecording ? Theme.danger : Theme.textSecondary)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 44)
                        .background(
                            Theme.subtleBackground,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(voice.isRecording)
                .accessibilityIdentifier("accountBatch.voiceStart")
            }

            voiceStatusSection

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("一键体验示例（全虚构样例）")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(sampleTexts, id: \.self) { sample in
                            Button {
                                voice.finish()
                                inputText = sample
                                parseCurrentInput()
                                Haptics.selection()
                            } label: {
                                Text(sample)
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.accent)
                                    .lineLimit(1)
                                    .padding(.horizontal, Theme.Spacing.m)
                                    .frame(minHeight: 44)
                                    .background(
                                        Theme.cardBackground,
                                        in: Capsule(style: .continuous)
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(Theme.Spacing.m)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var voiceStatusSection: some View {
        if voice.isRecording {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(spacing: Theme.Spacing.s) {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 8, height: 8)
                    Text("正在聆听（仅设备端离线识别）")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: Theme.Spacing.s)
                    Button {
                        voice.finish()
                        Haptics.tap()
                    } label: {
                        Text("说完了")
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(.white)
                            .padding(.horizontal, Theme.Spacing.m)
                            .frame(height: 34)
                            .frame(minHeight: 44)
                            .background(
                                Theme.accentSolid,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("accountBatch.voiceFinish")
                }
                Text(voice.transcript.isEmpty ? "请说出账户名称和余额，例如「招行储蓄卡余额两万八」…" : voice.transcript)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Spacing.m)
            .background(
                Theme.subtleBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Label("只用设备端语音识别，录音不上传不保存；也可以直接打字或键盘听写。", systemImage: "lock.shield")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if voice.needsFallback {
                    Button {
                        inputFocused = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(voice.statusMessage ?? "端侧语音识别暂不可用，请改用键盘输入或键盘听写。")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("点这里聚焦上方输入框（可用键盘自带麦克风听写）")
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(Theme.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Spacing.s)
                        .background(
                            Theme.warning.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                } else if let status = voice.statusMessage, !status.isEmpty {
                    Text(status)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 草稿预览区

    @ViewBuilder
    private var previewSection: some View {
        if entries.isEmpty {
            emptyPreviewCard
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("共识别 \(entries.count) 条 · 新建 \(createIntentCount) · 校准 \(calibrateIntentCount) · 跳过 \(skipIntentCount)")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                    Text(tab == .setup
                         ? "建账提示：已存在的同名/同卡账户默认跳过防重复，不会静默覆盖已有期初；可在每行菜单手动改为「校准」。"
                         : "校准提示：默认只校准匹配到的已有账户；只听到信用额度的行不会按 0 校准；未找到账户的行默认跳过。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Theme.cardBackground,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.5)
                )

                ForEach($entries) { binding in
                    previewRow(binding)
                }
            }
        }
    }

    private var emptyPreviewCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(hasParsedOnce ? "未识别到账户条目" : "预览区", systemImage: hasParsedOnce ? "info.circle" : "waveform.badge.plus")
                .font(Theme.Fonts.bodyStrong)
                .foregroundStyle(hasParsedOnce && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.warning : Theme.accent)
            if hasParsedOnce && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("这些话听起来像日常消费而不是账户余额；请用「XX卡余额…」「XX欠…」格式描述账户。记日常流水请用首页语音记账。")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("说一句或粘贴多句账户余额，点「解析草稿」预览；例如：招行储蓄卡余额两万、微信零钱八百。")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
    }

    private func previewRow(_ binding: Binding<BatchDraftEntry>) -> some View {
        let entry = binding.wrappedValue
        let rowType = previewAccountType(entry)
        let rowEmoji = previewIconEmoji(entry, type: rowType)
        let rowColor = previewColorHex(entry)

        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .center, spacing: Theme.Spacing.m) {
                BankMarkView(
                    bankId: entry.setup.bankId,
                    fallbackEmoji: rowEmoji,
                    fallbackColorHex: rowColor,
                    accountType: rowType,
                    size: 36
                )
                VStack(alignment: .leading, spacing: 3) {
                    TextField("账户名称", text: binding.setup.suggestedName)
                        .font(Theme.Fonts.rowTitleStrong)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("账户名称")
                    HStack(spacing: Theme.Spacing.s) {
                        Text(rowType.displayName)
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                        if let tail = entry.setup.cardTail, !tail.isEmpty {
                            Text("尾号 \(tail)")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        if let due = entry.setup.dueDay {
                            Text("还款日 \(due) 日")
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(Theme.accent)
                        }
                        if let bill = entry.setup.billDay {
                            Text("账单日 \(bill) 日")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            LedgerHairline()

            actionDetailView(entry)

            if let matchedId = entry.matchedAccountId,
               let matched = accounts.first(where: { $0.id == matchedId && $0.deletedAt == nil }) {
                Text("匹配到：\(matched.displayName)")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }

            let visibleWarnings = dedupedWarnings(entry)
            if !visibleWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleWarnings, id: \.self) { w in
                        Text("· " + w)
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack(spacing: Theme.Spacing.s) {
                Button {
                    openAmountEditor(for: entry.id)
                } label: {
                    Label("修改金额", systemImage: "pencil")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, Theme.Spacing.s)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountBatch.editAmount.\(entry.id.uuidString)")

                Spacer(minLength: 0)

                actionMenu(entry)
            }
        }
        .padding(Theme.Spacing.m)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func actionDetailView(_ entry: BatchDraftEntry) -> some View {
        switch entry.action {
        case .createNew:
            VStack(alignment: .leading, spacing: 4) {
                if entry.targetSignedBalanceMinor < 0 {
                    Text("新建当前欠款：\(Money.format(Money.absMinor(entry.targetSignedBalanceMinor)))（计入总负债）")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                    Text("期初余额 \(Money.format(entry.targetSignedBalanceMinor))，写期初不算收入。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Text("新建期初余额：\(Money.format(entry.targetSignedBalanceMinor))")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                    Text("写入新账户期初余额，不算收入或消费。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
                if entry.matchedAccountId != nil {
                    Text("注意：已匹配到同名/同卡账户，选择新建将另建一个独立账户。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.warning)
                } else if entry.mode == .accountCalibration {
                    Text("未找到该已有账户，确认后将新建并设期初余额。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

        case .calibrateExisting(let accountId):
            let target = accounts.first(where: { $0.id == accountId && $0.deletedAt == nil })
            VStack(alignment: .leading, spacing: 4) {
                if let target {
                    let current = AccountBatchApplier.currentSignedBalance(of: target, transactions: txns)
                    Text("校准已有账户：\(target.displayName)")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                    Text("目标余额 \(Money.format(entry.targetSignedBalanceMinor)) · 当前 \(Money.format(current))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                    if !entry.hasExplicitTargetBalance {
                        missingTargetWarning(entry)
                    } else if let delta = LocalLanguageKernel.calibrationAdjustmentMinor(
                        targetSignedMinor: entry.targetSignedBalanceMinor,
                        currentSignedMinor: current
                    ) {
                        Text("差额 \(Money.format(delta, showSign: true))（写余额调整，不计收支）")
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.accent)
                    } else {
                        Text("差额 ¥0.00 · 当前余额已与目标一致，无需调整")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    Text("原匹配账户已不可用（可能已删除或归档），本条不会写入调整。")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.warning)
                }
            }

        case .skip:
            VStack(alignment: .leading, spacing: 4) {
                if !entry.hasExplicitTargetBalance {
                    missingTargetWarning(entry)
                } else if entry.mode == .accountSetup, entry.matchedAccountId != nil {
                    Text("已存在同名/同卡账户，默认跳过防重复；可手动改为校准。")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                } else if entry.mode == .accountCalibration, entry.matchedAccountId == nil {
                    Text("未找到已有账户，默认跳过；可手动改为新建。")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Text("本条将跳过，不修改任何账户或余额。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private func missingTargetWarning(_ entry: BatchDraftEntry) -> some View {
        Button {
            openAmountEditor(for: entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label("未听到明确余额（只听到额度？），本条不会写调整", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.warning)
                Text("点这里手动输入明确目标余额以启用本条校准")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.accent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func actionMenu(_ entry: BatchDraftEntry) -> some View {
        Menu {
            Button("新建账户") {
                updateAction(entry.id, to: .createNew)
            }
            if let matchedId = entry.matchedAccountId,
               let matched = accounts.first(where: { $0.id == matchedId && $0.deletedAt == nil }) {
                Button("校准「\(matched.displayName)」") {
                    updateAction(entry.id, to: .calibrateExisting(matchedId))
                }
                .disabled(!entry.hasExplicitTargetBalance)
            }
            Button("跳过") {
                updateAction(entry.id, to: .skip)
            }
        } label: {
            HStack(spacing: 4) {
                Text(actionMenuTitle(entry))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(Theme.Fonts.smallStrong)
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minWidth: 96, minHeight: 44)
            .background(
                Theme.subtleBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accountBatch.actionMenu.\(entry.id.uuidString)")
    }

    // MARK: - 底部主按钮

    private var bottomBar: some View {
        VStack(spacing: 0) {
            LedgerHairline()
            VStack(spacing: Theme.Spacing.s) {
                Button {
                    performApply()
                } label: {
                    Text(isApplying ? "正在保存…" : "确认执行（新建 \(createIntentCount) · 校准 \(calibrateIntentCount)）")
                        .font(Theme.Fonts.cardTitle)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            Theme.accentSolid,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
                .opacity(canApply ? 1 : 0.45)
                .accessibilityIdentifier("accountBatch.confirm")

                Text("确认后统一写入账本并刷新余额；重要账本建议先备份。新建记期初不虚增收入，校准只写差额调整。")
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.m)
        }
        .background(Theme.pageBackground)
    }

    // MARK: - 修改金额小面板

    private var editingEntryType: AccountType {
        guard let id = amountEditEntryId, let entry = entries.first(where: { $0.id == id }) else { return .debit }
        if case .calibrateExisting(let accountId) = entry.action,
           let account = accounts.first(where: { $0.id == accountId }) {
            return account.type
        }
        return AccountBatchApplier.resolvedAccountType(hint: entry.setup.accountKindHint, bankId: entry.setup.bankId)
    }

    private var amountEditorSheet: some View {
        let type = editingEntryType
        let parsed = Money.parse(amountInputText)
        let signedPreview = parsed.map { BalanceService.signedBalance(fromActualInput: $0, accountType: type) }

        return VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text(editingEntryIsCreate ? "修改新建期初金额" : "修改目标余额")
                .font(.title3.weight(.semibold))
                .padding(.top, Theme.Spacing.l)

            if type.isLiability {
                Text("当前账户是负债账户：请输入实际欠款正数（例如欠 1200 填 1200，内部记为 −1200；如有溢缴可填负数）。保存后差额写「余额调整」，不计消费收入。")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if editingEntryIsCreate {
                Text("请输入新账户的期初余额（正数资产、负数欠款或透支）。新建金额直接写期初余额，不产生任何收入或消费流水。")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("请输入校准后的目标余额（正数资产余额，负数表示透支/负余额）。保存后按「目标 − 当前」带符号差额写余额调整。")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                TextField("0.00", text: $amountInputText)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Fonts.amountM)
                    .accessibilityIdentifier("accountBatch.amountField")
                if let signedPreview {
                    Text(editingEntryIsCreate
                         ? "写入期初余额：\(Money.format(signedPreview))"
                         : "内部目标余额：\(Money.format(signedPreview))")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.accent)
                } else {
                    Text("请输入有效金额数字")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.warning)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: Theme.Spacing.m) {
                Button("取消") {
                    showAmountEditor = false
                }
                .font(Theme.Fonts.bodyStrong)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    Theme.subtleBackground,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
                .buttonStyle(.plain)

                Button("确定") {
                    applyManualAmount()
                }
                .font(Theme.Fonts.bodyStrong)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    Theme.accentSolid,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
                .buttonStyle(.plain)
                .disabled(parsed == nil)
                .opacity(parsed == nil ? 0.45 : 1)
            }
            .padding(.bottom, Theme.Spacing.m)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .background(Theme.pageBackground)
        .presentationDetents([.height(360)])
    }

    private var editingEntryIsCreate: Bool {
        guard let id = amountEditEntryId, let entry = entries.first(where: { $0.id == id }) else { return true }
        if case .createNew = entry.action { return true }
        return false
    }

    // MARK: - 行为方法

    private func handleTabChange(_ newTab: BatchModeTab) {
        Haptics.selection()
        voice.finish()
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries = []
            hasParsedOnce = false
            parsedInputSnapshot = inputText
        } else {
            parseCurrentInput(mode: newTab.parseMode)
        }
    }

    private func parseCurrentInput(mode explicitMode: LocalParseMode? = nil) {
        guard let bookId = targetBookId else { return }
        let mode: LocalParseMode = explicitMode ?? tab.parseMode
        // 严格模式隔离：只走账户建账/账户校准解析入口，绝不调用流水记账解析。
        let parsed: [BatchDraftEntry]
        switch Self.normalizedMode(mode) {
        case .accountSetup:
            parsed = AccountBatchApplier.parseEntries(
                text: inputText,
                mode: .accountSetup,
                accounts: accounts,
                transactions: txns,
                bookId: bookId
            )
        case .accountCalibration:
            parsed = AccountBatchApplier.parseEntries(
                text: inputText,
                mode: .accountCalibration,
                accounts: accounts,
                transactions: txns,
                bookId: bookId
            )
        case .ledgerEntry:
            parsed = []
        }
        entries = parsed
        parsedInputSnapshot = inputText
        hasParsedOnce = true
    }

    private func startVoiceInput() {
        guard !voice.isRecording else { return }
        textBeforeRecording = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        inputFocused = false
        Haptics.tap()
        voice.requestAndStart()
    }

    private func updateAction(_ entryId: UUID, to action: RowAction) {
        guard let idx = entries.firstIndex(where: { $0.id == entryId }) else { return }
        entries[idx].action = action
        Haptics.selection()
    }

    private func openAmountEditor(for entryId: UUID) {
        guard let entry = entries.first(where: { $0.id == entryId }) else { return }
        let type: AccountType
        if case .calibrateExisting(let accountId) = entry.action,
           let account = accounts.first(where: { $0.id == accountId }) {
            type = account.type
        } else {
            type = AccountBatchApplier.resolvedAccountType(hint: entry.setup.accountKindHint, bankId: entry.setup.bankId)
        }
        amountEditEntryId = entryId
        amountInputText = Money.rawText(BalanceService.inputBalance(entry.targetSignedBalanceMinor, accountType: type))
        inputFocused = false
        showAmountEditor = true
    }

    private func applyManualAmount() {
        guard let id = amountEditEntryId, let idx = entries.firstIndex(where: { $0.id == id }) else {
            showAmountEditor = false
            return
        }
        guard let input = Money.parse(amountInputText) else { return }
        let type: AccountType
        if case .calibrateExisting(let accountId) = entries[idx].action,
           let account = accounts.first(where: { $0.id == accountId }) {
            type = account.type
        } else {
            type = AccountBatchApplier.resolvedAccountType(hint: entries[idx].setup.accountKindHint, bankId: entries[idx].setup.bankId)
        }
        let signed = BalanceService.signedBalance(fromActualInput: input, accountType: type)
        entries[idx].applyManualTargetSignedBalance(signed)
        showAmountEditor = false
        Haptics.selection()
    }

    private func performApply() {
        guard let bookId = targetBookId, !isApplying else { return }
        voice.finish()
        inputFocused = false
        isApplying = true
        let outcome = AccountBatchApplier.apply(
            entries: entries,
            bookId: bookId,
            context: context
        )
        isApplying = false
        if outcome.saved {
            // 成功后清空待执行意图，防止用户不点「完成」关闭弹窗而重复点击「确认执行」造成重复建卡
            for idx in entries.indices where entries[idx].action != .skip {
                entries[idx].action = .skip
            }
            Haptics.success()
            resultOutcome = outcome
            showResultAlert = true
        } else {
            Haptics.warning()
            errorAlertMessage = outcome.errorMessage ?? "保存失败，本次批量操作未生效，请重试。"
            showErrorAlert = true
        }
    }

    private func undoLastBatch(_ outcome: BatchApplyOutcome) {
        let ok = AccountBatchApplier.undoBatch(
            createdAccountIds: outcome.createdAccountIds,
            adjustmentTxnIds: outcome.adjustmentTxnIds,
            context: context
        )
        if ok {
            Haptics.success()
            dismiss()
        } else {
            errorAlertMessage = "撤销保存失败，请稍后在账户管理或明细页中手动处理。"
            showErrorAlert = true
        }
    }

    private func resultSummaryText(_ outcome: BatchApplyOutcome) -> String {
        "已完成：新建 \(outcome.createdCount) 个账户、校准 \(outcome.adjustedCount) 个账户、跳过 \(outcome.skippedCount) 条（其中差额为 0 无需调整 \(outcome.unchangedCount) 个）"
    }

    // MARK: - 行展示辅助

    private func previewAccount(_ entry: BatchDraftEntry) -> Account? {
        if case .calibrateExisting(let id) = entry.action {
            return accounts.first(where: { $0.id == id && $0.deletedAt == nil })
        }
        return nil
    }

    private func previewAccountType(_ entry: BatchDraftEntry) -> AccountType {
        if let acc = previewAccount(entry) { return acc.type }
        return AccountBatchApplier.resolvedAccountType(hint: entry.setup.accountKindHint, bankId: entry.setup.bankId)
    }

    private func previewIconEmoji(_ entry: BatchDraftEntry, type: AccountType) -> String {
        if let acc = previewAccount(entry) { return acc.iconEmoji }
        return AccountBatchApplier.createIconEmoji(for: entry.setup, type: type)
    }

    private func previewColorHex(_ entry: BatchDraftEntry) -> String {
        if let acc = previewAccount(entry) { return acc.colorHex }
        return AccountBatchApplier.createColorHex(for: entry.setup)
    }

    private func actionMenuTitle(_ entry: BatchDraftEntry) -> String {
        switch entry.action {
        case .createNew:
            return "新建账户"
        case .calibrateExisting:
            return "校准已有"
        case .skip:
            return "跳过"
        }
    }

    private func dedupedWarnings(_ entry: BatchDraftEntry) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for w in entry.warnings {
            let trimmed = w.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            // 已由醒目提示表达过的场景不重复刷屏。
            if !entry.hasExplicitTargetBalance && trimmed.contains("未识别到明确的目标余额") { continue }
            if !entry.hasExplicitTargetBalance && trimmed.contains("信用额度不是校准目标") { continue }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }
}

private extension BatchDraftEntry {
    enum PreviewIntentKind {
        case create
        case calibrate
        case skip
    }

    var effectiveIntentKind: PreviewIntentKind {
        switch action {
        case .createNew:
            return .create
        case .calibrateExisting:
            return hasExplicitTargetBalance ? .calibrate : .skip
        case .skip:
            return .skip
        }
    }
}
