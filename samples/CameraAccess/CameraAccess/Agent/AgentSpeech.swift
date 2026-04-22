import AVFoundation
import Foundation
import Speech

/// What the speech subsystem can tell the UI.
enum SpeechAvailability: Equatable {
    case available
    case micPermissionDenied
    case speechPermissionDenied
    case notSupportedOnDevice
    case unknownError(String)
}

protocol SpeechServiceDelegate: AnyObject {
    func speechService(_ service: SpeechService, didUpdatePartial text: String)
    func speechService(_ service: SpeechService, didFinishWith text: String?)
    func speechService(_ service: SpeechService, didFailWith error: Error)
}

/// Push-to-talk speech recognizer. Caller owns lifecycle (start/stop).
/// Uses on-device when supported, otherwise falls back to server transcription.
@MainActor
final class SpeechService: NSObject {
    weak var delegate: SpeechServiceDelegate?

    private let recognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var isRunning: Bool = false
    private var lastPartial: String = ""

    override init() {
        self.recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        super.init()
    }

    /// Request both Speech and Mic permissions. Returns the resulting availability.
    func requestPermissions() async -> SpeechAvailability {
        guard recognizer?.isAvailable == true else {
            return .notSupportedOnDevice
        }

        // Speech permission
        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation {
            cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            return .speechPermissionDenied
        }

        // Mic permission
        let micGranted: Bool = await withCheckedContinuation { cont in
            if #available(iOS 17.0, *) {
                AVAudioApplication.requestRecordPermission { granted in
                    cont.resume(returning: granted)
                }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    cont.resume(returning: granted)
                }
            }
        }
        return micGranted ? .available : .micPermissionDenied
    }

    /// Returns the current availability without prompting.
    func currentAvailability() -> SpeechAvailability {
        guard recognizer?.isAvailable == true else { return .notSupportedOnDevice }
        if SFSpeechRecognizer.authorizationStatus() != .authorized {
            return .speechPermissionDenied
        }
        let micStatus: AVAudioSession.RecordPermission
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: micStatus = .granted
            case .denied: micStatus = .denied
            case .undetermined: micStatus = .undetermined
            @unknown default: micStatus = .undetermined
            }
        } else {
            micStatus = AVAudioSession.sharedInstance().recordPermission
        }
        if micStatus != .granted { return .micPermissionDenied }
        return .available
    }

    func start() throws {
        guard !isRunning else { return }
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(
                domain: "SpeechService", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Speech recognizer not available"])
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        request = req

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) {
            [weak req] buffer, _ in
            req?.append(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()

        lastPartial = ""
        isRunning = true
        NSLog("[Speech] start")

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                self.lastPartial = text
                Task { @MainActor in
                    self.delegate?.speechService(self, didUpdatePartial: text)
                }
                if result.isFinal {
                    Task { @MainActor in
                        self.delegate?.speechService(self, didFinishWith: text)
                    }
                }
            }
            if let error {
                Task { @MainActor in
                    self.delegate?.speechService(self, didFailWith: error)
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        NSLog("[Speech] stop (lastPartial=\"%@\")", lastPartial)
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
        isRunning = false

        // Deliver one final delegate hit if no isFinal arrived.
        let final = lastPartial
        Task { @MainActor in
            self.delegate?.speechService(self, didFinishWith: final.isEmpty ? nil : final)
        }
    }
}
