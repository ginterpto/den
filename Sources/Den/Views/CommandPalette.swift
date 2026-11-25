import SwiftUI
import AppKit
import DenCore

struct CommandPalette: View {
    @Environment(SessionStore.self) private var store
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id = UUID()
        let title: String
        let subtitle: String?
        let symbol: String
        let color: Color?
        let action: () -> Void
    }

    private var items: [Item] {
        var all: [Item] = []
        for (i, s) in store.sessions.enumerated() {
            all.append(Item(title: s.displayName, subtitle: [s.branchLine, s.status.label, i < 9 ? "⌘\(i + 1)" : nil].compactMap { $0 }.joined(separator: " · "),
                            symbol: s.kind.symbol, color: s.color) { store.select(s.id) })
        }
        for k in AgentKind.allCases where store.availableAgents.contains(k) {
            all.append(Item(title: "New \(k.displayName) session", subtitle: store.selected.map { "in \($0.workingDir.abbreviatingHome)" },
                            symbol: "plus", color: nil) { store.requestNewSession(kind: k) })
        }
        for r in store.previous.prefix(15) {
            all.append(Item(title: "Resume \(r.displayName)", subtitle: [r.kind.displayName, r.git?.branch].compactMap { $0 }.joined(separator: " · "),
                            symbol: "arrow.uturn.backward", color: Color(hex: r.colorHex)) { store.resume(r) })
        }
        if let s = store.selected {
            all.append(Item(title: "Toggle plain terminal", subtitle: "⌘J", symbol: "terminal", color: nil) { s.showShell.toggle() })
            all.append(Item(title: "Reveal in Finder", subtitle: s.workingDir.abbreviatingHome, symbol: "folder", color: nil) {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.workingDir)
            })
            all.append(Item(title: "Open in editor", subtitle: nil, symbol: "chevron.left.slash.chevron.right", color: nil) { openInEditor(s.workingDir) })
            all.append(Item(title: "Close session", subtitle: s.displayName, symbol: "xmark", color: nil) { confirmClose(s, store: store) })
        }
        all.append(Item(title: "Jump to session that needs you", subtitle: "⌘⇧A", symbol: "exclamationmark.bubble", color: nil) { store.selectMostUrgent() })
        all.append(Item(title: PetController.shared.isVisible ? "Hide pet" : "Show pet", subtitle: "⌘⇧P", symbol: "pawprint", color: nil) { PetController.shared.toggle() })
        for p in PetLibrary.shared.packs {
            all.append(Item(title: "Pet: \(p.name)", subtitle: p.builtin ? "built-in" : "yours", symbol: "pawprint.fill", color: nil) { PetLibrary.shared.selectedId = p.id })
        }
        all.append(Item(title: "How to add a pet", subtitle: nil, symbol: "questionmark.circle", color: nil) { PetGuideWindow.show() })
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { fuzzy(q, "\($0.title) \($0.subtitle ?? "")".lowercased()) }
    }

    private func fuzzy(_ q: String, _ s: String) -> Bool {
        var it = s.makeIterator()
        for c in q where c != " " {
            var found = false
            while let n = it.next() { if n == c { found = true; break } }
            if !found { return false }
        }
        return true
    }

    var body: some View {
        let list = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { store.showPalette = false }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Sessions, actions, pets…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit { run(list) }
                }
                .padding(14)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol).frame(width: 18).foregroundStyle(item.color ?? .secondary)
                                    Text(item.title).font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    if let s = item.subtitle { Text(s).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1) }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(i == index ? Color.accentColor.opacity(0.25) : .clear))
                                .contentShape(Rectangle())
                                .onTapGesture { index = i; run(list) }
                                .id(i)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: index) { proxy.scrollTo(index) }
                }
            }
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
            .padding(.top, 80)
        }
        .onAppear { focused = true; index = 0 }
        .onChange(of: query) { index = 0 }
        .onKeyPress(.downArrow) { index = min(index + 1, max(0, list.count - 1)); return .handled }
        .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
        .onKeyPress(.escape) { store.showPalette = false; return .handled }
    }

    private func run(_ list: [Item]) {
        guard list.indices.contains(index) else { return }
        store.showPalette = false
        let action = list[index].action
        DispatchQueue.main.async { action() }
    }
}
