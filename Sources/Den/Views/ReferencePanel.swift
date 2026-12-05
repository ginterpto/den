import SwiftUI
import AppKit
import PDFKit
import QuickLookThumbnailing
import MarkdownUI
import AVKit
import DenCore

struct ReferencePanel: View {
    @Environment(SessionStore.self) private var store
    let session: Session
    @Binding var visible: Bool
    @Binding var tab: String
    var showTabs = false
    @AppStorage("refsFilter") private var filter = "all"
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change
    @State private var viewing: String?
    private static let topID = "references-top"
    @State private var scrollAnchor: String? = ReferencePanel.topID

    private var paths: [String] {
        session.references.paths.filter { p in
            guard let k = ReferenceKind.of(path: p) else { return false }
            switch filter {
            case "images": return k == .image
            case "docs": return k != .image
            default: return true
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if showTabs { PanelTabs(tab: $tab) } else { Text("References").font(.system(size: 12, weight: .bold)) }
                Text("\(session.references.paths.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                Spacer()
                Picker("", selection: $filter) {
                    Image(systemName: "square.grid.2x2").tag("all").help("All")
                    Image(systemName: "photo").tag("images").help("Images")
                    Image(systemName: "doc.text").tag("docs").help("Docs")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 104)
                Menu {
                    Button("Add file…") { addFile() }
                    Button("Clear all", role: .destructive) { session.references.clear(); store.save() }
                } label: { Image(systemName: "ellipsis").font(.system(size: 11)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                IconButton(symbol: "xmark", help: "Hide panel (⌘⇧R)") { withAnimation { visible = false } }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }

            // Newest first, and no auto-scrolling. The scroll position is tracked by item: at the very top
            // that's the 1-pt marker, so new cards appear right under it; scrolled anywhere else it's the
            // card you're looking at, which SwiftUI keeps in place while new cards are inserted above.
            ScrollView {
                LazyVStack(spacing: 12) {
                    Color.clear.frame(height: 1).padding(.bottom, -12).id(Self.topID)
                    ForEach(paths.reversed(), id: \.self) { p in
                        ReferenceCard(path: p, session: session, onOpen: { viewing = p })
                            .id(p)
                    }
                }
                .scrollTargetLayout()
                .padding(12)
            }
            .scrollPosition(id: $scrollAnchor, anchor: .top)
            .onChange(of: session.id) { scrollAnchor = Self.topID; AudioPlayback.shared.stop() }
        }
        .background(Theme.windowBackground)
        .onChange(of: paths) {
            if let p = AudioPlayback.shared.path, !paths.contains(p) { AudioPlayback.shared.stop() }
        }
        .onDisappear { AudioPlayback.shared.stop() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for pr in providers {
                _ = pr.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { session.addReferences([url.path]) } }
                }
            }
            return true
        }
        .sheet(item: Binding(get: { viewing.map(IdentifiedPath.init) }, set: { viewing = $0?.id })) { ip in
            ReferenceViewer(path: ip.id)
        }
    }

    private func addFile() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.directoryURL = URL(fileURLWithPath: session.workingDir)
        if p.runModal() == .OK { session.addReferences(p.urls.map(\.path)) }
    }
}

struct IdentifiedPath: Identifiable { let id: String }

/// Loaded content of a reference, reloaded when the file's modification date changes.
/// Pictures (images, PDF pages, HTML and video posters) are decoded off the main thread, downsampled to
/// `maxPixels` on the long side, and can be dropped with `unload()` while the card is off screen; their
/// size is kept so the card holds its height and the list doesn't jump.
@Observable
final class ReferenceContent {
    var image: NSImage?
    /// Pixel size of the last picture, kept after `unload()` for placeholders.
    var imageSize: CGSize?
    /// For image files: the full size in pixels, and in points at 100% (honouring the file's DPI).
    var pixelSize: CGSize?
    var pointSize: CGSize?
    var text: String?
    /// Seconds, for video and audio.
    var duration: Double?
    var modified: Date?
    var missing = false
    /// Bumped by load/unload so results of a superseded load are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var upgrading = false

