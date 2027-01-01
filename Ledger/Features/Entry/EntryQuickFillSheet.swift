import SwiftUI

/// 语音 / 文字快速填入面板：端侧语音识别与键盘输入共用同一文本，确认后把文本交给记一笔表单。
/// 模式红线：只解析并填入表单字段，绝不在这里直接入账、绝不改账户余额、绝不新建账户。
struct EntryQuickFillSheet: View {
    let onText: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var voice = VoiceCaptureController()
    @FocusState private var inputFocused: Bool

    private let examples = [
        "午饭 32 块",
        "昨天打车 26 用招行",
        "工资到账 15000",
        "前天超市买水果 58 块 5"
    ]

    private var transcriptBinding: Binding<String> {
        Binding(
            get: { voice.transcript },
            set: { voice.transcript = $0 }
        )
    }

    private var trimmedText: String {
        voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("语音 / 文字快速填入", mode: .sheet)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("说一句或写一句，自动填进当前记一笔表单")
                            .font(Theme.Fonts.cardTitle)
                            .foregroundStyle(.primary)
                        Text("识别金额、收支方向、分类、账户、商家与日期后只填入输入框，仍需你点「保存」才入账；不会自动修改账户余额或新建账户。")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 语音输入区
                    VStack(spacing: Theme.Spacing.s) {
                        Button {
                            inputFocused = false
                            if voice.isRecording {
                                voice.finish()
                            } else {
                                voice.requestAndStart()
                            }
                        } label: {
                            Label(
                                voice.isRecording ? "说完了" : (voice.supportsOnDevice ? "开始语音输入（端侧识别）" : "开始语音输入"),
                                systemImage: voice.isRecording ? "stop.circle.fill" : "mic.fill"
                            )
                            .font(Theme.Fonts.bodyStrong)
                            .foregroundStyle(voice.isRecording ? Theme.accent : Color.white)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(
                                voice.isRecording ? Theme.accentSoft : Theme.accentSolid,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            )
                        }
                        .buttonStyle(PressableStyle())

                        HStack(spacing: Theme.Spacing.xs) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.accent)
                            Text(voice.isRecording ? "正在聆听…说完自动停，或点上方「说完了」。" : "语音只在设备上转成文字，录音不保存、不上传。")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                            Spacer(minLength: 0)
                        }
                    }

                    if let status = voice.statusMessage, !status.isEmpty {
                        Text(status)
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 可编辑文本框（直接绑定 transcript，支持键盘输入与系统键盘听写修改）
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("填入内容（可直接改）")
                            .font(Theme.Fonts.footnoteStrong)
                            .foregroundStyle(Theme.textSecondary)
                        TextEditor(text: transcriptBinding)
                            .font(Theme.Fonts.body)
                            .focused($inputFocused)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 96)
                            .padding(Theme.Spacing.s)
                            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .strokeBorder(inputFocused ? Theme.accent : Theme.hairline, lineWidth: inputFocused ? 1 : 0.5)
                            }
                    }

                    // 示例一键填入
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text("点示例试试")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textTertiary)
                        ChipFlowLayout(spacing: Theme.Spacing.s, lineSpacing: Theme.Spacing.xs) {
                            ForEach(examples, id: \.self) { example in
                                Button {
                                    voice.showsConsent = false
                                    voice.transcript = example
                                    inputFocused = true
                                } label: {
                                    Text(example)
                                        .font(Theme.Fonts.footnote)
                                        .foregroundStyle(Theme.accent)
                                        .padding(.horizontal, Theme.Spacing.m)
                                        .frame(minHeight: 44)
                                        .background(Theme.cardBackground, in: Capsule())
                                        .overlay {
                                            Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5)
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .scrollDismissesKeyboard(.interactively)

            // 底部确认填入按钮
            VStack(spacing: Theme.Spacing.s) {
                LedgerHairline()
                Button {
                    commitText()
                } label: {
                    Text("填入记一笔")
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(trimmedText.isEmpty ? Theme.textTertiary : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(
                            trimmedText.isEmpty ? Theme.subtleBackground : Theme.accentSolid,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        )
                }
                .buttonStyle(PressableStyle())
                .disabled(trimmedText.isEmpty)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.s)
            }
        }
        .background { Theme.pageBackground.ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { inputFocused = false }
                    .fontWeight(.semibold)
            }
        }
        .onDisappear {
            voice.finish()
        }
    }

    private func commitText() {
        let text = trimmedText
        guard !text.isEmpty else { return }
        voice.finish()
        inputFocused = false
        onText(text)
        dismiss()
    }
}
