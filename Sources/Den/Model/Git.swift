import Foundation
import Darwin

struct GitSnapshot: Equatable, Codable {
    var branch: String
    var repoRoot: String
    /// Name of the linked worktree folder when the session runs in one (not the main checkout).
    var worktree: String?
    var dirty: Int
    var repoName: String { repoRoot.lastPathComponent }
}

enum Git {
    static let queue = DispatchQueue(label: "den.git", qos: .utility, attributes: .concurrent)

    static func run(_ args: [String], in dir: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.environment = ["GIT_OPTIONAL_LOCKS": "0", "PATH": "/usr/bin:/bin:/opt/homebrew/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func snapshot(of dir: String) -> GitSnapshot? {
        // These work in a fresh repo with no commits too (unlike --abbrev-ref HEAD).
        guard let info = run(["rev-parse", "--show-toplevel", "--git-dir", "--git-common-dir"], in: dir) else { return nil }
        let lines = info.components(separatedBy: "\n")
        guard lines.count >= 3 else { return nil }
        let top = lines[0]
        func abs(_ p: String) -> String { p.hasPrefix("/") ? (p as NSString).standardizingPath : ((dir as NSString).appendingPathComponent(p) as NSString).standardizingPath }
        let gitDir = abs(lines[1]), common = abs(lines[2])
        var branch = run(["symbolic-ref", "--short", "-q", "HEAD"], in: dir) ?? ""
        if branch.isEmpty { branch = run(["rev-parse", "--short", "HEAD"], in: dir).map { "detached @\($0)" } ?? "HEAD" }
        let worktree: String? = gitDir != common ? top.lastPathComponent : nil
        // For a worktree, name the repo after the main checkout, not the worktree folder.
        let root = worktree != nil ? (common as NSString).deletingLastPathComponent : top
        let dirty = run(["status", "--porcelain", "--untracked-files=normal"], in: dir)?
            .split(separator: "\n").count ?? 0
        return GitSnapshot(branch: branch, repoRoot: root, worktree: worktree, dirty: dirty)
    }

    /// Creates `<repo>/../<repo>.worktrees/<name>` on a new branch `name` and returns its path.
    static func addWorktree(repo: String, name: String) throws -> String {
        guard let top = run(["rev-parse", "--show-toplevel"], in: repo) else {
            throw NSError(domain: "Den", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a git repository: \(repo)"])
        }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let base = ((top as NSString).deletingLastPathComponent as NSString).appendingPathComponent("\(top.lastPathComponent).worktrees")
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        let path = (base as NSString).appendingPathComponent(safe)
        let exists = run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: top) != nil
        let args = exists ? ["worktree", "add", path, name] : ["worktree", "add", "-b", name, path]
        guard run(args, in: top) != nil || FileManager.default.fileExists(atPath: path) else {
            throw NSError(domain: "Den", code: 2, userInfo: [NSLocalizedDescriptionKey: "git worktree add failed for \(name)"])
        }
        return path
    }
}

enum ProcInfo {
    /// Current directory of a process (via libproc).
    static func cwd(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(size)) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// The foreground process group of a pty (the program the user is running in the shell).
    static func foregroundPid(ptyFd: Int32) -> pid_t? {
        guard ptyFd >= 0 else { return nil }
        let pg = tcgetpgrp(ptyFd)
        return pg > 0 ? pg : nil
    }
}
