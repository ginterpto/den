import AppKit
import SwiftTerm
import UniformTypeIdentifiers

/// Thread-safe timestamp, touched from SwiftTerm's parse thread.
final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date?
    func touch(_ d: Date = Date()) { lock.lock(); value = d; lock.unlock() }
    var date: Date? { lock.lock(); defer { lock.unlock() }; return value }
}

/// SwiftTerm's local-process view plus what Den needs: activity clocks, drag & drop of files
/// (inserted as shell-escaped paths, like Terminal.app), and screen text for reference scanning.
final class DenTerminalView: LocalProcessTerminalView {
    let outputClock = Clock()
    let inputClock = Clock()
    var onUserInput: (() -> Void)?
    var onDroppedPaths: (([String]) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        let size = UserDefaults.standard.double(forKey: "terminalFontSize")
        font = Theme.terminalFont(size: size > 0 ? size : 13)
        nativeBackgroundColor = Theme.terminalBackground
        nativeForegroundColor = Theme.terminalForeground
        caretColor = NSColor(srgbRed: 0.49, green: 0.55, blue: 1, alpha: 1)
        selectedTextBackgroundColor = NSColor(srgbRed: 0.49, green: 0.55, blue: 1, alpha: 0.35)
        installColors(Theme.ansi.map { SwiftTerm.Color(red8: UInt16($0.0), green8: UInt16($0.1), blue8: UInt16($0.2)) })
        optionAsMetaKey = true
        registerForDraggedTypes([.fileURL, .URL, .png, .tiff, .string])
        let output = outputClock, input = inputClock
        setProcessOutputHandler {
            // Output right after a keystroke is just the echo, not the program working.
            if let i = input.date, Date().timeIntervalSince(i) < 0.35 { return }
            output.touch()
        }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        inputClock.touch()
        onUserInput?()
        super.send(source: source, data: data)
    }

    func setFontSize(_ size: CGFloat) {
        font = Theme.terminalFont(size: size)
    }

    // MARK: Text

    /// Visible screen text with soft-wrapped rows joined, for path scanning.
    func visibleText() -> String {
        let snap = terminalStateSnapshot()
        var out = ""
        for row in snap.visibleRows {
            if !row.isWrapped && !out.isEmpty { out += "\n" }
            out += row.text.replacingOccurrences(of: "\u{0}", with: " ")
        }
        return out
    }

    /// Inserts text as a paste (bracketed when the program asked for it), so agents treat dropped
    /// image paths as attachments.
    func insertAsPaste(_ text: String) {
        if terminalStateSnapshot().bracketedPasteMode {
            send(txt: "\u{1b}[200~" + text + "\u{1b}[201~")
        } else {
            send(txt: text)
        }
        inputClock.touch()
    }

    // MARK: Drag & drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        var paths: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            paths = urls.map(\.path)
        }
        if paths.isEmpty, let image = NSImage(pasteboard: pb), let saved = Self.saveDroppedImage(image) {
            paths = [saved]
        }
        if paths.isEmpty, let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            insertAsPaste(urls.map(\.absoluteString).joined(separator: " ") + " ")
            return true
        }
        if paths.isEmpty, let s = pb.string(forType: .string) {
            insertAsPaste(s)
            return true
        }
        guard !paths.isEmpty else { return false }
        insertAsPaste(paths.map(Self.escapeForShell).joined(separator: " ") + " ")
        onDroppedPaths?(paths)
        window?.makeFirstResponder(self)
        return true
    }

    /// Terminal.app style: backslash-escape shell specials instead of quoting.
    static func escapeForShell(_ path: String) -> String {
        var out = ""
        for ch in path {
            if " \\'\"()[]{}&;|<>*?$`!#~".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// Images dragged from a browser have no file: save them so the agent can read them.
    static func saveDroppedImage(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let dir = AppPaths.support.appendingPathComponent("drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("drop-\(f.string(from: Date())).png")
        return (try? png.write(to: url)) != nil ? url.path : nil
    }
}
