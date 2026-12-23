import AppKit
import CursorCore
import ServiceManagement
import SwiftUI

/// User-adjustable options for the menu bar item and app behaviour.
/// Stored in UserDefaults through `@AppStorage`, keyed by these names.
enum Pref {
    static let showInMenuBar = "showInMenuBar"
    static let menuBarIcon = "menuBarIcon"
    static let showNameInMenuBar = "showNameInMenuBar"
    static let hideDockIcon = "hideDockIcon"
    static let menuShowsThemes = "menuShowsThemes"
    static let menuShowsHelper = "menuShowsHelper"
    static let menuShowsTurnOff = "menuShowsTurnOff"
    static let menuShowsPreview = "menuShowsPreview"
    static let palette = "appPalette"
    static let askEnabled = "askEnabled"
    static let askShortcut = "askShortcut"
    static let askModel = "askModel"
    static let didFirstLaunch = "didFirstLaunch"
    static let deletedBundledThemes = "deletedBundledThemes"
    static let updateInstallError = "updateInstallError"
    static let autoUpdateCheck = "autoUpdateCheck"
    static let lastUpdateCheck = "lastUpdateCheck"
    static let menuShowsWallpaper = "menuShowsWallpaper"
    static let wallpaperPauseOnBattery = "wallpaperPauseOnBattery"
    static let wallpaperPauseWhenCovered = "wallpaperPauseWhenCovered"
    static let wallpaperMatchStill = "wallpaperMatchStill"
    static let lockScreenWallpaper = "lockScreenWallpaper"
}

/// Rebuilds a view tree when the colour palette changes, or when the macOS
/// accent colour changes (for "Match macOS"), since colours are read when views are drawn.
struct PaletteScope<Content: View>: View {
    @AppStorage(Pref.palette) private var palette = Palette.system.rawValue
    @State private var accentChanges = 0
    @ViewBuilder var content: Content

    var body: some View {
        content
            .id("\(palette)-\(accentChanges)")
            .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
                accentChanges += 1
            }
    }
}

enum MenuBarIcon: String, CaseIterable, Identifiable {
    case themeArrow, forge, cursor, sparkles
    var id: String { rawValue }

    var title: String {
        switch self {
        case .themeArrow: "Active theme's arrow"
        case .forge: "Duckey badge"
        case .cursor: "Plain cursor"
        case .sparkles: "Sparkle cursor"
        }
    }

    var symbol: String {
        switch self {
        case .themeArrow, .cursor: "cursorarrow"
        case .forge: "cursorarrow.square.fill"
        case .sparkles: "cursorarrow.rays"
        }
    }
}

/// Applies the Dock-icon preference.
enum DockIcon {
    static func apply(hidden: Bool) {
        // .accessory = menu bar app with no Dock icon; .regular = normal app.
        NSApp.setActivationPolicy(hidden ? .accessory : .regular)
        if !hidden { NSApp.activate(ignoringOtherApps: true) }
    }
}

/// "Open at login" for the app itself (so the menu bar item is always there).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

extension LoadedTheme {
    /// The arrow's first frame as a small menu-bar-sized image.
    func menuBarImage(height: CGFloat = 18) -> NSImage? {
        guard let cursor = cursors.first(where: { $0.names.contains(KnownCursors.arrow) }) ?? cursors.first,
              let frame = cursor.frameImages.first else { return nil }
        let aspect = CGFloat(frame.width) / CGFloat(frame.height)
        let image = NSImage(cgImage: frame, size: NSSize(width: height * aspect, height: height))
        image.isTemplate = false
        return image
    }
}
