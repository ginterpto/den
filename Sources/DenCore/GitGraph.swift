import Foundation

/// One commit from `git log`, as the Git panel shows it.
public struct GitCommit: Equatable, Sendable, Identifiable {
    public var hash: String
    public var parents: [String]
    public var author: String
    public var date: Date
    /// Ref names pointing here: "HEAD -> main", "origin/main", "tag: v1".
    public var refs: [String]
    public var subject: String

    public var id: String { hash }
    public var shortHash: String { String(hash.prefix(7)) }

    public init(hash: String, parents: [String], author: String, date: Date, refs: [String], subject: String) {
        self.hash = hash; self.parents = parents; self.author = author; self.date = date; self.refs = refs; self.subject = subject
    }

    /// Field and record separators used in `logFormat`.
    public static let fieldSep = "\u{1F}", recordSep = "\u{1E}"
    /// `git log --format=` producing what `parse` reads.
    public static let logFormat = "%H%x1f%P%x1f%an%x1f%at%x1f%D%x1f%s%x1e"

    public static func parse(_ out: String) -> [GitCommit] {
        out.components(separatedBy: recordSep).compactMap { rec in
            let f = rec.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: fieldSep)
            guard f.count >= 6, !f[0].isEmpty else { return nil }
            let refs = f[4].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return GitCommit(hash: f[0], parents: f[1].split(separator: " ").map(String.init), author: f[2],
                             date: Date(timeIntervalSince1970: TimeInterval(f[3]) ?? 0), refs: refs,
                             subject: f[5...].joined(separator: fieldSep))
        }
    }
}

/// How to draw one row of the commit graph. Columns are lane indexes; a line runs from a column at the
/// row's top (or the node in the middle) to a column at the middle (or the row's bottom).
public struct GraphRow: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var from: Int, to: Int
        public init(from: Int, to: Int) { self.from = from; self.to = to }
    }
    /// Column of the commit's dot.
    public var column: Int
    /// Top half: lanes arriving from the row above, ending at `to` in the middle (the node, or straight through).
    public var top: [Line]
    /// Bottom half: lanes leaving towards the row below, starting at `from` in the middle.
    public var bottom: [Line]
    /// Lanes this row needs to be drawn (max column + 1).
    public var width: Int
    public var isMerge: Bool
}

public enum GitGraph {
    /// Lays out commits (newest first, topological order) into lanes: each lane waits for the next commit
    /// it expects; a commit takes the lane expecting it, merges close the other lanes expecting it, and
    /// extra parents open new lanes.
    public static func layout(_ commits: [GitCommit]) -> [GraphRow] {
        var lanes: [String?] = []
        var rows: [GraphRow] = []
        rows.reserveCapacity(commits.count)
        for c in commits {
            let before = lanes
            let col: Int
            if let i = lanes.firstIndex(where: { $0 == c.hash }) {
                col = i
            } else if let free = lanes.firstIndex(where: { $0 == nil }) {
                col = free
            } else {
                lanes.append(nil); col = lanes.count - 1
            }
            var top: [GraphRow.Line] = []
            for (i, h) in before.enumerated() {
                guard let h else { continue }
                top.append(.init(from: i, to: h == c.hash ? col : i))
                if h == c.hash { lanes[i] = nil }   // every lane waiting for this commit ends here
            }
            // First parent always continues this lane (even if another lane expects it too: they meet at
            // the parent, in the leftmost lane, so a branch's mainline never shifts sideways). Other
            // parents join a lane already expecting them, or open a new one.
            var targets: [Int] = []
            if let first = c.parents.first {
                lanes[col] = first; targets.append(col)
            }
            for p in c.parents.dropFirst() {
                if let j = lanes.firstIndex(where: { $0 == p }) {
                    targets.append(j)
                } else if let free = lanes.firstIndex(where: { $0 == nil }) {
                    lanes[free] = p; targets.append(free)
                } else {
                    lanes.append(p); targets.append(lanes.count - 1)
                }
            }
            while lanes.last == .some(nil) { lanes.removeLast() }
            var bottom: [GraphRow.Line] = targets.map { .init(from: col, to: $0) }
            for (i, h) in lanes.enumerated() where h != nil && !targets.contains(i) {
                bottom.append(.init(from: i, to: i))
            }
            let used = (top + bottom).flatMap { [$0.from, $0.to] } + [col]
            rows.append(GraphRow(column: col, top: top, bottom: bottom, width: (used.max() ?? 0) + 1,
                                 isMerge: c.parents.count > 1))
        }
        return rows
    }
}
