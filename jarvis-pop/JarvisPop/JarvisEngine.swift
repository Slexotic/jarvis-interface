import Foundation
import AVFoundation
import Speech
import Security

/// Wake-phrase listener + talk loop.
/// Start it in the foreground; the `audio` background mode keeps the mic hot
/// (orange dot on) so "Hey Jarvis" works over other apps. Apple gives no
/// system wake word to third-party apps, and a killed app cannot listen.
@MainActor
final class JarvisEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum State: String {
        case off = "Off"
        case waiting = "Listening for \u{201C}Hey Jarvis\u{201D}"
        case awake = "Yes, sir?"
        case thinking = "Thinking\u{2026}"
        case speaking = "Speaking"
    }

    @Published var state: State = .off
    @Published var heard = ""
    @Published var reply = ""
    @Published var statusLine = "Tap Start listening, then say \u{201C}Hey Jarvis\u{201D}."

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var restartTimer: Timer?
    private var silenceTimer: Timer?
    private let synth = AVSpeechSynthesizer()
    private var afterSpeaking: (() -> Void)?
    /// Called once listening is live, so the UI can float the orb into the corner.
    var onReady: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    // MARK: - Lifecycle

    func start() {
        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                Task { @MainActor in
                    guard let self else { return }
                    guard auth == .authorized, granted else {
                        self.statusLine = "Microphone and Speech Recognition permission are required."
                        return
                    }
                    self.beginSession()
                }
            }
        }
    }

    func stop() {
        restartTimer?.invalidate()
        silenceTimer?.invalidate()
        task?.cancel()
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .off
        statusLine = "Stopped."
    }

    private func beginSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            statusLine = "Audio session failed: \(error.localizedDescription)"
            return
        }
        state = .waiting
        startRecognition()
        onReady?()
    }

    /// Rolling recognition: Apple caps a task at about a minute, so restart
    /// it on a timer while waiting for the wake phrase.
    private func startRecognition() {
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true {
            req.requiresOnDeviceRecognition = true
        }
        request = req

        let input = audioEngine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }
        audioEngine.prepare()
        try? audioEngine.start()

        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            Task { @MainActor in
                if let result {
                    self.handle(transcript: result.bestTranscription.formattedString,
                                isFinal: result.isFinal)
                }
                if error != nil, self.state == .waiting {
                    // Delay avoids a tight restart loop if recognition is unavailable.
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if self.state == .waiting { self.startRecognition() }
                    }
                }
            }
        }

        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .waiting else { return }
                self.startRecognition()
            }
        }
    }

    // MARK: - Wake + command

    private func handle(transcript: String, isFinal: Bool) {
        let lower = transcript.lowercased()
        switch state {
        case .waiting:
            if lower.contains("jarvis") {
                task?.cancel()
                let after = lower.components(separatedBy: "jarvis").last?
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?")) ?? ""
                if after.split(separator: " ").count >= 3 {
                    // Command in the same breath: answer straight away, no ack delay.
                    heard = after
                    state = .awake
                    Task { await self.askBrain(after) }
                } else {
                    state = .awake
                    heard = ""
                    speak("Yes, sir?") { [weak self] in
                        guard let self, self.state == .awake else { return }
                        self.startRecognition() // fresh task to capture the command
                        self.armSilenceTimer(seconds: 6)
                    }
                }
            }
        case .awake:
            heard = transcript
            armSilenceTimer(seconds: isFinal ? 0.25 : 0.8)
        default:
            break
        }
    }

    private func armSilenceTimer(seconds: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .awake else { return }
                let command = self.heard.trimmingCharacters(in: .whitespacesAndNewlines)
                if command.isEmpty {
                    self.state = .waiting
                    self.startRecognition()
                } else {
                    await self.askBrain(command)
                }
            }
        }
    }

    // MARK: - Brain (free xKiro model; not Muse, no memory/tools in v1)

    private func askBrain(_ command: String) async {
        state = .thinking
        guard let key = Keychain.read("xkiro-key"), !key.isEmpty else {
            reply = "I need an xKiro key in Settings before I can think, sir."
            state = .speaking
            speak(reply) { [weak self] in
                self?.state = .waiting
                self?.startRecognition()
            }
            return
        }
        let model = UserDefaults.standard.string(forKey: "model") ?? "qwen/qwen3.7-flash:free"
        var req = URLRequest(url: URL(string: "https://api.xkiro.com/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 180,
            "messages": [
                ["role": "system", "content": "You are Jarvis from Iron Man: calm, polished, precise, understated, dry-witted British AI butler. Address the user as sir or Mister Exotic. Keep spoken replies to one or two short sentences."],
                ["role": "user", "content": command],
            ],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let choices = json?["choices"] as? [[String: Any]]
            let message = choices?.first?["message"] as? [String: Any]
            reply = (message?["content"] as? String) ?? "I have nothing useful, sir."
        } catch {
            reply = "The connection failed, sir."
        }
        state = .speaking
        task?.cancel() // do not listen to my own voice
        speak(reply) { [weak self] in
            self?.state = .waiting
            self?.heard = ""
            self?.startRecognition()
        }
    }

    private func speak(_ text: String, then: (() -> Void)? = nil) {
        afterSpeaking = then
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-GB")
        utterance.rate = 0.52
        synth.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        speechSynthesizer(synthesizer, didFinish: utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            let next = afterSpeaking
            afterSpeaking = nil
            next?()
        }
    }
}

enum Keychain {
    static func save(_ value: String, for key: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
