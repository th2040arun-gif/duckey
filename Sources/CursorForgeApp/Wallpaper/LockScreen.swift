import AppKit
import AVFoundation

/// Puts one wallpaper on the lock screen, as an extra aerial in System Settings → Wallpaper.
///
/// macOS has no public way to do this. Duckey writes its own copy of Apple's aerial
/// catalog with one more entry and points macOS at the copy (`AerialManifestLocalPathOverride`).
/// Apple's catalog, videos and the user's wallpaper choice are never changed, and
/// turning it off removes everything again. While it's on, macOS doesn't fetch newer catalogs.
@MainActor
final class LockScreen: ObservableObject {
    static let shared = LockScreen()

    enum LockError: LocalizedError {
        case unsupported, otherApp
        var errorDescription: String? {
            switch self {
            case .unsupported: "Animated lock screens need macOS 27, and its aerial wallpapers weren't found on this Mac."
            case .otherApp: "Another app is already adding its own videos to the lock screen. Turn that off first."
            }
        }
    }

    /// The wallpaper on the lock screen, if any.
    @Published private(set) var current: UUID?
    /// The wallpaper being converted, and how far along it is (0...1).
    @Published private(set) var converting: UUID?
    @Published private(set) var progress = 0.0
    private var task: Task<Void, Never>?

    static var isSupported: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    private init() {
        current = UserDefaults.standard.string(forKey: Pref.lockScreenWallpaper).flatMap(UUID.init)
    }

    // MARK: Actions

