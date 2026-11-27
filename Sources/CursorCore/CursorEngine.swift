import CoreGraphics
import Foundation

public enum CursorError: Error, CustomStringConvertible {
    case missingSystemFunction(String)
    case systemCallFailed(String, Int32)
    case invalidTheme(String)
    case noActiveTheme

    public var description: String {
        switch self {
        case .missingSystemFunction(let f):
            return "This version of macOS doesn't provide \(f), which is needed to change cursors."
        case .systemCallFailed(let what, let code):
            return "macOS refused to \(what) (error \(code))."
        case .invalidTheme(let why):
            return "Invalid theme: \(why)"
        case .noActiveTheme:
            return "No theme is active."
        }
    }
}

/// Applies and removes cursor themes system-wide.
public enum CursorEngine {
    /// Registers every cursor in the theme with WindowServer.
    public static func apply(_ theme: LoadedTheme) throws {
        let themeNames = Set(theme.allNames)
        for cursor in theme.cursors {
            for name in cursor.names {
                try register(cursor, as: name)
                // WindowServer really draws the arrow and text cursor from their "S"
                // slots (ArrowS, IBeamS); registering one also updates its plain twin.
                // Registering only the plain name gets silently overridden, so if a
                // theme doesn't provide the S slot itself, fill it with the same art.
                if let twin = KnownCursors.drawnTwin[name], !themeNames.contains(twin) {
                    try register(cursor, as: twin)
                }
            }
        }
    }

    private static func register(_ cursor: LoadedCursor, as name: String) throws {
        try PrivateAPI.register(
            name: name, sizeInPoints: cursor.pointSize, hotspot: cursor.hotspot,
            frameCount: cursor.frames, frameDuration: cursor.frameDuration,
            images: cursor.images)
    }

    /// Puts the standard macOS cursors back. Returns false if the built-in
    /// slots (arrow, text cursor, ...) couldn't be restored because no saved
    /// copy of them exists; those then come back at the next login.
    @discardableResult
    public static func reset(alsoRemoving names: [String] = []) throws -> Bool {
        for name in Set(names + KnownCursors.all) { PrivateAPI.remove(name: name) }
        try PrivateAPI.unregisterAll()
        guard let defaults = SystemDefaults.load() else { return false }
        // Restore slot by slot: one slot macOS won't take back must not stop
        // the arrow and text cursor from returning.
        var arrowRestored = false
        for cursor in defaults.cursors {
            for name in cursor.names {
                guard (try? register(cursor, as: name)) != nil else { continue }
                if name == KnownCursors.arrow { arrowRestored = true }
            }
        }
        return arrowRestored
    }

    /// Saves macOS's built-in cursors (if not done yet), then applies the theme.
    public static func applySavingDefaults(_ theme: LoadedTheme) throws {
        try SystemDefaults.saveIfNeeded()
        try apply(theme)
    }

    /// True when WindowServer still has this theme's arrow registered with the
    /// theme's frame count. Used by the helper to detect that macOS reset cursors.
    public static func isApplied(_ theme: LoadedTheme) -> Bool {
        guard let probe = theme.cursors.first(where: { $0.names.contains(KnownCursors.arrow) }) ?? theme.cursors.first,
              let name = probe.names.first,
              let reg = PrivateAPI.registered(name: name) else { return false }
        return reg.frameCount == probe.frames && reg.size == probe.pointSize
    }

    public struct Info {
        public let name: String
        public let frames: Int
        public let size: CGSize
        public let hotspot: CGPoint
        public let imageCount: Int
    }

    public static func registeredCursors(_ names: [String] = KnownCursors.all) -> [Info] {
        names.compactMap { name in
            PrivateAPI.registered(name: name).map {
                Info(name: name, frames: $0.frameCount, size: $0.size, hotspot: $0.hotspot, imageCount: $0.imageCount)
            }
        }
    }

    public static func systemSupport() -> [(String, Bool)] { PrivateAPI.availability() }
}

/// The cursor identifiers macOS uses. Not every one is used by every app.
public enum KnownCursors {
    public static let arrow = "com.apple.coregraphics.Arrow"

    /// Plain name -> the slot WindowServer actually draws from.
    public static let drawnTwin = [
        "com.apple.coregraphics.Arrow": "com.apple.coregraphics.ArrowS",
        "com.apple.coregraphics.IBeam": "com.apple.coregraphics.IBeamS",
    ]

    public static let all: [String] = [
        "com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx", "com.apple.coregraphics.ArrowS",
        "com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamS", "com.apple.coregraphics.IBeamXOR",
        "com.apple.coregraphics.Alias", "com.apple.coregraphics.Copy", "com.apple.coregraphics.Move",
        "com.apple.coregraphics.Wait", "com.apple.coregraphics.Empty",
    ] + ([2, 3, 4, 5] + Array(7...43)).map { "com.apple.cursor.\($0)" }
}
