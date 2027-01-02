import Foundation
import Speech
import AVFoundation
import Combine

/// 端侧语音记账：Speech 框架离线识别（requiresOnDeviceRecognition），不保存录音、不联网。
/// 设备不支持离线识别或没有权限时，给出友好提示并切到键盘听写（needsFallback）。
@MainActor
final class VoiceCaptureController: ObservableObject {
    @Published var transcript = ""
    @Published var isRecording = false
    @Published var statusMessage: String?
    /// 无法用端侧语音时，界面切到键盘听写输入框
    @Published var needsFallback = false
    /// 首次使用先展示一次性隐私说明
    @Published var showsConsent = true

    /// 懒加载：绝不放在存储属性 init 阶段创建，避免未使用语音的页面打开时初始化 Speech 服务并触发系统网络权限弹窗。
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var silenceTask: Task<Void, Never>?

    var supportsOnDevice: Bool {
        // 尚未初始化识别器时乐观返回 true，绝不在渲染按钮时提前触碰 Speech 守护进程；真正按下开始时才校验。
        guard let recognizer else { return true }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    private func ensureRecognizer() -> SFSpeechRecognizer? {
        if let recognizer { return recognizer }
        let created = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        recognizer = created
        return created
    }

    /// 用户在说明页点「开始说话」后调用：请求语音识别 + 麦克风权限，再开始录音。
    func requestAndStart() {
        showsConsent = false
        statusMessage = nil
        needsFallback = false
        guard let recognizer = ensureRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            needsFallback = true
            statusMessage = "这台设备暂不支持离线语音识别，请点输入框上的麦克风用键盘听写。"
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized else {
                    self.needsFallback = true
                    self.statusMessage = "没有语音识别权限。可以到系统设置里开启，或直接改用键盘听写。"
                    return
                }
                AVAudioApplication.requestRecordPermission { granted in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard granted else {
                            self.needsFallback = true
                            self.statusMessage = "没有麦克风权限。可以到系统设置里开启，或直接改用键盘听写。"
                            return
                        }
                        self.beginRecording()
                    }
                }
            }
        }
    }

    private func beginRecording() {
        guard let recognizer = ensureRecognizer() else {
            needsFallback = true
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            // 硬约束：只走端侧识别，不申请云端识别权限（Info.plist 里也不写 NSSpeechRecognitionUsageDescription 之外的云端项）
            req.requiresOnDeviceRecognition = true
            req.addsPunctuation = true
            request = req

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                cleanupAudio()
                needsFallback = true
                statusMessage = "这台设备没有可用的麦克风输入，请改用键盘听写。"
                return
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buffer, _ in
                req?.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            transcript = ""
            isRecording = true

            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let text {
                        self.transcript = text
                        self.scheduleSilenceStop()
                    }
                    if isFinal {
                        self.finish()
                    } else if error != nil && self.isRecording {
                        if self.transcript.isEmpty {
                            self.statusMessage = "没听清，再说一次试试。"
                        }
                        self.finish()
                    }
                }
            }
            scheduleSilenceStop(initial: true)
        } catch {
            cleanupAudio()
            needsFallback = true
            statusMessage = "麦克风启动失败，请改用键盘听写。"
        }
    }

    private func scheduleSilenceStop(initial: Bool = false) {
        silenceTask?.cancel()
        let delay: UInt64 = initial ? 8_000_000_000 : 1_100_000_000
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            guard let self, self.isRecording else { return }
            self.finish()
        }
    }

    /// 结束录音（静音自动结束 / 用户点「说完了」/ 页面关闭）。
    func finish() {
        guard isRecording || audioEngine.isRunning || task != nil else { return }
        isRecording = false
        silenceTask?.cancel()
        silenceTask = nil
        request?.endAudio()
        cleanupAudio()
        task?.cancel()
        task = nil
        request = nil
    }

    private func cleanupAudio() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func reset() {
        finish()
        transcript = ""
        statusMessage = nil
        needsFallback = false
    }

    /// 把转写文本交给统一解析器。
    func makeDraft(catalog: CaptureCatalog, now: Date = Date()) -> CaptureDraft {
        UnifiedEntryParser.parseDraft(transcript, catalog: catalog, source: .voice, now: now)
    }
}
