import Foundation
import Testing
@testable import CubadiveCore

@Test func theWakePhraseIsFoundHoweverTheRecognizerSpellsIt() {
    for heard in ["Hey Cubadive open Safari", "Hey, Cuba dive, open Safari", "hey Kuba dive open Safari",
                  "Hey scuba dive open Safari", "Hi Cuba drive. open Safari", "OK Cubadive open Safari",
                  "Cuba dive open Safari", "Hey Cubadive: open Safari"] {
        #expect(WakePhrase.remainder(in: heard) == "open Safari", "\(heard)")
    }
    #expect(WakePhrase.remainder(in: "Hey Cubadive.") == "")
}

@Test func ordinarySpeechIsNotTheWakePhrase() {
    for heard in ["", "hey", "Hey there, open Safari", "open Safari", "scuba diving is fun", "scuba dive tomorrow",
                  "we built hey Cubadive last year", "Hey could I have the bill", "Hey Siri open Safari",
                  "Hey cooperative people", "OK let's go"] {
        #expect(WakePhrase.remainder(in: heard) == nil, "\(heard)")
    }
}

@Test func onlyAddressedSpeechIsACommand() {
    func decide(_ s: String, awake: Bool = false, running: Bool = false, confirming: Bool = false) -> HandsFreeAction {
        HandsFreeAction.decide(s, awake: awake, taskRunning: running, confirming: confirming)
    }
    #expect(decide("open Safari") == .ignore)
    #expect(decide("Hey Cubadive, open Safari") == .command("open Safari"))
    #expect(decide("Hey Cubadive") == .wake)
    #expect(decide("open Safari", awake: true) == .command("open Safari"))
    #expect(decide("", awake: true) == .ignore)
    // Stop: with the phrase always, bare only while there is something to stop.
    #expect(decide("Hey Cubadive, stop.") == .stop)
    #expect(decide("Stop!", running: true) == .stop)
    #expect(decide("रुको", running: true) == .stop)
    #expect(decide("Stop") == .ignore)
    #expect(decide("stop the timer", running: true) == .ignore)
    #expect(decide("Hey Cubadive stop the timer") == .command("stop the timer"))
    // A voice in the room never answers or replaces a confirmation.
    #expect(decide("Hey Cubadive yes send it", confirming: true) == .ignore)
    #expect(decide("Hey Cubadive", confirming: true) == .ignore)
    #expect(decide("cancel", confirming: true) == .stop)
}

/// 40 ms of a tone at `level` (0...1), as the microphone delivers it.
private func chunk(_ level: Double) -> Data {
    var d = Data()
    for i in 0..<960 {
        let v = UInt16(bitPattern: Int16(sin(Double(i) * 0.2) * level * 32767))
        d.append(UInt8(v & 0xFF))
        d.append(UInt8(v >> 8))
    }
    return d
}

private func run(_ gate: inout UtteranceGate, _ level: Double, seconds: Double) -> [UtteranceGate.Event] {
    (0..<Int((seconds / 0.04).rounded())).flatMap { _ in gate.feed(chunk(level)) }
}

@Test func anUtteranceStartsWithSpeechAndEndsAfterAPause() throws {
    var gate = UtteranceGate()
    #expect(run(&gate, 0.0005, seconds: 5).isEmpty, "a quiet room")
    #expect(run(&gate, 0.2, seconds: 1) == [.started])
    #expect(run(&gate, 0.0005, seconds: 0.4).isEmpty, "a short pause inside the request")
    #expect(run(&gate, 0.2, seconds: 1).isEmpty)
    let end = run(&gate, 0.0005, seconds: 1)
    guard case .ended(let pcm)? = end.first, end.count == 1 else { Issue.record("no end: \(end.count)"); return }
    let seconds = Double(pcm.count / 2) / 24_000
    #expect(seconds > 3 && seconds < 4, "both parts and a little of the room before: \(seconds)")
    #expect(run(&gate, 0.2, seconds: 0.5) == [.started], "ready for the next one")
}

@Test func aClickIsNotSpeechAndAFanDoesNotHoldTheRequestOpen() {
    var gate = UtteranceGate()
    _ = run(&gate, 0.0005, seconds: 2)
    #expect(run(&gate, 0.3, seconds: 0.04).isEmpty)
    #expect(run(&gate, 0.0005, seconds: 1).isEmpty)
    #expect(run(&gate, 0.3, seconds: 1) == [.started])
    #expect(run(&gate, 0.02, seconds: 2).count == 1, "a steady fan ends it")
}

@Test func anUtteranceNeverGrowsPastItsLimit() {
    var gate = UtteranceGate()
    let ends = run(&gate, 0.3, seconds: 21).filter { $0 != .started }
    #expect(ends.count == 1)
}