    private static let decodeQueue = DispatchQueue(label: "den.reference-decode", qos: .userInitiated, attributes: .concurrent)

    func load(_ path: String, kind: ReferenceKind, maxPixels: CGFloat) {
        let mod = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        guard let mod else { missing = true; return }
        missing = false
        if mod == modified { return }
        modified = mod
        generation += 1
        let gen = generation
        switch kind {
        case .image:
            Self.decodeQueue.async {
                if let info = Self.imageInfo(path) {
                    DispatchQueue.main.async {
                        guard gen == self.generation else { return }
                        self.pixelSize = info.pixels
                        self.pointSize = info.points
                    }
                }
                if let cg = Self.downsample(path, maxPixels: maxPixels) {
                    self.deliver(cg, gen: gen)
                } else if let img = NSImage(contentsOfFile: path), img.isValid, img.size.width > 0 {
                    // Formats ImageIO can't read (SVG): vector or small, fine as is.
                    DispatchQueue.main.async { self.set(img, gen: gen) }
                } else {
                    self.thumbnail(path, maxPixels: maxPixels, gen: gen)
                }
            }
        case .markdown, .text:
            text = (try? String(contentsOfFile: path, encoding: .utf8)).map { String($0.prefix(kind == .text ? 6000 : 20000)) }
        case .pdf:
            Self.decodeQueue.async {
                guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), let page = doc.page(at: 0) else { return }
                let b = page.bounds(for: .mediaBox)
                let scale = maxPixels / max(b.width, b.height, 1)
                let img = page.thumbnail(of: NSSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
                DispatchQueue.main.async { self.set(img, gen: gen) }
            }
        case .html:
            thumbnail(path, maxPixels: maxPixels, gen: gen)
        case .audio where duration != nil:
            break   // already know the length; nothing to show but that
        case .video, .audio:
            loadMedia(path, kind: kind, maxPixels: maxPixels, gen: gen)
        }
    }

    /// Drops the decoded picture (the card scrolled away); the next `load` decodes it again.
    func unload() {
        guard image != nil || modified != nil else { return }
        generation += 1
        image = nil
        modified = nil
    }

    private func set(_ img: NSImage, gen: Int) {
        guard gen == generation else { return }
        image = img
        imageSize = img.size
    }

    private func deliver(_ cg: CGImage, gen: Int) {
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        DispatchQueue.main.async { self.set(img, gen: gen) }
    }

    /// Swaps the picture for a sharper decode (up to `limit` px) when the current one is smaller than
    /// the file, e.g. once the viewer is zoomed in. Done at most once per load.
    func loadFullResolution(_ path: String, limit: CGFloat = 8192) {
        guard !upgrading, let px = pixelSize, let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let target = min(max(px.width, px.height), limit)
        guard CGFloat(max(cg.width, cg.height)) < target - 1 else { return }
        upgrading = true
        let gen = generation
        Self.decodeQueue.async {
            if let cg = Self.downsample(path, maxPixels: target) { self.deliver(cg, gen: gen) }
        }
    }

    /// Pixel size (orientation applied) and the size in points at the file's DPI (72 if unknown).
    static func imageInfo(_ path: String) -> (pixels: CGSize, points: CGSize)? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
        else { return nil }
        let rotated = ((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        let dpiX = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let dpiY = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? dpiX
        var pixels = CGSize(width: w, height: h)
        var points = CGSize(width: w * 72 / max(dpiX, 1), height: h * 72 / max(dpiY, 1))
        if rotated {
            pixels = CGSize(width: h, height: w)
            points = CGSize(width: points.height, height: points.width)
        }
        return (pixels, points)
    }

    /// Decodes straight to a thumbnail no larger than `maxPixels`, never the full bitmap.
    static func downsample(_ path: String, maxPixels: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixels)),
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Duration, plus a poster frame for video, loaded asynchronously.
    private func loadMedia(_ path: String, kind: ReferenceKind, maxPixels: CGFloat, gen: Int) {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        Task.detached {
            let secs = (try? await asset.load(.duration))?.seconds ?? .nan
            await MainActor.run { self.duration = secs.isFinite && secs > 0 ? secs : nil }
            guard kind == .video else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
            let at = CMTime(seconds: secs.isFinite ? min(1, secs / 2) : 0, preferredTimescale: 600)
            generator.generateCGImageAsynchronously(for: at) { cg, _, _ in
                if let cg { self.deliver(cg, gen: gen) }
            }
        }
    }

