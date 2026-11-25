import Foundation
import AppKit
import SwiftUI
import DenCore

private struct SavedState: Codable {
    var sessions: [SessionRecord] = []
    var previous: [SessionRecord] = []
    var recentFolders: [String] = []
    var selected: UUID?
}

/// Owns every session: creation, resume, order, status updates from hooks and terminal activity,
/// reference collection and persistence.
@MainActor @Observable
final class SessionStore {
    static let shared = SessionStore()

    var sessions: [Session] = []
    /// Sessions from earlier runs that can be resumed (newest first).
    var previous: [SessionRecord] = []
    var recentFolders: [String] = []
    var selectedId: UUID?
    var availableAgents: Set<AgentKind> = [.shell]
    var agentsChecked = false

    // UI state shared by windows and commands.
    var newSessionRequest: NewSessionRequest?
    var showPalette = false
    var lastUserActivity = Date()
    /// Bumps every tick so time-based labels ("3m") refresh.
    var now = Date()

    /// Called for every status effect (pet, notifications, sounds).
    @ObservationIgnored var onEffect: ((Session, ActivityEffect) -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var previousRunIds: Set<UUID> = []

    var selected: Session? { sessions.first { $0.id == selectedId } }

    private init() {
        AppPaths.writeClaudeSettings()
        load()
        installDarwinObserver()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        detectAgents()
    }

    func isFromLastRun(_ r: SessionRecord) -> Bool { previousRunIds.contains(r.id) }

    // MARK: Creating sessions

    struct NewSessionRequest: Identifiable {
        let id = UUID()
        var kind: AgentKind?
        var folder: String?
    }

    func requestNewSession(kind: AgentKind? = nil, folder: String? = nil) {
        newSessionRequest = NewSessionRequest(kind: kind, folder: folder ?? selected?.workingDir)
    }

    func nextColor() -> String {
        let used = Set(sessions.map(\.colorHex))
        return Theme.palette.first { !used.contains($0) } ?? Theme.palette[sessions.count % Theme.palette.count]
    }

    @discardableResult
    func newSession(kind: AgentKind, folder: String, prompt: String?, colorHex: String, extraArgs: String = "",
                    worktree: String? = nil, title: String? = nil) throws -> Session {
        var dir = folder
        if let wt = worktree?.trimmingCharacters(in: .whitespaces), !wt.isEmpty {
            dir = try Git.addWorktree(repo: folder, name: wt)
        }
        let s = Session(kind: kind, cwd: dir, colorHex: colorHex, initialPrompt: prompt, extraArgs: extraArgs)
        s.customTitle = title?.isEmpty == false ? title : nil
        let claudeId = kind == .claude ? UUID().uuidString.lowercased() : nil
        s.agentSessionId = claudeId
        attach(s)
        s.start(spec(for: s, prompt: prompt, newSessionId: claudeId))
        sessions.append(s)
        select(s.id)
        rememberFolder(folder)
        refreshGit(s)
        save()
        return s
    }

    func resume(_ r: SessionRecord) {
        let s = Session(id: r.id, kind: r.kind, cwd: r.cwd, colorHex: r.colorHex, initialPrompt: r.initialPrompt, extraArgs: r.extraArgs)
        s.customTitle = r.customTitle
        s.liveCwd = r.liveCwd
        s.git = r.git
        s.references = r.references ?? ReferenceList()
        s.refsVisible = r.refsVisible ?? true
        s.agentSessionId = r.agentSessionId
        attach(s)
        try? FileManager.default.removeItem(at: eventsURL(s))
        s.start(spec(for: s, prompt: nil, resume: r.kind.isAgent, resumeId: r.agentSessionId))
        sessions.append(s)
        previous.removeAll { $0.id == r.id }
        select(s.id)
        refreshGit(s)
        save()
    }

    /// Restart an ended session in place (keeps colour, order and references).
    func restart(_ s: Session, resume: Bool = true) {
        try? FileManager.default.removeItem(at: eventsURL(s))
        s.eventsOffset = 0
        s.start(spec(for: s, prompt: resume ? nil : s.initialPrompt, resume: resume && s.kind.isAgent,
                     resumeId: s.activity.agentSessionId ?? s.agentSessionId))
    }

    private func spec(for s: Session, prompt: String?, newSessionId: String? = nil, resume: Bool = false, resumeId: String? = nil) -> LaunchSpec {
        LaunchSpec(kind: s.kind, prompt: prompt, extraArgs: s.extraArgs, resumeId: resumeId, resume: resume,
                   newSessionId: newSessionId, hookPath: AppPaths.hookPath, claudeSettingsPath: AppPaths.claudeSettings.path,
                   codexHooks: UserDefaults.standard.bool(forKey: "codexHooks"))
    }

    private func attach(_ s: Session) {
        s.onEffect = { [weak self] session, effect in self?.onEffect?(session, effect) }
    }

    func close(_ s: Session) {
        s.terminate()
        var r = s.record
        r.endedAt = Date()
        if r.lastStatus != .ended { r.lastStatus = .ended }
        previous.insert(r, at: 0)
        previous = Array(previous.prefix(40))
        let idx = sessions.firstIndex { $0.id == s.id }
        sessions.removeAll { $0.id == s.id }
        try? FileManager.default.removeItem(at: eventsURL(s))
        if selectedId == s.id, let i = idx {
            selectedId = sessions.isEmpty ? nil : sessions[min(i, sessions.count - 1)].id
        }
        save()
    }

    func forget(_ r: SessionRecord) {
        previous.removeAll { $0.id == r.id }
        save()
    }

    func clearPrevious() {
        previous.removeAll()
        save()
    }

    func select(_ id: UUID?) {
        selectedId = id
        lastUserActivity = Date()
        if let s = selected {
            s.activity.markSeen()
            if Date().timeIntervalSince(s.lastGitRefresh) > 2 { refreshGit(s) }
        }
    }

    func selectRelative(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        let i = sessions.firstIndex { $0.id == selectedId } ?? 0
        select(sessions[(i + delta + sessions.count) % sessions.count].id)
    }

    /// Jumps to the session that most needs the user (attention, then unseen done).
    func selectMostUrgent() {
        let pick = sessions.filter { $0.status == .attention }.min { $0.activity.statusSince < $1.activity.statusSince }
            ?? sessions.filter { $0.status == .done }.max { $0.activity.statusSince < $1.activity.statusSince }
        if let p = pick { select(p.id) }
    }

    /// Drag-reorder: put `id` where `target` is.
    func move(_ id: UUID, to target: UUID) {
        guard id != target, let from = sessions.firstIndex(where: { $0.id == id }),
              let to = sessions.firstIndex(where: { $0.id == target }) else { return }
        let s = sessions.remove(at: from)
        sessions.insert(s, at: to)
    }

    private func rememberFolder(_ f: String) {
        recentFolders.removeAll { $0 == f }
        recentFolders.insert(f, at: 0)
        recentFolders = Array(recentFolders.prefix(12))
    }

    // MARK: Hook events

    private func eventsURL(_ s: Session) -> URL { AppPaths.events.appendingPathComponent("\(s.id.uuidString).jsonl") }

    private func installDarwinObserver() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { SessionStore.shared.pumpEvents() } }
        }, "dev.den.hook-event" as CFString, nil, .deliverImmediately)
    }

    func pumpEvents() {
        for s in sessions { pump(s) }
    }

    private func pump(_ s: Session) {
        let url = eventsURL(s)
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size > s.eventsOffset else { return }
        try? h.seek(toOffset: s.eventsOffset)
        guard let data = try? h.readToEnd(), let lastNL = data.lastIndex(of: 0x0A) else { return }
        let complete = data[data.startIndex...lastNL]
        s.eventsOffset += UInt64(complete.count)
        for line in complete.split(separator: 0x0A) {
            guard let str = String(data: Data(line), encoding: .utf8), let e = HookEvent.parse(line: str) else { continue }
            let effect = s.activity.apply(e)
            if let c = s.activity.cwd, c != s.liveCwd { s.liveCwd = c; refreshGit(s) }
            s.addReferences(e.filePaths.map { $0.hasPrefix("/") ? $0 : (s.workingDir as NSString).appendingPathComponent($0) })
            if let p = e.prompt { scanText(p, for: s) }
            if let m = e.lastAssistantMessage { scanText(m, for: s) }
            if ["Stop", "PostToolUse", "SubagentStop"].contains(e.event) { scanTranscript(s) }
            if e.event == "PostToolUse" || e.event == "Stop" { s.lastGitRefresh = .distantPast }
            if let eff = effect { onEffect?(s, eff) }
        }
    }

    // MARK: References

    private func bases(_ s: Session) -> [String] {
        var b = [s.workingDir, s.cwd]
        if let r = s.git?.repoRoot { b.append(r) }
        return b
    }

    func scanText(_ text: String, for s: Session) {
        let refs = PathExtractor.references(in: text, bases: bases(s))
        if !refs.isEmpty { s.addReferences(refs) }
    }

    private static let scanQueue = DispatchQueue(label: "den.transcript-scan", qos: .utility)

    /// Reads what the transcript gained since the last scan and extracts paths, off the main thread:
    /// transcripts run to hundreds of MB, and scanning them here used to freeze the app.
    private func scanTranscript(_ s: Session) {
        guard let path = s.activity.transcriptPath, !s.transcriptScanPending else { return }
        s.transcriptScanPending = true
        let known = s.transcriptOffsets[path]
        let bases = bases(s)
        Self.scanQueue.async {
            var newOffset: UInt64?
            var refs: [String] = []
            if let h = FileHandle(forReadingAtPath: path) {
                defer { try? h.close() }
                let size = (try? h.seekToEnd()) ?? 0
                var off = known ?? (size > 2_000_000 ? size - 2_000_000 : 0)
                if off > size { off = 0 }
                // Never chew through more than 2 MB per event, even after a long gap.
                if size - off > 2_000_000 { off = size - 2_000_000 }
                try? h.seek(toOffset: off)
                if let data = try? h.readToEnd(), !data.isEmpty {
                    newOffset = off + UInt64(data.count)
                    var text = String(decoding: data, as: UTF8.self)
                    text = text.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"")
                        .replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\t", with: " ")
                    refs = PathExtractor.references(in: text, bases: bases)
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    s.transcriptScanPending = false
                    if let newOffset { s.transcriptOffsets[path] = newOffset }
                    if !refs.isEmpty { s.addReferences(refs) }
                }
            }
        }
    }

    // MARK: Ticking

    private func tick() {
        let t = Date()
        now = t
        let appActive = NSApp.isActive
        for s in sessions {
            guard let term = s.terminal else { continue }
            let out = term.outputClock.date
            if let e = s.activity.applyHeuristic(lastOutput: out, now: t, isShell: s.kind == .shell) { onEffect?(s, e) }
            s.activity.applyStall(lastOutput: out, now: t)
            if s.id == selectedId, appActive, s.status == .done, t.timeIntervalSince(s.activity.statusSince) > 4 {
                s.activity.markSeen(at: t)
            }
            if let o = out, o > s.lastScan, t.timeIntervalSince(s.lastScan) > 2.5 {
                s.lastScan = t
                scanText(term.visibleText(), for: s)
            }
            if !s.activity.hooksSeen, let pid = ProcInfo.foregroundPid(ptyFd: term.process.childfd),
               let c = ProcInfo.cwd(of: pid), c != s.liveCwd {
                s.liveCwd = c
                refreshGit(s)
            }
            let gitEvery: TimeInterval = s.id == selectedId ? 5 : 20
            if t.timeIntervalSince(s.lastGitRefresh) > gitEvery { refreshGit(s) }
        }
        updateDockBadge()
        if t.timeIntervalSince(lastSave) > 10 { save() }
    }

    func refreshGit(_ s: Session) {
        s.lastGitRefresh = Date()
        let dir = s.workingDir
        Git.queue.async {
            let snap = Git.snapshot(of: dir)
            DispatchQueue.main.async { if s.git != snap { s.git = snap } }
        }
    }

    private func updateDockBadge() {
        let n = sessions.filter { $0.status == .attention }.count
        let label = n > 0 ? "\(n)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    // MARK: Agents

    func detectAgents() {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Session.userShell)
            p.arguments = ["-l", "-i", "-c", "for c in claude codex agy; do command -v $c >/dev/null 2>&1 && echo $c; done"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            var found: Set<AgentKind> = [.shell]
            if (try? p.run()) != nil {
                let deadline = Date().addingTimeInterval(8)
                while p.isRunning && Date() < deadline { usleep(50_000) }
                if p.isRunning { p.terminate() }
                let out = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
                for line in out.split(separator: "\n") {
                    if let k = AgentKind.allCases.first(where: { $0.executable == String(line).trimmingCharacters(in: .whitespaces) }) { found.insert(k) }
                }
            }
            DispatchQueue.main.async {
                self.availableAgents = found.count > 1 ? found : Set(AgentKind.allCases)
                self.agentsChecked = true
            }
        }
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: AppPaths.stateFile),
              let st = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        // Everything that was open at quit becomes resumable, newest activity first.
        let lastRun = st.sessions.map { r -> SessionRecord in
            var r = r
            r.endedAt = r.endedAt ?? Date()
            return r
        }
        previousRunIds = Set(lastRun.map(\.id))
        var seen = Set<UUID>()
        previous = (lastRun + st.previous).filter { seen.insert($0.id).inserted }
        previous = Array(previous.prefix(40))
        recentFolders = st.recentFolders
        // Old event files are meaningless now.
        if let files = try? FileManager.default.contentsOfDirectory(at: AppPaths.events, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    func save() {
        lastSave = Date()
        let st = SavedState(sessions: sessions.map(\.record), previous: previous, recentFolders: recentFolders, selected: selectedId)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(st) { try? data.write(to: AppPaths.stateFile, options: .atomic) }
    }

    func shutdown() {
        save()
        for s in sessions { s.terminate() }
    }
}
