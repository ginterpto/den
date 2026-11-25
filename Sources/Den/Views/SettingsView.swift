import SwiftUI
import AppKit
import DenCore

struct SettingsView: View {
    @Environment(PetLibrary.self) private var library
    @AppStorage("terminalFontSize") private var fontSize = 13.0
    @AppStorage("terminalFontName") private var fontName = ""
    @AppStorage("notifyDone") private var notifyDone = true
    @AppStorage("notifyAttention") private var notifyAttention = true
    @AppStorage("petSounds") private var sounds = true
    @AppStorage("codexHooks") private var codexHooks = false
    @AppStorage("petSize") private var petSize = 96.0
    @AppStorage("petBubbles") private var bubbles = true
    @AppStorage("menuBarExtra") private var menuBarExtra = true
    @AppStorage(Theme.backgroundKey) private var backgroundHex = Theme.defaultBackgroundHex

    var body: some View {
        TabView {
            Form {
                Section("Appearance") {
                    LabeledContent("Background") {
                        HStack(spacing: 8) {
                            ForEach(Theme.backgroundPresets, id: \.hex) { preset in
                                Button { backgroundHex = preset.hex } label: {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(Color(hex: preset.hex))
                                        .frame(width: 22, height: 22)
                                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(
                                            backgroundHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                                                ? Color.accentColor : Color.white.opacity(0.2),
                                            lineWidth: backgroundHex.caseInsensitiveCompare(preset.hex) == .orderedSame ? 2 : 1))
                                }
                                .buttonStyle(.plain)
                                .help(preset.name)
                            }
                            ColorPicker("Custom", selection: Binding(
                                get: { Color(hex: backgroundHex) },
                                set: { backgroundHex = $0.hexString }
                            ), supportsOpacity: false)
                            .labelsHidden()
                            .help("Custom colour")
                        }
                    }
                    Text("Text stays light, so very pale colours will be hard to read.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Terminal") {
                    HStack {
                        Text("Font size")
                        Slider(value: $fontSize, in: 9...24, step: 1)
                        Text("\(Int(fontSize))").monospacedDigit().frame(width: 24)
                    }
                    TextField("Font (PostScript name, empty = auto)", text: $fontName)
                    Text("Tip: ⌘+ / ⌘− change the size of every terminal.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Notifications") {
                    Toggle("When a session finishes and you're not looking", isOn: $notifyDone)
                    Toggle("When a session needs you", isOn: $notifyAttention)
                    Toggle("Play sounds", isOn: $sounds)
                    Toggle("Menu bar status item", isOn: $menuBarExtra)
                }
                Section("Agents") {
                    Toggle("Rich Codex status via lifecycle hooks", isOn: $codexHooks)
                    Text("Claude always reports its status through hooks Den adds for its own sessions (your settings are untouched). Codex reports finished turns via notify; enabling hooks adds working/permission states, but Codex asks you to review the hooks once.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Pet") {
                    Picker("Pet", selection: Binding(get: { library.current?.id ?? "" }, set: { library.selectedId = $0 })) {
                        ForEach(library.packs) { p in Text(p.name + (p.builtin ? "" : "  (yours)")).tag(p.id) }
                    }
                    Picker("Size", selection: $petSize) {
                        Text("Small").tag(64.0); Text("Medium").tag(96.0); Text("Large").tag(128.0); Text("Huge").tag(168.0)
                    }
                    Toggle("Show pet", isOn: Binding(get: { PetController.shared.isVisible }, set: { $0 ? PetController.shared.show() : PetController.shared.hide() }))
                    Toggle("Speech bubbles", isOn: $bubbles)
                }
                Section("Your pets") {
                    ForEach(library.packs.filter { !$0.builtin }) { p in
                        HStack {
                            if let img = p.frames(for: .idle).first {
                                Image(nsImage: img).resizable().interpolation(p.pixelArt ? .none : .high).frame(width: 28, height: 28)
                            }
                            Text(p.name)
                            Spacer()
                            Button("Remove", role: .destructive) { library.delete(p) }
                        }
                    }
                    HStack {
                        Button("Add pet from images…") { addPet() }
                        Button("Pet guide") { PetGuideWindow.show() }
                        Button("Open pets folder") { NSWorkspace.shared.open(AppPaths.userPets) }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Pet", systemImage: "pawprint") }
        }
        .frame(width: 520, height: 440)
        .onChange(of: fontSize) { SessionStore.shared.applyFontSize() }
        .onChange(of: fontName) { SessionStore.shared.applyFontSize() }
        .onChange(of: backgroundHex) { SessionStore.shared.applyBackground() }
    }

    private func addPet() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.message = "Choose a pet folder or its images (idle.png, working.png, …)"
        if p.runModal() == .OK {
            PetController.shared.importDropped(p.urls)
        }
    }
}

extension SessionStore {
    func applyFontSize() {
        let size = UserDefaults.standard.double(forKey: "terminalFontSize")
        for s in sessions {
            s.terminal?.setFontSize(size > 0 ? size : 13)
            s.shell?.setFontSize(size > 0 ? size : 13)
        }
    }

    func applyBackground() {
        let bg = Theme.terminalBackground
        for s in sessions {
            s.terminal?.nativeBackgroundColor = bg
            s.shell?.nativeBackgroundColor = bg
        }
    }

    func bumpFontSize(_ delta: Double) {
        let cur = UserDefaults.standard.double(forKey: "terminalFontSize")
        let next = delta == 0 ? 13 : min(28, max(8, (cur > 0 ? cur : 13) + delta))
        UserDefaults.standard.set(next, forKey: "terminalFontSize")
        applyFontSize()
    }
}
