import SwiftUI
import AppKit
import UserNotifications
import DenCore

@main
struct DenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @AppStorage("menuBarExtra") private var menuBarExtra = true
    private let store = SessionStore.shared
    private let library = PetLibrary.shared

    init() {
        // Build helper: `Den --render-icon out.png [pet]` writes the app icon and exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icon"), args.count > i + 1 {
            MainActor.assumeIsolated {
                let lib = PetLibrary.shared
                let pack = args.count > i + 2 ? lib.packs.first { $0.id == args[i + 2] } : lib.packs.first { $0.id == "byte" }
                guard let pack else {
                    FileHandle.standardError.write(Data("render-icon: no pet (\(lib.packs.count) packs)\n".utf8)); exit(1)
                }
                guard let tiff = AppIcon.render(pack).tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                    FileHandle.standardError.write(Data("render-icon: render failed\n".utf8)); exit(1)
                }
                do { try png.write(to: URL(fileURLWithPath: args[i + 1])) } catch {
                    FileHandle.standardError.write(Data("render-icon: \(error)\n".utf8)); exit(1)
                }
            }
            exit(0)
        }
    }

    var body: some Scene {
        Window("Den", id: "main") {
            MainView()
                .environment(store)
                .environment(library)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands { DenCommands(store: store) }

        Settings {
            SettingsView().environment(library).preferredColorScheme(.dark)
        }

        MenuBarExtra(isInserted: $menuBarExtra) {
            MenuBarContent().environment(store)
        } label: {
            MenuBarLabel().environment(store)
        }
    }
}

