import SwiftUI
import AppKit
import DenCore

struct NewSessionSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: SessionStore.NewSessionRequest

    @AppStorage("lastAgent") private var lastAgent = AgentKind.claude.rawValue
    @State private var kind: AgentKind = .claude
    @State private var folder = ""
    @State private var prompt = ""
    @State private var colorHex = ""
    @State private var useWorktree = false
    @State private var worktreeName = ""
    @State private var extraArgs = ""
    @State private var title = ""
    @State private var showAdvanced = false
    @State private var isGitRepo = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("New session").font(.system(size: 17, weight: .bold, design: .rounded))
                Spacer()
                Circle().fill(Color(hex: colorHex)).frame(width: 12, height: 12)
            }

            HStack(spacing: 8) {
                ForEach(AgentKind.allCases) { k in agentTile(k) }
            }

            VStack(alignment: .leading, spacing: 6) {
                label("Folder")
                HStack(spacing: 6) {
                    TextField("~/Developer/project", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Menu {
                        ForEach(store.recentFolders, id: \.self) { f in
                            Button(f.abbreviatingHome) { folder = f }
                        }
                        if store.recentFolders.isEmpty { Text("No recent folders") }
                    } label: { Image(systemName: "clock.arrow.circlepath") }
                        .menuStyle(.borderlessButton).fixedSize().help("Recent folders")
                    Button("Choose…", action: chooseFolder)
                }
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { folder = url.path } }
                    }
                    return true
                }
                if isGitRepo && kind != .shell {
                    HStack(spacing: 8) {
                        Toggle("New git worktree", isOn: $useWorktree).toggleStyle(.checkbox)
                        if useWorktree {
                            TextField("branch-name", text: $worktreeName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                    .font(.system(size: 12))
                }
            }

            if kind != .shell {
                VStack(alignment: .leading, spacing: 6) {
                    label("First prompt (optional)")
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $prompt)
                            .font(.system(size: 13))
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(height: 96)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
                        if prompt.isEmpty {
                            Text("What should \(kind.displayName) do? Leave empty to start idle.")
                                .font(.system(size: 13)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                label("Color")
                ColorSwatches(hex: $colorHex)
            }

            DisclosureGroup(isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Custom title (default: project folder)", text: $title).textFieldStyle(.roundedBorder)
                    if kind.isAgent {
                        TextField("Extra \(kind.executable ?? "") arguments, e.g. --model … ", text: $extraArgs)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        Text("Remembered for the next \(kind.displayName) session.").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 6)
            } label: { label("Advanced") }

            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            HStack {
                if !store.availableAgents.contains(kind) && store.agentsChecked {
                    Label("\(kind.executable ?? "") not found on PATH", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start") { start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(folder.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear(perform: setup)
        .onChange(of: folder) { checkGit() }
        .onChange(of: kind) { extraArgs = UserDefaults.standard.string(forKey: "extraArgs.\(kind.rawValue)") ?? "" }
    }

    private func label(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
    }

    private func agentTile(_ k: AgentKind) -> some View {
        let on = kind == k
        let available = store.availableAgents.contains(k)
        return Button { kind = k } label: {
            VStack(spacing: 6) {
                Image(systemName: k.symbol).font(.system(size: 18, weight: .semibold))
                Text(k.displayName).font(.system(size: 11.5, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .foregroundStyle(on ? Color(hex: colorHex) : .secondary)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? Color(hex: colorHex).opacity(0.16) : Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Color(hex: colorHex).opacity(0.8) : Theme.hairline, lineWidth: on ? 1.5 : 1))
            .opacity(available ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }

    private func setup() {
        kind = request.kind ?? AgentKind(rawValue: lastAgent) ?? .claude
        folder = request.folder ?? store.recentFolders.first ?? FileManager.default.homeDirectoryForCurrentUser.path
        colorHex = store.nextColor()
        extraArgs = UserDefaults.standard.string(forKey: "extraArgs.\(kind.rawValue)") ?? ""
        checkGit()
    }

    private func checkGit() {
        let f = (folder as NSString).expandingTildeInPath
        Git.queue.async {
            let ok = Git.run(["rev-parse", "--is-inside-work-tree"], in: f) == "true"
            DispatchQueue.main.async { isGitRepo = ok }
        }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.directoryURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }

    private func start() {
        let f = ((folder as NSString).expandingTildeInPath as NSString).standardizingPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue else {
            error = "That folder doesn't exist."
            return
        }
        if useWorktree && worktreeName.trimmingCharacters(in: .whitespaces).isEmpty {
            error = "Name the worktree branch."
            return
        }
        lastAgent = kind.rawValue
        UserDefaults.standard.set(extraArgs, forKey: "extraArgs.\(kind.rawValue)")
        do {
            try store.newSession(kind: kind, folder: f, prompt: kind == .shell ? nil : prompt, colorHex: colorHex,
                                 extraArgs: kind.isAgent ? extraArgs : "", worktree: useWorktree && kind != .shell ? worktreeName : nil,
                                 title: title)
            dismiss()
        } catch let e {
            error = e.localizedDescription
        }
    }
}
