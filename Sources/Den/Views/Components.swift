import SwiftUI
import AppKit
import DenCore

/// Status capsule: icon + label, with a live pulse while the session is busy or needs the user.
struct StatusPill: View {
    let status: SessionStatus
    var compact = false

    var body: some View {
        let c = Theme.color(for: status)
        HStack(spacing: 4) {
            ZStack {
                if status.isBusy || status == .attention {
                    // Driven by the clock, not a repeatForever animation: those stacked up on every
                    // status change (pulsing harder and harder) and leaked into the pill's layout.
                    let period = status == .attention ? 0.8 : 1.4
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                        let p = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        let eased = 1 - (1 - p) * (1 - p)   // ease-out
                        Circle().fill(c.opacity(0.5)).frame(width: 6, height: 6)
                            .scaleEffect(1 + 1.2 * eased).opacity(1 - eased)
                    }
                    .frame(width: 6, height: 6)
                }
                Circle().fill(c).frame(width: 6, height: 6)
            }
            if !compact {
                Text(status.label).font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(c)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, compact ? 5 : 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(c.opacity(0.16)))
        .overlay(Capsule().strokeBorder(c.opacity(0.35), lineWidth: 0.5))
        .help(status.label)
    }
}

/// A thin draggable divider that edits a persisted width/height.
struct ResizeHandle: View {
    enum Axis { case vertical, horizontal }
    let axis: Axis
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// +1 when dragging right/down grows the value, -1 when it shrinks it.
    var direction: Double = 1
    @State private var start: Double?
    @State private var hover = false

    var body: some View {
        Rectangle()
            .fill(hover || start != nil ? Color.accentColor.opacity(0.5) : Theme.hairline)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .padding(axis == .vertical ? .horizontal : .vertical, 3)
            .contentShape(Rectangle())
            .onHover { h in
                hover = h
                if h { (axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if start == nil { start = value }
                    let delta = axis == .vertical ? g.translation.width : g.translation.height
                    value = min(range.upperBound, max(range.lowerBound, start! + delta * direction))
                }
                .onEnded { _ in start = nil })
    }
}

/// Hosts a long-lived terminal NSView; switching sessions swaps the subview instead of recreating it.
struct TerminalHost: NSViewRepresentable {
    let terminal: DenTerminalView
    var focus: Bool

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = Theme.terminalBackground.cgColor
        return v
    }

    func updateNSView(_ container: NSView, context: Context) {
        if terminal.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            terminal.frame = container.bounds
            terminal.autoresizingMask = [.width, .height]
            container.addSubview(terminal)
        }
        if focus {
            DispatchQueue.main.async {
                if let w = container.window, w.firstResponder !== terminal, !(w.firstResponder is NSTextView) {
                    w.makeFirstResponder(terminal)
                }
            }
        }
    }
}

/// Colour swatch used in menus (SwiftUI menus drop tint, so draw an image).
func swatchImage(_ hex: String, size: CGFloat = 12) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
        (NSColor(hex: hex) ?? .gray).setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
        return true
    }
    img.isTemplate = false
    return img
}

struct ColorSwatches: View {
    @Binding var hex: String
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Theme.palette, id: \.self) { c in
                Circle().fill(Color(hex: c)).frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(.white.opacity(hex == c ? 0.9 : 0), lineWidth: 2))
                    .onTapGesture { hex = c }
            }
            ColorPicker("", selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.hexString }), supportsOpacity: false)
                .labelsHidden().frame(width: 24)
        }
    }
}

extension View {
    /// Small rounded "chip" style for header buttons.
    func chipButton() -> some View {
        self.buttonStyle(.plain)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(active ? Color.accentColor : (hover ? .primary : .secondary))
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(hover || active ? 0.08 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}
