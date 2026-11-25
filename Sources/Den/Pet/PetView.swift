import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DenCore

struct PetView: View {
    let controller: PetController
    @Environment(SessionStore.self) private var store
    @Environment(PetLibrary.self) private var library
    @AppStorage("petSize") private var petSize = 96.0
    @Environment(\.openWindow) private var openWindow
    @State private var hover = false
    @State private var hopStart = Date.distantPast

    private var state: PetState { controller.state }

    var body: some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            if state.expanded {
                SessionListBubble(controller: controller)
                    .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
            } else if let b = state.bubble {
                SpeechBubble(bubble: b) { controller.primaryClick() } onClose: { state.bubble = nil }
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    .id(b.id)
            } else if hover, !state.mood.headline.isEmpty {
                Text(state.mood.headline)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.75)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }
            pet
            SessionDots()
        }
        .frame(width: PetController.windowSize.width, height: PetController.windowSize.height, alignment: .bottom)
        .onChange(of: state.hop) { hopStart = Date() }
    }

    private var pet: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let anim = state.animation
            let pack = library.current
            var motion = Motion.for(anim, t: t, sinceHop: ctx.date.timeIntervalSince(hopStart))
            let _ = motion.applyGrab(grabbed: state.grabbed, swing: state.swing, speed: state.carrySpeed, t: t,
                                     sinceLanding: ctx.date.timeIntervalSince(state.landedAt), size: petSize)
            ZStack(alignment: .bottom) {
                // Ground shadow shrinks as the pet hops.
                Ellipse().fill(.black.opacity(state.grabbed ? 0.14 : 0.28))
                    .frame(width: petSize * 0.55 * (1 - min(0.5, -motion.y / 60)), height: petSize * 0.09)
                    .blur(radius: 2)
                    .offset(y: 2)
                if let pack, let img = frame(pack: pack, anim: anim, t: t) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(pack.pixelArt ? .none : .high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: petSize, height: petSize)
                        .scaleEffect(x: motion.scaleX, y: motion.scaleY, anchor: .bottom)
                        .rotationEffect(.degrees(motion.rotation), anchor: motion.hangFromTop ? .top : .bottom)
                        .offset(x: motion.x, y: motion.y)
                        .overlay(alignment: .topTrailing) { badge(pack: pack, anim: anim, t: t) }
                        .shadow(color: state.dropTargeted ? Color.accentColor : .clear, radius: 12)
                } else {
                    Image(systemName: "pawprint.fill").font(.system(size: petSize * 0.5)).foregroundStyle(.secondary)
                        .frame(width: petSize, height: petSize)
                }
            }
        }
        .frame(width: petSize + 40, height: petSize + 8)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeInOut(duration: 0.15)) { hover = h } }
        // Click and drag are handled natively in screen coordinates (see PetMouseCatcher).
        .overlay { PetMouseCatcher(controller: controller) }
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { state.dropTargeted }, set: { state.dropTargeted = $0 })) { providers in
            loadURLs(providers) { controller.importDropped($0) }
            return true
        }
        .contextMenu { PetMenu(controller: controller) }
        .help("Click: jump to what needs you · Drag: move · Drop images: new pet · Right-click: options")
    }

    private func frame(pack: PetPack, anim: PetAnimation, t: Double) -> NSImage? {
        let frames = pack.frames(for: anim)
        guard !frames.isEmpty else { return nil }
        if anim == .sleep {
            // Slow breathing: ping-pong through the sleep frames.
            guard frames.count > 1 else { return frames[0] }
            let seq = Array(frames.indices) + frames.indices.dropFirst().dropLast().reversed()
            return frames[seq[Int(t / 0.9) % seq.count]]
        }
        if anim == .grab {
            // Held still: the surprised dangle. Carried around: flail / fly, faster with speed.
            guard frames.count > 1 else { return frames[0] }
            if state.carrySpeed < 120 {
                return t.truncatingRemainder(dividingBy: 2.2) < 1.6 ? frames[0] : frames[1]
            }
            let flail = Array(frames.dropFirst())
            let fps = min(14, 5 + state.carrySpeed / 150)
            return flail[Int(t * fps) % flail.count]
        }
        if anim == .idle {
            // Extra idle frames are blinks/fidgets: show them briefly every few seconds.
            guard frames.count > 1 else { return frames[0] }
            let cycle = t.truncatingRemainder(dividingBy: 3.4)
            if cycle < 0.16 { return frames[1] }
            if frames.count > 2, cycle > 1.7 && cycle < 1.9 { return frames[2] }
            return frames[0]
        }
        return frames[Int(t * pack.fps) % frames.count]
    }

    /// When a pack lacks art for a state, a small badge says it instead.
    @ViewBuilder private func badge(pack: PetPack, anim: PetAnimation, t: Double) -> some View {
        let symbol: String? = switch anim {
        case .thinking where !pack.has(.thinking): "ellipsis.bubble.fill"
        case .working where !pack.has(.working): "hammer.fill"
        case .background where !pack.has(.background): "square.stack.3d.up.fill"
        case .attention where !pack.has(.attention): "exclamationmark.circle.fill"
        case .done where !pack.has(.done): "checkmark.seal.fill"
        case .sleep where !pack.has(.sleep): "zzz"
        default: nil
        }
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: max(12, petSize * 0.18), weight: .bold))
                .foregroundStyle(Theme.color(for: status(for: anim)))
                .shadow(radius: 2)
                .offset(x: 4, y: -4 + sin(t * 3) * 2)
        }
    }

    private func status(for a: PetAnimation) -> SessionStatus {
        if a == .grab { return .attention }
        return switch a {
        case .thinking: .thinking
        case .working: .working
        case .background: .background
        case .attention, .error: .attention
        case .done: .done
        default: .idle
        }
    }
}

