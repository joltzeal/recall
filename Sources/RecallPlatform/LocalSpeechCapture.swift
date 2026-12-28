import AVFoundation
import Speech
import RecallContracts

@MainActor public final class LocalSpeechCapture: SpeechCapture {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var cancelled = false
    private var listening = false

    public init() {}

    public func start(_ receive: @escaping @MainActor @Sendable (String, Bool) -> Void) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: AppLanguage.current.locale),
              recognizer.supportsOnDeviceRecognition else {
            throw WorkspaceError.invalid(L10n.text("本机暂不支持所选语言的离线识别，可使用系统听写快捷键。"))
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard !cancelled else { return }
        guard status == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else {
            throw WorkspaceError.invalid(L10n.text("请在系统设置中允许 Recall 访问语音识别和麦克风。"))
        }
        guard !cancelled else { return }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw WorkspaceError.invalid(L10n.text("麦克风不可用，请检查声音输入设备。"))
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.recognizer = recognizer
        self.request = request
        node.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(request))
        listening = true
        do {
            try engine.start()
        } catch {
            cancel()
            throw WorkspaceError.invalid(L10n.text("无法开始录音，请检查麦克风后重试。"))
        }
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, final in
            guard let self, !self.cancelled else { return }
            if final { self.cancel() }
            receive(text, final)
        })
    }

    // Audio taps and recognition callbacks run outside the main actor.
    private nonisolated static func tap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func handler(_ receive: @escaping @MainActor @Sendable (String, Bool) -> Void)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal == true || error != nil
            Task { @MainActor in receive(text, final) }
        }
    }

    public func finish() {
        guard listening else { return }
        listening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
    }

    public func cancel() {
        cancelled = true
        finish()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
    }
}
