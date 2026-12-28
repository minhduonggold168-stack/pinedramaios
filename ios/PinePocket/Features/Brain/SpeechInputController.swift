import AVFoundation
import Foundation
import Speech

/// Vietnamese voice-to-text controller backing the microphone button in the Gemini-style composer.
@MainActor
final class SpeechInputController: ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var errorMessage: String?

    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    func toggleListening(onText: @escaping (String) -> Void) {
        if isListening {
            stopListening()
        } else {
            startListening(onText: onText)
        }
    }

    func startListening(onText: @escaping (String) -> Void) {
        errorMessage = nil
        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard authStatus == .authorized else {
                    self.errorMessage = "Vui lòng cho phép Nhận diện giọng nói trong Cài đặt iOS."
                    return
                }
                self.beginSession(onText: onText)
            }
        }
    }

    private func beginSession(onText: @escaping (String) -> Void) {
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            errorMessage = "Nhận diện giọng nói hiện chưa khả dụng."
            return
        }
        stopListening()

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        onText(result.bestTranscription.formattedString)
                        if result.isFinal {
                            self.stopListening()
                        }
                    } else if error != nil {
                        self.stopListening()
                    }
                }
            }
        } catch {
            errorMessage = "Không mở được micro."
            stopListening()
        }
    }

    func stopListening() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
    }
}