    func use(_ wallpaper: Wallpaper) {
        guard converting == nil else { return }
        converting = wallpaper.id
        progress = 0
        task = Task {
            do {
                try await install(wallpaper)
            } catch is CancellationError {
            } catch {
                WallpaperLibrary.shared.alert = .init(title: "Couldn't set the lock screen", message: error.localizedDescription)
            }
            converting = nil
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    func turnOff() {
        cancel()
        do {
            try LockScreenCatalog.remove()
            setCurrent(nil)
        } catch {
            WallpaperLibrary.shared.alert = .init(title: "Couldn't turn off the lock screen video", message: error.localizedDescription)
        }
    }

    /// At launch: brings the catalog up to date after a macOS update.
    func start() {
        guard let current, let wallpaper = WallpaperLibrary.shared.wallpaper(current) else { return }
        try? LockScreenCatalog.refresh(name: wallpaper.name)
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    private func install(_ wallpaper: Wallpaper) async throws {
        guard Self.isSupported else { throw LockError.unsupported }
        try LockScreenCatalog.check()
        let fm = FileManager.default
        let work = WallpaperPaths.dir.appendingPathComponent("LockScreen-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let video = work.appendingPathComponent("video.mov"), thumbnail = work.appendingPathComponent("thumbnail.png")
        let report: @Sendable (Double) -> Void = { value in Task { @MainActor in LockScreen.shared.progress = value } }
        try await Task.detached(priority: .userInitiated) {
            try await LockScreenVideo.convert(wallpaper, to: video, progress: report)
            try await LockScreenCatalog.makeThumbnail(of: video, to: thumbnail)
        }.valueCancelling()
        try Task.checkCancellation()
        try LockScreenCatalog.install(video: video, thumbnail: thumbnail, name: wallpaper.name)
        setCurrent(wallpaper.id)
    }

    private func setCurrent(_ id: UUID?) {
        current = id
        UserDefaults.standard.set(id?.uuidString, forKey: Pref.lockScreenWallpaper)
        WallpaperEngine.shared.updateStills()
    }
}

private extension Task where Failure == Error {
    /// Waits for a detached task, passing on cancellation.
    func valueCancelling() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}

/// The files and settings behind `LockScreen`.
enum LockScreenCatalog {
    // Fixed, so changing the video keeps it selected in System Settings.
    static let assetID = "D0C4E700-0A17-4C6B-9E52-7B1F3A5D9C01"
    static let categoryID = "D0C4E700-0A17-4C6B-9E52-7B1F3A5D9C02"
    static let subcategoryID = "D0C4E700-0A17-4C6B-9E52-7B1F3A5D9C03"
    private static let pathKey = "AerialManifestLocalPathOverride", forceKey = "AerialManifestForceLocal"

    /// Tests point these elsewhere.
    nonisolated(unsafe) static var aerials = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials", isDirectory: true)
    nonisolated(unsafe) static var domain = "com.apple.wallpaper.aerial"
    nonisolated(unsafe) static var restartsMacOS = true

    private static let builtIn = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json")
    static var catalog: URL { aerials.appendingPathComponent("duckey/entries.json") }
    static var video: URL { aerials.appendingPathComponent("videos/\(assetID).mov") }
    static var thumbnail: URL { aerials.appendingPathComponent("thumbnails/\(assetID).png") }

    static func check() throws {
        if let path = setting(pathKey) as? String, path != catalog.path { throw LockScreen.LockError.otherApp }
        guard newestApple() != nil else { throw LockScreen.LockError.unsupported }
    }

    static func install(video newVideo: URL, thumbnail newThumbnail: URL, name: String) throws {
        try check()
        // The marks macOS leaves on aerials it has finished downloading; without them it would try to download this one.
        for (key, value) in [("SourceURL", video.absoluteString), ("LastETag", "\"duckey\"")] {
            _ = Array(value.utf8).withUnsafeBytes { setxattr(newVideo.path, key, $0.baseAddress, $0.count, 0, 0) }
        }
        try put(newVideo, at: video)
        try put(newThumbnail, at: thumbnail)
        try write(makeCatalog(name: name))
        set(pathKey, catalog.path)
        set(forceKey, true)
        restartWallpaperServices()
    }

    /// Rebuilds the catalog if Apple's has changed since. Does nothing if another app took over the setting.
    static func refresh(name: String) throws {
        guard setting(pathKey) as? String == catalog.path, FileManager.default.fileExists(atPath: video.path) else { return }
        let fresh = try makeCatalog(name: name)
        guard fresh != (try? Data(contentsOf: catalog)) else { return }
        try write(fresh)
        restartWallpaperServices()
    }

    static func remove() throws {
        // Settings first, so macOS never points at a missing catalog.
        if setting(pathKey) as? String == catalog.path {
            set(pathKey, nil)
            set(forceKey, nil)
        }
        let fm = FileManager.default
        for file in [catalog.deletingLastPathComponent(), video, thumbnail] where fm.fileExists(atPath: file.path) {
            try fm.removeItem(at: file)
        }
        restartWallpaperServices()
    }

    // MARK: Catalog

    /// Apple's catalog: the downloaded one, or the one built into macOS if that's newer (as macOS chooses).
    private static func newestApple() -> [String: Any]? {
        let found = [aerials.appendingPathComponent("manifest/entries.json"), builtIn].compactMap { url -> [String: Any]? in
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["assets"] is [[String: Any]], json["categories"] is [[String: Any]] else { return nil }
            return json
        }
        return found.max { ($0["version"] as? Int ?? 0) < ($1["version"] as? Int ?? 0) }
    }

    static func makeCatalog(name: String) throws -> Data {
        guard var json = newestApple(), var assets = json["assets"] as? [[String: Any]],
              var categories = json["categories"] as? [[String: Any]] else { throw LockScreen.LockError.unsupported }
        let picture = thumbnail.absoluteString
        assets.append([
            "id": assetID, "accessibilityLabel": name, "localizedNameKey": name, "shotID": "DUCKEY_LOCK_SCREEN",
            "categories": [categoryID], "subcategories": [subcategoryID], "preferredOrder": 0,
            "includeInShuffle": false, "showInTopLevel": true, "pointsOfInterest": [String: String](),
            "previewImage": picture, "url-4K-SDR-240FPS": video.absoluteString,
        ])
        let shared: [String: Any] = [
            "localizedNameKey": "Duckey", "localizedDescriptionKey": "Your lock screen video from Duckey.",
            "previewImage": picture, "representativeAssetID": assetID,
        ]
        let subcategory = shared.merging(["id": subcategoryID, "preferredOrder": 0]) { $1 }
        categories.append(shared.merging(["id": categoryID, "preferredOrder": 1000, "subcategories": [subcategory]]) { $1 })
        json["assets"] = assets
        json["categories"] = categories
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    private static func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: catalog, options: .atomic)
    }

    private static func put(_ new: URL, at place: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard rename(new.path, place.path) != 0 else { return } // replaces an older one in one step
        if fm.fileExists(atPath: place.path) { try fm.removeItem(at: place) }
        try fm.moveItem(at: new, to: place)
    }

    static func makeThumbnail(of video: URL, to url: URL) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.maximumSize = CGSize(width: 640, height: 640)
        let image = try generator.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: Settings and services

    private static func setting(_ key: String) -> Any? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    private static func set(_ key: String, _ value: Any?) {
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList?, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    /// macOS starts both again by itself and reads the catalog anew.
    private static func restartWallpaperServices() {
        guard restartsMacOS else { return }
        let killall = Process()
        killall.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killall.arguments = ["WallpaperAgent", "WallpaperAerialsExtension"]
        killall.standardError = FileHandle.nullDevice
        try? killall.run()
        killall.waitUntilExit()
    }
}
