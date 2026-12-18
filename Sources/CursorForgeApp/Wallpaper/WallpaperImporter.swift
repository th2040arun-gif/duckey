import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Turns a video or GIF file into a library `Wallpaper` (its own folder with the video and a thumbnail).
enum WallpaperImporter {
    enum ImportError: LocalizedError {
        case unreadable, noVideoTrack, emptyDuration, gifHasNoFrames, writerFailed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: "The file could not be read. Duckey plays MP4, MOV, M4V and GIF files."
            case .noVideoTrack: "The file has no video track."
            case .emptyDuration: "The video has an invalid or empty duration."
            case .gifHasNoFrames: "The GIF has no frames."
            case .writerFailed(let why): "Could not convert the GIF to video: \(why)"
            }
        }
    }

    static let allowedTypes: [UTType] = [.movie, .video, .gif]

    static func isSupported(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return allowedTypes.contains { type.conforms(to: $0) }
    }

    static func importFile(_ source: URL) async throws -> Wallpaper {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        var wallpaper = Wallpaper(name: source.deletingPathExtension().lastPathComponent, file: "", duration: 0, width: 0, height: 0)
        let fm = FileManager.default
        try fm.createDirectory(at: wallpaper.folder, withIntermediateDirectories: true)
        do {
            let isGIF = UTType(filenameExtension: source.pathExtension.lowercased())?.conforms(to: .gif) == true
            if isGIF {
                wallpaper.file = "video.mov"
                wallpaper.fromGIF = true
                try await convertGIF(source, to: wallpaper.videoURL)
            } else {
                let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension.lowercased()
                wallpaper.file = "video.\(ext)"
                try fm.copyItem(at: source, to: wallpaper.videoURL)
            }

            let asset = AVURLAsset(url: wallpaper.videoURL)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ImportError.noVideoTrack }
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw ImportError.emptyDuration }
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = natural.applying(transform)
            wallpaper.duration = duration
            wallpaper.width = abs(shown.width)
            wallpaper.height = abs(shown.height)
            try await makeThumbnail(asset: asset, duration: duration, to: wallpaper.thumbnailURL)
            return wallpaper
        } catch let error as ImportError {
            try? fm.removeItem(at: wallpaper.folder)
            throw error
        } catch {
            try? fm.removeItem(at: wallpaper.folder)
            // AVFoundation's own errors for unsupported formats (WebM etc.) are cryptic.
            if (error as NSError).domain == AVFoundationErrorDomain { throw ImportError.unreadable }
            throw error
        }
    }

    // MARK: Thumbnails and stills

    static func makeThumbnail(asset: AVAsset, duration: Double, to url: URL) async throws {
        let image = try await frame(of: asset, at: min(1, duration / 2), maxSize: CGSize(width: 640, height: 640))
        try writeJPEG(image, to: url, quality: 0.8)
    }

    /// A full-size frame, for the matching still desktop picture.
    static func still(of wallpaper: Wallpaper) async throws -> URL {
        let url = WallpaperPaths.stillsDir.appendingPathComponent("\(wallpaper.id.uuidString)-\(wallpaper.quarterTurns).jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try FileManager.default.createDirectory(at: WallpaperPaths.stillsDir, withIntermediateDirectories: true)
        var image = try await frame(of: AVURLAsset(url: wallpaper.videoURL), at: 0, maxSize: .zero)
        if wallpaper.quarterTurns % 4 != 0 { image = rotate(image, quarterTurns: wallpaper.quarterTurns) ?? image }
        try writeJPEG(image, to: url, quality: 0.9)
        return url
    }

    private static func frame(of asset: AVAsset, at seconds: Double, maxSize: CGSize) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        if #available(macOS 15, *) {
            return try await generator.image(at: time).image
        }
        return try await withCheckedThrowingContinuation { cont in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, error in
                if let image { cont.resume(returning: image) } else { cont.resume(throwing: error ?? ImportError.unreadable) }
            }
        }
    }

    private static func rotate(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = ((quarterTurns % 4) + 4) % 4
        let w = image.width, h = image.height
        let (ow, oh) = turns % 2 == 0 ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(turns) * .pi / 2) // clockwise on screen
        ctx.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

    private static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ImportError.unreadable
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImportError.unreadable }
    }

    // MARK: GIF → video

    /// Writes the GIF's frames, with their own timing, into an H.264 movie.
    /// Transparent areas become black.
    static func convertGIF(_ gif: URL, to output: URL) async throws {
        guard let source = CGImageSourceCreateWithURL(gif as CFURL, nil) else { throw ImportError.unreadable }
        let count = CGImageSourceGetCount(source)
        guard count > 0, let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ImportError.gifHasNoFrames }

        // H.264 wants even dimensions; keep huge GIFs within its limits.
        let scale = min(1, 3840 / Double(max(first.width, first.height)))
        let width = max(2, Int(Double(first.width) * scale) / 2 * 2)
        let height = max(2, Int(Double(first.height) * scale) / 2 * 2)

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw ImportError.writerFailed("unsupported size") }
        writer.add(input)
        guard writer.startWriting() else { throw ImportError.writerFailed(writer.error?.localizedDescription ?? "unknown") }
        writer.startSession(atSourceTime: .zero)

        let timescale: CMTimeScale = 600
        var time = CMTime.zero
        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw ImportError.writerFailed("no pixel buffers") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw ImportError.writerFailed("no pixel buffer") }
            draw(image, into: buffer, width: width, height: height)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw ImportError.writerFailed(writer.error?.localizedDescription ?? "frame \(index)")
            }
            time = CMTimeAdd(time, CMTime(seconds: frameDelay(source, index), preferredTimescale: timescale))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: time)
        await writer.finishWriting()
        if writer.status != .completed { throw ImportError.writerFailed(writer.error?.localizedDescription ?? "unknown") }
    }

    /// The frame's delay, clamped like browsers do (tiny delays mean 0.1 s).
    private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return delay < 0.02 ? 0.1 : delay
    }

    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
}
