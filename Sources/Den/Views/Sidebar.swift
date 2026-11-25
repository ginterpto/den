import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DenCore

struct SidebarView: View {
    @Environment(SessionStore.self) private var store
    @State private var dragging: UUID?
    @State private var renaming: Session?
    @AppStorage("previousExpanded") private var previousExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(Array(store.sessions.enumerated()), id: \.element.id) { idx, s in
                        SessionCell(session: s, index: idx, selected: s.id == store.selectedId, renaming: $renaming)
                            .onTapGesture { store.select(s.id) }
                            .onDrag {
                                dragging = s.id
                                return NSItemProvider(object: s.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text], delegate: ReorderDrop(target: s.id, dragging: $dragging, store: store))
                            .opacity(dragging == s.id ? 0.5 : 1)
                    }
                    if store.sessions.isEmpty { emptyHint }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: store.sessions.map(\.id))
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    let folder = isDir.boolValue ? url.path : url.deletingLastPathComponent().path
                    DispatchQueue.main.async { store.requestNewSession(folder: folder) }
                }
                return true
            }
            if !store.previous.isEmpty { PreviousSessionsView(expanded: $previousExpanded) }
            footer
        }
        .sheet(item: $renaming) { s in RenameSheet(session: s) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Den").font(.system(size: 15, weight: .bold, design: .rounded))
            Spacer()
            Menu {
                ForEach(AgentKind.allCases) { k in
                    Button { store.requestNewSession(kind: k) } label: { Label("New \(k.displayName) session", systemImage: k.symbol) }
                        .disabled(!store.availableAgents.contains(k))
                }
            } label: {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
            } primaryAction: {
                store.requestNewSession()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New session (⌘N) — click and hold for a specific agent")
        }
        .padding(.leading, 78) // room for the traffic lights
        .padding(.trailing, 14)
        .frame(height: 38)
    }

    private var emptyHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles.rectangle.stack").font(.system(size: 26)).foregroundStyle(.tertiary)
            Text("No sessions").font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text("⌘N to start one, or drop a folder here").font(.caption).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            let busy = store.sessions.filter { $0.status.isBusy }.count
            let attention = store.sessions.filter { $0.status == .attention }.count
            if attention > 0 {
                Label("\(attention)", systemImage: "exclamationmark.bubble.fill").foregroundStyle(Theme.color(for: .attention))
                    .onTapGesture { store.selectMostUrgent() }
                    .help("Jump to the session that needs you (⌘⇧A)")
            }
            if busy > 0 {
                Label("\(busy)", systemImage: "bolt.fill").foregroundStyle(Theme.color(for: .working))
                    .help("\(busy) busy")
            }
            Spacer()
            PetToggleButton()
            IconButton(symbol: "command", help: "Command palette (⌘K)") { store.showPalette = true }
            SettingsLink { Image(systemName: "gearshape").font(.system(size: 12)).foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Settings (⌘,)")
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 14)
        .frame(height: 34)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

private struct ReorderDrop: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let store: SessionStore

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { store.move(d, to: target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        store.save()
        return true
    }
}

struct SessionCell: View {
    @Environment(SessionStore.self) private var store
    let session: Session
    let index: Int
    let selected: Bool
    @Binding var renaming: Session?
    @State private var hover = false

