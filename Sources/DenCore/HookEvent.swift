import Foundation

/// One line written by `den-hook`: `{"agent":"claude","event":"PreToolUse","ts":1732.5,"payload":{...}}`.
public struct HookEvent: Sendable, Equatable {
    public var agent: String
    public var event: String
    public var ts: Date
    // The payload fields Den uses, pulled out of the agent's JSON.
    public var agentSessionId: String?
    public var cwd: String?
    public var transcriptPath: String?
    public var toolName: String?
    public var toolDetail: String?
    public var filePaths: [String] = []
    public var message: String?
    public var notificationType: String?
    public var lastAssistantMessage: String?
    public var prompt: String?
    public var runInBackground = false

    public init(agent: String, event: String, ts: Date = Date()) {
        self.agent = agent
        self.event = event
        self.ts = ts
    }

    public static func parse(line: String) -> HookEvent? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let agent = obj["agent"] as? String, let event = obj["event"] as? String
        else { return nil }
        var e = HookEvent(agent: agent, event: event,
                          ts: Date(timeIntervalSince1970: (obj["ts"] as? Double) ?? Date().timeIntervalSince1970))
        let p = obj["payload"] as? [String: Any] ?? [:]
        e.agentSessionId = (p["session_id"] ?? p["thread-id"] ?? p["thread_id"]) as? String
        e.cwd = p["cwd"] as? String
        e.transcriptPath = p["transcript_path"] as? String
        e.toolName = p["tool_name"] as? String
        e.message = p["message"] as? String
        e.notificationType = p["notification_type"] as? String
        e.lastAssistantMessage = (p["last_assistant_message"] ?? p["last-assistant-message"]) as? String
        e.prompt = p["prompt"] as? String
        if let input = p["tool_input"] as? [String: Any] {
            e.runInBackground = (input["run_in_background"] as? Bool) ?? false
            for key in ["file_path", "notebook_path", "path"] {
                if let s = input[key] as? String { e.filePaths.append(s) }
            }
            e.toolDetail = Self.summarize(tool: e.toolName ?? "", input: input)
        }
        if e.event == "notify", let type = p["type"] as? String { e.notificationType = type }
        return e
    }

    /// A short human line for a tool call, e.g. "Edit · Session.swift" or "Bash · swift test".
    static func summarize(tool: String, input: [String: Any]) -> String {
        if let path = (input["file_path"] ?? input["notebook_path"]) as? String {
            return "\(tool) · \((path as NSString).lastPathComponent)"
        }
        if let cmd = input["command"] as? String {
            let first = cmd.split(separator: "\n").first.map(String.init) ?? cmd
            return "\(tool) · \(first.prefix(60))"
        }
        if let desc = (input["description"] ?? input["pattern"] ?? input["query"] ?? input["url"]) as? String {
            return "\(tool) · \(desc.prefix(60))"
        }
        return tool
    }
}

/// What the app should do after an event changed a session (notify, celebrate…).
public enum ActivityEffect: Equatable, Sendable {
    case turnFinished(message: String?)
    case needsAttention(message: String?)
    case ended
}

/// The status state machine for one session. Fed by hook events (exact) and by terminal
/// activity (a heuristic used only while no hook has ever fired for the session).
public struct SessionActivity: Equatable, Sendable {
    public var status: SessionStatus = .starting
    public var detail: String?
    public var agentSessionId: String?
    public var transcriptPath: String?
    public var cwd: String?
    public var lastMessage: String?
    public var hooksSeen = false
    public var subagents = 0
    public var backgroundTasks = 0
    public var statusSince = Date()
    /// When the current turn started (UserPromptSubmit), for "worked 3m" summaries.
    public var turnStartedAt: Date?

    public init() {}

    mutating func set(_ s: SessionStatus, at date: Date) {
        if s != status { status = s; statusSince = date }
    }

