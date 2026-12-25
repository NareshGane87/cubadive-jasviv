import Foundation

/// Hands-free voice: "Hey Jasviv, open Safari" with no key held. The pure
/// half: what counts as the wake phrase, when an utterance ends, and what an
/// utterance asks for. The app listens and transcribes on this Mac only
/// (HandsFreeListener); nothing said without the wake phrase leaves it.
public enum WakePhrase {
    public static let display = "Hey Jasviv"
    /// Spellings the recognizer is told to expect.
    public static let hints = ["Hey Jasviv", "Jasviv"]

    static let name = "jasviv"
    /// What a recognizer that does not know the name writes for it. One more
    /// wrong letter is allowed on each; two would let "Hey Jasmin" through.
    static let spellings = [name, "jasveev", "jasveer", "jazzviv", "joshviv", "justviv"]
    static let greetings: Set<String> = ["hey", "hay", "hi", "hello", "ok", "okay"]

    /// The words after the wake phrase ("" for the phrase alone), or nil when
    /// `text` does not start with it. The recognizer does not know the name
    /// and writes "Jas Viv", "Jazz Viv" or "Jasveer", so after a greeting a
    /// near miss counts. Without a greeting ("Jasviv, stop") only the name
    /// itself does.
    public static func remainder(in text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < words.count, i < 2, greetings.contains(normalized(words[i])) { i += 1 }
        let greeted = i > 0
        var best: (distance: Int, end: Int)?
        var joined = ""
        for end in i..<min(words.count, i + 3) {
            joined += normalized(words[end])
            let d = greeted ? spellings.map { distance(joined, $0) }.min() ?? Int.max : distance(joined, name)
            if d <= (greeted ? 1 : 0), d < (best?.distance ?? Int.max) { best = (d, end + 1) }
        }
        guard let best else { return nil }
        return words[best.end...].joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.!?;:-")))
    }

    static func normalized(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Edit distance (insert, delete, replace).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = row[j]
                row[j] = next
            }
        }
        return row[b.count]
    }
}

/// What one hands-free utterance asks for.
public enum HandsFreeAction: Equatable, Sendable {
    case ignore
    /// The wake phrase alone: the next utterance is the request.
    case wake
    case command(String)
    case stop

    static let stopWords: Set<String> = [
        "stop", "stop it", "stop now", "stop that", "stop stop", "cancel", "cancel that", "cancel it", "abort", "halt",
        "never mind", "nevermind", "arrete", "annule", "para", "detente", "cancela", "basta", "stopp", "abbrechen",
        "ruko", "रुको", "बंद करो", "रुक जाओ",
    ]

    static func isStop(_ text: String) -> Bool {
        let plain = text.folding(options: [.caseInsensitive], locale: nil).lowercased()
        let latin = plain.folding(options: .diacriticInsensitive, locale: nil)
        return [plain, latin].contains { s in
            stopWords.contains(s.components(separatedBy: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                .filter { !$0.isEmpty && $0 != "please" }.joined(separator: " "))
        }
    }

    /// `awake`: said right after the wake phrase alone. `taskRunning`: a bare
    /// "stop" then stops the task, because stopping must never need a phrase.
    /// `confirming`: a question is on screen. Only a stop gets through: a voice
    /// in the room never answers or replaces a confirmation.
    public static func decide(_ text: String, awake: Bool, taskRunning: Bool, confirming: Bool = false) -> HandsFreeAction {
        let rest = WakePhrase.remainder(in: text)
        let said = (rest ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest != nil || awake || taskRunning || confirming, isStop(said) { return .stop }
        if confirming { return .ignore }
        if rest == "" { return .wake }
        guard rest != nil || awake, !said.isEmpty else { return .ignore }
        return .command(said)
    }
}

/// Cuts a continuous microphone stream into utterances by loudness, like the
/// brain's EnergyVAD (audio/vad.py): speech is well above the room's own
/// level, and an utterance ends after a pause. Keeps only the last moment of
/// audio while nobody speaks.
public struct UtteranceGate: Sendable {
    public enum Event: Equatable, Sendable {
        case started
        case ended(Data)
    }

    public static let sampleRate = 24_000
    static let marginDB = 12.0, minDB = -45.0
    static let startSeconds = 0.09, pauseSeconds = 0.8, preRollSeconds = 0.4, maxSeconds = 20.0
    /// Steady sound at one quieter level this long after the speech (a fan)
    /// is the room, not speech.
    static let steadySeconds = 1.0, steadyDropDB = 10.0, steadyRangeDB = 6.0

    private var noise = -60.0
    private var active = false
    private var buffer = Data()
    private var voiced = 0.0, silent = 0.0, steady = 0.0
    private var low = 0.0, high = 0.0, peak = -120.0

    public init() {}

    /// Little-endian PCM16 mono at 24 kHz.
    public mutating func feed(_ pcm: Data) -> [Event] {
        guard pcm.count >= 2 else { return [] }
        let seconds = Self.seconds(pcm.count)
        let db = Self.decibels(pcm)
        let loud = db > max(Self.minDB, noise + Self.marginDB)
        buffer.append(pcm)
        guard active else {
            if !loud { noise = 0.95 * noise + 0.05 * db }
            voiced = loud ? voiced + seconds : 0
            peak = loud ? max(peak, db) : -120
            guard voiced >= Self.startSeconds else {
                let keep = Int(Self.preRollSeconds * Double(Self.sampleRate)) * 2
                if buffer.count > keep { buffer = Data(buffer.suffix(keep)) }
                return []
            }
            active = true
            silent = 0
            steady = 0
            return [.started]
        }
        if loud {
            silent = 0
            peak = max(peak, db)
            if db > peak - Self.steadyDropDB {
                steady = 0
            } else if steady > 0, max(high, db) - min(low, db) <= Self.steadyRangeDB {
                low = min(low, db)
                high = max(high, db)
                steady += seconds
            } else {
                low = db
                high = db
                steady = seconds
            }
        } else {
            silent += seconds
        }
        let room = steady >= Self.steadySeconds
        if room { noise = max(noise, high) }
        let full = Self.seconds(buffer.count) >= Self.maxSeconds
        // Loud without a pause for this long is music or a machine: learn its level.
        if full, silent == 0 { noise = max(noise, min(db, -20) - Self.marginDB / 2) }
        guard silent >= Self.pauseSeconds || room || full else { return [] }
        let utterance = buffer
        reset()
        return [.ended(utterance)]
    }

    /// Drops the open utterance; the learned room level stays.
    public mutating func reset() {
        active = false
        buffer = Data()
        voiced = 0
        silent = 0
        steady = 0
        peak = -120
    }

    static func seconds(_ bytes: Int) -> Double { Double(bytes / 2) / Double(sampleRate) }

    static func decibels(_ pcm: Data) -> Double {
        let n = pcm.count / 2
        var sum = 0.0
        pcm.withUnsafeBytes { raw in
            for i in 0..<n {
                let v = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
                sum += v * v
            }
        }
        return sum > 0 ? 10 * log10(sum / Double(n)) : -120
    }
}
