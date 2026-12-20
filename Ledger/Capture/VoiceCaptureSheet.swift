import SwiftUI
import UIKit

// MARK: - 语音记账（端侧识别 + 键盘听写兜底）

struct VoiceCaptureSheet: View {
    let catalog: CaptureCatalog
    var onDraft: (CaptureDraft) -> Void

    @StateObject private var voice = VoiceCaptureController()
    @Environment(\.dismiss) private var dismiss
    @FocusState private var fallbackFocused: Bool

    private var previewDraft: CaptureDraft {
        voice.makeDraft(catalog: catalog)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if voice.showsConsent {
                    consentView
                } else if voice.needsFallback {
                    fallbackView
                } else if voice.isRecording {
                    listeningView
                } else {
                    reviewView
                }
            }
            .padding(Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.m)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.pageBackground)
        .overlay(alignment: .topTrailing) {
            LedgerIconButton(systemName: "xmark", label: "关闭") {
                voice.finish()
                dismiss()
            }
            .padding(Theme.Spacing.m)
        }
        .onDisappear {
            voice.finish()
        }
    }

    // MARK: 说明页

    private var consentView: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            ZStack {
                Circle()
                    .fill(Theme.accentSoft)
                    .frame(width: 72, height: 72)
                Image(systemName: "waveform")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.top, Theme.Spacing.l)

            VStack(alignment: .leading, spacing: 6) {
                Text("说一句，就记好了")
                    .font(Theme.Fonts.title)
                Text("比如「午饭 32 块」「昨天打车 26 用招行」「工资到账 15000」。说完停一秒自动结束。")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(3)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                exampleRow("午饭 32 块")
                exampleRow("上周三 打车 26 用招行")
                exampleRow("昨天超市 128 块 5 毛")
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(Theme.accent)
                Text("只用设备端语音识别，录音不保存、不上传、不联网。")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

            Button {
                Haptics.tap()
                voice.requestAndStart()
            } label: {
                Label("开始说话", systemImage: "mic.fill")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .buttonStyle(PressableStyle())

            Button {
                voice.showsConsent = false
                voice.needsFallback = true
                fallbackFocused = true
            } label: {
                Text("改用键盘输入（支持键盘听写）")
                    .font(Theme.Fonts.bodyStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    /// 点示例直接填入键盘输入框，省去照着抄一遍；与文本记账页示例行为一致。
    private func exampleRow(_ text: String) -> some View {
        Button {
            voice.transcript = text
            voice.showsConsent = false
            voice.needsFallback = true
            fallbackFocused = true
            Haptics.selection()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "mic")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
                Text("“\(text)”")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minHeight: 44)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("填入示例：\(text)")
    }

    // MARK: 录音中

    private var listeningView: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Theme.accentSoft)
                        .frame(width: 56, height: 56)
                    Image(systemName: "waveform")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("在听…")
                        .font(Theme.Fonts.sectionTitle)
                    Text("说完停 1 秒会自动结束")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.top, Theme.Spacing.l)

            Text(voice.transcript.isEmpty ? "试试说「午饭 32 块」" : voice.transcript)
                .font(Theme.Fonts.amount(22, weight: .medium))
                .foregroundStyle(voice.transcript.isEmpty ? Theme.textSecondary : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                .padding(Theme.Spacing.l)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))

            if let status = voice.statusMessage {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }

            Button {
                Haptics.tap()
                voice.finish()
            } label: {
                Text("说完了")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .buttonStyle(PressableStyle())
        }
    }

    // MARK: 键盘 / 听写兜底

    private var fallbackView: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 6) {
                Text("用文字说也一样")
                    .font(Theme.Fonts.title)
                    .padding(.top, Theme.Spacing.l)
                if let status = voice.statusMessage {
                    Text(status)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("打开系统设置（检查麦克风 / 语音识别权限）", systemImage: "gearshape")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.accent)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("在输入框里打字，或点键盘右下角的麦克风直接听写。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            TextField("例如：昨天午饭 32 块用招行", text: $voice.transcript, axis: .vertical)
                .lineLimit(3...5)
                .font(Theme.Fonts.amount(18, weight: .regular))
                .focused($fallbackFocused)
                .padding(Theme.Spacing.m)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

            Button {
                submitTranscript()
            } label: {
                Text("识别并核对")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(
                        voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? AnyShapeStyle(Color.secondary.opacity(0.4))
                            : AnyShapeStyle(Theme.accentSolid),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    )
            }
            .buttonStyle(PressableStyle())
            .disabled(voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { fallbackFocused = true }
    }

    // MARK: 识别结果复核

    private var reviewView: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("听到了这些")
                    .font(Theme.Fonts.title)
                    .padding(.top, Theme.Spacing.l)
                Text("核对文稿，不对就在下面改；字段要改，点「确认并记账」后在下一步修改。")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }

            TextField("再说一次", text: $voice.transcript, axis: .vertical)
                .lineLimit(2...4)
                .font(Theme.Fonts.sectionTitle)
                .padding(Theme.Spacing.m)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

            VStack(spacing: 0) {
                previewRow("金额", Money.format(previewDraft.amountMinor ?? 0), filled: previewDraft.hasValidAmount)
                Divider()
                previewRow("分类", categoryName, filled: previewDraft.categoryId != nil)
                Divider()
                previewRow("商家", previewDraft.payee ?? "—", filled: previewDraft.payee != nil)
                Divider()
                previewRow("账户", accountName, filled: previewDraft.accountId != nil)
                Divider()
                previewRow("日期", BrainCardEngine.dayText(previewDraft.occurredAt ?? Date()), filled: previewDraft.occurredAt != nil)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))

            if !previewDraft.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(previewDraft.warnings, id: \.self) { warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                            Text(warning)
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }

            Button {
                submitTranscript()
            } label: {
                Text("确认并记账")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .buttonStyle(PressableStyle())
            .disabled(voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                voice.reset()
                voice.showsConsent = true
            } label: {
                Text("重说一次")
                    .font(Theme.Fonts.bodyStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private var categoryName: String {
        guard let id = previewDraft.categoryId, let ref = catalog.category(id: id) else { return "未分类" }
        return ref.name
    }

    private var accountName: String {
        guard let id = previewDraft.accountId, let ref = catalog.account(id: id) else { return "默认账户" }
        return ref.displayName
    }

    private func previewRow(_ label: String, _ value: String, filled: Bool) -> some View {
        HStack {
            Text(label)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(filled ? Theme.Fonts.rowTitleStrong : Theme.Fonts.rowTitle)
                .foregroundStyle(filled ? Color.primary : Theme.textSecondary)
        }
        .frame(minHeight: 44)
    }

    private func submitTranscript() {
        let trimmed = voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let draft = voice.makeDraft(catalog: catalog)
        Haptics.tap()
        onDraft(draft)
        dismiss()
    }
}

// MARK: - 一句话文字输入

struct TextCaptureSheet: View {
    let catalog: CaptureCatalog
    var onDraft: (CaptureDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var source: CaptureSource = .text
    @FocusState private var focused: Bool

    private var clipboardText: String {
        (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let examples = ["午饭 32 块", "昨天打车 26 用招行", "上周三 超市 128 块 5 毛", "工资到账 15000", "房租 2800 昨天 招行"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("一句话记账")
                        .font(Theme.Fonts.title)
                        .padding(.top, Theme.Spacing.l)
                    Text("花了多少、做什么、哪天、用哪张卡，像发消息一样写下来。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }

                TextField("例如：昨天午饭 32 块用招行", text: $text, axis: .vertical)
                    .lineLimit(2...5)
                    .font(Theme.Fonts.amount(18, weight: .regular))
                    .focused($focused)
                    .padding(Theme.Spacing.l)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .strokeBorder(Theme.divider, lineWidth: 0.5)
                    )
                    .onSubmit { submit() }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(examples, id: \.self) { example in
                            Button {
                                text = example
                                source = .text
                                Haptics.selection()
                            } label: {
                                Text(example)
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(Theme.cardBackground, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if !clipboardText.isEmpty {
                            Button {
                                text = clipboardText
                                source = .clipboard
                                Haptics.tap()
                            } label: {
                                Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(Theme.cardBackground, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("把剪贴板里的支付通知或账单文字填进输入框")
                        }
                    }
                }

                Button(action: submit) {
                    Text("识别并核对")
                        .font(Theme.Fonts.cardTitle)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(
                            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? AnyShapeStyle(Color.secondary.opacity(0.4))
                                : AnyShapeStyle(Theme.accentSolid),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                }
                .buttonStyle(PressableStyle())
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                VStack(alignment: .leading, spacing: 6) {
                    Label("也可以不对着键盘说", systemImage: "mic.badge.plus")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(.primary)
                    Text("对 Siri 说「用轻账记一笔 午饭 32」，或在「快捷指令」App 里添加「一句话记一笔」。高置信的支出会直接入账，回到轻账 5 秒内可撤销。")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(2)
                }
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.pageBackground)
        .overlay(alignment: .topTrailing) {
            LedgerIconButton(systemName: "xmark", label: "关闭") {
                dismiss()
            }
            .padding(Theme.Spacing.m)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true }
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let draft = TextDraftParser(catalog: catalog, source: source).parse(trimmed)
        Haptics.tap()
        onDraft(draft)
        dismiss()
    }
}