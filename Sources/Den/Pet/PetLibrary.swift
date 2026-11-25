import Foundation
import AppKit
import SwiftUI
import DenCore

/// A loaded pet: frames per animation plus its manifest.
struct PetPack: Identifiable {
    let id: String          // folder name
    let folder: URL
    let builtin: Bool
    let manifest: PetManifest
    let frames: [PetAnimation: [NSImage]]

    var name: String { manifest.name ?? id.capitalized }
    var fps: Double { manifest.fps ?? 4 }
    var pixelArt: Bool { manifest.pixelArt ?? true }
    var tint: NSColor { manifest.tint.flatMap(NSColor.init(hex:)) ?? NSColor(srgbRed: 0.49, green: 0.55, blue: 1, alpha: 1) }

    func frames(for a: PetAnimation) -> [NSImage] {
        guard let r = PetAnimation.resolve(a, in: Set(frames.keys)) else { return [] }
        return frames[r] ?? []
    }

    /// Whether the pack has its own art for `a` (else the pet acts it out with motion only).
    func has(_ a: PetAnimation) -> Bool { frames[a] != nil }

    static func load(folder: URL, builtin: Bool) -> PetPack? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        let layout = PetAnimation.layout(fileNames: names)
        var frames: [PetAnimation: [NSImage]] = [:]
        for (anim, files) in layout {
            let imgs = files.compactMap { NSImage(contentsOf: folder.appendingPathComponent($0)) }
            if !imgs.isEmpty { frames[anim] = imgs }
        }
        guard !frames.isEmpty else { return nil }
        var manifest = PetManifest()
        if let data = try? Data(contentsOf: folder.appendingPathComponent("pet.json")),
           let m = try? JSONDecoder().decode(PetManifest.self, from: data) { manifest = m }
        if manifest.pixelArt == nil, let first = frames.values.first?.first {
            // Small images are almost certainly pixel art; big ones look better smoothed.
            manifest.pixelArt = first.size.width <= 256
        }
        return PetPack(id: folder.lastPathComponent, folder: folder, builtin: builtin, manifest: manifest, frames: frames)
    }
}

@MainActor @Observable
final class PetLibrary {
    static let shared = PetLibrary()

    var packs: [PetPack] = []
    var selectedId: String {
        didSet {
            UserDefaults.standard.set(selectedId, forKey: "selectedPet")
            AppIcon.apply(for: current)
        }
    }

    var current: PetPack? { packs.first { $0.id == selectedId } ?? packs.first }

    private init() {
        selectedId = UserDefaults.standard.string(forKey: "selectedPet") ?? "byte"
        reload()
    }

    func reload() {
        var list: [PetPack] = []
        let fm = FileManager.default
        if let builtin = AppPaths.builtinPets, let dirs = try? fm.contentsOfDirectory(at: builtin, includingPropertiesForKeys: nil) {
            list += dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { PetPack.load(folder: $0, builtin: true) }
        }
        if let dirs = try? fm.contentsOfDirectory(at: AppPaths.userPets, includingPropertiesForKeys: nil) {
            list += dirs.filter { $0.hasDirectoryPath }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                .compactMap { PetPack.load(folder: $0, builtin: false) }
        }
        // Built-in order: Byte, Mochi, Bolt first.
        let order = ["byte", "mochi", "bolt"]
        packs = list.sorted { (order.firstIndex(of: $0.id) ?? 99, $0.name) < (order.firstIndex(of: $1.id) ?? 99, $1.name) }
    }

