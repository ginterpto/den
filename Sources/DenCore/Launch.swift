import Foundation

/// Quotes a string for zsh/sh: `it's` -> `'it'\''s'`.
public func shellQuote(_ s: String) -> String {
    if !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=:@%+,".contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Everything needed to build the command line a session runs.
public struct LaunchSpec: Sendable, Equatable {
    public var kind: AgentKind
    public var prompt: String?
    public var extraArgs: String
    /// Agent conversation to reopen (Claude/Codex session id). `resume == true` with nil id = "most recent".
    public var resumeId: String?
    public var resume: Bool
    /// Claude only: the session id Den assigns up front so it can resume it later.
    public var newSessionId: String?
    /// Absolute path of the `den-hook` helper.
    public var hookPath: String
    /// Path of the Claude settings file that installs Den's hooks.
    public var claudeSettingsPath: String?
    /// Also pass Codex lifecycle hooks (Codex asks the user to review them once).
    public var codexHooks: Bool

    public init(kind: AgentKind, prompt: String? = nil, extraArgs: String = "", resumeId: String? = nil,
                resume: Bool = false, newSessionId: String? = nil, hookPath: String,
                claudeSettingsPath: String? = nil, codexHooks: Bool = false) {
        self.kind = kind; self.prompt = prompt; self.extraArgs = extraArgs; self.resumeId = resumeId
        self.resume = resume; self.newSessionId = newSessionId; self.hookPath = hookPath
        self.claudeSettingsPath = claudeSettingsPath; self.codexHooks = codexHooks
    }

    var trimmedPrompt: String? {
        guard let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
        return p
    }

    /// The command passed to `zsh -l -i -c`, or nil for a plain interactive shell.
    public func command() -> String? {
        var parts: [String] = []
        let extra = extraArgs.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .shell:
            return nil
        case .claude:
            parts = ["claude"]
            if resume {
                parts += resumeId.map { ["--resume", shellQuote($0)] } ?? ["--continue"]
            } else if let id = newSessionId {
                parts += ["--session-id", shellQuote(id)]
            }
            if let settings = claudeSettingsPath { parts += ["--settings", shellQuote(settings)] }
            if !extra.isEmpty { parts.append(extra) }
            if !resume, let p = trimmedPrompt { parts.append(shellQuote(p)) }
        case .codex:
            parts = ["codex"]
            if resume { parts += ["resume"] + (resumeId.map { [shellQuote($0)] } ?? ["--last"]) }
            parts += ["-c", shellQuote("notify=[\"\(hookPath)\",\"codex\",\"notify\"]")]
            parts += ["-c", "tui.notifications=true"]
            if codexHooks {
                for ev in Self.codexHookEvents {
                    let cmd = "\(shellQuote(hookPath)) codex \(ev)"
                    parts += ["-c", shellQuote("hooks.\(ev)=[{hooks=[{type=\"command\",command=\"\(cmd.replacingOccurrences(of: "\"", with: "\\\""))\"}]}]")]
                }
            }
            if !extra.isEmpty { parts.append(extra) }
            if !resume, let p = trimmedPrompt { parts.append(shellQuote(p)) }
        case .antigravity:
            parts = ["agy"]
            if resume { parts += resumeId.map { ["--conversation", shellQuote($0)] } ?? ["--continue"] }
            if !extra.isEmpty { parts.append(extra) }
            if !resume, let p = trimmedPrompt { parts += ["-i", shellQuote(p)] }
        }
        return parts.joined(separator: " ")
    }

    public static let claudeHookEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "PermissionRequest", "Notification", "Stop", "SubagentStart", "SubagentStop", "PreCompact", "SessionEnd",
    ]
    public static let codexHookEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop",
        "SubagentStart", "SubagentStop", "Interrupt",
    ]

    /// Claude `--settings` file content that reports every lifecycle event to `den-hook`.
    public static func claudeSettingsJSON(hookPath: String) -> String {
        var hooks: [String: Any] = [:]
        for ev in claudeHookEvents {
            var entry: [String: Any] = ["hooks": [["type": "command", "command": "\(shellQuote(hookPath)) claude \(ev)", "timeout": 5]]]
            if ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"].contains(ev) { entry["matcher"] = "*" }
            hooks[ev] = [entry]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys])
        return String(data: data, encoding: .utf8)!
    }
}
