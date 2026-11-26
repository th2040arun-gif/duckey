import Foundation

/// The user's installed themes: folders inside `~/Library/Application Support/CursorForge/Themes`.
public enum ThemeLibrary {
    public static func installedURLs() -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: AppPaths.themesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { fm.fileExists(atPath: $0.appendingPathComponent("theme.json").path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Validates a theme folder, then copies it into the library (replacing a
    /// theme with the same folder name). Returns the installed copy.
    @discardableResult
    public static func install(from source: URL) throws -> URL {
        _ = try LoadedTheme.load(from: source)
        let fm = FileManager.default
        var name = source.lastPathComponent
        if !name.hasSuffix(".cursortheme") { name += ".cursortheme" }
        let dest = AppPaths.themesDir.appendingPathComponent(name, isDirectory: true)
        if source.standardizedFileURL == dest.standardizedFileURL { return dest }
        try fm.createDirectory(at: AppPaths.themesDir, withIntermediateDirectories: true)
        let staging = AppPaths.themesDir.appendingPathComponent(".incoming-\(UUID().uuidString)")
        try fm.copyItem(at: source, to: staging)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: staging, to: dest)
        return dest
    }

    /// Moves an installed theme to the Trash.
    public static func remove(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

/// High-level actions shared by the app and the command-line tool.
public enum CursorController {
    /// Applies an installed theme and makes it the one the helper keeps applied.
    public static func activate(_ url: URL) throws -> LoadedTheme {
        let theme = try LoadedTheme.load(from: url)
        try CursorEngine.applySavingDefaults(theme)
        try Config(activeTheme: url.path).save()
        notifyHelper()
        return theme
    }

    /// Goes back to the standard cursors. Returns false if the built-in
    /// cursors couldn't be fully restored (see `CursorEngine.reset`).
    @discardableResult
    public static func deactivate() throws -> Bool {
        let extra = Config.load().activeTheme
            .flatMap { try? LoadedTheme.load(from: URL(fileURLWithPath: $0)) }?.allNames ?? []
        try Config(activeTheme: nil).save()
        notifyHelper()
        return try CursorEngine.reset(alsoRemoving: extra)
    }

    public static var activeThemeURL: URL? {
        Config.load().activeTheme.map { URL(fileURLWithPath: $0) }
    }

    static func notifyHelper() {
        DistributedNotificationCenter.default().postNotificationName(
            AppPaths.reapplyNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }
}

/// Installs the background helper as a per-user LaunchAgent.
public enum HelperManager {
    private static var domain: String { "gui/\(getuid())" }

    public static var isRunning: Bool {
        run("/bin/launchctl", ["print", "\(domain)/\(AppPaths.label)"]).status == 0
    }

    /// Copies `binary` to CursorForge's support folder (so the helper keeps
    /// working if the app or build folder moves) and starts it now and at login.
    public static func install(binary: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: binary.path) else {
            throw CursorError.invalidTheme("helper not found at \(binary.path)")
        }
        try fm.createDirectory(at: AppPaths.binDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: AppPaths.helperBinary.path) { try fm.removeItem(at: AppPaths.helperBinary) }
        try fm.copyItem(at: binary, to: AppPaths.helperBinary)

        let plist: [String: Any] = [
            "Label": AppPaths.label,
            "ProgramArguments": [AppPaths.helperBinary.path],
            "RunAtLoad": true,
            "KeepAlive": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "StandardOutPath": AppPaths.logFile.path,
            "StandardErrorPath": AppPaths.logFile.path,
        ]
        try fm.createDirectory(at: AppPaths.launchAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: AppPaths.launchAgent, options: .atomic)

        if isRunning { run("/bin/launchctl", ["bootout", "\(domain)/\(AppPaths.label)"]) }
        let result = run("/bin/launchctl", ["bootstrap", domain, AppPaths.launchAgent.path])
        guard result.status == 0 else {
            throw CursorError.invalidTheme("launchctl couldn't start the helper: \(result.output)")
        }
    }

    public static func uninstall() throws {
        if isRunning { run("/bin/launchctl", ["bootout", "\(domain)/\(AppPaths.label)"]) }
        let fm = FileManager.default
        for url in [AppPaths.launchAgent, AppPaths.helperBinary] where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    /// True when the installed helper copy differs from `binary` (e.g. after an app update).
    public static func needsUpdate(from binary: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: AppPaths.helperBinary.path) else { return false }
        return !fm.contentsEqual(atPath: binary.path, andPath: AppPaths.helperBinary.path)
    }

    @discardableResult
    static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