    /// Imports dropped files: a folder (a whole pet), or a set of images named by animation
    /// (idle.png, working_1.png …). Unnamed images become idle frames. Returns the new pet's id.
    @discardableResult
    func importPet(from urls: [URL], name: String? = nil) throws -> String {
        let fm = FileManager.default
        var files: [URL] = []
        var suggested = name
        for u in urls {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: u.path, isDirectory: &isDir)
            if isDir.boolValue {
                suggested = suggested ?? u.lastPathComponent
                let inner = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                files += inner
            } else {
                files.append(u)
            }
        }
        let images = files.filter { PetAnimation.imageExtensions.contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else {
            throw NSError(domain: "Den", code: 3, userInfo: [NSLocalizedDescriptionKey: "No images found. Drop PNG/GIF files named like idle.png, working_1.png…"])
        }
        let base = (suggested ?? "My Pet").trimmingCharacters(in: .whitespaces)
        var id = base.lowercased().replacingOccurrences(of: " ", with: "-")
        var n = 2
        while fm.fileExists(atPath: AppPaths.userPets.appendingPathComponent(id).path) || packs.contains(where: { $0.id == id }) {
            id = base.lowercased().replacingOccurrences(of: " ", with: "-") + "-\(n)"; n += 1
        }
        let dest = AppPaths.userPets.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for f in images { try? fm.copyItem(at: f, to: dest.appendingPathComponent(f.lastPathComponent)) }
        if let manifest = files.first(where: { $0.lastPathComponent == "pet.json" }) {
            try? fm.copyItem(at: manifest, to: dest.appendingPathComponent("pet.json"))
        } else {
            let m = PetManifest(name: base == "My Pet" && n > 2 ? "\(base) \(n - 1)" : base)
            try? JSONEncoder().encode(m).write(to: dest.appendingPathComponent("pet.json"))
        }
        reload()
        selectedId = id
        return id
    }

    func delete(_ pack: PetPack) {
        guard !pack.builtin else { return }
        try? FileManager.default.removeItem(at: pack.folder)
        if selectedId == pack.id { selectedId = "byte" }
        reload()
    }
}

/// Renders the selected pet onto a rounded tile and installs it as the app icon (Dock now, Finder/Dock later).
@MainActor enum AppIcon {
    static func render(_ pack: PetPack, size: CGFloat = 1024) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current else { return img }
        let inset = size * 0.1
        let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
        // Shadow under the tile like stock macOS icons.
        ctx.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = size * 0.025
        shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
        shadow.set()
        NSColor(srgbRed: 0.09, green: 0.09, blue: 0.12, alpha: 1).setFill()
        path.fill()
        ctx.restoreGraphicsState()

        ctx.saveGraphicsState()
        path.addClip()
        let tint = pack.tint
        let gradient = NSGradient(colors: [tint.blended(withFraction: 0.55, of: NSColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 1))!,
                                           NSColor(srgbRed: 0.08, green: 0.08, blue: 0.11, alpha: 1)])
        gradient?.draw(in: tile, angle: -90)
        // Soft spotlight behind the pet.
        let glow = NSGradient(colors: [tint.withAlphaComponent(0.55), tint.withAlphaComponent(0)])
        glow?.draw(in: NSBezierPath(ovalIn: tile.insetBy(dx: tile.width * 0.08, dy: tile.width * 0.08)), relativeCenterPosition: NSPoint(x: 0, y: -0.1))
        // A faint terminal prompt in the corner.
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: size * 0.085, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.35),
        ]
        NSAttributedString(string: ">_", attributes: attrs).draw(at: NSPoint(x: tile.minX + size * 0.06, y: tile.maxY - size * 0.15))
        if let frame = pack.frames(for: .idle).first {
            let s = tile.width * 0.74
            let r = NSRect(x: tile.midX - s / 2, y: tile.minY + tile.height * 0.04, width: s, height: s)
            ctx.imageInterpolation = pack.pixelArt ? .none : .high
            frame.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
        }
        ctx.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = size * 0.004
        path.stroke()
        return img
    }

    static func apply(for pack: PetPack?) {
        guard let pack else { return }
        let icon = render(pack)
        NSApp.applicationIconImage = icon
        // Persist on the bundle so Finder and the Dock show it while Den is closed.
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return }
        let key = "bundleIconPet"
        let stamp = "\(pack.id)|\(bundle)"
        if UserDefaults.standard.string(forKey: key) == stamp { return }
        DispatchQueue.global(qos: .utility).async {
            if NSWorkspace.shared.setIcon(icon, forFile: bundle, options: []) {
                UserDefaults.standard.set(stamp, forKey: key)
                // Nudge Finder/Dock to refresh the cached icon.
                FileManager.default.createFile(atPath: bundle + "/.touch", contents: nil)
                try? FileManager.default.removeItem(atPath: bundle + "/.touch")
            }
        }
    }
}
