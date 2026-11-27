import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A saved copy of macOS's own built-in cursors (arrow, text cursor, ...).
///
/// macOS has no call that restores its built-in cursor slots once something
/// has replaced them: they only go back at the next login. So before
/// CursorForge themes anything for the first time, it saves what those slots
/// contain, and `reset` puts that copy back.
///
/// The copy is created on the user's own Mac at runtime and stored as an
/// ordinary theme folder; Apple's artwork is never shipped with the app.
public enum SystemDefaults {
    public static var url: URL { AppPaths.support.appendingPathComponent("SystemDefaults.cursortheme", isDirectory: true) }

    /// The built-in slots that survive `CoreCursorUnregisterAll`.
    static let builtInSlots = [
        "Arrow", "ArrowCtx", "ArrowS", "IBeam", "IBeamS", "IBeamXOR",
        "Alias", "Copy", "Move", "Wait", "Empty",
    ].map { "com.apple.coregraphics.\($0)" }

    public static var isSaved: Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("theme.json").path)
    }

    /// True when a saved copy exists and it can put the arrow back, the one
    /// slot that otherwise stays themed until the next login.
    public static var isUsable: Bool {
        guard let saved = load() else { return false }
        return saved.cursors.contains { $0.names.contains(KnownCursors.arrow) }
    }

    /// Saves the current built-in cursors, unless a usable copy already exists
    /// or a Duckey theme is active (then the slots hold our art, not Apple's).
    @discardableResult
    public static func saveIfNeeded() throws -> Bool {
        guard !isUsable, Config.load().activeTheme == nil else { return false }
        try save()
        return true
    }

    /// For the helper at login: macOS has just put its own cursors back, so if
    /// there's no usable copy yet, this is the moment to take one. Skipped when
    /// `theme` is still showing (the helper restarted mid-session, e.g. after
    /// an update), because the slots would hold the theme's art.
    @discardableResult
    public static func saveIfPristine(activeTheme theme: LoadedTheme?) -> Bool {
        guard !isUsable else { return false }
        if let theme, CursorEngine.isApplied(theme) { return false }
        return (try? save()) != nil
    }

    public static func save() throws {
        let fm = FileManager.default
        let staging = AppPaths.support.appendingPathComponent(".defaults-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var specs: [CursorSpec] = []
        for name in builtInSlots {
            guard let (info, images) = PrivateAPI.registeredWithImages(name: name) else { continue }
            let short = name.replacingOccurrences(of: "com.apple.coregraphics.", with: "")
            var files: [String] = []
            for (i, image) in images.enumerated() {
                let file = "\(short)-\(i).png"
                try writePNG(image, to: staging.appendingPathComponent(file))
                files.append(file)
            }
            specs.append(CursorSpec(
                names: [name], images: files, frames: max(info.frameCount, 1),
                frameDuration: info.frameCount > 1 ? info.frameDuration : 1,
                hotspot: [info.hotspot.x, info.hotspot.y],
                pointSize: [info.size.width, info.size.height]))
        }
        guard !specs.isEmpty else { throw CursorError.invalidTheme("couldn't read the built-in cursors") }

        let manifest = ThemeManifest(name: "macOS defaults", author: "Saved from this Mac", version: 1, cursors: specs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: staging.appendingPathComponent("theme.json"))

        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try fm.moveItem(at: staging, to: url)
    }

    public static func load() -> LoadedTheme? {
        isSaved ? try? LoadedTheme.load(from: url, lenient: true) : nil
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CursorError.invalidTheme("can't write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CursorError.invalidTheme("can't write \(url.lastPathComponent)")
        }
    }
}
