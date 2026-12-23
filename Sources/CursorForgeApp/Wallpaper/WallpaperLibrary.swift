import AppKit
import Foundation
import UniformTypeIdentifiers

/// The wallpaper library, playlists and display choices, saved to
/// ~/Library/Application Support/CursorForge/Wallpapers/wallpapers.json.
/// Every change is saved and handed to the `WallpaperEngine`.
@MainActor
final class WallpaperLibrary: ObservableObject {
    static let shared = WallpaperLibrary()

    @Published private(set) var state = WallpaperState()
    @Published private(set) var importing = 0
    @Published var alert: AppModel.AppAlert?

    private init() {
        if let data = try? Data(contentsOf: WallpaperPaths.stateFile),
           let saved = try? JSONDecoder().decode(WallpaperState.self, from: data) {
            state = saved
        }
        // Drop entries whose files went missing.
        state.wallpapers.removeAll { !FileManager.default.fileExists(atPath: $0.videoURL.path) }
    }

    /// Called at launch: resumes wallpapers that were playing.
    func start() { WallpaperEngine.shared.apply(state) }

    var wallpapers: [Wallpaper] { state.wallpapers }
    var playlists: [WallpaperPlaylist] { state.playlists }
    var running: Bool { state.running }
    var hasAnythingToPlay: Bool { state.allDisplays != nil || (state.perDisplay && !state.displays.isEmpty) }

    func wallpaper(_ id: UUID) -> Wallpaper? { state.wallpapers.first { $0.id == id } }
    func playlist(_ id: UUID) -> WallpaperPlaylist? { state.playlists.first { $0.id == id } }

    func title(of source: WallpaperSource?) -> String {
        switch source {
        case .wallpaper(let id)?: wallpaper(id)?.name ?? "Missing"
        case .playlist(let id)?: playlist(id).map { "\($0.name) (playlist)" } ?? "Missing"
        case nil: "Nothing"
        }
    }

    // MARK: Saving

    private func change(_ edit: (inout WallpaperState) -> Void) {
        edit(&state)
        save()
        WallpaperEngine.shared.apply(state)
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: WallpaperPaths.dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: WallpaperPaths.stateFile, options: .atomic)
        } catch {
            alert = .init(title: "Couldn't save wallpapers", message: error.localizedDescription)
        }
    }

    // MARK: Importing

    func chooseAndImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Wallpaper"
        panel.message = "Choose videos (MP4, MOV, M4V) or GIFs to use as live wallpapers."
        panel.prompt = "Import"
        panel.allowedContentTypes = WallpaperImporter.allowedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    /// Imports files; returns the imported wallpapers' ids through `done`.
    func importFiles(_ urls: [URL], done: (([UUID]) -> Void)? = nil) {
        let files = urls.filter(WallpaperImporter.isSupported)
        let skipped = urls.count - files.count
        guard !files.isEmpty else {
            if skipped > 0 { alert = .init(title: "Nothing to import", message: "Duckey plays MP4, MOV, M4V and GIF files.") }
            return
        }
        importing += files.count
        Task {
            var added: [UUID] = []
            var failures: [String] = []
            for url in files {
                do {
                    let wallpaper = try await WallpaperImporter.importFile(url)
                    change { $0.wallpapers.append(wallpaper) }
                    added.append(wallpaper.id)
                } catch {
                    failures.append("• \(url.lastPathComponent): \(error.localizedDescription)")
                }
                importing -= 1
            }
            if !failures.isEmpty || skipped > 0 {
                let extra = skipped > 0 ? "\n• \(skipped) file(s) weren't videos or GIFs." : ""
                alert = .init(title: "Couldn't import \(failures.count + skipped) file(s)",
                              message: failures.joined(separator: "\n") + extra)
            }
            done?(added)
        }
    }

    // MARK: Editing wallpapers

    func update(_ wallpaper: Wallpaper) {
        change { s in
            if let i = s.wallpapers.firstIndex(where: { $0.id == wallpaper.id }) { s.wallpapers[i] = wallpaper }
        }
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var w = wallpaper(id) else { return }
        w.name = trimmed
        update(w)
    }

    func rotate(_ id: UUID, by turns: Int) {
        guard var w = wallpaper(id) else { return }
        w.quarterTurns = ((w.quarterTurns + turns) % 4 + 4) % 4
        update(w)
    }

    /// Moves the wallpaper's folder to the Trash and removes it from playlists and displays.
    func remove(_ id: UUID) {
        guard let w = wallpaper(id) else { return }
        if LockScreen.shared.converting == id { LockScreen.shared.cancel() }
        if LockScreen.shared.current == id { LockScreen.shared.turnOff() }
        try? FileManager.default.trashItem(at: w.folder, resultingItemURL: nil)
        change { s in
            s.wallpapers.removeAll { $0.id == id }
            for i in s.playlists.indices { s.playlists[i].items.removeAll { $0 == id } }
            if s.allDisplays == .wallpaper(id) { s.allDisplays = nil }
            s.displays = s.displays.filter { $0.value != .wallpaper(id) }
            if !self.hasSomething(s) { s.running = false }
        }
    }

    private func hasSomething(_ s: WallpaperState) -> Bool {
        s.allDisplays != nil || (s.perDisplay && !s.displays.isEmpty)
    }

    // MARK: Playlists

    @discardableResult
    func createPlaylist(name: String = "Untitled Playlist", items: [UUID] = []) -> UUID {
        let playlist = WallpaperPlaylist(name: name, items: items)
        change { $0.playlists.append(playlist) }
        return playlist.id
    }

    func updatePlaylist(_ playlist: WallpaperPlaylist) {
        change { s in
            if let i = s.playlists.firstIndex(where: { $0.id == playlist.id }) { s.playlists[i] = playlist }
        }
    }

    func removePlaylist(_ id: UUID) {
        change { s in
            s.playlists.removeAll { $0.id == id }
            if s.allDisplays == .playlist(id) { s.allDisplays = nil }
            s.displays = s.displays.filter { $0.value != .playlist(id) }
            if !self.hasSomething(s) { s.running = false }
        }
    }

    // MARK: Displays and playback

    /// Shows `source` on every display (`display == nil`) or on one display, and starts playback.
    func show(_ source: WallpaperSource, on display: String? = nil) {
        change { s in
            if let display {
                s.perDisplay = true
                s.displays[display] = source
            } else {
                s.allDisplays = source
                s.displays = [:]
            }
            s.running = true
        }
    }

    /// The display's own choice (nil = same as all displays).
    func setSource(_ source: WallpaperSource?, forDisplay display: String) {
        change { s in s.displays[display] = source }
    }

    func setAllDisplays(_ source: WallpaperSource?) {
        change { s in
            s.allDisplays = source
            if !self.hasSomething(s) { s.running = false }
        }
    }

    func setPerDisplay(_ on: Bool) { change { $0.perDisplay = on } }

    func setRunning(_ on: Bool) {
        change { $0.running = on && self.hasSomething($0) }
    }

    func toggleRunning() { setRunning(!state.running) }

    /// Re-applies after an option changed (pausing, still pictures).
    func optionsChanged() { WallpaperEngine.shared.apply(state) }

    func revealFolder() {
        try? FileManager.default.createDirectory(at: WallpaperPaths.dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([WallpaperPaths.dir])
    }
}
