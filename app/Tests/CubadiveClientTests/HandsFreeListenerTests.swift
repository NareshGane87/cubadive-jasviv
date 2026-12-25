import Foundation
import Testing
@testable import CubadiveClient
@testable import CubadiveCore

private func pcm(_ level: Int16, seconds: Double) -> [Data] {
    let one = PCMChunker.littleEndian((0..<960).map { $0 % 20 < 10 ? level : -level })
    return Array(repeating: one, count: Int((seconds / 0.04).rounded()))
}

@MainActor private func until(_ done: () -> Bool) async throws {
    for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
}

@MainActor @Suite struct HandsFreeListenerTests {
    let us = Locale(identifier: "en-US")

    @Test func speechBecomesOneTranscriptAndSilenceNone() async throws {
        let recognizer = FakeRecognizer(result: .success("Hey Cubadive open safari"))
        let listener = HandsFreeListener(recognizer: recognizer, locale: us)
        var started = 0
        var texts: [String?] = []
        listener.onSpeechStarted = { started += 1 }
        listener.onTranscript = { texts.append($0) }
        (pcm(0, seconds: 2) + pcm(8000, seconds: 1) + pcm(0, seconds: 1.5)).forEach(listener.feed)
        try await until { !texts.isEmpty }
        #expect(started == 1)
        #expect(texts == ["Hey Cubadive open safari"])
        #expect(recognizer.heard.count == 1, "silence is never transcribed")
    }

    @Test func nothingIsReportedAfterStop() async throws {
        let listener = HandsFreeListener(recognizer: FakeRecognizer(), locale: us)
        var texts: [String?] = []
        listener.onTranscript = { texts.append($0) }
        pcm(8000, seconds: 1).forEach(listener.feed)
        listener.stop()
        pcm(0, seconds: 1.5).forEach(listener.feed)
        try await Task.sleep(for: .milliseconds(200))
        #expect(texts.isEmpty)
    }

    @Test func dictationTurnedOffIsSaidAndACoughIsNot() async throws {
        for (error, expected) in [
            (NSError(domain: "kLSRErrorDomain", code: 201), HandsFreeListener.dictationOff),
            (NSError(domain: "kAFAssistantErrorDomain", code: 1110), nil),
        ] as [(NSError, String?)] {
            let listener = HandsFreeListener(recognizer: FakeRecognizer(result: .failure(error)), locale: us)
            var heard = 0
            var problem: String?
            listener.onTranscript = { _ in heard += 1 }
            listener.onProblem = { problem = $0 }
            (pcm(8000, seconds: 1) + pcm(0, seconds: 1.5)).forEach(listener.feed)
            try await until { heard == 1 }
            try await Task.sleep(for: .milliseconds(50))
            #expect(heard == 1)
            #expect(problem == expected)
        }
    }

    @Test func aLanguageThisMacCannotRecognizeIsRefused() {
        #expect(HandsFreeListener.locale(us, recognizer: FakeRecognizer()) == us)
        #expect(HandsFreeListener.locale(Locale(identifier: "hi-IN"), recognizer: FakeRecognizer(onDevice: false)) == nil)
    }
}