    private func thumbnail(_ path: String, maxPixels: CGFloat, gen: Int) {
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: maxPixels / 2, height: maxPixels / 2 * 1.33),
                                               scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            DispatchQueue.main.async { if let rep { self.set(rep.nsImage, gen: gen) } }
        }
    }
}

struct ReferenceCard: View {
    let path: String
    let session: Session
    let onOpen: () -> Void
    @State private var content = ReferenceContent()
    @State private var hover = false
    @State private var onScreen = false
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change
    /// One timer for every card; only cards on screen act on it.
    private static let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    /// Card pictures are ~340 pt wide: 2× for Retina, with headroom for a wider panel.
    static let cardPixels: CGFloat = 900

    var kind: ReferenceKind { ReferenceKind.of(path: path) ?? .text }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(session.color)
                Text(path.lastPathComponent).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if hover {
                    IconButton(symbol: "text.insert", help: "Insert path into the terminal") {
                        session.terminal?.insertAsPaste(DenTerminalView.escapeForShell(path) + " ")
                    }
                    IconButton(symbol: "arrow.up.forward.app", help: "Open with default app") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    IconButton(symbol: "xmark", help: "Remove from panel") { session.references.remove(path) }
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            Text(relativeDir).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.head)
                .padding(.horizontal, 10).padding(.bottom, 6)
            preview
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if kind != .audio { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }
                .onTapGesture { if kind != .audio { onOpen() } }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hover ? session.color.opacity(0.6) : Theme.hairline))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hover = $0 }
        .onAppear {
            onScreen = true
            content.load(path, kind: kind, maxPixels: Self.cardPixels)
        }
        .onDisappear {
            onScreen = false
            content.unload()
        }
        .onReceive(Self.ticker) { _ in if onScreen { content.load(path, kind: kind, maxPixels: Self.cardPixels) } }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
            Button("Insert Path in Terminal") { session.terminal?.insertAsPaste(DenTerminalView.escapeForShell(path) + " ") }
            Divider()
            Button("Remove", role: .destructive) { session.references.remove(path) }
        }
        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider() }
    }

    private var relativeDir: String {
        let dir = (path as NSString).deletingLastPathComponent
        let base = session.git?.repoRoot ?? session.workingDir
        if dir.hasPrefix(base) { return "./" + dir.dropFirst(base.count).drop { $0 == "/" } }
        return dir.abbreviatingHome
    }

    @ViewBuilder private var preview: some View {
        if content.missing {
            Label("File no longer exists", systemImage: "questionmark.folder").font(.caption).foregroundStyle(.tertiary)
                .padding(16)
        } else {
            switch kind {
            case .image, .pdf, .html:
                if let img = content.image {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(img.size.width < 200 ? .none : .high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 560)
                        .background(kind == .image ? AnyView(Checkerboard()) : AnyView(Color.white))
                } else if let sz = content.imageSize {
                    placeholder(sz, maxHeight: 560)
                } else {
                    ProgressView().controlSize(.small).padding(20)
                }
            case .markdown:
                if let t = content.text {
                    Markdown(t)
                        .markdownTheme(.den)
                        .markdownImageProvider(.local(base: (path as NSString).deletingLastPathComponent))
                        .padding(.horizontal, 12).padding(.bottom, 12)
                        .frame(maxWidth: .infinity, maxHeight: 420, alignment: .topLeading)
                        .clipped()
                        .overlay(alignment: .bottom) { fade }
                }
            case .text:
                if let t = content.text {
                    Text(t).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: 300, alignment: .topLeading)
                        .padding(.horizontal, 12).padding(.bottom, 12)
                        .clipped()
                        .overlay(alignment: .bottom) { fade }
                }
            case .video:
                ZStack {
                    if let img = content.image {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 420)
                    } else if let sz = content.imageSize {
                        placeholder(sz, maxHeight: 420)
                    } else {
                        Color.black.frame(height: 160)
                    }
                    Image(systemName: "play.circle.fill").font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.9)).shadow(radius: 6)
                }
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .overlay(alignment: .bottomTrailing) { durationBadge }
            case .audio:
                // One shared player: nothing is created or started by scrolling, only by pressing play.
                AudioControl(path: path, tint: session.color, knownDuration: content.duration)
                    .frame(height: 44)
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
    }

    private var fade: some View {
        LinearGradient(colors: [.clear, Theme.windowBackground.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            .frame(height: 36).allowsHitTesting(false)
    }

    /// Same footprint as the unloaded picture, so the card keeps its height.
    private func placeholder(_ size: CGSize, maxHeight: CGFloat) -> some View {
        Color.white.opacity(0.02)
            .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
            .frame(maxHeight: maxHeight)
    }

    @ViewBuilder private var durationBadge: some View {
        if let d = content.duration {
            Text(formatDuration(d)).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(.black.opacity(0.7))).foregroundStyle(.white)
                .padding(6)
        }
    }
}