    @discardableResult
    public mutating func apply(_ e: HookEvent) -> ActivityEffect? {
        // Codex's `notify` only reports finished turns; it does not replace the activity heuristic.
        if e.event != "notify" { hooksSeen = true }
        if let id = e.agentSessionId, !id.isEmpty { agentSessionId = id }
        if let t = e.transcriptPath { transcriptPath = t }
        if let c = e.cwd, !c.isEmpty { cwd = c }
        let at = e.ts
        switch e.event {
        case "SessionStart":
            if status == .starting || status == .ended { set(.idle, at: at) }
            detail = nil
        case "UserPromptSubmit":
            set(.thinking, at: at)
            detail = e.prompt.map { "“\($0.prefix(50))”" }
            backgroundTasks = 0
            turnStartedAt = at
        case "PreToolUse":
            set(.working, at: at)
            detail = e.toolDetail ?? e.toolName
            if e.runInBackground { backgroundTasks += 1 }
        case "PostToolUse", "PostToolUseFailure":
            if status == .working { set(.thinking, at: at) }
        case "SubagentStart":
            subagents += 1
        case "SubagentStop":
            subagents = max(0, subagents - 1)
            if status == .background && subagents == 0 && backgroundTasks == 0 {
                set(.done, at: at)
                return .turnFinished(message: lastMessage)
            }
        case "PreCompact":
            set(.thinking, at: at)
            detail = "Compacting context…"
        case "PermissionRequest":
            set(.attention, at: at)
            detail = e.toolDetail.map { "Approve \($0)" } ?? "Approval needed"
            return .needsAttention(message: detail)
        case "Notification":
            let type = e.notificationType ?? ""
            let msg = e.message ?? ""
            if type == "idle_prompt" || msg.localizedCaseInsensitiveContains("waiting for your input") {
                if status != .done { set(.idle, at: at) }
            } else if type == "auth_success" {
                break
            } else {
                set(.attention, at: at)
                detail = msg.isEmpty ? "Needs your attention" : msg
                return .needsAttention(message: detail)
            }
        case "Stop", "agent-turn-complete", "notify":
            if let m = e.lastAssistantMessage, !m.isEmpty { lastMessage = m }
            if subagents > 0 || backgroundTasks > 0 {
                set(.background, at: at)
                detail = subagents > 0 ? "\(subagents) subagent\(subagents == 1 ? "" : "s") running" : "Background task running"
                return nil
            }
            set(.done, at: at)
            detail = lastMessage.map { String($0.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces) }
            return .turnFinished(message: lastMessage)
        case "Interrupt":
            set(.idle, at: at)
        case "SessionEnd":
            set(.ended, at: at)
            return .ended
        default:
            break
        }
        return nil
    }

    /// The user looked at the session: a finished turn is no longer news.
    public mutating func markSeen(at date: Date = Date()) {
        if status == .done { set(.idle, at: date) }
    }

    /// Heuristic for agents without hooks (and as the very first signal before SessionStart).
    /// - Parameters:
    ///   - lastOutput: last time the program wrote to the terminal (excluding keystroke echo).
    ///   - now: current time.
    @discardableResult
    public mutating func applyHeuristic(lastOutput: Date?, now: Date, isShell: Bool) -> ActivityEffect? {
        guard !hooksSeen, status != .ended, status != .attention else { return nil }
        let quietFor = lastOutput.map { now.timeIntervalSince($0) } ?? .infinity
        if quietFor < 1.2 {
            if status != .working {
                // Starting programs print their banner: count that as starting, not work.
                if status == .starting && now.timeIntervalSince(statusSince) < 4 { return nil }
                set(.working, at: now)
                turnStartedAt = now
            }
            return nil
        }
        if status == .working && quietFor > 2.5 {
            let worked = now.timeIntervalSince(turnStartedAt ?? statusSince)
            // A shell that printed for a moment is not a "finished job".
            if isShell && worked < 8 { set(.idle, at: now); return nil }
            set(.done, at: now)
            return .turnFinished(message: nil)
        }
        if status == .starting && quietFor > 3 { set(.idle, at: now) }
        return nil
    }

    /// Hooks do not fire when the user interrupts a turn (Esc). Agents animate a spinner the whole
    /// time they are busy, so a long silence while "busy" means the turn was cancelled.
    @discardableResult
    public mutating func applyStall(lastOutput: Date?, now: Date, after seconds: TimeInterval = 12) -> Bool {
        guard hooksSeen, status == .thinking || status == .working else { return false }
        let quietFor = lastOutput.map { now.timeIntervalSince($0) } ?? .infinity
        guard quietFor > seconds, now.timeIntervalSince(statusSince) > seconds else { return false }
        set(.idle, at: now)
        detail = "Interrupted"
        return true
    }

    public mutating func processExited(at date: Date = Date()) -> ActivityEffect? {
        guard status != .ended else { return nil }
        set(.ended, at: date)
        return .ended
    }

    /// A bell from a program without hooks usually means "look at me".
    public mutating func bell(at date: Date = Date()) -> ActivityEffect? {
        guard !hooksSeen, status != .ended else { return nil }
        set(.attention, at: date)
        detail = "Rang the bell"
        return .needsAttention(message: nil)
    }

    /// The user typed into a session that was waiting on them.
    public mutating func userTyped(at date: Date = Date()) {
        if status == .attention && !hooksSeen { set(.idle, at: date) }
        markSeen(at: date)
    }
}
