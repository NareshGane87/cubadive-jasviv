import AVFoundation
import CubadiveClient
import CubadiveCore
import Foundation

/// Hands-free voice (off until turned on). While on, the microphone stays
/// open and every utterance is transcribed on this Mac. Only what follows
/// "Hey Cubadive" becomes a request, sent as text exactly like a typed one,
/// so modes, confirmations and Esc twice work the same. Push to talk and Live
/// have the microphone to themselves while they run.
extension AppState {
    /// After the wake phrase alone, how long the request may take to start.
    static let awakeSeconds: TimeInterval = 8
    /// No PCM for this long (a device unplugged, the Mac slept): reopen.
    static let handsFreeStall: TimeInterval = 4

    /// The switch in the popover and Settings > Voice.
    func setHandsFree(_ on: Bool) {
        handsFreeNote = nil
        guard on else { handsFree = false; return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        Task { @MainActor [self] in
            guard await askMicrophone() else {
                handsFreeNote = "Allow the microphone for Cubadive in System Settings > Privacy & Security > Microphone."
                return
            }
            guard await handsFreeRecognizer.authorize() else {
                handsFreeNote = "Allow Cubadive in System Settings > Privacy & Security > Speech Recognition."
                return
            }
            handsFree = true
        }
    }

    /// Opens or closes the hands-free microphone to match the settings and
    /// whatever else is using it. Safe to call at any time.
    func refreshHandsFree() {
        let wanted = handsFree && disclosureAccepted && !listening && !live && !screenLocked && !quietSessions
        if !wanted {
            closeHandsFree()
        } else if handsFreeListener == nil {
            openHandsFree()
        }
    }

    /// The language or microphone changed.
    func restartHandsFree() {
        closeHandsFree()
        refreshHandsFree()
    }

    private func openHandsFree() {
        let wanted = SpeechFallback.locale(voiceLanguage: voiceLanguage)
        guard let locale = HandsFreeListener.locale(wanted, recognizer: handsFreeRecognizer) else {
            let name = Locale.current.localizedString(forIdentifier: wanted.identifier) ?? wanted.identifier
            handsFreeNote = "This Mac cannot recognize \(name) on device. Pick another language in Settings > Voice."
            return
        }
        let listener = HandsFreeListener(recognizer: handsFreeRecognizer, locale: locale)
        listener.onSpeechStarted = { [weak self] in self?.handsFreeSpeechStarted() }
        listener.onTranscript = { [weak self] in self?.handsFreeHeard($0) }
        listener.onProblem = { [weak self] in self?.handsFreeNote = $0 }
        let mic = makeHandsFreeMic()
        mic.deviceID = chosenMicrophone
        let clock = audioClock
        let heartbeat = Heartbeat(clock())
        mic.onChunk = { [weak listener] pcm in
            heartbeat.beat(clock())
            listener?.feed(pcm)
        }
        handsFreeListener = listener
        handsFreeMic = mic
        handsFreeHeartbeat = heartbeat
        stopHandsFreeWatch = startHandsFreeWatch { [weak self] in self?.checkHandsFree() }
        // A failed start is retried by the watch, like a stall.
        do {
            try mic.start()
            handsFreeNote = nil
        } catch { handsFreeNote = Self.handsFreeMicNote }
    }

    static let handsFreeMicNote = "The microphone is unavailable. Trying again."

    func closeHandsFree() {
        stopHandsFreeWatch?()
        stopHandsFreeWatch = nil
        handsFreeListener?.stop()
        handsFreeListener = nil
        handsFreeMic?.stop()
        handsFreeMic?.onChunk = nil
        handsFreeMic = nil
        handsFreeHeartbeat = nil
        sleepAgain()
    }

    /// Runs every second while hands-free listens.
    func checkHandsFree() {
        if let until = awakeUntil, !handsFreeSpeaking, audioClock() > until { sleepAgain() }
        guard let last = handsFreeHeartbeat?.last, audioClock() - last >= Self.handsFreeStall else { return }
        restartHandsFree()
    }

    /// The request after a bare "Hey Cubadive" did not come.
    private func sleepAgain() {
        guard awakeUntil != nil else { return }
        awakeUntil = nil
        handsFreeSpeaking = false
        if overlay.model.state == .listening, !listening, !live { overlay.model.set(state: .idle) }
    }

    func handsFreeSpeechStarted() {
        // Speech that begins in time counts, however long it lasts.
        if let until = awakeUntil, audioClock() <= until { handsFreeSpeaking = true }
    }

    func handsFreeHeard(_ text: String?) {
        let awake = handsFreeSpeaking && awakeUntil != nil
        handsFreeSpeaking = false
        guard let text else { return }
        handsFreeNote = nil  // it works
        let confirming = overlay.model.confirm != nil
        switch HandsFreeAction.decide(text, awake: awake, taskRunning: current != nil, confirming: confirming) {
        case .ignore:
            break
        case .wake:
            session?.stopSpeaking()
            awakeUntil = audioClock() + Self.awakeSeconds
            overlay.model.set(state: .listening, text: "Go ahead")
        case .stop:
            awakeUntil = nil
            session?.stopSpeaking()
            stop()
        case .command(let request):
            awakeUntil = nil
            session?.stopSpeaking()
            overlay.model.set(state: .thinking)
            let typed = draft  // a half-typed request in the popover stays
            ask(request)
            draft = typed
        }
    }
}

/// When the hands-free microphone last delivered audio; written on its thread.
final class Heartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval
    init(_ t: TimeInterval) { time = t }
    func beat(_ t: TimeInterval) { lock.withLock { time = t } }
    var last: TimeInterval { lock.withLock { time } }
}
