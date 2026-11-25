import Foundation

/// The animations a pet can have. Any missing one falls back along `fallbacks`, ending at `idle`.
public enum PetAnimation: String, CaseIterable, Codable, Sendable {
    case idle, thinking, working, background, attention, done, sleep, walk, error
    /// Being dragged around by the user.
    case grab

    /// File-name prefixes accepted for each animation (case-insensitive).
    public var aliases: [String] {
        switch self {
        case .idle: ["idle", "stand", "default", "base"]
        case .thinking: ["thinking", "think"]
        case .working: ["working", "work", "typing", "busy"]
        case .background: ["background", "bg", "waiting", "wait"]
        case .attention: ["attention", "alert", "needs", "help"]
        case .done: ["done", "happy", "celebrate", "success"]
        case .sleep: ["sleep", "sleeping", "nap"]
        case .walk: ["walk", "walking", "move"]
        case .error: ["error", "sad", "fail"]
        case .grab: ["grab", "grabbed", "held", "dangle", "drag"]
        }
    }

    public var fallbacks: [PetAnimation] {
        switch self {
        case .idle: []
        case .background: [.working, .thinking]
        case .error: [.attention]
        case .walk: [.idle]
        case .grab: [.attention]
        default: []
        }
    }

    public static let imageExtensions: Set<String> = ["png", "gif", "jpg", "jpeg", "webp", "heic", "tiff", "bmp"]

    /// "working_2.png" → (.working, 2); "idle.png" → (.idle, 0); "walk1" → (.walk, 1).
    public static func classify(fileName: String) -> (PetAnimation, Int)? {
        let url = URL(fileURLWithPath: fileName)
        guard imageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        // Longest alias first so "sleeping" beats "sleep"… and "background" beats "bg".
        let all = PetAnimation.allCases.flatMap { a in a.aliases.map { (a, $0) } }.sorted { $0.1.count > $1.1.count }
        for (anim, alias) in all where stem.hasPrefix(alias) {
            let rest = stem.dropFirst(alias.count).trimmingCharacters(in: CharacterSet(charactersIn: " _-."))
            if rest.isEmpty { return (anim, 0) }
            if let n = Int(rest) { return (anim, n) }
        }
        return nil
    }

    /// Groups image file names into animations, frames sorted by their number then name.
    /// Unrecognised names become extra idle frames so a folder of arbitrary images still works.
    public static func layout(fileNames: [String]) -> [PetAnimation: [String]] {
        var buckets: [PetAnimation: [(Int, String)]] = [:]
        var unknown: [String] = []
        for f in fileNames {
            if let (a, n) = classify(fileName: f) { buckets[a, default: []].append((n, f)) }
            else if imageExtensions.contains(URL(fileURLWithPath: f).pathExtension.lowercased()) { unknown.append(f) }
        }
        if buckets[.idle] == nil, !unknown.isEmpty {
            buckets[.idle] = unknown.sorted().enumerated().map { ($0.offset, $0.element) }
        }
        return buckets.mapValues { $0.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.1) }
    }

    /// Resolves an animation with fallbacks to whatever the pack has.
    public static func resolve(_ a: PetAnimation, in available: Set<PetAnimation>) -> PetAnimation? {
        if available.contains(a) { return a }
        for f in a.fallbacks where available.contains(f) { return f }
        return available.contains(.idle) ? .idle : available.first
    }
}

/// `pet.json` inside a pet folder. Every field is optional.
public struct PetManifest: Codable, Equatable, Sendable {
    public var name: String?
    /// Frames per second for frame animations (default 4).
    public var fps: Double?
    /// Draw with nearest-neighbour scaling (crisp pixels). Default true.
    public var pixelArt: Bool?
    /// Hex colour for the app-icon background, e.g. "#FFB347".
    public var tint: String?
    /// Default display height in points (default 96).
    public var size: Double?
    /// Short phrases the pet says, per animation name, e.g. {"done": ["Nailed it!"]}.
    public var phrases: [String: [String]]?

    public init(name: String? = nil, fps: Double? = nil, pixelArt: Bool? = nil, tint: String? = nil,
                size: Double? = nil, phrases: [String: [String]]? = nil) {
        self.name = name; self.fps = fps; self.pixelArt = pixelArt; self.tint = tint; self.size = size; self.phrases = phrases
    }
}