struct DenCommands: Commands {
    let store: SessionStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { store.requestNewSession() }.keyboardShortcut("n")
            Menu("New Session With") {
                Button("Claude") { store.requestNewSession(kind: .claude) }.keyboardShortcut("1", modifiers: [.command, .option])
                Button("Codex") { store.requestNewSession(kind: .codex) }.keyboardShortcut("2", modifiers: [.command, .option])
                Button("Antigravity") { store.requestNewSession(kind: .antigravity) }.keyboardShortcut("3", modifiers: [.command, .option])
                Button("Shell") { store.requestNewSession(kind: .shell) }.keyboardShortcut("4", modifiers: [.command, .option])
            }
            Divider()
            Button("Close Session") { if let s = store.selected { confirmClose(s, store: store) } }
                .keyboardShortcut("w")
                .disabled(store.selected == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Terminal…") {
                let item = NSMenuItem()
                item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
                (store.selected?.showShell == true ? store.selected?.shell : store.selected?.terminal)?.performFindPanelAction(item)
            }
            .keyboardShortcut("f")
        }
        CommandMenu("Session") {
            Button("Command Palette") { store.showPalette.toggle() }.keyboardShortcut("k")
            Divider()
            Button("Next Session") { store.selectRelative(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { store.selectRelative(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Jump to Session That Needs You") { store.selectMostUrgent() }.keyboardShortcut("a", modifiers: [.command, .shift])
            ForEach(0..<9, id: \.self) { i in
                Button("Session \(i + 1)") { if store.sessions.indices.contains(i) { store.select(store.sessions[i].id) } }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Divider()
            Button("Toggle Plain Terminal") { store.selected?.showShell.toggle() }.keyboardShortcut("j")
            Button("Toggle References") {
                let d = UserDefaults.standard
                d.set(!(d.object(forKey: "refsVisible") as? Bool ?? true), forKey: "refsVisible")
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Resume / Restart Session") { if let s = store.selected { store.restart(s) } }
                .disabled(store.selected?.status != .ended)
        }
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { store.bumpFontSize(1) }.keyboardShortcut("+")
            Button("Smaller Text") { store.bumpFontSize(-1) }.keyboardShortcut("-")
            Button("Actual Size") { store.bumpFontSize(0) }.keyboardShortcut("0")
            Divider()
            Button("Show/Hide Pet") { PetController.shared.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("How to Add a Pet…") { PetGuideWindow.show() }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // One Den at a time: a second copy hands over to the first.
        let me = NSRunningApplication.current
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "-")
            .first(where: { $0 != me }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        let store = SessionStore.shared
        AppIcon.apply(for: PetLibrary.shared.current)
        PetController.shared.setup()
        store.onEffect = { session, effect in
            PetController.shared.react(to: effect, session: session)
            Notifier.post(effect, session: session)
        }
        Notifier.setup(delegate: self)
        // `Den --open <folder> [--agent claude|codex|antigravity|shell] [--prompt "..."]`
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open"), args.count > i + 1 {
            var q = ["folder": args[i + 1]]
            if let j = args.firstIndex(of: "--agent"), args.count > j + 1 { q["agent"] = args[j + 1] }
            if let j = args.firstIndex(of: "--prompt"), args.count > j + 1 { q["prompt"] = args[j + 1] }
            handle(query: q)
        }
    }

    /// den://open?folder=/path&agent=claude&prompt=...   (used by the `den` command-line helper)
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "den" {
            var q: [String: String] = [:]
            for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { q[item.name] = item.value ?? "" }
            handle(query: q)
        }
    }

    private func handle(query q: [String: String]) {
        let store = SessionStore.shared
        guard let folder = q["folder"].map({ ($0 as NSString).expandingTildeInPath }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let agent = q["agent"].flatMap(AgentKind.init(rawValue:)) {
            _ = try? store.newSession(kind: agent, folder: folder, prompt: q["prompt"], colorHex: store.nextColor())
        } else {
            store.requestNewSession(folder: folder)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = SessionStore.shared.sessions.filter { $0.status.isBusy || $0.status == .attention }
        guard !busy.isEmpty else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Quit Den?"
        a.informativeText = "\(busy.map(\.displayName).joined(separator: ", ")) \(busy.count == 1 ? "is" : "are") still working. Quitting stops them; you can resume them next time."
        a.addButton(withTitle: "Quit")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        PetController.shared.saveOrigin()
        SessionStore.shared.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { PetController.shared.focus(session: nil) }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["session"] as? String).flatMap(UUID.init(uuidString:))
        DispatchQueue.main.async { MainActor.assumeIsolated { PetController.shared.focus(session: id) } }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

@MainActor enum Notifier {
    static var enabled: Bool { Bundle.main.bundleIdentifier != nil }

    static func setup(delegate: UNUserNotificationCenterDelegate) {
        guard enabled else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func post(_ effect: ActivityEffect, session: Session) {
        let d = UserDefaults.standard
        let sounds = d.object(forKey: "petSounds") as? Bool ?? true
        let looking = NSApp.isActive && SessionStore.shared.selectedId == session.id
        let content = UNMutableNotificationContent()
        switch effect {
        case .turnFinished(let message):
            if sounds && !looking { NSSound(named: "Glass")?.play() }
            guard d.object(forKey: "notifyDone") as? Bool ?? true, !looking else { return }
            content.title = "\(session.displayName) is done"
            content.body = message.map { String($0.prefix(220)) } ?? "\(session.kind.displayName) finished its turn."
        case .needsAttention(let message):
            if sounds { NSSound(named: "Funk")?.play() }
            guard d.object(forKey: "notifyAttention") as? Bool ?? true, !looking else { return }
            content.title = "\(session.displayName) needs you"
            content.body = message ?? "Waiting for your input."
        case .ended:
            return
        }
        guard enabled else { return }
        if let b = session.branchLine { content.subtitle = b }
        content.userInfo = ["session": session.id.uuidString]
        content.threadIdentifier = session.id.uuidString
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

struct MenuBarLabel: View {
    @Environment(SessionStore.self) private var store
    var body: some View {
        let attention = store.sessions.filter { $0.status == .attention }.count
        let busy = store.sessions.filter { $0.status.isBusy }.count
        HStack(spacing: 2) {
            Image(systemName: attention > 0 ? "pawprint.fill" : "pawprint")
            if attention > 0 { Text("\(attention)") } else if busy > 0 { Text("\(busy)") }
        }
    }
}

struct MenuBarContent: View {
    @Environment(SessionStore.self) private var store
    var body: some View {
        if store.sessions.isEmpty { Text("No sessions") }
        ForEach(store.sessions) { s in
            Button("\(symbol(s.status))  \(s.displayName) — \(s.status.label)") { PetController.shared.focus(session: s.id) }
        }
        Divider()
        Button("New Session…") { PetController.shared.focus(session: nil); store.requestNewSession() }
        Button(PetController.shared.isVisible ? "Hide Pet" : "Show Pet") { PetController.shared.toggle() }
        Button("Open Den") { PetController.shared.focus(session: nil) }
        Divider()
        Button("Quit Den") { NSApp.terminate(nil) }
    }

    private func symbol(_ s: SessionStatus) -> String {
        switch s {
        case .attention: "🟠"
        case .working: "🔵"
        case .thinking: "🟣"
        case .background: "🩵"
        case .done: "🟢"
        case .starting: "⚪️"
        case .idle: "⚫️"
        case .ended: "◻️"
        }
    }
}
