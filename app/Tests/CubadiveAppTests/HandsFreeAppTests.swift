import CubadiveClient
import CubadiveCore
import Foundation
import Testing
@testable import CubadiveApp

private final class FakeMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var fails = false
    private(set) var open = false
    func start() throws {
        if fails { throw CocoaError(.featureUnsupported) }
        open = true
    }
    func stop() { open = false }
}

private final class Recognizer: OnDeviceRecognizer {
    var allowed = true
    func supportsOnDevice(_ locale: Locale) -> Bool { true }
    func authorize() async -> Bool { allowed }
    func transcribe(_ pcm: Data, locale: Locale) async throws -> String { "" }
}

/// An app with hands-free on, no brain (requests queue in `pendingText`), and
/// a clock the test moves.
@MainActor private final class Bench {
    let state: AppState
    let talkMic = FakeMic()
    let recognizer = Recognizer()
    var mics: [FakeMic] = []
    var now: TimeInterval = 100
    var micFails = false

    init(_ name: String = #function) {
        KeychainStore.service = "ai.cubadive.hands-free-tests"
        let suite = "ai.cubadive.app.hands-free-tests.\(name)"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        state = AppState(store: store, mic: talkMic)
        state.keyIsSaved = { _ in false }
        state.provider = "OpenAI"
        state.model = "gpt-6-luna"
        state.speechModel = ""
        state.captureMode = .screen
        state.startAudioWatch = { _ in {} }
        state.startHandsFreeWatch = { _ in {} }
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
        state.recordReadiness = { _ in }
        state.askMicrophone = { true }
        state.handsFreeRecognizer = recognizer
        state.audioClock = { [unowned self] in self.now }
        state.makeHandsFreeMic = { [unowned self] in
            let m = FakeMic()
            m.fails = self.micFails
            self.mics.append(m)
            return m
        }
        state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: true)))
        state.session = ClientSession(config: SessionConfig())
        state.status = .connecting
        state.handsFree = true
    }

    var listening: Bool { mics.last?.open ?? false }
    var asked: [String] { state.pendingText.map(\.text) }
}

@MainActor @Suite(.serialized) struct HandsFreeAppTests {
    @Test func itIsOffUntilTurnedOnAndNeedsBothPermissions() async throws {
        let b = Bench()
        b.state.handsFree = false
        #expect(!b.listening)
        b.recognizer.allowed = false
        b.state.setHandsFree(true)
        for _ in 0..<200 where b.state.handsFreeNote == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!b.state.handsFree && b.state.handsFreeNote?.contains("Speech Recognition") == true)
        b.recognizer.allowed = true
        b.state.setHandsFree(true)
        for _ in 0..<200 where !b.state.handsFree { try await Task.sleep(for: .milliseconds(10)) }
        #expect(b.listening && b.state.handsFreeNote == nil)
        b.state.setHandsFree(false)
        #expect(!b.listening)
    }

    @Test func onlyTheRequestAfterTheWakePhraseIsAsked() {
        let b = Bench()
        b.state.draft = "half typed"
        b.state.handsFreeHeard("what a nice day")
        b.state.handsFreeHeard(nil)
        #expect(b.asked.isEmpty)
        b.state.handsFreeHeard("Hey Jas Viv, open Safari")
        #expect(b.asked == ["open Safari"])
        #expect(b.state.draft == "half typed")
    }

    @Test func theWakePhraseAloneWaitsForTheNextUtterance() {
        let b = Bench()
        b.state.handsFreeHeard("Hey Jasviv")
        #expect(b.state.overlay.model.state == .listening)
        b.now += 5
        b.state.handsFreeSpeechStarted()
        b.now += 6  // a long request that began in time
        b.mics.last?.onChunk?(Data([0, 0]))  // the microphone is still delivering
        b.state.checkHandsFree()
        b.state.handsFreeHeard("open Safari")
        #expect(b.asked == ["open Safari"])
        b.state.handsFreeSpeechStarted()
        b.state.handsFreeHeard("and this is for someone else")
        #expect(b.asked.count == 1)
    }

    @Test func nothingSaidInTimePutsItBackToSleep() {
        let b = Bench()
        b.state.handsFreeHeard("Hey Jasviv")
        b.now += AppState.awakeSeconds + 1
        b.mics.last?.onChunk?(Data([0, 0]))
        b.state.checkHandsFree()
        #expect(b.state.overlay.model.state == .idle)
        b.state.handsFreeSpeechStarted()
        b.state.handsFreeHeard("open Safari")
        #expect(b.asked.isEmpty)
    }

    @Test func aPendingConfirmationIsNeverAnsweredOrReplaced() {
        let b = Bench()
        var answers: [Bool] = []
        b.state.overlay.model.onConfirm = { answers.append($1) }
        b.state.overlay.model.requestConfirm(id: "c", summary: "Send the email", countdown: 30)
        b.state.handsFreeHeard("Hey Jasviv")
        b.state.handsFreeHeard("Hey Jasviv, yes")
        #expect(b.state.overlay.model.confirm != nil && answers.isEmpty && b.asked.isEmpty)
        b.state.overlay.model.answerConfirm(false)
    }

    @Test func pushToTalkAndALockedScreenPauseIt() {
        let b = Bench()
        #expect(b.listening)
        b.state.startListening()
        #expect(b.talkMic.open && !b.listening)
        b.state.stopListening()
        #expect(!b.talkMic.open && b.listening)
        b.state.screenLocked = true
        #expect(!b.listening)
        b.state.screenLocked = false
        #expect(b.listening)
    }

    @Test func aStalledOrBusyMicrophoneIsReopened() {
        let b = Bench()
        b.now += 3
        b.state.checkHandsFree()
        #expect(b.mics.count == 1)
        b.micFails = true
        b.now += 2
        b.state.checkHandsFree()
        #expect(b.mics.count == 2 && b.state.handsFreeNote == AppState.handsFreeMicNote)
        b.micFails = false
        b.now += 5
        b.state.checkHandsFree()
        #expect(b.listening && b.state.handsFreeNote == nil)
    }
}
