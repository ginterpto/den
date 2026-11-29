import Foundation

/// The kinds of file the reference panel can show.
public enum ReferenceKind: String, Codable, Sendable, CaseIterable {
    case image, markdown, pdf, html, text, video, audio

    public static func of(path: String) -> ReferenceKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "svg": .image
        case "md", "markdown", "mdx": .markdown
        case "pdf": .pdf
        case "html", "htm": .html
        case "txt", "csv": .text
        // Formats AVFoundation plays (no webm/ogg/avi).
        case "mp4", "mov", "m4v": .video
        case "mp3", "wav", "m4a", "aac", "aif", "aiff", "flac", "caf": .audio
        default: nil
        }
    }

    public var symbol: String {
        switch self {
        case .image: "photo"
        case .markdown: "doc.richtext"
        case .pdf: "doc.text"
        case .html: "globe"
        case .text: "doc.plaintext"
        case .video: "film"
        case .audio: "waveform"
        }
    }
}

/// Finds file paths in free text (terminal screen, transcripts, prompts) in order of appearance.
public enum PathExtractor {
    static let exts = "png|jpe?g|gif|webp|heic|bmp|tiff?|svg|md|markdown|mdx|pdf|html?|txt|csv|mp4|mov|m4v|mp3|wav|m4a|aac|aiff?|flac|caf"

    // Quoted paths may contain spaces; bare paths may contain backslash-escaped spaces.
    static let patterns: [NSRegularExpression] = [
        #"file://(/[^\s'"`<>)\]]+?\.(?:EXT))\b"#,
        #"["'`]((?:~|\.{0,2}/|[A-Za-z0-9_])[^"'`\n]*?\.(?:EXT))["'`]"#,
        #"\]\(([^)\s]+?\.(?:EXT))\)"#,
        // Bounded repeats and `@`/`+` in the lookbehind keep this linear: unbounded, it went quadratic
        // on base64 blobs in transcripts (15s for 2 MB, on the main thread).
        #"(?<![\w/.~@+\-])((?:~|\.{1,2})?/?(?:[\w.@+\-]|\\ ){1,255}(?:/(?:[\w.@+\-]|\\ ){1,255}){0,40}\.(?:EXT))(?![\w\-])"#,
    ].map { try! NSRegularExpression(pattern: $0.replacingOccurrences(of: "EXT", with: exts), options: [.caseInsensitive]) }

    /// Raw candidates in order of first appearance (deduplicated, not yet resolved or checked on disk).
    public static func candidates(in text: String) -> [String] {
        let ns = text as NSString
        var hits: [(NSRange, String)] = []
        for re in patterns {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
                let r = m.range(at: 1)
                guard r.location != NSNotFound else { continue }
                var s = ns.substring(with: r).replacingOccurrences(of: "\\ ", with: " ")
                s = s.removingPercentEncoding ?? s
                hits.append((r, s))
            }
        }
        // Earlier and longer matches win; a match inside one already taken is a fragment of it.
        hits.sort { $0.0.location != $1.0.location ? $0.0.location < $1.0.location : $0.0.length > $1.0.length }
        var taken: [NSRange] = []
        var seen = Set<String>(), out: [String] = []
        for (r, s) in hits {
            if taken.contains(where: { NSIntersectionRange($0, r).length > 0 }) { continue }
            taken.append(r)
            if !s.hasPrefix("http"), seen.insert(s).inserted { out.append(s) }
        }
        return out
    }

    /// Turns a candidate into an absolute, standardized path, trying each base directory for relative ones.
    public static func resolve(_ candidate: String, bases: [String], exists: (String) -> Bool) -> String? {
        var c = candidate
        if c.hasPrefix("~") { c = (c as NSString).expandingTildeInPath }
        if c.hasPrefix("/") {
            let p = (c as NSString).standardizingPath
            return exists(p) ? p : nil
        }
        for base in bases where !base.isEmpty {
            let p = ((base as NSString).appendingPathComponent(c) as NSString).standardizingPath
            if exists(p) { return p }
        }
        return nil
    }

    /// Candidates → existing absolute paths of supported kinds, in order.
    public static func references(in text: String, bases: [String],
                                  exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for c in candidates(in: text) where ReferenceKind.of(path: c) != nil {
            if let p = resolve(c, bases: bases, exists: exists), seen.insert(p).inserted { out.append(p) }
        }
        return out
    }
}

/// Append-only ordered set: the reference panel's order never changes once an item is shown.
public struct ReferenceList: Codable, Equatable, Sendable {
    public private(set) var paths: [String] = []
    public private(set) var hidden: Set<String> = []

    public init() {}

    /// Returns true if anything new was added.
    @discardableResult
    public mutating func add(_ newPaths: [String]) -> Bool {
        var changed = false
        for p in newPaths where !paths.contains(p) && !hidden.contains(p) {
            paths.append(p); changed = true
        }
        return changed
    }

    public mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
        hidden.insert(path)
    }

    public mutating func clear() {
        hidden.formUnion(paths)
        paths.removeAll()
    }
}
