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
    /// Being dragged by the user.
    var grabbed = false
    /// Pendulum angle in degrees while dangling (and while settling after release).
    var swing = 0.0
    /// How fast the pet is being carried (points per second), drives the flailing.
    var carrySpeed = 0.0
    /// When the pet was last put down, for the landing squash.
    var landedAt = Date.distantPast
    /// Increments on every reaction so the view can play a hop.
    var hop = 0
    /// The current screen's visible frame in window coordinates (y up), so bubbles can stay on screen.
    var screenInWindow = CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)

    struct Bubble: Equatable {
        var title: String
        var subtitle: String?
        var sessionId: UUID?
        var color: Color
        var id = UUID()
    }

    var animation: PetAnimation { grabbed ? .grab : (reaction ?? mood.animation) }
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

    /// Transparent (click-through) window: the pet sits centred at `lowerHeight` from the bottom, with room
    /// on both sides and above/below so a bubble can extend whichever way keeps it on screen.
    /// Tall enough for the 7-row session list above a Huge pet, or below any pet.
    static let windowSize = NSSize(width: 640, height: 740)
    static let lowerHeight: CGFloat = 280
    /// Window origin = pet anchor − this. Layout 1 (340×250, pet at the bottom) used (170, 0).
    private static let anchorOffset = NSPoint(x: windowSize.width / 2, y: lowerHeight)
    private static let layoutVersion = 2

    var isVisible: Bool { UserDefaults.standard.object(forKey: "petVisible") as? Bool ?? true }

    func setup() {
        if isVisible { show() }
        moodTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMood() }
        }
        updateMood()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScreenGeometry() }
        }
    }

    /// Publishes the visible frame of the screen the pet stands on, relative to the window.
    func updateScreenGeometry() {
        guard let f = panel?.frame else { return }
        let pet = NSPoint(x: f.minX + Self.anchorOffset.x, y: f.minY + Self.anchorOffset.y + 40)
        let screen = NSScreen.screens.first { $0.frame.contains(pet) } ?? panel?.screen ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let r = vf.offsetBy(dx: -f.minX, dy: -f.minY)
        if r != state.screenInWindow { state.screenInWindow = r }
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
        panel = p
        p.setFrameOrigin(savedOrigin())
        updateScreenGeometry()
    }

    private func savedOrigin() -> NSPoint {
        let d = UserDefaults.standard
        let a = Self.anchorOffset
        if var x = d.object(forKey: "petX") as? Double, var y = d.object(forKey: "petY") as? Double {
            if d.integer(forKey: "petLayout") < Self.layoutVersion {
                // Same spot on screen, new window shape.
                x += 170 - a.x; y -= a.y
                d.set(x, forKey: "petX"); d.set(y, forKey: "petY"); d.set(Self.layoutVersion, forKey: "petLayout")
            }
            let pt = NSPoint(x: x, y: y)
            if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -40, dy: -40).contains(NSPoint(x: pt.x + a.x, y: pt.y + a.y + 40)) }) { return pt }
        }
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - 190 - a.x, y: vf.minY + 4 - a.y)
    }

    func saveOrigin() {
        guard let o = panel?.frame.origin else { return }
        UserDefaults.standard.set(o.x, forKey: "petX")
        UserDefaults.standard.set(o.y, forKey: "petY")
        UserDefaults.standard.set(Self.layoutVersion, forKey: "petLayout")
    }

    /// Moves the window so its origin is at a screen point (from the pet's mouse tracking).
    func move(to origin: NSPoint) {
        panel?.setFrameOrigin(origin)
        updateScreenGeometry()
    }

    var windowOrigin: NSPoint { panel?.frame.origin ?? .zero }

    // MARK: Grab & swing

    private var physicsTimer: Timer?
    private var lastX = 0.0, lastY = 0.0, lastVX = 0.0, accelX = 0.0, angularVelocity = 0.0
    private var lastTick = Date()
    private var grabBubbleShown = false

    func beginGrab() {
        state.grabbed = true
        state.expanded = false
        let o = windowOrigin
        lastX = o.x; lastY = o.y; lastVX = 0; accelX = 0
        lastTick = Date()
        NSCursor.closedHand.set()
        // A quip, unless the bubble is telling the user something about a session.
        grabBubbleShown = false
        if state.bubble?.sessionId == nil {
            let pack = PetLibrary.shared.current
            say(PetBrain.phrase(for: .grab, custom: pack?.manifest.phrases, seed: Int.random(in: 0..<1000)), for: 2.2)
            grabBubbleShown = true
        }
        startPhysics()
    }

    func endGrab() {
        state.grabbed = false
        state.landedAt = Date()
        state.carrySpeed = 0
        NSCursor.openHand.set()
        if grabBubbleShown || state.bubble == nil {
            let pack = PetLibrary.shared.current
            let list = pack?.manifest.phrases?["drop"] ?? PetBrain.dropPhrases
            say(list.randomElement() ?? "Oof!", for: 2)
        }
        saveOrigin()
    }

    private func startPhysics() {
        guard physicsTimer == nil else { return }
        physicsTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepPhysics() }
        }
    }

    /// Damped pendulum hanging from the cursor: accelerating the hand sideways swings the body the other way.
    private func stepPhysics() {
        let now = Date()
        let dt = min(1.0 / 20, max(1.0 / 240, now.timeIntervalSince(lastTick)))
        lastTick = now
        let o = windowOrigin
        let vx = (o.x - lastX) / dt, vy = (o.y - lastY) / dt
        lastX = o.x; lastY = o.y
        if state.grabbed {
            accelX = accelX * 0.6 + ((vx - lastVX) / dt) * 0.4
            state.carrySpeed = state.carrySpeed * 0.8 + hypot(vx, vy) * 0.2
        } else {
            accelX = 0
        }
        lastVX = vx
        let k = 55.0, damping = state.grabbed ? 4.5 : 7.0, drive = 5.0
        angularVelocity += (-k * state.swing - damping * angularVelocity + accelX * drive / 10) * dt
        state.swing = max(-55, min(55, state.swing + angularVelocity * dt))
        if !state.grabbed && abs(state.swing) < 0.2 && abs(angularVelocity) < 0.5 {
            state.swing = 0
            angularVelocity = 0
            physicsTimer?.invalidate()
            physicsTimer = nil
        }
    }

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
