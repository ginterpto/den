import Foundation

/// The kinds of program a Den session can run.
public enum AgentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex, antigravity, shell

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .shell: "Shell"
        }
    }

    /// The CLI binary looked up on the login-shell PATH.
    public var executable: String? {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .antigravity: "agy"
        case .shell: nil
        }
    }

    /// SF Symbol used across the UI.
    public var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "atom"
        case .shell: "terminal"
        }
    }

    public var isAgent: Bool { self != .shell }
}

/// What a session is doing right now. Ordered from most to least urgent for the pet.
public enum SessionStatus: String, Codable, CaseIterable, Sendable {
    case attention   // waiting on the user: permission prompt, question
    case working     // running a tool
    case thinking    // model is generating / planning
    case background  // turn ended but subagents or background tasks still run
    case starting
    case done        // finished a turn the user has not looked at yet
    case idle        // waiting for the next prompt
    case ended       // process exited

    public var label: String {
        switch self {
        case .attention: "Needs you"
        case .working: "Working"
        case .thinking: "Thinking"
        case .background: "Background"
        case .starting: "Starting"
        case .done: "Done"
        case .idle: "Idle"
        case .ended: "Ended"
        }
    }

    /// Lower is more urgent.
    public var urgency: Int { SessionStatus.allCases.firstIndex(of: self)! }

    public var isBusy: Bool { self == .working || self == .thinking || self == .background || self == .starting }
}
