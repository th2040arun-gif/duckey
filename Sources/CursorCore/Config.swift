import Foundation

/// Where CursorForge keeps its state, shared by the CLI and the helper.
public enum AppPaths {
    public static let label = "local.cursorforge.helper"
    /// Posted by the CLI so a running helper reloads the active theme.
    public static let reapplyNotification = Notification.Name("local.cursorforge.reapply")

    public static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CursorForge", isDirectory: true)
    }
    public static var configFile: URL { support.appendingPathComponent("config.json") }
    /// Applied themes are copied here. Library/Application Support isn't a
    /// privacy-protected folder (unlike Documents, Desktop or Downloads), so the
    /// background helper can read it without a permission prompt.
    public static var themesDir: URL { support.appendingPathComponent("Themes", isDirectory: true) }
    public static var binDir: URL { support.appendingPathComponent("bin", isDirectory: true) }
    public static var helperBinary: URL { binDir.appendingPathComponent("cursorforge-helper") }
    public static var launchAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    public static var logFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CursorForge.log")
    }
}

public struct Config: Codable {
    /// Absolute path of the theme folder to keep applied, or nil for system cursors.
    public var activeTheme: String?

    public init(activeTheme: String? = nil) { self.activeTheme = activeTheme }

    public static func load() -> Config {
        guard let data = try? Data(contentsOf: AppPaths.configFile),
              let config = try? JSONDecoder().decode(Config.self, from: data) else { return Config() }
        return config
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: AppPaths.configFile, options: .atomic)
    }
}