/// Procedural motion layered on top of frame animation, so even a single-image pet feels alive.
struct Motion {
    var x = 0.0, y = 0.0, rotation = 0.0, scaleX = 1.0, scaleY = 1.0
    var hangFromTop = false

    /// Dangling from the cursor while grabbed, then a squash-and-bounce landing.
    @discardableResult
    mutating func applyGrab(grabbed: Bool, swing: Double, speed: Double, t: Double, sinceLanding: Double, size: Double) -> Bool {
        if grabbed || abs(swing) > 0.2 {
            hangFromTop = true
            rotation = swing
            x = 0
        }
        if grabbed {
            // Lifted off the ground and stretched a little by its own weight, wiggling when carried fast.
            y = -size * 0.16
            scaleY = 1.06 + min(0.06, speed / 6000)
            scaleX = 0.96 + sin(t * 22) * min(0.03, speed / 20000)
            return true
        }
        if sinceLanding < 0.55 {
            // Drop (0–0.1 s), squash on impact, spring back with a small overshoot.
            let lift = size * 0.16
            if sinceLanding < 0.1 {
                y = -lift * (1 - sinceLanding / 0.1)
                scaleY = 1.06
            } else {
                let p = (sinceLanding - 0.1) / 0.45
                let squash = exp(-5 * p) * cos(p * .pi * 3.2)
                scaleY = 1 - 0.22 * squash
                scaleX = 1 + 0.16 * squash
                y = 0
            }
            return true
        }
        return false
    }

    static func `for`(_ a: PetAnimation, t: Double, sinceHop: Double) -> Motion {
        var m = Motion()
        switch a {
        case .idle:
            m.scaleY = 1 + sin(t * 2.2) * 0.018
            m.scaleX = 1 - sin(t * 2.2) * 0.01
        case .working:
            m.y = -abs(sin(t * 9)) * 2
        case .thinking:
            m.rotation = sin(t * 1.4) * 3
            m.y = -abs(sin(t * 1.4)) * 2
        case .background:
            m.rotation = sin(t * 2) * 2
        case .done:
            m.y = -abs(sin(t * 6.5)) * 12
            m.scaleY = 1 + sin(t * 13) * 0.03
        case .attention, .error:
            let burst = t.truncatingRemainder(dividingBy: 1.6) < 0.45
            m.x = burst ? sin(t * 40) * 3 : 0
            m.y = -abs(sin(t * 5)) * 6
        case .sleep:
            m.scaleY = 1 + sin(t * 1.1) * 0.03
        case .walk:
            m.y = -abs(sin(t * 9)) * 3
        case .grab:
            break
        }
        // A one-off hop when something happens (squash, then stretch up).
        if sinceHop < 0.5 {
            let p = sinceHop / 0.5
            m.y += -sin(p * .pi) * 22
            m.scaleY *= p < 0.15 ? 0.85 : 1.06
        }
        return m
    }
}

struct SpeechBubble: View {
    let bubble: PetState.Bubble
    let onTap: () -> Void
    let onClose: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(bubble.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(bubble.title).font(.system(size: 12.5, weight: .bold, design: .rounded))
                if let s = bubble.subtitle {
                    Text(s).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            if hover {
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: 300, alignment: .leading)
        .foregroundStyle(.white)
        .background(BubbleShape().fill(Color(white: 0.1).opacity(0.94)))
        .overlay(BubbleShape().stroke(bubble.color.opacity(0.6), lineWidth: 1))
        .padding(.bottom, 8)
        .onHover { hover = $0 }
        .onTapGesture(perform: onTap)
    }
}

/// Rounded rectangle with a tail pointing down at the pet.
struct BubbleShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: 12)
        let mid = r.midX
        p.move(to: CGPoint(x: mid - 8, y: r.maxY))
        p.addLine(to: CGPoint(x: mid, y: r.maxY + 8))
        p.addLine(to: CGPoint(x: mid + 8, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct SessionDots: View {
    @Environment(SessionStore.self) private var store
    var body: some View {
        HStack(spacing: 4) {
            ForEach(store.sessions.prefix(12)) { s in
                Circle()
                    .fill(s.color)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Theme.color(for: s.status), lineWidth: s.status == .idle ? 0 : 1.5).padding(-2))
                    .opacity(s.status == .ended ? 0.35 : 1)
                    .help("\(s.displayName): \(s.status.label)")
                    .onTapGesture { PetController.shared.focus(session: s.id) }
            }
        }
        .frame(height: 12)
    }
}

