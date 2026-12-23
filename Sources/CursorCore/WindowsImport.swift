import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts a Windows cursor pack (`.ani` / `.cur` files, usually with an
/// `install.inf` or `.crs` file saying which file is which cursor) into a
/// Duckey theme folder.
public enum WindowsImport {
    static let pointSize = 32
    static let scales = [1, 2, 4]
    static let maxFrames = 24

    /// Windows cursor role -> macOS cursor slots that use that artwork.
    static let roleToMac: [String: [String]] = [
        "arrow": ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx",
                  "com.apple.coregraphics.ArrowS", "com.apple.cursor.24"],
        "ibeam": ["com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamS",
                  "com.apple.coregraphics.IBeamXOR", "com.apple.cursor.26"],
        "wait": ["com.apple.coregraphics.Wait"],
        "appstarting": ["com.apple.cursor.4"],
        "hand": ["com.apple.cursor.13", "com.apple.cursor.2"],
        "help": ["com.apple.cursor.40"],
        "crosshair": ["com.apple.cursor.7", "com.apple.cursor.8", "com.apple.cursor.41", "com.apple.cursor.20"],
        "no": ["com.apple.cursor.3"],
        "sizeall": ["com.apple.coregraphics.Move", "com.apple.cursor.39"],
        "sizewe": ["com.apple.cursor.17", "com.apple.cursor.18", "com.apple.cursor.19",
                   "com.apple.cursor.27", "com.apple.cursor.28", "com.apple.cursor.38"],
        "sizens": ["com.apple.cursor.21", "com.apple.cursor.22", "com.apple.cursor.23",
                   "com.apple.cursor.31", "com.apple.cursor.32", "com.apple.cursor.36"],
        "sizenwse": ["com.apple.cursor.33", "com.apple.cursor.34", "com.apple.cursor.35"],
        "sizenesw": ["com.apple.cursor.29", "com.apple.cursor.30", "com.apple.cursor.37"],
    ]

    /// Names used in `.crs` sections and `install.inf` [Strings] keys.
    static let aliases: [String: String] = [
        "arrow": "arrow", "pointer": "arrow", "normal": "arrow",
        "ibeam": "ibeam", "text": "ibeam",
        "wait": "wait", "busy": "wait",
        "appstarting": "appstarting", "work": "appstarting", "working": "appstarting",
        "hand": "hand", "link": "hand",
        "help": "help",
        "crosshair": "crosshair", "cross": "crosshair", "precision": "crosshair",
        "no": "no", "unavailable": "no",
        "sizeall": "sizeall", "move": "sizeall",
        "sizewe": "sizewe", "horz": "sizewe", "horizontal": "sizewe",
        "sizens": "sizens", "vert": "sizens", "vertical": "sizens",
        "sizenwse": "sizenwse", "dgn1": "sizenwse",
        "sizenesw": "sizenesw", "dgn2": "sizenesw",
    ]

    /// Keywords for packs that have no mapping file: matched against file names.
    static let fileNameHints: [(String, [String])] = [
        ("appstarting", ["working", "background", "appstarting", "work"]),
        ("help", ["help"]),
        ("hand", ["link", "hand"]),
        ("ibeam", ["text", "ibeam", "beam"]),
        ("crosshair", ["precision", "cross"]),
        ("no", ["unavailable", "unavail", "no"]),
        ("sizens", ["vertical", "vert", "sizens", "ns"]),
        ("sizewe", ["horizontal", "horz", "sizewe", "we"]),
        ("sizenwse", ["diagonal1", "diagonal_resize_1", "dgn1", "nwse"]),
        ("sizenesw", ["diagonal2", "diagonal_resize_2", "dgn2", "nesw"]),
        ("sizeall", ["move", "sizeall"]),
        ("wait", ["busy", "wait"]),
        ("arrow", ["normal", "arrow", "pointer", "select"]),
    ]

    // MARK: Public

    /// True when the folder holds .ani/.cur files (directly).
    public static func looksLikePack(_ folder: URL) -> Bool {
        cursorFiles(in: folder).isEmpty == false
    }

    /// True for a single Windows cursor file.
    public static func isCursorFile(_ url: URL) -> Bool {
        ["ani", "cur"].contains(url.pathExtension.lowercased())
    }

    /// A theme name and author for loose cursor files, from names like
    /// "Marvel X-Men Logo Cursor--cursor--SweezyCursors.cur" → ("Marvel X-Men Logo", "Sweezy Cursors").
    public static func looseFilesInfo(_ files: [URL]) -> (name: String, author: String?) {
        let base = files.first?.deletingPathExtension().lastPathComponent ?? "Cursor"
        let parts = base.components(separatedBy: "--").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var name = parts.first ?? base
        for suffix in [" Cursors", " Cursor", " Pointer", " cursor", " pointer"] where name.hasSuffix(suffix) && name.count > suffix.count {
            name = String(name.dropLast(suffix.count))
        }
        if files.count == 1, parts.count < 2 { name = prettyName(name) }
        var author: String?
        if parts.count >= 3, let site = parts.last {
            // "SweezyCursors" → "Sweezy Cursors"
            author = site.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        }
        return (name, author)
    }

    /// Writes a Duckey theme for the pack into `destination` (created).
    /// Returns the number of cursor designs converted.
    @discardableResult
    public static func convert(pack: URL, to destination: URL, name: String? = nil, author: String? = nil) throws -> Int {
        let mapping = roleMapping(for: pack)
        guard !mapping.isEmpty else {
            throw CursorError.invalidTheme("couldn't tell which cursor file is which in \(pack.lastPathComponent)")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        var specs: [CursorSpec] = []
        for (role, file) in mapping.sorted(by: { $0.key < $1.key }) {
            guard let names = roleToMac[role] else { continue }
            let data: Data
            do { data = try Data(contentsOf: file) } catch { continue }
            guard let cursor = try? parseCursorFile(data) else { continue }
            var images: [String] = []
            for scale in scales {
                let px = pointSize * scale
                guard let strip = makeStrip(cursor.frames, size: px) else { continue }
                let name = "\(role)@\(scale)x.png"
                try writePNG(strip, to: destination.appendingPathComponent(name))
                images.append(name)
            }
            guard images.count == scales.count else { continue }
            let w = Double(cursor.sourceSize.width), h = Double(cursor.sourceSize.height)
            specs.append(CursorSpec(
                names: names, images: images, frames: cursor.frames.count,
                frameDuration: cursor.frames.count > 1 ? (cursor.secondsPerFrame * 10_000).rounded() / 10_000 : 1,
                hotspot: [(cursor.hotspot.x * Double(pointSize) / w * 100).rounded() / 100,
                          (cursor.hotspot.y * Double(pointSize) / h * 100).rounded() / 100],
                pointSize: [Double(pointSize), Double(pointSize)]))
        }
        guard !specs.isEmpty else {
            throw CursorError.invalidTheme("none of the cursor files in \(pack.lastPathComponent) could be read")
        }
        let info = readme(in: pack)
        // Single-cursor downloads ("Name--cursor--Site.cur") carry a better name than their folder.
        let files = cursorFiles(in: pack).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let loose = files.contains { $0.lastPathComponent.components(separatedBy: "--").count >= 3 } ? looseFilesInfo(files) : nil
        let manifest = ThemeManifest(name: name ?? info.name ?? loose?.name ?? prettyName(pack.lastPathComponent),
                                     author: author ?? info.author ?? loose?.author, version: 1, cursors: specs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: destination.appendingPathComponent("theme.json"))
        return specs.count
    }

    // MARK: Which file is which cursor

    static func cursorFiles(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { ["ani", "cur"].contains($0.pathExtension.lowercased()) }
    }

    /// role -> file, from install.inf, then a .crs file, then file names.
    static func roleMapping(for pack: URL) -> [String: URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: pack, includingPropertiesForKeys: nil)) ?? []
        let byLowerName = Dictionary(items.map { ($0.lastPathComponent.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        func file(_ name: String) -> URL? {
            let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"\t\r"))
            let last = clean.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? clean
            return byLowerName[last.lowercased()]
        }

        var mapping: [String: URL] = [:]
        if let inf = items.first(where: { $0.pathExtension.lowercased() == "inf" }), let text = readText(inf) {
            var inStrings = false
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inStrings = line.lowercased() == "[strings]"; continue }
                guard inStrings, let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: eq)...])
                if let role = aliases[key], let url = file(value) { mapping[role] = url }
            }
        }
        if mapping.isEmpty, let crs = items.first(where: { $0.pathExtension.lowercased() == "crs" }), let text = readText(crs) {
            var role: String?
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") {
                    role = aliases[line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()]
                } else if let role, line.lowercased().hasPrefix("path"), let eq = line.firstIndex(of: "="),
                          let url = file(String(line[line.index(after: eq)...])) {
                    mapping[role] = url
                }
            }
        }
        if mapping.isEmpty {
            var remaining = cursorFiles(in: pack).sorted { $0.lastPathComponent < $1.lastPathComponent }
            // Single-cursor downloads name the role between dashes: "Name--cursor--Site.cur"
            // is the arrow, "Name--pointer--Site.cur" the hand over links.
            for url in remaining {
                let parts = url.deletingPathExtension().lastPathComponent.lowercased().components(separatedBy: "--")
                guard parts.count >= 3 else { continue }
                let tag = parts[1].trimmingCharacters(in: .whitespaces)
                if tag == "cursor", mapping["arrow"] == nil { mapping["arrow"] = url }
                else if tag == "pointer", mapping["hand"] == nil { mapping["hand"] = url }
            }
            remaining.removeAll { url in mapping.values.contains(url) }
            // Otherwise guess from names like "Busy.ani", "Text Select.cur".
            for (role, hints) in fileNameHints where mapping[role] == nil {
                let match = remaining.first { url in
                    let words = url.deletingPathExtension().lastPathComponent.lowercased()
                        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
                    let joined = words.joined()
                    return hints.contains { hint in words.contains(hint) || (hint.count > 3 && joined.contains(hint)) }
                }
                if let match {
                    mapping[role] = match
                    remaining.removeAll { $0 == match }
                }
            }
            // A single cursor nobody could name is the arrow.
            if mapping["arrow"] == nil, remaining.count == 1, cursorFiles(in: pack).count == 1 {
                mapping["arrow"] = remaining[0]
            }
        }
        return mapping
    }

    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        for encoding in [String.Encoding.utf8, .utf16, .windowsCP1252, .isoLatin1] {
            if let s = String(data: data, encoding: encoding) { return s.replacingOccurrences(of: "\u{FEFF}", with: "") }
        }
        return nil
    }

    /// "=== One Piece Animated Cursor Set ===" and "By: Someone" from a readme.
    static func readme(in pack: URL) -> (name: String?, author: String?) {
        let items = (try? FileManager.default.contentsOfDirectory(at: pack, includingPropertiesForKeys: nil)) ?? []
        guard let url = items.first(where: { $0.lastPathComponent.lowercased().hasPrefix("readme") }),
              let text = readText(url) else { return (nil, nil) }
        var name: String?, author: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if name == nil, line.hasPrefix("==="), line.count > 6 {
                var n = line.trimmingCharacters(in: CharacterSet(charactersIn: "= "))
                for suffix in [" Cursor Set", " cursor set", " Cursors"] where n.hasSuffix(suffix) {
                    n = String(n.dropLast(suffix.count))
                }
                if !n.isEmpty { name = n }
            }
            if author == nil, line.lowercased().hasPrefix("by:") {
                let a = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                if !a.isEmpty { author = a }
            }
        }
        if let a = author, text.lowercased().contains("public domain") { author = a + " (public domain)" }
        return (name, author)
    }

    static func prettyName(_ folder: String) -> String {
        folder.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: .ani / .cur parsing

    struct ParsedCursor {
        var frames: [CGImage]
        var hotspot: CGPoint
        var sourceSize: CGSize
        var secondsPerFrame: Double
    }

    static func parseCursorFile(_ data: Data) throws -> ParsedCursor {
        let bytes = [UInt8](data)
        if bytes.count >= 12, Array(bytes[0..<4]) == Array("RIFF".utf8) {
            return try parseANI(bytes)
        }
        let (image, hotspot) = try parseCUR(bytes[...])
        return ParsedCursor(frames: [image], hotspot: hotspot,
                            sourceSize: CGSize(width: image.width, height: image.height), secondsPerFrame: 1)
    }

    private static func u16(_ b: ArraySlice<UInt8>, _ o: Int) -> Int {
        let i = b.startIndex + o
        return Int(b[i]) | Int(b[i + 1]) << 8
    }
    private static func u32(_ b: ArraySlice<UInt8>, _ o: Int) -> Int {
        let i = b.startIndex + o
        return Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }
    private static func i32(_ b: ArraySlice<UInt8>, _ o: Int) -> Int { Int(Int32(truncatingIfNeeded: u32(b, o))) }

    static func parseANI(_ bytes: [UInt8]) throws -> ParsedCursor {
        let all = bytes[...]
        var icons: [(CGImage, CGPoint)] = []
        var rates: [Int] = [], seq: [Int] = []
        var jiffies = 6
        var pos = 12
        while pos + 8 <= bytes.count {
            let id = String(decoding: bytes[pos..<pos + 4], as: UTF8.self)
            let size = u32(all, pos + 4)
            let start = pos + 8, end = min(start + size, bytes.count)
            let body = bytes[start..<end]
            switch id {
            case "anih" where body.count >= 36:
                jiffies = max(u32(body, 28), 1)
            case "rate":
                rates = stride(from: 0, to: body.count - 3, by: 4).map { u32(body, $0) }
            case "seq ":
                seq = stride(from: 0, to: body.count - 3, by: 4).map { u32(body, $0) }
            case "LIST" where body.count >= 4 && String(decoding: body.prefix(4), as: UTF8.self) == "fram":
                var p = 4
                while p + 8 <= body.count {
                    let sid = String(decoding: body[(body.startIndex + p)..<(body.startIndex + p + 4)], as: UTF8.self)
                    let ssize = u32(body, p + 4)
                    let s0 = body.startIndex + p + 8, s1 = min(s0 + ssize, body.endIndex)
                    if sid == "icon", let icon = try? parseCUR(bytes[s0..<s1]) { icons.append(icon) }
                    p += 8 + ssize + (ssize & 1)
                }
            default: break
            }
            pos = start + size + (size & 1)
        }
        guard !icons.isEmpty else { throw CursorError.invalidTheme("animated cursor has no frames") }
        let order = seq.isEmpty ? Array(icons.indices) : seq.filter { $0 < icons.count }
        var frames = order.map { icons[$0].0 }
        var avg = rates.isEmpty ? Double(jiffies) : Double(rates.reduce(0, +)) / Double(rates.count)
        if frames.count > maxFrames { // keep the animation's length by dropping frames evenly
            let step = Double(frames.count) / Double(maxFrames)
            frames = (0..<maxFrames).map { frames[Int(Double($0) * step)] }
            avg *= step
        }
        let first = icons[order.first ?? 0]
        return ParsedCursor(frames: frames, hotspot: first.1,
                            sourceSize: CGSize(width: first.0.width, height: first.0.height),
                            secondsPerFrame: max(avg, 1) / 60)
    }

    /// Largest image in a .cur / .ico, and its click point.
    static func parseCUR(_ b: ArraySlice<UInt8>) throws -> (CGImage, CGPoint) {
        guard b.count >= 6 else { throw CursorError.invalidTheme("cursor file is too short") }
        let kind = u16(b, 2), count = u16(b, 4)
        var best: (w: Int, h: Int, hx: Int, hy: Int, size: Int, offset: Int)?
        for i in 0..<count where 6 + 16 * i + 16 <= b.count {
            let e = 6 + 16 * i
            let w = Int(b[b.startIndex + e]) == 0 ? 256 : Int(b[b.startIndex + e])
            let h = Int(b[b.startIndex + e + 1]) == 0 ? 256 : Int(b[b.startIndex + e + 1])
            let entry = (w, h, u16(b, e + 4), u16(b, e + 6), u32(b, e + 8), u32(b, e + 12))
            if best == nil || w * h > best!.w * best!.h { best = entry }
        }
        guard let best, best.offset + best.size <= b.count else {
            throw CursorError.invalidTheme("cursor file has no readable image")
        }
        let blob = b[(b.startIndex + best.offset)..<(b.startIndex + best.offset + best.size)]
        let image: CGImage
        if blob.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            guard let src = CGImageSourceCreateWithData(Data(blob) as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw CursorError.invalidTheme("cursor PNG image can't be read")
            }
            image = img
        } else {
            image = try decodeDIB(blob, width: best.w, height: best.h)
        }
        let hotspot = kind == 2 ? CGPoint(x: best.hx, y: best.hy) : .zero // .ico files have no click point
        return (image, hotspot)
    }

    /// Windows cursors are at most 256 px; anything far beyond that is a broken file.
    static let maxDIBSide = 1024

    /// Windows cursor bitmap: BITMAPINFOHEADER, pixels (bottom-up), then a 1-bit AND mask.
    static func decodeDIB(_ b: ArraySlice<UInt8>, width: Int, height: Int) throws -> CGImage {
        guard b.count >= 40 else { throw CursorError.invalidTheme("cursor bitmap is too short") }
        let headerSize = u32(b, 0)
        let w = max(i32(b, 4), 1)
        let h = max(abs(i32(b, 8)) / 2, 1) // height covers the image and its mask
        let bpp = u16(b, 14)
        // Values come straight from the file: bound them before any arithmetic,
        // so a crafted header can't overflow (Swift traps on overflow).
        guard [1, 4, 8, 24, 32].contains(bpp) else {
            throw CursorError.invalidTheme("unsupported cursor colour depth (\(bpp)-bit)")
        }
        guard w <= maxDIBSide, h <= maxDIBSide, (40...b.count).contains(headerSize) else {
            throw CursorError.invalidTheme("cursor bitmap header is invalid")
        }
        let paletteCount = bpp <= 8 ? (u32(b, 32) == 0 ? 1 << bpp : u32(b, 32)) : 0
        let paletteStart = headerSize
        let pixelStart = paletteStart + paletteCount * 4
        let rowBytes = ((w * bpp + 31) / 32) * 4
        let maskStart = pixelStart + rowBytes * h
        let maskRowBytes = ((w + 31) / 32) * 4
        guard pixelStart + rowBytes * h <= b.count else { throw CursorError.invalidTheme("cursor bitmap is truncated") }
        let hasMask = maskStart + maskRowBytes * h <= b.count

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        var anyAlpha = false
        for y in 0..<h {
            let srcRow = pixelStart + (h - 1 - y) * rowBytes // bottom-up
            for x in 0..<w {
                var r = 0, g = 0, bl = 0, a = 255
                switch bpp {
                case 32:
                    let o = srcRow + x * 4
                    bl = Int(b[b.startIndex + o]); g = Int(b[b.startIndex + o + 1])
                    r = Int(b[b.startIndex + o + 2]); a = Int(b[b.startIndex + o + 3])
                    if a > 0 { anyAlpha = true }
                case 24:
                    let o = srcRow + x * 3
                    bl = Int(b[b.startIndex + o]); g = Int(b[b.startIndex + o + 1]); r = Int(b[b.startIndex + o + 2])
                case 1, 4, 8:
                    let bit = x * bpp
                    let byte = Int(b[b.startIndex + srcRow + bit / 8])
                    let shift = 8 - bpp - (bit % 8)
                    let index = (byte >> shift) & ((1 << bpp) - 1)
                    let p = paletteStart + index * 4
                    if p + 2 < b.count {
                        bl = Int(b[b.startIndex + p]); g = Int(b[b.startIndex + p + 1]); r = Int(b[b.startIndex + p + 2])
                    }
                default:
                    throw CursorError.invalidTheme("unsupported cursor colour depth (\(bpp)-bit)")
                }
                let d = (y * w + x) * 4
                rgba[d] = UInt8(r); rgba[d + 1] = UInt8(g); rgba[d + 2] = UInt8(bl); rgba[d + 3] = UInt8(a)
            }
        }
        // Without real alpha, transparency comes from the AND mask (1 = transparent).
        if (bpp < 32 || !anyAlpha) && hasMask {
            for y in 0..<h {
                let row = maskStart + (h - 1 - y) * maskRowBytes
                for x in 0..<w {
                    let byte = Int(b[b.startIndex + row + x / 8])
                    let transparent = (byte >> (7 - x % 8)) & 1 == 1
                    rgba[(y * w + x) * 4 + 3] = transparent ? 0 : 255
                }
            }
        }
        // Premultiply for CoreGraphics.
        for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] < 255 {
            let a = Int(rgba[i + 3])
            rgba[i] = UInt8(Int(rgba[i]) * a / 255)
            rgba[i + 1] = UInt8(Int(rgba[i + 1]) * a / 255)
            rgba[i + 2] = UInt8(Int(rgba[i + 2]) * a / 255)
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw CursorError.invalidTheme("couldn't build the cursor image")
        }
        return image
    }

    // MARK: Output

    /// Frames stacked vertically at `size`×`size` each. Enlarging by a whole
    /// factor keeps pixel art crisp; anything else is smoothed.
    static func makeStrip(_ frames: [CGImage], size: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: size, height: size * frames.count, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (i, frame) in frames.enumerated() {
            let crisp = size >= frame.width && size % max(frame.width, 1) == 0
            ctx.interpolationQuality = crisp ? .none : .high
            // CoreGraphics' origin is bottom-left: frame 0 goes at the top.
            let y = (frames.count - 1 - i) * size
            ctx.draw(frame, in: CGRect(x: 0, y: y, width: size, height: size))
        }
        return ctx.makeImage()
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CursorError.invalidTheme("can't write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CursorError.invalidTheme("can't write \(url.lastPathComponent)") }
    }
}