/// The one audio player in Den: playing a file stops whatever was playing. Owned outside the views, so
/// cards scrolling in and out never create, restart or stop playback.
@MainActor @Observable
final class AudioPlayback {
    static let shared = AudioPlayback()

    private(set) var path: String?
    private(set) var isPlaying = false
    private(set) var current: Double = 0
    private(set) var duration: Double?

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    func toggle(_ path: String) {
        guard self.path == path, let player else { play(path); return }
        if isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true }
    }

    func play(_ path: String) {
        stop()
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        let player = AVPlayer(playerItem: item)
        self.player = player
        self.path = path
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.current = t.seconds.isFinite ? t.seconds : 0
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = false
                self.current = 0
                self.player?.seek(to: .zero)
            }
        }
        player.play()
        isPlaying = true
    }

    /// Seeks the playing file to a fraction of its length.
    func seek(_ path: String, to fraction: Double) {
        guard self.path == path, let player, let d = duration else { return }
        current = d * min(max(fraction, 0), 1)
        player.seek(to: CMTime(seconds: current, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; endObserver = nil; player = nil
        path = nil; isPlaying = false; current = 0; duration = nil
    }
}

/// Play/pause, a seekable progress track and the time, for one audio file. Cheap to create: it only reads
/// `AudioPlayback` and holds no player of its own.
struct AudioControl: View {
    let path: String
    var tint: Color
    var knownDuration: Double?
    var large = false
    @State private var scrub: Double?

    var body: some View {
        let playback = AudioPlayback.shared
        let active = playback.path == path
        let duration = (active ? playback.duration : nil) ?? knownDuration
        let progress = scrub ?? (active && (duration ?? 0) > 0 ? playback.current / duration! : 0)
        HStack(spacing: 10) {
            Button { playback.toggle(path) } label: {
                Image(systemName: active && playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: large ? 34 : 26))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).help(active && playback.isPlaying ? "Pause" : "Play")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(tint.opacity(active ? 0.9 : 0.4))
                        .frame(width: max(0, geo.size.width * progress))
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if active { scrub = min(max(v.location.x / geo.size.width, 0), 1) } }
                    .onEnded { v in
                        if active { playback.seek(path, to: v.location.x / geo.size.width) }
                        scrub = nil
                    })
            }
            Text(timeLabel(active: active, duration: duration, progress: progress))
                .font(.system(size: large ? 12 : 11, design: .monospaced)).foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 6)
    }

    private func timeLabel(active: Bool, duration: Double?, progress: Double) -> String {
        guard let duration else { return active ? formatDuration(AudioPlayback.shared.current) : "–:––" }
        return active ? "\(formatDuration(duration * progress)) / \(formatDuration(duration))" : formatDuration(duration)
    }
}

