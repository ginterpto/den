import SwiftUI
import AppKit
import MarkdownUI
import DenCore

@MainActor enum PetGuideWindow {
    private static var window: NSWindow?

    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 680),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Add your own pet"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PetGuideView().environment(PetLibrary.shared).preferredColorScheme(.dark))
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    static let markdown = """
    # Add your own pet

    **Drop images onto the pet** (or a folder of them) and Den turns them into a new pet and selects it. It also becomes the app icon.

    ## What to provide

    One image is enough. More images make the pet more expressive. Name each file after the moment it shows:

    | File name | When it shows | Fallback |
    |---|---|---|
    | `idle.png` | Base look, used for the app icon and as every fallback (**required**) | first image you drop |
    | `idle2.png`, `idle3.png` | Blink / fidget frames, flashed every few seconds | — |
    | `thinking.png` | An agent is thinking or planning | idle + 💭 badge |
    | `working.png`, `working2.png` … | An agent is running tools | idle + 🔨 badge |
    | `background.png` | Subagents / background tasks still running | working |
    | `attention.png` | A session needs you (permission, question) | idle + ❗ badge |
    | `done.png` | A session finished | idle + ✓ badge |
    | `sleep.png`, `sleep2.png` … | Nothing is running: the pet naps (frames play slowly, like breathing) | idle + zzz |
    | `error.png` | Something failed | attention |
    | `grab.png`, `grab2.png` … | Being dragged: frame 1 while held still, the rest flail faster the faster you carry it. Draw it dangling from the **top centre** | attention |

    Numbered files (`working_1.png`, `working-2.png`, `working3.png`) are frames of one animation, played in order. Aliases work too: `typing`, `alert`, `happy`, `nap`…

    ## Image tips

    - **PNG with a transparent background**, square, the character centred with its feet near the bottom edge.
    - Keep the same canvas size and character position in every frame so it doesn't jump.
    - Pixel art: small sizes (32–128 px) look crisp; Den scales them without blurring.
    - Animated GIFs work as single frames; split them into numbered PNGs for animation.

    ## Optional `pet.json`

    ```json
    {
      "name": "Pixel",
      "fps": 4,
      "pixelArt": true,
      "tint": "#7C8CFF",
      "phrases": { "done": ["Woo!"], "attention": ["Psst!"] }
    }
    ```

    `tint` colours the app-icon background. `phrases` replace what the pet says for `done`, `attention`, `working`, `thinking`, `sleep`, `idle`, `grab` (picked up) and `drop` (put down).

    Your pets live in `~/Library/Application Support/Den/Pets/<name>/`: edit the files there and pick the pet again to reload.
    """
}

struct PetGuideView: View {
    @Environment(PetLibrary.self) private var library
    @State private var targeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Markdown(PetGuideWindow.markdown)
                    .markdownTheme(.gitHub.text { ForegroundColor(Color(white: 0.88)); BackgroundColor(.clear); FontSize(13) })
                    .textSelection(.enabled)
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .foregroundStyle(targeted ? Color.accentColor : .secondary)
                    .frame(height: 110)
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 26))
                            Text("Or drop images / a folder here").font(.callout)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                        loadURLs(providers) { PetController.shared.importDropped($0) }
                        return true
                    }
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 24)
        }
    }
}
