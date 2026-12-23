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

    /// Adds a theme to the library and returns the installed copy. Accepts:
    ///  - a Duckey theme folder (with theme.json),
    ///  - a Windows cursor pack folder (.ani/.cur files), converted automatically,
    ///  - a .zip of either (also when the zip holds a single folder),
    ///  - a single .cur / .ani file (see `install(cursorFiles:)`).
    @discardableResult
    public static func install(from source: URL) throws -> URL {
        if WindowsImport.isCursorFile(source) { return try install(cursorFiles: [source]) }
        let fm = FileManager.default
        var scratch: URL?
        defer { if let scratch { try? fm.removeItem(at: scratch) } }

        var folder = source
        if source.pathExtension.lowercased() == "zip" {
            let unzipped = fm.temporaryDirectory.appendingPathComponent("duckey-import-\(UUID().uuidString)")
            scratch = unzipped
            try fm.createDirectory(at: unzipped, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", source.path, unzipped.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw CursorError.invalidTheme("couldn't unzip \(source.lastPathComponent)") }
            folder = unzipped
        }
        folder = themeOrPackFolder(in: folder) ?? folder

        let hasManifest = fm.fileExists(atPath: folder.appendingPathComponent("theme.json").path)
        let baseName = (source.pathExtension.lowercased() == "zip"
                        ? source.deletingPathExtension().lastPathComponent
                        : folder.lastPathComponent)
        if !hasManifest {
            guard WindowsImport.looksLikePack(folder) else {
                throw CursorError.invalidTheme("\(source.lastPathComponent) isn't a Duckey theme (no theme.json) and has no Windows cursor files (.ani or .cur)")
            }
            let converted = fm.temporaryDirectory
                .appendingPathComponent("duckey-convert-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent(baseName.hasSuffix(".cursortheme") ? baseName : baseName + ".cursortheme")
            if scratch == nil { scratch = converted.deletingLastPathComponent() }
            try WindowsImport.convert(pack: folder, to: converted)
            defer { try? fm.removeItem(at: converted.deletingLastPathComponent()) }
            return try copyIntoLibrary(converted)
        }
        return try copyIntoLibrary(folder)
    }

    /// Makes one theme from loose .cur / .ani files, such as single cursors downloaded
    /// from sites like Sweezy Cursors ("Name--cursor--Site.cur" plus "Name--pointer--Site.cur").
    /// Each file's role comes from its name; a lone file becomes the arrow.
    @discardableResult
    public static func install(cursorFiles files: [URL]) throws -> URL {
        let files = files.filter(WindowsImport.isCursorFile)
        guard !files.isEmpty else { throw CursorError.invalidTheme("no .cur or .ani files were given") }
        let fm = FileManager.default
        let info = WindowsImport.looseFilesInfo(files)
        let scratch = fm.temporaryDirectory.appendingPathComponent("duckey-files-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        let pack = scratch.appendingPathComponent("pack", isDirectory: true)
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        for file in files {
            try fm.copyItem(at: file, to: pack.appendingPathComponent(file.lastPathComponent))
        }
        let converted = scratch.appendingPathComponent(safeFolderName(info.name) + ".cursortheme", isDirectory: true)
        try WindowsImport.convert(pack: pack, to: converted, name: info.name, author: info.author)
        return try copyIntoLibrary(converted)
    }

    private static func safeFolderName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Cursor" : cleaned
    }

    /// The folder itself if it holds a theme or cursor files, else its only subfolder that does.
    private static func themeOrPackFolder(in folder: URL) -> URL? {
        let fm = FileManager.default
        func usable(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appendingPathComponent("theme.json").path) || WindowsImport.looksLikePack(url)
        }
        if usable(folder) { return folder }
        let subfolders = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.lastPathComponent != "__MACOSX" }
        let candidates = subfolders.filter(usable)
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func copyIntoLibrary(_ source: URL) throws -> URL {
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

    /// Copies themes that ship inside the app (Contents/Resources/Themes) into the
    /// library: new ones, and ones whose bundled `version` is newer than the copy
    /// installed. A theme the user deleted stays deleted (`skip`).
    /// Returns the URLs of themes that were added or refreshed.
    @discardableResult
    public static func installBundled(from folder: URL, skip: Set<String> = []) -> [URL] {
        let fm = FileManager.default
        let bundled = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "cursortheme" }
        var changed: [URL] = []
        for source in bundled where !skip.contains(source.lastPathComponent) {
            guard let new = try? LoadedTheme.load(from: source) else { continue }
            let dest = AppPaths.themesDir.appendingPathComponent(source.lastPathComponent, isDirectory: true)
            if let existing = try? LoadedTheme.load(from: dest),
               (existing.manifest.version ?? 0) >= (new.manifest.version ?? 0) { continue }
            if let url = try? copyIntoLibrary(source) { changed.append(url) }
        }
        return changed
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
        // Reset before telling the helper, so it never looks at the cursor slots
        // while they still hold the theme's art.
        defer { notifyHelper() }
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
