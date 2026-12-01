import CoreGraphics
import Foundation
import ImageIO

/// On-disk theme format (a folder, conventionally named `Something.cursortheme`):
///
///     Anya.cursortheme/
///       theme.json
///       arrow@1x.png   arrow@2x.png   arrow@4x.png
///       ...
///
/// Each cursor's PNG is a vertical strip: frame 0 on top, then frame 1, and so on.
/// `images` lists the same strip at several resolutions (1x, 2x, ...), all of
/// which describe a cursor `pointSize` points wide.
public struct ThemeManifest: Codable {
    public var name: String
    public var author: String?
    public var version: Int?
    public var cursors: [CursorSpec]
}

public struct CursorSpec: Codable {
    /// macOS cursor identifiers this artwork is used for, e.g.
    /// `com.apple.coregraphics.Arrow`, `com.apple.cursor.13`.
    public var names: [String]
    /// PNG strips, relative to the theme folder, ordered from smallest to largest.
    public var images: [String]
    public var frames: Int
    /// Seconds per frame. Ignored when `frames` is 1.
    public var frameDuration: Double
    /// Click point in points, measured from the top-left corner.
    public var hotspot: [Double]
    /// Cursor size in points. Defaults to 32x32.
    public var pointSize: [Double]?
}

public struct LoadedCursor {
    public let names: [String]
    public let images: [CGImage]
    public let frames: Int
    public let frameDuration: Double
    public let hotspot: CGPoint
    public let pointSize: CGSize
}

public struct LoadedTheme {
    public let url: URL
    public let manifest: ThemeManifest
    public let cursors: [LoadedCursor]

    public var name: String { manifest.name }
    public var allNames: [String] { cursors.flatMap(\.names) }

    /// macOS draws at most this many animation frames per cursor.
    public static let maxFrames = 24

    /// `lenient` is for art Duckey captured from WindowServer itself (the saved
    /// macOS cursors): it skips the frame-count and proportion checks meant for
    /// hand-made themes, and drops a cursor that can't be read instead of
    /// rejecting the whole set. Displays and macOS versions report slightly
    /// different sizes, and one odd slot must not cost the user their arrow.
    public static func load(from url: URL, lenient: Bool = false) throws -> LoadedTheme {
        let manifestURL = url.appendingPathComponent("theme.json")
        guard let data = try? Data(contentsOf: manifestURL) else {
            throw CursorError.invalidTheme("no theme.json in \(url.path)")
        }
        let manifest: ThemeManifest
        do { manifest = try JSONDecoder().decode(ThemeManifest.self, from: data) }
        catch { throw CursorError.invalidTheme("theme.json is not valid: \(error)") }

        var seen = Set<String>()
        var cursors: [LoadedCursor] = []
        for (i, spec) in manifest.cursors.enumerated() {
            let label = spec.names.first ?? "cursor #\(i)"
            func fail(_ why: String) -> CursorError { .invalidTheme("\(label): \(why)") }
            if lenient {
                if let cursor = try? lenientCursor(spec, in: url, fail: fail) { cursors.append(cursor) }
                continue
            }

            guard !spec.names.isEmpty else { throw fail("needs at least one name") }
            for n in spec.names where !seen.insert(n).inserted { throw fail("\(n) is listed twice") }
            guard (1...maxFrames).contains(spec.frames) else { throw fail("frames must be 1...\(maxFrames)") }
            guard spec.frames == 1 || spec.frameDuration > 0 else { throw fail("frameDuration must be > 0") }
            guard spec.hotspot.count == 2 else { throw fail("hotspot must be [x, y]") }
            guard !spec.images.isEmpty else { throw fail("needs at least one image") }

            let ps = spec.pointSize ?? [32, 32]
            guard ps.count == 2, ps.allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= 1024 }) else {
                throw fail("pointSize must be [w, h], each between 1 and 1024")
            }
            let pointSize = CGSize(width: ps[0], height: ps[1])

            var images: [CGImage] = []
            for file in spec.images {
                let image = try loadPNG(url.appendingPathComponent(file), fail: fail)
                // Each strip must hold exactly `frames` frames of the cursor's aspect ratio.
                let frameHeight = Double(image.height) / Double(spec.frames)
                let expected = Double(image.width) * pointSize.height / pointSize.width
                guard image.height % spec.frames == 0, abs(frameHeight - expected) < 0.5 else {
                    throw fail("\(file) is \(image.width)x\(image.height); expected \(spec.frames) stacked frames of \(image.width)x\(Int(expected))")
                }
                images.append(image)
            }
            cursors.append(LoadedCursor(
                names: spec.names, images: images, frames: spec.frames,
                frameDuration: spec.frames == 1 ? 1 : spec.frameDuration,
                hotspot: CGPoint(x: spec.hotspot[0], y: spec.hotspot[1]),
                pointSize: pointSize))
        }
        guard !cursors.isEmpty else { throw CursorError.invalidTheme("theme has no cursors") }
        return LoadedTheme(url: url, manifest: manifest, cursors: cursors)
    }

    private static func lenientCursor(_ spec: CursorSpec, in url: URL, fail: (String) -> CursorError) throws -> LoadedCursor {
        guard !spec.names.isEmpty, !spec.images.isEmpty, spec.hotspot.count == 2 else { throw fail("incomplete") }
        let ps = spec.pointSize ?? [32, 32]
        guard ps.count == 2, ps.allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= 1024 }) else {
            throw fail("pointSize must be [w, h], each between 1 and 1024")
        }
        let images = try spec.images.map { try loadPNG(url.appendingPathComponent($0), fail: fail) }
        let frames = max(spec.frames, 1)
        return LoadedCursor(
            names: spec.names, images: images, frames: frames,
            frameDuration: frames == 1 ? 1 : max(spec.frameDuration, 0.01),
            hotspot: CGPoint(x: spec.hotspot[0], y: spec.hotspot[1]),
            pointSize: CGSize(width: ps[0], height: ps[1]))
    }

    private static func loadPNG(_ url: URL, fail: (String) -> CursorError) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw fail("can't read image \(url.lastPathComponent)")
        }
        return image
    }
}