    var body: some View {
        let c = session.color
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: session.kind.symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(c)
                    .frame(width: 14)
                Text(session.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                StatusPill(status: session.status)
            }
            if let branch = session.branchLine {
                HStack(spacing: 4) {
                    Image(systemName: session.git?.worktree != nil ? "square.split.2x1" : "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .semibold))
                    Text(branch).lineLimit(1).truncationMode(.middle)
                    if let d = session.git?.dirty, d > 0 {
                        Text("±\(d)").font(.system(size: 9, weight: .bold, design: .rounded))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                            .help("\(d) changed file\(d == 1 ? "" : "s")")
                    }
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.leading, 20)
            }
            if let line = activityLine {
                Text(line)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [c.opacity(selected ? 0.34 : 0.22), c.opacity(selected ? 0.16 : 0.08)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(c.opacity(selected ? 0.95 : (hover ? 0.6 : 0.38)), lineWidth: selected ? 1.6 : 1)
        )
        .overlay(alignment: .topTrailing) {
            if index < 9 && hover {
                Text("⌘\(index + 1)").font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary)
                    .offset(x: -8, y: -12)
            }
        }
        .shadow(color: selected ? c.opacity(0.35) : .clear, radius: 10, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hover = $0 }
        .contextMenu { menu }
        .help(session.workingDir.abbreviatingHome)
    }

    private var activityLine: String? {
        let d = session.activity.detail ?? cleanTitle
        guard let d, !d.isEmpty else {
            return session.status == .ended ? "Ended \(shortAgo(session.activity.statusSince, now: store.now)) ago" : nil
        }
        let ago = session.status == .idle || session.status == .done ? " · \(shortAgo(session.activity.statusSince, now: store.now))" : ""
        return d + ago
    }

    /// Agents put spinners / emoji in front of their window titles.
    private var cleanTitle: String? {
        let t = session.terminalTitle.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let stripped = t.drop { !$0.isLetter && !$0.isNumber }
        return stripped.isEmpty ? nil : String(stripped)
    }

    @ViewBuilder private var menu: some View {
        Button("Rename…") { renaming = session }
        Menu("Color") {
            ForEach(Theme.palette, id: \.self) { hex in
                Button { session.colorHex = hex; store.save() } label: {
                    Label { Text(hex == session.colorHex ? "✓ Current" : " ") } icon: { Image(nsImage: swatchImage(hex)) }
                }
            }
        }
        Divider()
        Button("Open Plain Terminal Here") { session.showShell = true; store.select(session.id) }
        Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.workingDir) }
        Button("Open in Editor") { openInEditor(session.workingDir) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.workingDir, forType: .string)
        }
        Divider()
        if session.status == .ended {
            Button("Resume") { store.restart(session) }
        }
        Button("Close Session", role: .destructive) { confirmClose(session, store: store) }
    }
}

/// Opens a folder in the first editor found (Cursor, VS Code, Zed, Xcode), else Finder.
@MainActor func openInEditor(_ path: String) {
    let url = URL(fileURLWithPath: path)
    for id in ["com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode", "dev.zed.Zed", "com.apple.dt.Xcode"] {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return
        }
    }
    NSWorkspace.shared.open(url)
}

@MainActor func confirmClose(_ s: Session, store: SessionStore) {
    if s.status.isBusy || s.status == .attention {
        let a = NSAlert()
        a.messageText = "Close “\(s.displayName)”?"
        a.informativeText = "This session is \(s.status.label.lowercased()). Closing stops it; you can resume it later from Previous sessions."
        a.addButton(withTitle: "Close")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
    }
    store.close(s)
}

struct RenameSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename session").font(.headline)
            TextField(session.git?.repoName ?? session.workingDir.lastPathComponent, text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(apply)
            Text("Leave empty to use the project folder name.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: apply).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { name = session.customTitle ?? "" }
    }

    private func apply() {
        let t = name.trimmingCharacters(in: .whitespaces)
        session.customTitle = t.isEmpty ? nil : t
        store.save()
        dismiss()
    }
}

struct PreviousSessionsView: View {
    @Environment(SessionStore.self) private var store
    @Binding var expanded: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("PREVIOUS SESSIONS").font(.system(size: 10, weight: .bold))
                        Text("\(store.previous.count)").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                if expanded {
                    Menu {
                        Button("Resume all from last run") {
                            for r in store.previous.filter({ store.isFromLastRun($0) }).reversed() { store.resume(r) }
                        }
                        Button("Clear list", role: .destructive) { store.clearPrevious() }
                    } label: { Image(systemName: "ellipsis").font(.system(size: 11)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            if expanded {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.previous) { r in PreviousRow(record: r) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 190)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

private struct PreviousRow: View {
    @Environment(SessionStore.self) private var store
    let record: SessionRecord
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(Color(hex: record.colorHex)).frame(width: 7, height: 7)
            Image(systemName: record.kind.symbol).font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 12)
            VStack(alignment: .leading, spacing: 0) {
                Text(record.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text([record.git?.branch, record.endedAt.map { shortAgo($0, now: store.now) + " ago" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 2)
            if hover {
                Button { store.forget(record) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Remove from list")
            }
            Button("Resume") { store.resume(record) }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Color(hex: record.colorHex).opacity(hover ? 0.4 : 0.2)))
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hover ? 0.05 : 0)))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { store.resume(record) }
        .help("\(record.kind.displayName) in \((record.liveCwd ?? record.cwd).abbreviatingHome)\(record.initialPrompt.map { "\n“\($0.prefix(120))”" } ?? "")")
    }
}
