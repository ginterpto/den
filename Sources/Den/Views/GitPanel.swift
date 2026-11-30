import SwiftUI
import AppKit
import DenCore

/// The right-hand side panel: References and Git tabs for the selected session.
struct SidePanel: View {
    let session: Session
    @Binding var visible: Bool
    @AppStorage("sidePanelTab") private var tab = "refs"

    var body: some View {
        let hasRefs = !session.references.paths.isEmpty, hasGit = session.git != nil
        // Show the chosen tab when it has something to show, else whichever does.
        if (tab == "git" && hasGit) || !hasRefs {
            GitPanel(session: session, visible: $visible, tab: $tab, showTabs: hasRefs)
        } else {
            ReferencePanel(session: session, visible: $visible, tab: $tab, showTabs: hasGit)
        }
    }

    /// Whether the panel has anything to show for a session.
    static func hasContent(_ s: Session) -> Bool { !s.references.paths.isEmpty || s.git != nil }
}

/// "References | Git" switcher in the panel header.
struct PanelTabs: View {
    @Binding var tab: String

    var body: some View {
        HStack(spacing: 2) {
            item("References", "refs")
            item("Git", "git")
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.05)))
    }

    private func item(_ title: String, _ value: String) -> some View {
        Button { tab = value } label: {
            Text(title).font(.system(size: 11.5, weight: tab == value ? .bold : .medium))
                .foregroundStyle(tab == value ? .primary : .secondary)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(tab == value ? Color.white.opacity(0.1) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Commits for a repo, reloaded off the main thread only when HEAD or any ref moved.
@MainActor @Observable
final class GitLogModel {
    private(set) var commits: [GitCommit] = []
    private(set) var rows: [GraphRow] = []
    private(set) var loaded = false
    private(set) var repoMissing = false
    @ObservationIgnored private var signature = ""
    @ObservationIgnored private var loading = false

    static let limit = 300

    func reload(dir: String, allBranches: Bool, force: Bool = false) {
        guard !loading else { return }
        loading = true
        let known = force ? "" : signature
        Git.queue.async {
            // Cheap check first: skip the log when nothing moved.
            let head = Git.run(["rev-parse", "HEAD"], in: dir)
            let refs = Git.run(["for-each-ref", "--format=%(objectname) %(refname)"], in: dir) ?? ""
            let isRepo = Git.run(["rev-parse", "--git-dir"], in: dir) != nil
            let sig = "\(allBranches)|\(head ?? "-")|\(refs)"
            var commits: [GitCommit]?
            if sig != known {
                let scope = allBranches ? ["HEAD", "--branches", "--remotes", "--tags"] : ["HEAD"]
                let out = head == nil ? "" : (Git.run(["log", "--topo-order", "-n", "\(Self.limit)",
                                                       "--format=\(GitCommit.logFormat)"] + scope, in: dir) ?? "")
                commits = GitCommit.parse(out)
            }
            let rows = commits.map(GitGraph.layout)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.loading = false
                    self.repoMissing = !isRepo
                    if let commits, let rows {
                        self.signature = sig
                        self.commits = commits
                        self.rows = rows
                    }
                    self.loaded = true
                }
            }
        }
    }
}

struct GitPanel: View {
    let session: Session
    @Binding var visible: Bool
    @Binding var tab: String
    var showTabs: Bool
    @AppStorage("gitAllBranches") private var allBranches = true
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change
    @State private var model = GitLogModel()
    private let ticker = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var dir: String { session.workingDir }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Theme.windowBackground)
        .task(id: "\(session.id)|\(allBranches)") { model.reload(dir: dir, allBranches: allBranches, force: true) }
        .onChange(of: session.git) { model.reload(dir: dir, allBranches: allBranches) }
        .onReceive(ticker) { _ in model.reload(dir: dir, allBranches: allBranches) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if showTabs { PanelTabs(tab: $tab) } else { Text("Git").font(.system(size: 12, weight: .bold)) }
            Spacer()
            Picker("", selection: $allBranches) {
                Image(systemName: "point.3.connected.trianglepath.dotted").tag(true).help("All branches")
                Image(systemName: "arrow.triangle.branch").tag(false).help("Current branch only")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 72)
            IconButton(symbol: "arrow.clockwise", help: "Refresh") { model.reload(dir: dir, allBranches: allBranches, force: true) }
            IconButton(symbol: "xmark", help: "Hide panel (⌘⇧R)") { withAnimation { visible = false } }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    @ViewBuilder private var content: some View {
        if model.repoMissing {
            placeholder("Not a git repository", symbol: "folder.badge.questionmark")
        } else if model.loaded && model.commits.isEmpty {
            placeholder("No commits yet", symbol: "circle.dashed")
        } else {
            let lanes = min(8, model.rows.map(\.width).max() ?? 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let g = session.git {
                        workingTree(g)
                    }
                    ForEach(Array(model.commits.enumerated()), id: \.element.hash) { i, c in
                        CommitRow(commit: c, row: model.rows[i], lanes: lanes,
                                  isHead: c.refs.contains { $0.hasPrefix("HEAD") })
                    }
                    if model.commits.count >= GitLogModel.limit {
                        Text("Showing the latest \(GitLogModel.limit) commits")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(10)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func workingTree(_ g: GitSnapshot) -> some View {
        HStack(spacing: 6) {
            Image(systemName: g.worktree != nil ? "square.split.2x1" : "arrow.triangle.branch")
                .font(.system(size: 10, weight: .bold))
            Text(g.branch).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).lineLimit(1)
            Spacer(minLength: 6)
            Text(g.dirty > 0 ? "\(g.dirty) uncommitted" : "clean")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(g.dirty > 0 ? Theme.color(for: .attention) : Color.secondary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func placeholder(_ text: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One commit: its slice of the graph, subject, refs and metadata.
struct CommitRow: View {
    let commit: GitCommit
    let row: GraphRow
    let lanes: Int
    let isHead: Bool
    @State private var hover = false

    static let height: CGFloat = 42
    static let laneWidth: CGFloat = 12

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            GraphCell(row: row, isHead: isHead)
                .frame(width: CGFloat(lanes) * Self.laneWidth + 8, height: Self.height)
                .clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(commit.subject)
                    .font(.system(size: 12, weight: isHead ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.tail)
                HStack(spacing: 4) {
                    ForEach(Array(commit.refs.prefix(3)), id: \.self) { RefBadge(ref: $0) }
                    Text(commit.shortHash).font(.system(size: 10, design: .monospaced))
                    Text("· \(commit.author) · \(shortAgo(commit.date))").lineLimit(1)
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4).padding(.trailing, 10)
        .frame(height: Self.height)
        .background(Color.white.opacity(hover ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help("\(commit.subject)\n\(commit.hash)\n\(commit.author), \(commit.date.formatted(date: .abbreviated, time: .shortened))")
        .contextMenu {
            Button("Copy Hash") { copy(commit.hash) }
            Button("Copy Short Hash") { copy(commit.shortHash) }
            Button("Copy Subject") { copy(commit.subject) }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// Draws one row of lanes: curves in from the row above, the commit dot, curves out to the row below.
struct GraphCell: View {
    let row: GraphRow
    let isHead: Bool

    static func color(_ lane: Int) -> Color { Color(hex: Theme.palette[lane % Theme.palette.count]) }

    var body: some View {
        Canvas { ctx, size in
            let w = CommitRow.laneWidth, mid = size.height / 2, h = size.height
            func x(_ c: Int) -> CGFloat { 8 + CGFloat(c) * w }
            for l in row.top {
                var p = Path()
                p.move(to: CGPoint(x: x(l.from), y: 0))
                p.addCurve(to: CGPoint(x: x(l.to), y: mid),
                           control1: CGPoint(x: x(l.from), y: mid * 0.55), control2: CGPoint(x: x(l.to), y: mid * 0.45))
                ctx.stroke(p, with: .color(Self.color(l.from)), lineWidth: 1.6)
            }
            for l in row.bottom {
                var p = Path()
                p.move(to: CGPoint(x: x(l.from), y: mid))
                p.addCurve(to: CGPoint(x: x(l.to), y: h),
                           control1: CGPoint(x: x(l.from), y: mid + (h - mid) * 0.55),
                           control2: CGPoint(x: x(l.to), y: mid + (h - mid) * 0.45))
                ctx.stroke(p, with: .color(Self.color(l.to)), lineWidth: 1.6)
            }
            let c = Self.color(row.column)
            let r: CGFloat = isHead ? 5 : 4
            let dot = Path(ellipseIn: CGRect(x: x(row.column) - r, y: mid - r, width: r * 2, height: r * 2))
            if row.isMerge || isHead {
                ctx.fill(dot, with: .color(Theme.windowBackground))
                ctx.stroke(dot, with: .color(c), lineWidth: isHead ? 2.2 : 1.8)
            } else {
                ctx.fill(dot, with: .color(c))
            }
        }
    }
}

/// A branch, remote or tag name on a commit.
struct RefBadge: View {
    let ref: String

    var body: some View {
        let (label, symbol, strong) = parts
        HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8, weight: .bold)) }
            Text(label).lineLimit(1)
        }
        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .foregroundStyle(strong ? Color.white : Color.secondary)
        .background(Capsule().fill(strong ? Color.accentColor.opacity(0.55) : Color.white.opacity(0.08)))
    }

    /// "HEAD -> main" is the checked-out branch; "tag: v1" a tag; "origin/main" a remote.
    private var parts: (String, String?, Bool) {
        if ref.hasPrefix("HEAD -> ") { return (String(ref.dropFirst(8)), "location.fill", true) }
        if ref == "HEAD" { return ("HEAD", "location.fill", true) }
        if ref.hasPrefix("tag: ") { return (String(ref.dropFirst(5)), "tag.fill", false) }
        if ref.contains("/") { return (ref, "cloud", false) }
        return (ref, nil, false)
    }
}
