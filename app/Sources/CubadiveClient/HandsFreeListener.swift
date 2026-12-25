import CubadiveCore
import Foundation

/// The microphone half of hands-free voice: PCM in, transcripts out. Audio is
/// cut into utterances and transcribed on this Mac (`OnDeviceRecognizer`); it
/// is never written to disk or handed to the brain.
public final class HandsFreeListener: @unchecked Sendable {
    /// Someone began to speak, or their words are known (nil: not speech, or
    /// it could not be transcribed). In order, on the main queue.
    public var onSpeechStarted: (() -> Void)?
    public var onTranscript: ((String?) -> Void)?
    /// The recognizer itself does not work here, in words for the user.
    public var onProblem: ((String) -> Void)?

    private let recognizer: OnDeviceRecognizer
    private let locale: Locale
    private let queue = DispatchQueue(label: "ai.cubadive.handsfree")
    private var gate = UtteranceGate()
    private var waiting: [Data] = []
    private var transcribing = false
    private var stopped = false
    private var failures = 0
    /// More than this many utterances waiting: the oldest is dropped.
    static let maxWaiting = 3

    public init(recognizer: OnDeviceRecognizer, locale: Locale) {
        self.recognizer = recognizer
        self.locale = locale
    }

    /// The language to listen in: the wanted one, else US English for another
    /// English this Mac cannot recognize on device; nil when it cannot.
    public static func locale(_ wanted: Locale, recognizer: OnDeviceRecognizer) -> Locale? {
        if recognizer.supportsOnDevice(wanted) { return wanted }
        let us = Locale(identifier: "en-US")
        return wanted.language.languageCode?.identifier == "en" && recognizer.supportsOnDevice(us) ? us : nil
    }

    public func feed(_ pcm: Data) {
        queue.async { [self] in
            guard !stopped else { return }
            for event in gate.feed(pcm) {
                switch event {
                case .started:
                    DispatchQueue.main.async { [weak self] in self?.onSpeechStarted?() }
                case .ended(let utterance):
                    waiting.append(utterance)
                    if waiting.count > Self.maxWaiting {
                        waiting.removeFirst()
                        report(nil)
                    }
                    next()
                }
            }
        }
    }

    /// Nothing is reported after this returns to the main queue's next turn.
    public func stop() {
        onSpeechStarted = nil
        onTranscript = nil
        onProblem = nil
        queue.async { [self] in
            stopped = true
            waiting.removeAll()
            gate.reset()
        }
    }

    private func report(_ text: String?) {
        DispatchQueue.main.async { [weak self] in self?.onTranscript?(text) }
    }

    /// One transcription at a time, in the order things were said. On `queue`.
    private func next() {
        guard !transcribing, !stopped, !waiting.isEmpty else { return }
        transcribing = true
        let pcm = waiting.removeFirst()
        Task { [self] in
            let result: Result<String, Error>
            do {
                result = .success(try await recognizer.transcribe(pcm, locale: locale, hints: WakePhrase.hints))
            } catch { result = .failure(error) }
            queue.async { [self] in
                transcribing = false
                guard !stopped else { return }
                switch result {
                case .success(let text):
                    failures = 0
                    report(text)
                case .failure(let error):
                    report(nil)
                    if let problem = problem(error) {
                        DispatchQueue.main.async { [weak self] in self?.onProblem?(problem) }
                    }
                }
                next()
            }
        }
    }

    public static let dictationOff =
        "macOS has speech recognition turned off. Turn on Dictation in System Settings > Keyboard."

    /// A cough or a door is "no speech": normal. Dictation turned off is said
    /// at once, anything else when it happens three times in a row.
    private func problem(_ error: Error) -> String? {
        let e = error as NSError
        if e.domain == "kLSRErrorDomain", e.code == 201 { return Self.dictationOff }
        if error is OnDeviceSpeechError || (e.domain == "kAFAssistantErrorDomain" && [203, 1110].contains(e.code)) {
            return nil
        }
        failures += 1
        return failures == 3 ? "Speech recognition on this Mac is failing: \(e.localizedDescription)" : nil
    }
}
