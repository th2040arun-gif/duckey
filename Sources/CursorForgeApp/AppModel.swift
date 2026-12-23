import UniformTypeIdentifiers
import AppKit
import CursorCore
import Foundation

/// One row in the theme list.
struct ThemeItem: Identifiable, Hashable {
    let url: URL
    let theme: LoadedTheme?
    let error: String?

    var id: String { url.path }
    var name: String { theme?.name ?? url.deletingPathExtension().lastPathComponent }
    var author: String? { theme?.manifest.author }

    static func == (a: ThemeItem, b: ThemeItem) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@MainActor
final class AppModel: ObservableObject {
    /// One model for the whole app, so the Dock menu acts on the same state as the windows.
    static let shared = AppModel()

    @Published private(set) var themes: [ThemeItem] = []
    @Published private(set) var activeURL: URL?
    @Published private(set) var helperRunning = false
    @Published var selection: ThemeItem.ID?
    @Published var alert: AppAlert?
    /// The theme waiting for "Delete?" confirmation.
    @Published var pendingDelete: ThemeItem?
    @Published private(set) var busy = false

    struct AppAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// The helper binary shipped inside CursorForge.app/Contents/Helpers.
    private var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cursorforge-helper")
    }

    /// Themes that ship inside the app (the built-in Duckey theme).
    private var bundledThemesFolder: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Themes", isDirectory: true)
    }

    init() {
        let defaults = UserDefaults.standard
        // Add (or refresh) the built-in Duckey theme, unless the user deleted it.
        let deleted = Set(defaults.stringArray(forKey: Pref.deletedBundledThemes) ?? [])
        ThemeLibrary.installBundled(from: bundledThemesFolder, skip: deleted)
        reload()

        // Very first launch with nothing applied yet: start with the Duckey cursor.
        if !defaults.bool(forKey: Pref.didFirstLaunch) {
            defaults.set(true, forKey: Pref.didFirstLaunch)
            if activeURL == nil, let duckey = themes.first(where: { $0.url.lastPathComponent == "Duckey.cursortheme" }) {
                apply(duckey)
            }
        }
        selection = themes.first(where: { isActive($0) })?.id ?? themes.first?.id
        // After an app update, refresh the helper copy so it runs the new code.
        if helperRunning, HelperManager.needsUpdate(from: bundledHelper) {
            try? HelperManager.install(binary: bundledHelper)
        }
    }

    func reload() {
        themes = ThemeLibrary.installedURLs().map { url in
            do { return ThemeItem(url: url, theme: try LoadedTheme.load(from: url), error: nil) }
            catch { return ThemeItem(url: url, theme: nil, error: "\(error)") }
        }
        activeURL = CursorController.activeThemeURL?.standardizedFileURL
        helperRunning = HelperManager.isRunning
        if let selection, !themes.contains(where: { $0.id == selection }) { self.selection = themes.first?.id }
    }

    var selectedItem: ThemeItem? { themes.first { $0.id == selection } }

    func isActive(_ item: ThemeItem) -> Bool { item.url.standardizedFileURL == activeURL }

    var activeItem: ThemeItem? { themes.first { isActive($0) } }

    // MARK: Actions

    func apply(_ item: ThemeItem) {
        perform("Couldn't apply “\(item.name)”") {
            _ = try CursorController.activate(item.url)
        }
    }

    func reset() {
        perform("Couldn't reset the cursors") {
            if try !CursorController.deactivate() {
                self.alert = AppAlert(
                    title: "Cursors mostly restored",
                    message: "The arrow and text cursor will return to normal at your next login.")
            }
        }
    }

    func setHelper(_ on: Bool) {
        perform(on ? "Couldn't start the helper" : "Couldn't stop the helper") {
            if on { try HelperManager.install(binary: self.bundledHelper) }
            else { try HelperManager.uninstall() }
        }
    }

    func addTheme() {
        let panel = NSOpenPanel()
        panel.title = "Add Cursor Theme"
        panel.message = "Choose a Duckey theme, a Windows cursor pack folder or .zip, or single .cur / .ani cursor files."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip] + ["cur", "ani"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK else { return }
        var added: URL?
        perform("Couldn't add the theme") {
            // Loose cursor files chosen together become one theme (e.g. a cursor and its pointer).
            let looseFiles = panel.urls.filter(WindowsImport.isCursorFile)
            for url in panel.urls where !WindowsImport.isCursorFile(url) { added = try ThemeLibrary.install(from: url) }
            if !looseFiles.isEmpty { added = try ThemeLibrary.install(cursorFiles: looseFiles) }
        }
        if let added { selection = added.path }
    }

    /// Moves a theme to the Trash (recoverable). If it's applied, the standard
    /// macOS cursors are restored first.
    func remove(_ item: ThemeItem) {
        let wasActive = isActive(item)
        let index = themes.firstIndex(of: item)
        perform("Couldn't delete “\(item.name)”") {
            if wasActive { try CursorController.deactivate() }
            try ThemeLibrary.remove(item.url)
        }
        // A deleted built-in theme shouldn't come back at the next launch.
        let folder = item.url.lastPathComponent
        if FileManager.default.fileExists(atPath: bundledThemesFolder.appendingPathComponent(folder).path) {
            var deleted = UserDefaults.standard.stringArray(forKey: Pref.deletedBundledThemes) ?? []
            if !deleted.contains(folder) { deleted.append(folder) }
            UserDefaults.standard.set(deleted, forKey: Pref.deletedBundledThemes)
        }
        // Select the neighbouring theme so the window isn't left empty.
        if let index, !themes.isEmpty { selection = themes[min(index, themes.count - 1)].id }
    }

    func revealThemesFolder() {
        try? FileManager.default.createDirectory(at: AppPaths.themesDir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.themesDir])
    }

    private func perform(_ failureTitle: String, _ work: () throws -> Void) {
        busy = true
        defer { busy = false; reload() }
        do { try work() }
        catch { alert = AppAlert(title: failureTitle, message: "\(error)") }
    }
}