/// "0:42", "12:05", "1:02:03".
func formatDuration(_ s: Double) -> String {
    let t = Int(s.rounded())
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

/// AVKit player for a local video or audio file; pauses when it goes away.
struct MediaPlayerView: NSViewRepresentable {
    let url: URL
    var style: AVPlayerViewControlsStyle = .floating
    var autoplay = false

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = style
        v.showsFullScreenToggleButton = style != .inline
        v.player = AVPlayer(url: url)
        if autoplay { v.player?.play() }
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if (v.player?.currentItem?.asset as? AVURLAsset)?.url != url {
            v.player?.pause()
            v.player = AVPlayer(url: url)
        }
    }

    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) {
        v.player?.pause()
        v.player = nil
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 8
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(.white.opacity(0.04)))
                }
            }
        }
    }
}

/// Full-size viewer opened by clicking a card. Anything slow to open (pictures, PDFs, long text) is loaded
/// off the main thread behind a `ViewerLoader`, then fades in.
struct ReferenceViewer: View {
    let path: String
    @Environment(\.dismiss) private var dismiss
    @State private var content = ReferenceContent()
    @State private var text: String?
    @State private var pdf: PDFDocument?
    @State private var failed = false
    @State private var zoom = ImageZoom()
    var kind: ReferenceKind { ReferenceKind.of(path: path) ?? .text }

    private var isReady: Bool {
        switch kind {
        case .pdf: pdf != nil
        case .markdown, .text: text != nil
        case .video, .audio: true
        case .image, .html: content.image != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: kind.symbol)
                Text(path.abbreviatingHome).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.head)
                Spacer()
                if (kind == .image || kind == .html), content.image != nil { zoomControls }
                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ZStack {
                if isReady {
                    loaded.transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else if failed || content.missing {
                    VStack(spacing: 10) {
                        Image(systemName: "eye.slash").font(.system(size: 28)).foregroundStyle(.tertiary)
                        Text(content.missing ? "File not found" : "No preview for this file").foregroundStyle(.secondary)
                        Button("Open in Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    }
                    .transition(.opacity)
                } else {
                    ViewerLoader(symbol: kind.symbol, name: (path as NSString).lastPathComponent)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.25), value: isReady)
            .animation(.easeOut(duration: 0.25), value: failed)
        }
        .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 760)
        .onAppear(perform: startLoading)
    }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "minus.magnifyingglass", help: "Zoom out (⌘−)") { zoom.zoomOut() }
            Button { zoom.toggle() } label: {
                Text("\(Int((zoom.magnification * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .frame(minWidth: 46)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(zoom.isFitting ? "Fitting the window. Click for actual size" : "Click to fit the window (⌘0)")
            IconButton(symbol: "plus.magnifyingglass", help: "Zoom in (⌘+)") { zoom.zoomIn() }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Fit to window (⌘0)", active: zoom.isFitting) { zoom.fit() }
        }
        .padding(.trailing, 6)
    }

    @ViewBuilder private var loaded: some View {
        switch kind {
        case .pdf:
            if let pdf { PDFKitView(document: pdf) }
        case .markdown:
            ScrollView {
                Markdown(text ?? "")
                    .markdownTheme(.den)
                    .markdownImageProvider(.local(base: (path as NSString).deletingLastPathComponent))
                    .textSelection(.enabled)
                    .padding(24)
                    .frame(maxWidth: 860, alignment: .leading)
            }
        case .text:
            ScrollView { Text(text ?? "").font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(20) }
        case .video:
            MediaPlayerView(url: URL(fileURLWithPath: path), style: .floating, autoplay: true)
        case .audio:
            VStack(spacing: 16) {
                Image(systemName: "waveform").font(.system(size: 56)).foregroundStyle(.secondary)
                if let d = content.duration { Text(formatDuration(d)).font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary) }
                AudioControl(path: path, tint: .accentColor, knownDuration: content.duration, large: true)
                    .frame(maxWidth: 520).frame(height: 52)
            }
            .onAppear { if AudioPlayback.shared.path != path { AudioPlayback.shared.play(path) } }
        case .image, .html:
            if let img = content.image {
                ZoomableImage(image: img, size: content.pointSize ?? img.size, zoom: zoom)
                    .background(kind == .image ? AnyView(Checkerboard()) : AnyView(Color.clear))
            }
        }
    }

    private func startLoading() {
        let path = path
        switch kind {
        case .pdf:
            DispatchQueue.global(qos: .userInitiated).async {
                let doc = PDFDocument(url: URL(fileURLWithPath: path))
                DispatchQueue.main.async { if let doc { pdf = doc } else { failed = true } }
            }
        case .markdown, .text:
            DispatchQueue.global(qos: .userInitiated).async {
                let s = (try? String(contentsOfFile: path, encoding: .utf8))
                    ?? (try? String(contentsOfFile: path, encoding: .isoLatin1))
                DispatchQueue.main.async { if let s { text = s } else { failed = true } }
            }
        default:
            content.load(path, kind: kind, maxPixels: 2800)
            zoom.onZoomedIn = { [content] in content.loadFullResolution(path) }
            // Picture decoders report no error when they give up; stop the loader eventually.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if !isReady { failed = true } }
        }
    }
}

