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

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(paths, id: \.self) { p in
                            ReferenceCard(path: p, session: session, onOpen: { viewing = p })
                                .id(p)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: session.references.paths.count) { old, new in
                    if new > old, let last = paths.last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
        }
        .background(Theme.windowBackground)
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
@Observable
final class ReferenceContent {
    var image: NSImage?
    var text: String?
    /// Seconds, for video and audio.
    var duration: Double?
    var modified: Date?
    var missing = false

    func load(_ path: String, kind: ReferenceKind, width: CGFloat) {
        let mod = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        guard let mod else { missing = true; return }
        missing = false
        if mod == modified { return }
        modified = mod
        switch kind {
        case .image:
            if let img = NSImage(contentsOfFile: path), img.isValid, img.size.width > 0 { image = img } else { thumbnail(path) }
        case .markdown, .text:
            text = (try? String(contentsOfFile: path, encoding: .utf8)).map { String($0.prefix(kind == .text ? 6000 : 20000)) }
        case .pdf:
            if let doc = PDFDocument(url: URL(fileURLWithPath: path)), let page = doc.page(at: 0) {
                let b = page.bounds(for: .mediaBox)
                let scale = max(1, 900 / max(b.width, 1))
                image = page.thumbnail(of: NSSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
            }
        case .html:
            thumbnail(path)
        case .video, .audio:
            loadMedia(path, kind: kind)
        }
    }

    /// Duration, plus a poster frame for video, loaded asynchronously.
    private func loadMedia(_ path: String, kind: ReferenceKind) {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        Task.detached {
            let secs = (try? await asset.load(.duration))?.seconds ?? .nan
            await MainActor.run { self.duration = secs.isFinite && secs > 0 ? secs : nil }
            guard kind == .video else { return }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 900, height: 900)
            let at = CMTime(seconds: secs.isFinite ? min(1, secs / 2) : 0, preferredTimescale: 600)
            gen.generateCGImageAsynchronously(for: at) { cg, _, _ in
                guard let cg else { return }
                DispatchQueue.main.async { self.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
            }
        }
    }

    private func thumbnail(_ path: String) {
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 900, height: 1200),
                                               scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            DispatchQueue.main.async { if let rep { self.image = rep.nsImage } }
        }
    }
}

struct ReferenceCard: View {
    let path: String
    let session: Session
    let onOpen: () -> Void
    @State private var content = ReferenceContent()
    @State private var hover = false
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex  // re-render on change
    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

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
        .onAppear { content.load(path, kind: kind, width: 400) }
        .onReceive(ticker) { _ in content.load(path, kind: kind, width: 400) }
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
                // Plays right in the card.
                MediaPlayerView(url: URL(fileURLWithPath: path), style: .inline, autoplay: false)
                    .frame(height: 44)
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
    }

    private var fade: some View {
        LinearGradient(colors: [.clear, Theme.windowBackground.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            .frame(height: 36).allowsHitTesting(false)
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

/// Full-size viewer opened by clicking a card.
struct ReferenceViewer: View {
    let path: String
    @Environment(\.dismiss) private var dismiss
    @State private var content = ReferenceContent()
    var kind: ReferenceKind { ReferenceKind.of(path: path) ?? .text }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: kind.symbol)
                Text(path.abbreviatingHome).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.head)
                Spacer()
                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            Group {
                switch kind {
                case .pdf:
                    PDFKitView(url: URL(fileURLWithPath: path))
                case .markdown:
                    ScrollView {
                        Markdown(content.text ?? "")
                            .markdownTheme(.den)
                            .markdownImageProvider(.local(base: (path as NSString).deletingLastPathComponent))
                            .textSelection(.enabled)
                            .padding(24)
                            .frame(maxWidth: 860, alignment: .leading)
                    }
                case .text:
                    ScrollView { Text(content.text ?? "").font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(20) }
                case .video:
                    MediaPlayerView(url: URL(fileURLWithPath: path), style: .floating, autoplay: true)
                case .audio:
                    VStack(spacing: 16) {
                        Image(systemName: "waveform").font(.system(size: 56)).foregroundStyle(.secondary)
                        if let d = content.duration { Text(formatDuration(d)).font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary) }
                        MediaPlayerView(url: URL(fileURLWithPath: path), style: .inline, autoplay: true)
                            .frame(maxWidth: 520).frame(height: 44)
                    }
                default:
                    if let img = content.image {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: img).resizable().interpolation(img.size.width < 300 ? .none : .high)
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 1400, maxHeight: 1000)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 760)
        .onAppear {
            content.load(path, kind: kind, width: 1400)
            if kind == .text || kind == .markdown { content.text = try? String(contentsOfFile: path, encoding: .utf8) }
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {}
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
