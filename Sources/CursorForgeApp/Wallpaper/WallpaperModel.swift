import AppKit
import CursorCore
import Foundation

/// How a video fills a display.
enum WallpaperFit: String, Codable, CaseIterable, Identifiable {
    case fill, fit, stretch
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fill: "Fill Screen"
        case .fit: "Fit Video"
        case .stretch: "Stretch"
        }
    }
    var symbol: String {
        switch self {
        case .fill: "arrow.up.left.and.arrow.down.right"
        case .fit: "rectangle.center.inset.filled"
        case .stretch: "arrow.left.and.right"
        }
    }
}

/// One imported video (GIFs are converted to video when imported).
struct Wallpaper: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// File name inside the wallpaper's own folder.
    var file: String
    var duration: Double
    var width: Double
    var height: Double
    var fit: WallpaperFit = .fill
    /// Colour around the video for "Fit Video", as 0xRRGGBB.
    var background: UInt32 = 0x000000
    /// Clockwise quarter turns, 0...3.
    var quarterTurns: Int = 0
    var fromGIF = false
    var addedAt = Date()

    var folder: URL { WallpaperPaths.dir.appendingPathComponent(id.uuidString, isDirectory: true) }
    var videoURL: URL { folder.appendingPathComponent(file) }
    var thumbnailURL: URL { folder.appendingPathComponent("thumbnail.jpg") }
    var rotationDegrees: Int { (quarterTurns % 4) * 90 }

    var durationText: String {
        let s = Int(duration.rounded())
        return s < 60 ? "\(max(s, 1))s" : String(format: "%d:%02d", s / 60, s % 60)
    }
    var sizeText: String { "\(Int(width))×\(Int(height))" }
}

/// An ordered list of wallpapers that plays one after another.
struct WallpaperPlaylist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var items: [UUID] = []
    /// 0 = move on when each video ends; otherwise loop each video this many seconds.
    var advanceSeconds: Int = 0
    var shuffle = false

    static let advanceChoices: [(seconds: Int, title: String)] = [
        (0, "When each video ends"), (60, "Every minute"), (300, "Every 5 minutes"),
        (900, "Every 15 minutes"), (1800, "Every 30 minutes"), (3600, "Every hour"),
    ]
}

/// What a display shows.
enum WallpaperSource: Codable, Hashable {
    case wallpaper(UUID)
    case playlist(UUID)
}

/// Everything saved to wallpapers.json.
struct WallpaperState: Codable {
    var wallpapers: [Wallpaper] = []
    var playlists: [WallpaperPlaylist] = []
    /// What every display shows (when `perDisplay` is off, or for displays without their own choice).
    var allDisplays: WallpaperSource?
    /// Display UUID → its own source, used when `perDisplay` is on.
    var displays: [String: WallpaperSource] = [:]
    var perDisplay = false
    /// Whether live wallpapers are playing (restored at launch).
    var running = false
}

enum WallpaperPaths {
    static var dir: URL { AppPaths.support.appendingPathComponent("Wallpapers", isDirectory: true) }
    static var stateFile: URL { dir.appendingPathComponent("wallpapers.json") }
    static var stillsDir: URL { dir.appendingPathComponent("Stills", isDirectory: true) }
}

/// A connected display, as the wallpaper engine sees it.
struct DisplayInfo: Identifiable, Hashable {
    let id: String          // stable display UUID
    let name: String
    let size: CGSize
    let isMain: Bool

    @MainActor static var current: [DisplayInfo] {
        NSScreen.screens.map { s in
            DisplayInfo(id: s.displayUUID, name: s.localizedName, size: s.frame.size, isMain: s == NSScreen.screens.first)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Survives reconnects and reboots, unlike the display number.
    var displayUUID: String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) as String? else { return "display-\(displayID)" }
        return string
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    var rgbValue: UInt32 {
        let c = usingColorSpace(.sRGB) ?? .black
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }
}