/// Loading indicator for the viewer: a comet-tailed ring orbiting the file's symbol, which breathes gently.
/// Fades in after a short delay so files that open instantly never flash it.
struct ViewerLoader: View {
    let symbol: String
    let name: String
    @State private var shown = false
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(start)
            let breathe = 0.5 + 0.5 * sin(t * 2.4)
            VStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.07), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(AngularGradient(colors: [Color.accentColor.opacity(0), Color.accentColor],
                                                center: .center, startAngle: .degrees(0), endAngle: .degrees(260)),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(t * 300))
                    Image(systemName: symbol)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.secondary)
                        .scaleEffect(0.94 + 0.08 * breathe)
                        .opacity(0.6 + 0.4 * breathe)
                }
                .frame(width: 64, height: 64)
                VStack(spacing: 4) {
                    Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 0) {
                        Text("Loading")
                        ForEach(0..<3) { i in
                            Text(".").opacity(Int(t * 3) % 4 > i ? 1 : 0.15)
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: 360)
            }
        }
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.92)
        .onAppear {
            start = Date()
            withAnimation(.easeOut(duration: 0.3).delay(0.12)) { shown = true }
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.document = document
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document !== document { v.document = document }
    }
}

// MARK: Markdown styling

extension MarkdownUI.Theme {
    static let den = MarkdownUI.Theme()
        .text {
            ForegroundColor(Color(white: 0.85))
            FontSize(12.5)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.9))
            BackgroundColor(Color.white.opacity(0.08))
        }
        .link { ForegroundColor(Color(hex: "#7FC1FF")) }
        .heading1 { cfg in cfg.label.markdownMargin(top: 8, bottom: 6).markdownTextStyle { FontWeight(.bold); FontSize(.em(1.5)) } }
        .heading2 { cfg in cfg.label.markdownMargin(top: 8, bottom: 4).markdownTextStyle { FontWeight(.bold); FontSize(.em(1.25)) } }
        .heading3 { cfg in cfg.label.markdownMargin(top: 6, bottom: 4).markdownTextStyle { FontWeight(.semibold); FontSize(.em(1.1)) } }
        .codeBlock { cfg in
            ScrollView(.horizontal) {
                cfg.label.markdownTextStyle { FontFamilyVariant(.monospaced); FontSize(.em(0.85)) }.padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
            .markdownMargin(top: 4, bottom: 8)
        }
        .blockquote { cfg in
            cfg.label.padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.2)).frame(width: 3) }
        }
        .paragraph { cfg in cfg.label.markdownMargin(top: 0, bottom: 8) }
        .listItem { cfg in cfg.label.markdownMargin(top: .em(0.15)) }
}

/// Resolves relative image links in markdown against the file's folder.
struct LocalImageProvider: ImageProvider {
    let base: String
    func makeImage(url: URL?) -> some View {
        Group {
            if let url, let img = NSImage(contentsOf: url.scheme == nil ? URL(fileURLWithPath: (base as NSString).appendingPathComponent(url.relativeString)) : url) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity)
            } else {
                EmptyView()
            }
        }
    }
}

extension ImageProvider where Self == LocalImageProvider {
    static func local(base: String) -> LocalImageProvider { LocalImageProvider(base: base) }
}
