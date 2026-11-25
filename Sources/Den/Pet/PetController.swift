import AppKit
import SwiftUI
import DenCore

/// Live state of the on-screen pet: what it shows, says, and where it walks.
@MainActor @Observable
final class PetState {
    var mood = PetMood(animation: .idle, headline: "", focus: nil, counts: [:])
    /// Temporary animation for a reaction (celebrate, alert) that overrides the mood.
    var reaction: PetAnimation?
    var bubble: Bubble?
    var expanded = false
    var dropTargeted = false
    /// Increments on every reaction so the view can play a hop.
    var hop = 0

    struct Bubble: Equatable {
        var title: String
        var subtitle: String?
        var sessionId: UUID?
        var color: Color
        var id = UUID()
    }

    var animation: PetAnimation { reaction ?? mood.animation }
}

/// Owns the floating, always-on-top, click-through-where-transparent pet window.
@MainActor final class PetController: NSObject, NSWindowDelegate {
    static let shared = PetController()

    let state = PetState()
    private var panel: NSPanel?
    private var moodTimer: Timer?
    private var reactionWork: DispatchWorkItem?
    private var bubbleWork: DispatchWorkItem?
    private var lastAnimation: PetAnimation = .idle

    static let windowSize = NSSize(width: 340, height: 250)

    var isVisible: Bool { UserDefaults.standard.object(forKey: "petVisible") as? Bool ?? true }

    func setup() {
        if isVisible { show() }
        moodTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMood() }
        }
        updateMood()
    }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        UserDefaults.standard.set(true, forKey: "petVisible")
        if panel == nil { createPanel() }
        panel?.orderFrontRegardless()
    }

    func hide() {
        UserDefaults.standard.set(false, forKey: "petVisible")
        panel?.orderOut(nil)
    }

    private func createPanel() {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.windowSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.delegate = self
        let host = NSHostingView(rootView: PetView(controller: self)
            .environment(SessionStore.shared)
            .environment(PetLibrary.shared))
        host.layer?.backgroundColor = .clear
        p.contentView = host
        p.setFrameOrigin(savedOrigin())
        panel = p
    }

    private func savedOrigin() -> NSPoint {
        let d = UserDefaults.standard
        if let x = d.object(forKey: "petX") as? Double, let y = d.object(forKey: "petY") as? Double {
            let pt = NSPoint(x: x, y: y)
            if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -40, dy: -40).contains(NSPoint(x: pt.x + 170, y: pt.y + 40)) }) { return pt }
        }
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - Self.windowSize.width - 20, y: vf.minY + 4)
    }

    func saveOrigin() {
        guard let o = panel?.frame.origin else { return }
        UserDefaults.standard.set(o.x, forKey: "petX")
        UserDefaults.standard.set(o.y, forKey: "petY")
    }

    /// Moves the window so its origin is at a screen point (from the pet's mouse tracking).
    func move(to origin: NSPoint) {
        panel?.setFrameOrigin(origin)
    }

    var windowOrigin: NSPoint { panel?.frame.origin ?? .zero }

    // MARK: Mood & reactions

    private func updateMood() {
        let store = SessionStore.shared
        let infos = store.sessions.map {
            PetSessionInfo(id: $0.id, name: $0.displayName, status: $0.status, statusSince: $0.activity.statusSince, detail: $0.activity.detail)
        }
        let m = PetBrain.mood(for: infos, lastUserActivity: store.lastUserActivity)
        if m != state.mood { state.mood = m }
        let anim = state.animation
        if anim != lastAnimation { lastAnimation = anim }
    }

    /// Reacts to a session event: bubble, a short animation, a hop.
    func react(to effect: ActivityEffect, session: Session) {
        let pack = PetLibrary.shared.current
        let seed = Int.random(in: 0..<1000)
        switch effect {
        case .turnFinished(let message):
            let first = message?.split(separator: "\n").first.map(String.init)
            say(PetBrain.phrase(for: .done, custom: pack?.manifest.phrases, seed: seed),
                subtitle: "\(session.displayName)\(first.map { ": \($0)" } ?? " finished")",
                session: session, for: 9)
            playReaction(.done, seconds: 3.5)
        case .needsAttention(let message):
            say(PetBrain.phrase(for: .attention, custom: pack?.manifest.phrases, seed: seed),
                subtitle: "\(session.displayName): \(message ?? "needs you")", session: session, for: 14)
            playReaction(.attention, seconds: 4)
        case .ended:
            say("Session ended", subtitle: session.displayName, session: session, for: 5)
        }
    }

    func say(_ title: String, subtitle: String? = nil, session: Session? = nil, for seconds: Double = 6) {
        guard UserDefaults.standard.object(forKey: "petBubbles") as? Bool ?? true else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            state.bubble = .init(title: title, subtitle: subtitle.map { String($0.prefix(140)) }, sessionId: session?.id,
                                 color: session?.color ?? .accentColor)
        }
        bubbleWork?.cancel()
        let w = DispatchWorkItem { [weak self] in withAnimation(.easeOut(duration: 0.25)) { self?.state.bubble = nil } }
        bubbleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func playReaction(_ a: PetAnimation, seconds: Double) {
        state.reaction = a
        state.hop += 1
        reactionWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.state.reaction = nil }
        reactionWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Clicking the pet: go to whatever it is pointing at, else toggle the session list.
    func primaryClick() {
        if let id = state.bubble?.sessionId ?? state.mood.focus, SessionStore.shared.sessions.contains(where: { $0.id == id }) {
            focus(session: id)
            state.bubble = nil
        } else {
            withAnimation(.spring(response: 0.3)) { state.expanded.toggle() }
        }
    }

    func focus(session id: UUID?) {
        NSApp.activate(ignoringOtherApps: true)
        for w in NSApp.windows where w.identifier?.rawValue == "main" || w.title == "Den" { w.makeKeyAndOrderFront(nil) }
        if let id { SessionStore.shared.select(id) }
    }

    // MARK: Drop to import a pet

    func importDropped(_ urls: [URL]) {
        do {
            let id = try PetLibrary.shared.importPet(from: urls)
            let name = PetLibrary.shared.packs.first { $0.id == id }?.name ?? "New pet"
            say("Hi, I'm \(name)!", subtitle: "New pet added and selected", for: 6)
            playReaction(.done, seconds: 3)
        } catch {
            say("Couldn't use those files", subtitle: error.localizedDescription, for: 8)
        }
    }
}
