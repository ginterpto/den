import Foundation
import SwiftUI
import SwiftTerm
import DenCore

/// What survives an app restart about a session.
struct SessionRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var kind: AgentKind
    var cwd: String
    var liveCwd: String?
    var customTitle: String?
    var colorHex: String
    var agentSessionId: String?
    var initialPrompt: String?
    var extraArgs: String
    var createdAt: Date
    var endedAt: Date?
    var lastStatus: SessionStatus
    var lastDetail: String?
    var git: GitSnapshot?
    var references: ReferenceList?
    var refsVisible: Bool?

    var displayName: String { customTitle ?? git?.repoName ?? (liveCwd ?? cwd).lastPathComponent }
}

@MainActor @Observable
final class Session: Identifiable {
    let id: UUID
    var kind: AgentKind
    var cwd: String
    var customTitle: String?
    var colorHex: String
    var initialPrompt: String?
    var extraArgs: String
    var createdAt: Date
    var activity = SessionActivity()
    var liveCwd: String?
    var git: GitSnapshot?
    var references = ReferenceList()
    var terminalTitle = ""
    var showShell = false
    var exitCode: Int32?
    /// Per-session: is the reference panel open for this session.
    var refsVisible = true
    /// A pinned agent conversation id (Claude: assigned by Den; Codex: reported by its notify hook).
    var agentSessionId: String?

    @ObservationIgnored var terminal: DenTerminalView?
    @ObservationIgnored var shell: DenTerminalView?
    @ObservationIgnored var eventsOffset: UInt64 = 0
    @ObservationIgnored var transcriptOffsets: [String: UInt64] = [:]
    /// A transcript scan is running in the background; further hook events wait for it.
    @ObservationIgnored var transcriptScanPending = false
    @ObservationIgnored var lastScan = Date.distantPast
    @ObservationIgnored var lastGitRefresh = Date.distantPast
    @ObservationIgnored fileprivate var delegateBox: TerminalDelegateBox?
    @ObservationIgnored var onEffect: ((Session, ActivityEffect) -> Void)?

    init(id: UUID = UUID(), kind: AgentKind, cwd: String, colorHex: String, initialPrompt: String? = nil, extraArgs: String = "") {
        self.id = id
        self.kind = kind
        self.cwd = cwd
        self.colorHex = colorHex
        self.initialPrompt = initialPrompt
        self.extraArgs = extraArgs
        self.createdAt = Date()
    }

    var color: SwiftUI.Color { SwiftUI.Color(hex: colorHex) }
    var status: SessionStatus { activity.status }
    var workingDir: String { liveCwd ?? activity.cwd ?? cwd }
    var displayName: String { customTitle ?? git?.repoName ?? workingDir.lastPathComponent }

    /// "⎇ main" or "worktree-name · branch".
    var branchLine: String? {
        guard let g = git else { return nil }
        if let wt = g.worktree, wt != g.branch { return "\(wt) · \(g.branch)" }
        return g.branch
    }

    var record: SessionRecord {
        SessionRecord(id: id, kind: kind, cwd: cwd, liveCwd: workingDir, customTitle: customTitle, colorHex: colorHex,
                      agentSessionId: activity.agentSessionId ?? agentSessionId, initialPrompt: initialPrompt,
                      extraArgs: extraArgs, createdAt: createdAt, endedAt: status == .ended ? activity.statusSince : nil,
                      lastStatus: status, lastDetail: activity.detail, git: git, references: references, refsVisible: refsVisible)
    }

    // MARK: Process

    static func environment(sessionId: UUID) -> [String] {
        var env = ProcessInfo.processInfo.environment
        // Den may itself be launched from an agent's terminal during development.
        for k in env.keys where k.hasPrefix("CLAUDE_CODE") || k == "CLAUDECODE" || k.hasPrefix("CODEX_") { env[k] = nil }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Den"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["DEN_SESSION_ID"] = sessionId.uuidString
        env["DEN_EVENTS_DIR"] = AppPaths.events.path
        env["DEN_HOOK"] = AppPaths.hookPath
        return env.map { "\($0.key)=\($0.value)" }
    }

    static var userShell: String {
        let s = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return FileManager.default.isExecutableFile(atPath: s) ? s : "/bin/zsh"
    }

    /// Starts the session's main terminal with `spec`.
    func start(_ spec: LaunchSpec) {
        let view = DenTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let box = TerminalDelegateBox(session: self, isShell: false)
        delegateBox = box
        view.processDelegate = box
        view.onUserInput = { [weak self] in
            self?.activity.userTyped()
        }
        view.onDroppedPaths = { [weak self] paths in
            self?.addReferences(paths)
        }
        terminal = view
        activity = SessionActivity()
        activity.agentSessionId = spec.resumeId ?? spec.newSessionId
        exitCode = nil
        let dir = FileManager.default.fileExists(atPath: workingDir) ? workingDir : cwd
        if let cmd = spec.command() {
            view.startProcess(executable: Self.userShell, args: ["-l", "-i", "-c", cmd],
                              environment: Self.environment(sessionId: id), currentDirectory: dir)
        } else {
            view.startProcess(executable: Self.userShell, args: ["-l"],
                              environment: Self.environment(sessionId: id), execName: "-" + Self.userShell.lastPathComponent,
                              currentDirectory: dir)
        }
    }

    /// The plain "run my own commands" terminal in the session's current folder.
    func ensureShell() -> DenTerminalView {
        if let s = shell, s.process.running { return s }
        let view = DenTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 240))
        let box = TerminalDelegateBox(session: self, isShell: true)
        objc_setAssociatedObject(view, &shellBoxKey, box, .OBJC_ASSOCIATION_RETAIN)
        view.processDelegate = box
        view.startProcess(executable: Self.userShell, args: ["-l"], environment: Self.environment(sessionId: UUID()),
                          execName: "-" + Self.userShell.lastPathComponent, currentDirectory: workingDir)
        shell = view
        return view
    }

    func terminate() {
        terminal?.terminate()
        shell?.terminate()
    }

    func addReferences(_ paths: [String]) {
        // Resolve symlinks (/tmp → /private/tmp) so one file is one card.
        let usable = paths.filter { ReferenceKind.of(path: $0) != nil && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        if !usable.isEmpty { references.add(usable) }
    }

    fileprivate func processExited(code: Int32?) {
        exitCode = code
        if let e = activity.processExited() { onEffect?(self, e) }
    }
}

private var shellBoxKey = 0

/// Receives SwiftTerm's process callbacks for a session (kept separate so the view does not retain the session).
@MainActor private final class TerminalDelegateBox: LocalProcessTerminalViewDelegate {
    weak var session: Session?
    let isShell: Bool
    init(session: Session, isShell: Bool) { self.session = session; self.isShell = isShell }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard !isShell else { return }
        session?.terminalTitle = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard !isShell, let d = directory, let url = URL(string: d), url.isFileURL else { return }
        session?.liveCwd = url.path
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        if isShell {
            DispatchQueue.main.async {
                guard let s = self.session, s.shell === source else { return }
                s.showShell = false
                s.shell = nil
            }
        } else {
            DispatchQueue.main.async {
                // A restarted session has a new terminal; ignore the old process ending.
                guard let s = self.session, s.terminal === source else { return }
                s.processExited(code: exitCode)
            }
        }
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        guard !isShell, let s = session else { return }
        if let e = s.activity.bell() { s.onEffect?(s, e) }
    }
}
