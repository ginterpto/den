import Foundation

/// A compact view of one session for the pet.
public struct PetSessionInfo: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var status: SessionStatus
    public var statusSince: Date
    public var detail: String?

    public init(id: UUID, name: String, status: SessionStatus, statusSince: Date, detail: String? = nil) {
        self.id = id; self.name = name; self.status = status; self.statusSince = statusSince; self.detail = detail
    }
}

/// What the pet should look like and say, derived from every live session.
public struct PetMood: Equatable, Sendable {
    public var animation: PetAnimation
    /// One-line summary for the bubble, e.g. "2 working · den needs you".
    public var headline: String
    /// The session the pet wants the user to look at, if any (attention first, then unseen done).
    public var focus: UUID?
    public var counts: [SessionStatus: Int]

    public init(animation: PetAnimation, headline: String, focus: UUID?, counts: [SessionStatus: Int]) {
        self.animation = animation; self.headline = headline; self.focus = focus; self.counts = counts
    }
}

public enum PetBrain {
    /// After this long with nothing busy and nothing new, the pet falls asleep.
    public static let sleepAfter: TimeInterval = 10 * 60

    public static func mood(for sessions: [PetSessionInfo], now: Date = Date(), lastUserActivity: Date) -> PetMood {
        var counts: [SessionStatus: Int] = [:]
        for s in sessions { counts[s.status, default: 0] += 1 }
        let live = sessions.filter { $0.status != .ended }
        let attention = live.filter { $0.status == .attention }.sorted { $0.statusSince < $1.statusSince }
        let done = live.filter { $0.status == .done }.sorted { $0.statusSince > $1.statusSince }

        var parts: [String] = []
        func add(_ st: SessionStatus, _ word: String) { if let n = counts[st], n > 0 { parts.append("\(n) \(word)") } }
        add(.working, "working"); add(.thinking, "thinking"); add(.background, "in background")

        if let a = attention.first {
            let more = attention.count > 1 ? " (+\(attention.count - 1))" : ""
            return PetMood(animation: .attention, headline: "\(a.name) needs you\(more)", focus: a.id, counts: counts)
        }
        if live.contains(where: { $0.status == .working }) {
            return PetMood(animation: .working, headline: parts.joined(separator: " · "), focus: done.first?.id, counts: counts)
        }
        if live.contains(where: { $0.status == .thinking || $0.status == .starting }) {
            return PetMood(animation: .thinking, headline: parts.isEmpty ? "Starting up…" : parts.joined(separator: " · "),
                           focus: done.first?.id, counts: counts)
        }
        if let d = done.first {
            let more = done.count > 1 ? " (+\(done.count - 1))" : ""
            let anim: PetAnimation = live.contains(where: { $0.status == .background }) ? .background : .done
            return PetMood(animation: anim, headline: "\(d.name) is done\(more)", focus: d.id, counts: counts)
        }
        if live.contains(where: { $0.status == .background }) {
            return PetMood(animation: .background, headline: parts.joined(separator: " · "), focus: nil, counts: counts)
        }
        let lastChange = live.map(\.statusSince).max() ?? .distantPast
        let quiet = now.timeIntervalSince(max(lastChange, lastUserActivity))
        if quiet > sleepAfter {
            return PetMood(animation: .sleep, headline: live.isEmpty ? "No sessions · zzz" : "All quiet · zzz", focus: nil, counts: counts)
        }
        let headline = live.isEmpty ? "No sessions yet" : "\(live.count) idle · ready when you are"
        return PetMood(animation: .idle, headline: headline, focus: nil, counts: counts)
    }

    static let defaultPhrases: [PetAnimation: [String]] = [
        .done: ["All done!", "Finished ✓", "Ta-da!", "Ready for review", "Nailed it"],
        .attention: ["Psst… over here!", "Need a decision", "Waiting on you", "Hey! Look!"],
        .working: ["On it…", "Typing away", "Crunching…", "Busy busy"],
        .thinking: ["Hmm…", "Thinking it through", "Pondering…"],
        .background: ["Helpers are out", "Running in the back"],
        .sleep: ["zzz", "…zzz…"],
        .idle: ["Hi!", "What's next?", "Ready!"],
    ]

    /// A short exclamation for an event, preferring the pet's own phrases.
    public static func phrase(for a: PetAnimation, custom: [String: [String]]?, seed: Int) -> String {
        let list = custom?[a.rawValue] ?? defaultPhrases[a] ?? defaultPhrases[.idle]!
        return list[abs(seed) % list.count]
    }
}
