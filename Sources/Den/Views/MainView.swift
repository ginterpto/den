import SwiftUI
import AppKit
import DenCore

struct MainView: View {
    @Environment(SessionStore.self) private var store
    @AppStorage("sidebarWidth") private var sidebarWidth = 270.0
    @AppStorage("refsWidth") private var refsWidth = 360.0
    @AppStorage("refsVisible") private var refsVisible = true
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: sidebarWidth)
                .background(VisualEffect(material: .sidebar))
            ResizeHandle(axis: .vertical, value: $sidebarWidth, range: 210...440)
            Group {
                if let s = store.selected {
                    SessionDetailView(session: s, refsVisible: $refsVisible)
                        .id(s.id)
                } else {
                    WelcomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
            if let s = store.selected, refsVisible, !s.references.paths.isEmpty {
                ResizeHandle(axis: .vertical, value: $refsWidth, range: 240...900, direction: -1)
                ReferencePanel(session: s, visible: $refsVisible)
                    .frame(width: refsWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(Theme.windowBackground)
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 480)
        .sheet(item: $store.newSessionRequest) { req in NewSessionSheet(request: req) }
        .overlay { if store.showPalette { CommandPalette().transition(.opacity) } }
        .animation(.easeInOut(duration: 0.18), value: store.showPalette)
        .preferredColorScheme(.dark)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct SessionDetailView: View {
    @Environment(SessionStore.self) private var store
    let session: Session
    @Binding var refsVisible: Bool
    @AppStorage("shellHeight") private var shellHeight = 220.0
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                VStack(spacing: 0) {
                    ZStack {
                        if let t = session.terminal {
                            TerminalHost(terminal: t, focus: !session.showShell)
                                .padding(.leading, 10).padding(.top, 6)
                                .background(Color(nsColor: Theme.terminalBackground))
                        }
                        if session.status == .ended { EndedOverlay(session: session) }
                    }
                    if session.showShell {
                        ResizeHandle(axis: .horizontal, value: $shellHeight, range: 90...max(120, geo.size.height - 120), direction: -1)
                        VStack(spacing: 0) {
                            HStack(spacing: 6) {
                                Image(systemName: "terminal").font(.system(size: 10, weight: .semibold))
                                Text("Shell · \(session.workingDir.abbreviatingHome)").font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1).truncationMode(.head)
                                Spacer()
                                IconButton(symbol: "xmark", help: "Hide shell (⌘J)") { session.showShell = false }
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10).frame(height: 24)
                            TerminalHost(terminal: session.ensureShell(), focus: true)
                                .padding(.leading, 10)
                        }
                        .frame(height: min(shellHeight, geo.size.height - 120))
                        .background(Color(nsColor: Theme.terminalBackground).opacity(0.85))
                    }
                }
            }
        }
        .background(Color(nsColor: Theme.terminalBackground))
    }

    private var header: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(session.color).frame(width: 4, height: 18)
            Image(systemName: session.kind.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(session.color)
            Text(session.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if let b = session.branchLine {
                HStack(spacing: 3) {
                    Image(systemName: session.git?.worktree != nil ? "square.split.2x1" : "arrow.triangle.branch").font(.system(size: 9, weight: .bold))
                    Text(b).lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            StatusPill(status: session.status)
            if let d = session.activity.detail, session.status != .idle {
                Text(d).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            IconButton(symbol: "terminal", help: "Plain terminal in this folder (⌘J)", active: session.showShell) {
                session.showShell.toggle()
            }
            IconButton(symbol: "sidebar.right", help: "References (⌘⇧R)", active: refsVisible && !session.references.paths.isEmpty) {
                withAnimation(.easeInOut(duration: 0.2)) { refsVisible.toggle() }
            }
            .overlay(alignment: .topTrailing) {
                if !session.references.paths.isEmpty {
                    Text("\(session.references.paths.count)").font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 3).background(Capsule().fill(session.color)).offset(x: 3, y: -2)
                }
            }
            IconButton(symbol: "folder", help: "Reveal in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.workingDir)
            }
            Menu {
                Button("Open in Editor") { openInEditor(session.workingDir) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.workingDir, forType: .string)
                }
                if let id = session.activity.agentSessionId ?? session.agentSessionId {
                    Button("Copy \(session.kind.displayName) Session ID") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                    }
                }
                Divider()
                Button("Restart (resume conversation)") { session.terminate(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.restart(session) } }
                Button("Close Session", role: .destructive) { confirmClose(session, store: store) }
            } label: { Image(systemName: "ellipsis").font(.system(size: 12)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Theme.windowBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LinearGradient(colors: [session.color.opacity(0.7), session.color.opacity(0)], startPoint: .leading, endPoint: .trailing)).frame(height: 1)
        }
    }
}

private struct EndedOverlay: View {
    @Environment(SessionStore.self) private var store
    let session: Session

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "stop.circle").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("\(session.kind.displayName) session ended").font(.headline)
            if let c = session.exitCode, c != 0 {
                Text(c == 127 ? "“\(session.kind.executable ?? "")” was not found on your PATH." : "Exit code \(c)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if session.kind.isAgent {
                    Button("Resume conversation") { store.restart(session, resume: true) }.keyboardShortcut(.defaultAction)
                    Button("Start fresh") { store.restart(session, resume: false) }
                } else {
                    Button("Restart shell") { store.restart(session, resume: false) }.keyboardShortcut(.defaultAction)
                }
                Button("Close") { store.close(session) }
            }
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(session.color.opacity(0.5)))
        .shadow(radius: 20)
    }
}

struct WelcomeView: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text("Den").font(.system(size: 40, weight: .heavy, design: .rounded))
                Text("A home for your coding agents").foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                ForEach(AgentKind.allCases) { k in
                    Button { store.requestNewSession(kind: k) } label: {
                        VStack(spacing: 8) {
                            Image(systemName: k.symbol).font(.system(size: 22, weight: .semibold))
                            Text(k.displayName).font(.system(size: 12, weight: .semibold))
                        }
                        .frame(width: 104, height: 84)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.availableAgents.contains(k))
                    .opacity(store.availableAgents.contains(k) ? 1 : 0.4)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                shortcut("⌘N", "New session")
                shortcut("⌘K", "Command palette")
                shortcut("⌘1…9", "Switch sessions")
                shortcut("⌘J", "Plain terminal in the session's folder")
                shortcut("⌘⇧A", "Jump to the session that needs you")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcut(_ k: String, _ d: String) -> some View {
        HStack(spacing: 10) {
            Text(k).font(.system(size: 11, weight: .semibold, design: .monospaced)).frame(width: 54, alignment: .trailing)
                .foregroundStyle(.primary)
            Text(d)
        }
    }
}
