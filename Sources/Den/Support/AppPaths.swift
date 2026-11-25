import Foundation
import DenCore

enum AppPaths {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Den", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static let events: URL = dir("events")
    static let userPets: URL = dir("Pets")
    static let stateFile = support.appendingPathComponent("state.json")
    static let claudeSettings = support.appendingPathComponent("claude-hooks.json")

    private static func dir(_ name: String) -> URL {
        let u = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// `den-hook` sits next to the app executable (in the .app and in `swift build` output).
    static var hookPath: String {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("den-hook").path
    }

    /// Rewritten at every launch so the hook path follows the app if it moves.
    static func writeClaudeSettings() {
        try? LaunchSpec.claudeSettingsJSON(hookPath: hookPath).write(to: claudeSettings, atomically: true, encoding: .utf8)
    }

    static var builtinPets: URL? {
        Bundle.module.url(forResource: "Pets", withExtension: nil)
    }
}

extension String {
    /// `/Users/me/x` → `~/x`
    var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
    var lastPathComponent: String { (self as NSString).lastPathComponent }
}