struct SessionListBubble: View {
    let controller: PetController
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(controller.state.mood.headline.isEmpty ? "Den" : controller.state.mood.headline)
                .font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            ForEach(store.sessions.prefix(7)) { s in
                HStack(spacing: 6) {
                    Circle().fill(s.color).frame(width: 7, height: 7)
                    Text(s.displayName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    StatusPill(status: s.status, compact: false)
                }
                .contentShape(Rectangle())
                .onTapGesture { controller.focus(session: s.id); controller.state.expanded = false }
            }
            if store.sessions.isEmpty { Text("No sessions running").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)) }
            HStack {
                Button("Open Den") { controller.focus(session: nil); controller.state.expanded = false }
                Spacer()
                Button("New session") {
                    controller.focus(session: nil)
                    controller.state.expanded = false
                    store.requestNewSession()
                }
            }
            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
            .padding(.top, 2)
        }
        .padding(10)
        .frame(width: 260)
        .foregroundStyle(.white)
        .background(BubbleShape().fill(Color(white: 0.1).opacity(0.95)))
        .overlay(BubbleShape().stroke(.white.opacity(0.15)))
        .padding(.bottom, 8)
    }
}

struct PetMenu: View {
    let controller: PetController
    @Environment(PetLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow
    @AppStorage("petSize") private var petSize = 96.0
    @AppStorage("petBubbles") private var bubbles = true
    @AppStorage("petSounds") private var sounds = true

    var body: some View {
        Menu("Pet") {
            ForEach(library.packs) { p in
                Button { library.selectedId = p.id } label: {
                    Text((p.id == library.current?.id ? "✓ " : "    ") + p.name + (p.builtin ? "" : " (yours)"))
                }
            }
        }
        Menu("Size") {
            ForEach([("Small", 64.0), ("Medium", 96.0), ("Large", 128.0), ("Huge", 168.0)], id: \.1) { name, v in
                Button((petSize == v ? "✓ " : "    ") + name) { petSize = v }
            }
        }
        Toggle("Speech bubbles", isOn: $bubbles)
        Toggle("Sounds", isOn: $sounds)
        Divider()
        Button("How to Add a Pet…") { PetGuideWindow.show() }
        Button("Open Pets Folder") { NSWorkspace.shared.open(AppPaths.userPets) }
        Divider()
        Button("Open Den") { controller.focus(session: nil) }
        Button("Hide Pet") { controller.hide() }
    }
}

/// Collects file URLs from drop providers, then calls back on the main thread.
func loadURLs(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
    let group = DispatchGroup()
    var urls: [URL] = []
    let lock = NSLock()
    for p in providers {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { lock.lock(); urls.append(url); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { done(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }) }
}

struct PetToggleButton: View {
    @State private var visible = PetController.shared.isVisible
    var body: some View {
        IconButton(symbol: visible ? "pawprint.fill" : "pawprint", help: visible ? "Hide pet (⌘⇧P)" : "Show pet (⌘⇧P)", active: visible) {
            PetController.shared.toggle()
            visible = PetController.shared.isVisible
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let v = PetController.shared.isVisible
            if v != visible { visible = v }
        }
    }
}

/// Transparent layer over the pet that turns a mouse press into either a click or a window drag.
/// Dragging follows the cursor in screen coordinates, so the pet can go anywhere, on any display.
struct PetMouseCatcher: NSViewRepresentable {
    let controller: PetController

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.controller = controller
        return v
    }
    func updateNSView(_ v: CatcherView, context: Context) { v.controller = controller }

    final class CatcherView: NSView {
        weak var controller: PetController?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        // Let right-clicks through to SwiftUI's context menu.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let t = NSApp.currentEvent?.type, t == .rightMouseDown || t == .rightMouseUp { return nil }
            if NSApp.currentEvent?.modifierFlags.contains(.control) == true { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window, let controller else { return }
            let startMouse = NSEvent.mouseLocation
            let startOrigin = window.frame.origin
            var dragged = false
            while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let now = NSEvent.mouseLocation
                let dx = now.x - startMouse.x, dy = now.y - startMouse.y
                if e.type == .leftMouseUp { break }
                if !dragged && hypot(dx, dy) < 3 { continue }
                MainActor.assumeIsolated {
                    if !dragged { controller.beginGrab() }
                    controller.move(to: NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
                }
                dragged = true
            }
            MainActor.assumeIsolated {
                if dragged { controller.endGrab() } else { controller.primaryClick() }
            }
        }
    }
}
