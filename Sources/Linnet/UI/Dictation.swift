import Foundation
import AVFoundation
import Speech

/// Live speech-to-text for the composer. Streams partial results into a callback so the
/// text box fills as you talk; whatever was typed before dictation started is preserved.
@Observable
final class Dictation {
    enum Phase: Equatable { case idle, starting, listening, error(String) }

    private(set) var phase: Phase = .idle
    /// 0…1 smoothed input level, drives the mic pulse.
    private(set) var level: Float = 0

    var isActive: Bool { phase == .starting || phase == .listening }

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var onText: ((String) -> Void)?
    private var silenceTimer: Timer?
    /// Utterances already finished in this dictation run. The recognizer starts each new
    /// utterance (after a pause) from an empty transcript, so earlier ones are kept here.
    private var committed = ""
    private var lastPartial = ""

    private func accumulate(_ result: SFSpeechRecognitionResult) -> String {
        let text = result.bestTranscription.formattedString
        // Fallback: the recognizer silently began a new utterance (text reset without a final).
        if !lastPartial.isEmpty, Self.isReset(from: lastPartial, to: text) {
            commit(lastPartial)
        }
        // On macOS 14+, metadata arrives on the result that closes an utterance.
        if result.speechRecognitionMetadata != nil || result.isFinal {
            commit(text)
            return committed
        }
        lastPartial = text
        return join(committed, text)
    }

    private func commit(_ text: String) {
        committed = join(committed, text)
        lastPartial = ""
    }

    private func join(_ a: String, _ b: String) -> String {
        let b = b.trimmingCharacters(in: .whitespaces)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    /// A new utterance shares no leading word with the previous partial and is much shorter.
    private static func isReset(from old: String, to new: String) -> Bool {
        guard new.count < old.count / 2 || new.isEmpty else { return false }
        let firstWord = { (s: String) in s.split(separator: " ").first.map { $0.lowercased() } ?? "" }
        return firstWord(old) != firstWord(new)
    }

    func toggle(onText: @escaping (String) -> Void) {
        if isActive { stop() } else { start(onText: onText) }
    }

    func start(onText: @escaping (String) -> Void) {
        guard !isActive else { return }
        self.onText = onText
        committed = ""; lastPartial = ""
        phase = .starting
        Self.authorize { [weak self] err in
            // Stopped (or restarted) while the permission prompt was up: don't open the mic.
            guard let self, self.phase == .starting else { return }
            if let err { self.phase = .error(err); self.clearErrorSoon(); return }
            do { try self.begin() } catch {
                self.teardown()
                self.phase = .error(error.localizedDescription)
                self.clearErrorSoon()
            }
        }
    }

    func stop() {
        guard isActive else { return }
        onText = nil          // no late results may overwrite what's in the box now
        request?.endAudio()   // let the recognizer flush its final result
        teardown()
        phase = .idle
    }

    // MARK: - Internals

    private static func authorize(_ done: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    done("Speech recognition not allowed — enable it in System Settings › Privacy & Security › Speech Recognition.")
                    return
                }
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: done(nil)
                case .notDetermined:
                    AVCaptureDevice.requestAccess(for: .audio) { ok in
                        DispatchQueue.main.async {
                            done(ok ? nil : "Microphone access denied — enable it in System Settings › Privacy & Security › Microphone.")
                        }
                    }
                default:
                    done("Microphone access denied — enable it in System Settings › Privacy & Security › Microphone.")
                }
            }
        }
    }

    private func begin() throws {
        let rec = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let rec, rec.isAvailable else {
            throw NSError(domain: "Dictation", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognizer unavailable."])
        }
        recognizer = rec

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Dictation", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone input available."])
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buf, _ in
            req.append(buf)
            let lvl = Self.rms(buf)
            DispatchQueue.main.async {
                guard let self else { return }
                self.level = self.level * 0.6 + lvl * 0.4
            }
        }
        engine.prepare()
        try engine.start()

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                // A finished run reports its end late; it must not stop a newer one.
                guard let self, self.request === req else { return }
                if let result {
                    self.onText?(self.accumulate(result))
                    self.armSilenceTimer()
                    if result.isFinal { self.finish() }
                } else if error != nil, self.isActive {
                    self.finish()
                }
            }
        }
        phase = .listening
        armSilenceTimer()
    }

    /// Auto-stop after a long pause so the mic doesn't stay hot forever.
    private func armSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            self?.stop()
        }
    }

    private func finish() {
        teardown()
        if case .error = phase { return }
        phase = .idle
    }

    private func teardown() {
        silenceTimer?.invalidate(); silenceTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        task?.finish(); task = nil
        request = nil
        level = 0
    }

    private func clearErrorSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if case .error = self?.phase { self?.phase = .idle }
        }
    }

    private static func rms(_ buf: AVAudioPCMBuffer) -> Float {
        guard let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
        let rms = sqrt(sum / Float(buf.frameLength))
        return min(1, rms * 12)
    }
}
