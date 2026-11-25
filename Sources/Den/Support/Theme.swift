import SwiftUI
import AppKit
import DenCore

enum Theme {
    /// Session colours offered in the picker (any colour works via the custom picker).
    static let palette: [String] = [
        "#7C8CFF", "#B07CFF", "#FF7CC8", "#FF6B6B", "#FF9F43", "#FFD166",
        "#5BD999", "#3CCFCF", "#4DA8FF", "#9AA4B2",
    ]

    /// Background shades offered in Settings → Appearance (any colour works via the custom picker).
    /// The UI stays light-on-dark, so these run from the original near-black up to a medium grey.
    static let backgroundPresets: [(name: String, hex: String)] = [
        ("Midnight", "#131418"), ("Charcoal", "#1C1E24"), ("Graphite", "#25282F"),
        ("Slate", "#2E323A"), ("Steel", "#3A3F48"), ("Ash", "#474C56"),
    ]
    static let defaultBackgroundHex = "#131418"
    static let backgroundKey = "backgroundHex"

    /// The user's chosen background (Settings → Appearance), shared by the window chrome and terminals.
    static var terminalBackground: NSColor {
        NSColor(hex: UserDefaults.standard.string(forKey: backgroundKey) ?? defaultBackgroundHex)
            ?? NSColor(hex: defaultBackgroundHex)!
    }
    static var windowBackground: Color { Color(nsColor: terminalBackground) }
    static let terminalForeground = NSColor(srgbRed: 0.86, green: 0.87, blue: 0.90, alpha: 1)
    static let panelBackground = Color.white.opacity(0.03)
    static let hairline = Color.white.opacity(0.08)

    static func color(for status: SessionStatus) -> Color {
        switch status {
        case .attention: Color(hex: "#FF9F43")
        case .working: Color(hex: "#4DA8FF")
        case .thinking: Color(hex: "#B07CFF")
        case .background: Color(hex: "#3CCFCF")
        case .starting: Color(hex: "#9AA4B2")
        case .done: Color(hex: "#5BD999")
        case .idle: Color(hex: "#8A93A3")
        case .ended: Color(hex: "#5A606B")
        }
    }

    static func symbol(for status: SessionStatus) -> String {
        switch status {
        case .attention: "exclamationmark.bubble.fill"
        case .working: "hammer.fill"
        case .thinking: "brain"
        case .background: "square.stack.3d.up.fill"
        case .starting: "power"
        case .done: "checkmark.circle.fill"
        case .idle: "moon.zzz.fill"
        case .ended: "stop.circle"
        }
    }

    /// Terminal font: the user's choice, else a good installed mono font.
    static func terminalFont(size: CGFloat) -> NSFont {
        let preferred = UserDefaults.standard.string(forKey: "terminalFontName") ?? ""
        for name in [preferred, "JetBrainsMono-Regular", "SFMono-Regular", "Menlo-Regular"] where !name.isEmpty {
            if let f = NSFont(name: name, size: size) { return f }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// A calm ANSI palette that matches the app chrome.
    static let ansi: [(UInt8, UInt8, UInt8)] = [
        (0x1E, 0x21, 0x28), (0xFF, 0x6B, 0x6B), (0x5B, 0xD9, 0x99), (0xFF, 0xD1, 0x66),
        (0x4D, 0xA8, 0xFF), (0xB0, 0x7C, 0xFF), (0x3C, 0xCF, 0xCF), (0xC8, 0xCC, 0xD4),
        (0x5A, 0x60, 0x6B), (0xFF, 0x8E, 0x8E), (0x7D, 0xE8, 0xB0), (0xFF, 0xE0, 0x8A),
        (0x7F, 0xC1, 0xFF), (0xC9, 0xA3, 0xFF), (0x6F, 0xE3, 0xE3), (0xF2, 0xF4, 0xF8),
    ]
}

extension Color {
    init(hex: String) {
        self.init(nsColor: NSColor(hex: hex) ?? .systemBlue)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// Relative "2m" style durations.
func shortAgo(_ date: Date, now: Date = Date()) -> String {
    let s = Int(now.timeIntervalSince(date))
    if s < 60 { return "\(max(s, 0))s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}
