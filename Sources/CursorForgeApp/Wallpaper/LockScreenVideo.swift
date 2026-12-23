import AVFoundation
import CoreImage
import VideoToolbox

/// Converts a wallpaper into the kind of video macOS plays on the lock screen.
///
/// The lock screen player only handles files built like Apple's aerials: 240 frames
/// a second, 10-bit HEVC, with frames sorted into five temporal layers. It plays one
/// layer while locked and steps through the others to slow down smoothly on unlock.
/// The hardware encoder makes four layers, so the topmost is split in two afterwards
/// (only labels change, never the picture).
enum LockScreenVideo {
    enum ConvertError: LocalizedError {
        case encoder(String), unreadable
        var errorDescription: String? {
            switch self {
            case .encoder(let why): "This Mac couldn't make the lock screen video: \(why)"
            case .unreadable: "The video could not be read."
            }
        }
    }

    static let width = 3840, height = 2160
    private static let fps = 240
    private static let frameTicks: Int64 = 1000 // at 240000 ticks a second
    private static let layers = 5
    /// Longer videos are cut to this, to keep converting quick.
    static let maxClipSeconds = 60.0
    /// The lock screen plays the file once, so the clip is repeated to about this length.
    private static let totalSeconds = 300.0

    static func convert(_ wallpaper: Wallpaper, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let frames = try await encode(wallpaper) { progress($0 * 0.95) }
        try Task.checkCancellation()
        try await write(frames, to: output)
        try LayerTable.sort(in: output)
        progress(1)
    }

    // MARK: Encoding

    /// Encoded frames in order, collected from the encoder's own thread.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [CMSampleBuffer] = []
        private var failure: OSStatus = noErr
        func add(_ status: OSStatus, _ sample: CMSampleBuffer?) {
            lock.lock(); defer { lock.unlock() }
            if let sample, status == noErr { samples.append(sample) } else { failure = status == noErr ? -1 : status }
        }
        var result: (samples: [CMSampleBuffer], failure: OSStatus) {
            lock.lock(); defer { lock.unlock() }
            return (samples, failure)
        }
    }

    private static func encode(_ wallpaper: Wallpaper, progress: (Double) -> Void) async throws -> [CMSampleBuffer] {
        let asset = AVURLAsset(url: wallpaper.videoURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConvertError.unreadable }
        let transform = try await track.load(.preferredTransform)
        let clip = min(try await track.load(.timeRange).duration.seconds, maxClipSeconds)
        // Whole groups of 8 frames, so the layer pattern carries on when the clip repeats.
        let count = max(8, Int(clip * Double(fps)) / 8 * 8)

        let format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let reader = try AVAssetReader(asset: asset)
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
        source.alwaysCopiesSampleData = false
        reader.add(source)
        guard reader.startReading() else { throw reader.error ?? ConvertError.unreadable }
        defer { reader.cancelReading() }

        let session = try makeSession(format)
        defer { VTCompressionSessionInvalidate(session) }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &pool)
        guard let pool else { throw ConvertError.encoder("no memory for frames") }
        // Ordinary video keeps its exact colours; only HDR is converted.
        let context = CIContext(options: [.cacheIntermediates: false]), plain = CIContext(options: [
            .cacheIntermediates: false, .workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
        ])

        func nextFrame() -> (time: Double, image: CVPixelBuffer)? {
            while let sample = source.copyNextSampleBuffer() {
                if let image = CMSampleBufferGetImageBuffer(sample) {
                    return (CMSampleBufferGetPresentationTimeStamp(sample).seconds, image)
                }
            }
            return nil
        }

        let collected = Collector()
        guard var shown = nextFrame() else { throw reader.error ?? ConvertError.unreadable }
        let start = shown.time
        var upcoming = nextFrame()
        var canvas = try draw(shown.image, wallpaper, transform, pool, (context, plain))
        for index in 0..<count {
            if index % 64 == 0 {
                try Task.checkCancellation()
                if collected.result.failure != noErr { break }
                progress(Double(index) / Double(count))
                await Task.yield()
            }
            // Each source frame is held until the next one is due (half a slot early, for rounding).
            let due = start + (Double(index) + 0.5) / Double(fps)
            var moved = false
            while let next = upcoming, next.time <= due {
                shown = next
                upcoming = nextFrame()
                moved = true
            }
            if moved { canvas = try autoreleasepool { try draw(shown.image, wallpaper, transform, pool, (context, plain)) } }
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: canvas,
                presentationTimeStamp: CMTime(value: Int64(index) * frameTicks, timescale: 240_000),
                duration: CMTime(value: frameTicks, timescale: 240_000),
                frameProperties: nil, infoFlagsOut: nil) { status, _, sample in collected.add(status, sample) }
            guard status == noErr else { throw ConvertError.encoder("error \(status)") }
        }
        if reader.status == .failed { throw reader.error ?? ConvertError.unreadable }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        let (samples, failure) = collected.result
        guard failure == noErr, samples.count == count else { throw ConvertError.encoder("error \(failure)") }
        return samples
    }

    private static func makeSession(_ format: OSType) throws -> VTCompressionSession {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
            imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: format] as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let session = created else { throw ConvertError.encoder("no HEVC hardware encoder (\(status))") }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main10_AutoLevel,
            kVTCompressionPropertyKey_RealTime: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_BaseLayerFrameRate: 15, // asks for as many layers as the encoder has
            // In display order, every frame above layer 0 is a safe point to switch layers.
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 5,
            kVTCompressionPropertyKey_AverageBitRate: 12_000_000,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in settings {
            let status = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            guard status == noErr else {
                VTCompressionSessionInvalidate(session)
                throw ConvertError.encoder("\(key) isn't supported (\(status))")
            }
        }
        return session
    }

    /// Draws a source frame with the wallpaper's rotation, fit and background colour.
    private static func draw(_ frame: CVPixelBuffer, _ wallpaper: Wallpaper, _ transform: CGAffineTransform,
                             _ pool: CVPixelBufferPool, _ contexts: (hdr: CIContext, sdr: CIContext)) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let target = made else { throw ConvertError.encoder("no memory for frames") }

        let transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        let hdr = transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
            || transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
        var image = CIImage(cvPixelBuffer: frame, options: hdr ? [:] : [.colorSpace: NSNull()])
        // The track's transform assumes y pointing down; Core Image's points up.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        let turn = CGAffineTransform(rotationAngle: -CGFloat(wallpaper.quarterTurns) * .pi / 2) // clockwise
        image = image.transformed(by: flip.concatenating(transform).concatenating(flip).concatenating(turn))
        let canvas = CGRect(x: 0, y: 0, width: width, height: height), size = image.extent.size
        var sx = canvas.width / size.width, sy = canvas.height / size.height
        switch wallpaper.fit {
        case .fill: sx = max(sx, sy); sy = sx
        case .fit: sx = min(sx, sy); sy = sx
        case .stretch: break
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.midX, y: -image.extent.midY)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(translationX: canvas.midX, y: canvas.midY)))
        let c = wallpaper.background
        let back = CIImage(color: CIColor(red: CGFloat(c >> 16 & 0xFF) / 255, green: CGFloat(c >> 8 & 0xFF) / 255, blue: CGFloat(c & 0xFF) / 255))
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            CVBufferSetAttachment(target, key, value, .shouldPropagate)
        }
        (hdr ? contexts.hdr : contexts.sdr).render(image.composited(over: back).cropped(to: canvas), to: target, bounds: canvas,
                       colorSpace: hdr ? CGColorSpace(name: CGColorSpace.itur_709) : nil)
        return target
    }

    // MARK: Writing

    /// The layer of each frame in display order. The encoder gives 0 3 2 3 1 3 2 3.
    private static let pattern = [0, 3, 2, 4, 1, 3, 2, 4]
    private static let encoderPattern = [0, 3, 2, 3, 1, 3, 2, 3]

    private static func write(_ samples: [CMSampleBuffer], to output: URL) async throws {
        guard let first = samples.first.flatMap(CMSampleBufferGetFormatDescription) else { throw ConvertError.encoder("no frames") }
        let format = try HEVCLayers.declare(layers, in: first)

        // Relabel each frame once; the repeats share its data.
        var frames: [(data: CMBlockBuffer, size: Int, layer: Int, key: Bool)] = []
        var sinceKey = 0
        for sample in samples {
            let info = attachments(of: sample)
            let key = !(info[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false)
            if key { sinceKey = 0 }
            let level = (info[kCMSampleAttachmentKey_HEVCTemporalLevelInfo as String] as? [String: Any])?[kCMHEVCTemporalLevelInfoKey_TemporalLevel as String] as? Int
            guard level == encoderPattern[sinceKey % 8], let block = CMSampleBufferGetDataBuffer(sample) else {
                throw ConvertError.encoder("its encoder doesn't make layered video")
            }
            let layer = pattern[sinceKey % 8]
            let data = try HEVCLayers.relabel(block, layer: layer)
            frames.append((data, CMBlockBufferGetDataLength(data), layer, key))
            sinceKey += 1
        }

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        writer.movieTimeScale = 240_000
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.mediaTimeScale = 240_000
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw ConvertError.encoder("unexpected format") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ConvertError.encoder("can't write") }
        writer.startSession(atSourceTime: .zero)
        let repeats = max(1, Int((totalSeconds * Double(fps) / Double(frames.count)).rounded(.up)))
        var index: Int64 = 0
        do {
            for _ in 0..<repeats {
                for frame in frames {
                    while !input.isReadyForMoreMediaData {
                        guard writer.status == .writing else { throw writer.error ?? ConvertError.encoder("can't write") }
                        try await Task.sleep(nanoseconds: 1_000_000)
                    }
                    guard input.append(try makeSample(frame, format, at: index)) else {
                        throw writer.error ?? ConvertError.encoder("can't write")
                    }
                    index += 1
                }
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ConvertError.encoder("can't write") }
    }

    private static func attachments(of sample: CMSampleBuffer) -> [String: Any] {
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]])?.first ?? [:]
    }

    private static func makeSample(_ frame: (data: CMBlockBuffer, size: Int, layer: Int, key: Bool),
                                   _ format: CMFormatDescription, at index: Int64) throws -> CMSampleBuffer {
        let time = CMTime(value: index * frameTicks, timescale: 240_000)
        var timing = CMSampleTimingInfo(duration: CMTime(value: frameTicks, timescale: 240_000), presentationTimeStamp: time, decodeTimeStamp: time)
        var size = frame.size
        var made: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: frame.data, formatDescription: format, sampleCount: 1,
                                  sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &made)
        guard let sample = made,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary])?.first else {
            throw ConvertError.encoder("no memory for frames")
        }
        info[kCMSampleAttachmentKey_NotSync] = !frame.key
        info[kCMSampleAttachmentKey_HEVCTemporalLevelInfo] = HEVCLayers.levelInfo(frame.layer, format)
        if frame.layer > 0 { info[kCMSampleAttachmentKey_HEVCTemporalSubLayerAccess] = true }
        if frame.layer >= 3 { info[kCMSampleAttachmentKey_IsDependedOnByOthers] = false }
        return sample
    }
}

/// The HEVC labels that say which temporal layer a frame is in and how many there are.
private enum HEVCLayers {
    /// Marks every part of the frame as belonging to `layer`, and as a switching point above layer 0.
    static func relabel(_ block: CMBlockBuffer, layer: Int) throws -> CMBlockBuffer {
        let length = CMBlockBufferGetDataLength(block)
        var made: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: length,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &made)
        var pointer: UnsafeMutablePointer<CChar>?
        guard let copy = made,
              CMBlockBufferGetDataPointer(copy, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: pointer) == noErr else {
            throw LockScreenVideo.ConvertError.encoder("no memory for frames")
        }
        let bytes = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
        var at = 0
        while at + 6 <= length { // 4-byte length, then a 2-byte header
            let size = Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            var type = bytes[at + 4] >> 1 & 0x3F
            if layer > 0, type < 2 { type += 2 } // trailing picture → temporal sub-layer access picture
            if type < 32 || type == 39 || type == 40 {
                bytes[at + 4] = bytes[at + 4] & 0x81 | type << 1
                bytes[at + 5] = bytes[at + 5] & 0xF8 | UInt8(layer + 1)
            }
            at += 4 + size
        }
        guard at == length else { throw LockScreenVideo.ConvertError.encoder("unexpected frame data") }
        return copy
    }

    private static func configuration(_ format: CMFormatDescription) -> Data? {
        let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any]
        return (extensions?[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any])?["hvcC"] as? Data
    }

    static func levelInfo(_ layer: Int, _ format: CMFormatDescription) -> [CFString: Any] {
        let c = [UInt8](configuration(format) ?? Data(count: 23))
        return [
            kCMHEVCTemporalLevelInfoKey_TemporalLevel: layer,
            kCMHEVCTemporalLevelInfoKey_ProfileSpace: Int(c[1] >> 6),
            kCMHEVCTemporalLevelInfoKey_TierFlag: Int(c[1] >> 5 & 1),
            kCMHEVCTemporalLevelInfoKey_ProfileIndex: Int(c[1] & 0x1F),
            kCMHEVCTemporalLevelInfoKey_ProfileCompatibilityFlags: Data(c[2..<6]),
            kCMHEVCTemporalLevelInfoKey_ConstraintIndicatorFlags: Data(c[6..<12]),
            kCMHEVCTemporalLevelInfoKey_LevelIndex: Int(c[12]),
        ]
    }

    /// The format description with `layers` declared in its hvcC record, VPS and SPS.
    static func declare(_ layers: Int, in format: CMFormatDescription) throws -> CMFormatDescription {
        let unexpected = LockScreenVideo.ConvertError.encoder("unexpected video header")
        guard let data = configuration(format), data.count > 23 else { throw unexpected }
        let old = [UInt8](data)
        var new = Array(old[0..<23])
        new[21] = new[21] & 0b1100_0111 | UInt8(layers) << 3
        var at = 23
        for _ in 0..<old[22] {
            guard at + 3 <= old.count else { throw unexpected }
            let type = old[at] & 0x3F, count = Int(old[at + 1]) << 8 | Int(old[at + 2])
            new += old[at..<at + 3]
            at += 3
            for _ in 0..<count {
                guard at + 2 <= old.count else { throw unexpected }
                let size = Int(old[at]) << 8 | Int(old[at + 1])
                guard at + 2 + size <= old.count else { throw unexpected }
                var unit = Array(old[at + 2..<at + 2 + size])
                if type == 32 || type == 33 {
                    guard let changed = extend(unit, isSPS: type == 33, to: layers) else { throw unexpected }
                    unit = changed
                }
                new += [UInt8(unit.count >> 8), UInt8(unit.count & 0xFF)] + unit
                at += 2 + size
            }
        }
        var extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        var atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any] ?? [:]
        atoms["hvcC"] = Data(new)
        extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = atoms
        extensions[kCMFormatDescriptionExtension_VerbatimSampleDescription as String] = nil // holds the old record
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var made: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: size.width, height: size.height,
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &made)
        guard let made else { throw unexpected }
        return made
    }

    /// Rewrites a VPS or SPS to declare `layers` temporal layers, giving new ones the top layer's limits.
    private static func extend(_ unit: [UInt8], isSPS: Bool, to layers: Int) -> [UInt8]? {
        var bits = Bits(unescaping: unit.dropFirst(2))
        bits.copy(isSPS ? 4 : 12)
        let old = bits.read(3) + 1
        guard old > 1, old <= layers else { return nil }
        bits.write(layers - 1, 3)
        bits.copy(isSPS ? 1 : 17)
        bits.copy(96) // general profile, tier and level
        guard bits.read(16) == 0 else { return nil } // no per-layer profiles; the field is as long for any count above 1
        bits.write(0, 16)
        if isSPS {
            bits.copyUE() // id
            if bits.copyUE() == 3 { bits.copy(1) } // chroma format
            bits.copyUE(); bits.copyUE() // size
            if bits.copyBit() == 1 { for _ in 0..<4 { bits.copyUE() } } // cropping
            bits.copyUE(); bits.copyUE(); bits.copyUE() // bit depths, picture order bits
        }
        if bits.copyBit() == 1 { // buffering limits for each layer
            for _ in 0..<(old - 1) * 3 { bits.copyUE() }
            let top = (0..<3).map { _ in bits.copyUE() }
            for _ in old..<layers { top.forEach { bits.writeUE($0) } }
        }
        bits.copyRest()
        return bits.failed ? nil : Array(unit.prefix(2)) + bits.escaped()
    }

    /// Reads one bit string while writing an edited copy of it.
    private struct Bits {
        private var input: [UInt8] = []
        private var position = 0
        private var output: [UInt8] = []
        private(set) var failed = false

        /// Takes a NAL unit's payload, dropping the 03 bytes that guard against start codes.
        init(unescaping bytes: ArraySlice<UInt8>) {
            var zeros = 0
            for byte in bytes {
                if zeros >= 2, byte == 3 { zeros = 0; continue }
                zeros = byte == 0 ? zeros + 1 : 0
                for shift in (0..<8).reversed() { input.append(byte >> UInt8(shift) & 1) }
            }
        }

        mutating func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                guard position < input.count else { failed = true; return 0 }
                value = value << 1 | Int(input[position])
                position += 1
            }
            return value
        }
        mutating func write(_ value: Int, _ count: Int) {
            for shift in (0..<count).reversed() { output.append(UInt8(value >> shift & 1)) }
        }
        mutating func copy(_ count: Int) { for _ in 0..<count { copyBit() } }
        @discardableResult mutating func copyBit() -> Int {
            let bit = read(1)
            write(bit, 1)
            return bit
        }
        @discardableResult mutating func copyUE() -> Int {
            var zeros = 0
            while !failed, zeros < 32, read(1) == 0 { zeros += 1 }
            let value = 1 << zeros - 1 + read(zeros)
            writeUE(value)
            return value
        }
        mutating func writeUE(_ value: Int) {
            let length = Int.bitWidth - (value + 1).leadingZeroBitCount
            write(value + 1, length * 2 - 1)
        }
        /// Everything up to and including the final stop bit, then padding.
        mutating func copyRest() {
            guard let stop = input.lastIndex(of: 1), stop >= position else { failed = true; return }
            output += input[position...stop]
            while output.count % 8 != 0 { output.append(0) }
        }
        func escaped() -> [UInt8] {
            var bytes: [UInt8] = [], zeros = 0
            for start in stride(from: 0, to: output.count, by: 8) {
                let byte = output[start..<start + 8].reduce(0) { $0 << 1 | $1 }
                if zeros >= 2, byte <= 3 { bytes.append(3); zeros = 0 }
                bytes.append(byte)
                zeros = byte == 0 ? zeros + 1 : 0
            }
            return bytes
        }
    }
}

/// Puts the movie's table of temporal layers in order. AVAssetWriter lists layers as it
/// first meets them (0 3 2 4 1); the lock screen player expects 0 1 2 3 4.
enum LayerTable {
    static func sort(in file: URL) throws {
        let unexpected = LockScreenVideo.ConvertError.encoder("unexpected movie layout")
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        // Find the moov box among the top-level ones.
        var offset: UInt64 = 0
        var moov: (start: UInt64, data: [UInt8])?
        while true {
            try handle.seek(toOffset: offset)
            guard let head = try handle.read(upToCount: 16).map([UInt8].init), head.count >= 8 else { break }
            var size = UInt64(number(head, 0))
            if size == 1, head.count == 16 { size = UInt64(number(head, 8)) << 32 | UInt64(number(head, 12)) }
            guard size >= 8 else { break }
            if name(head, 4) == "moov" {
                try handle.seek(toOffset: offset)
                moov = (offset, [UInt8](try handle.read(upToCount: Int(size)) ?? Data()))
            }
            offset += size
        }
        guard let start = moov?.start, var data = moov?.data else { throw unexpected }
        guard let table = find(["moov", "trak", "mdia", "minf", "stbl"], in: data) else { throw unexpected }

        // 'sgpd' describes the groups, 'csgm' (or 'sbgp') says which group each frame is in.
        var order: [Int: Int] = [:]
        let boxes = children(of: table, in: data)
        for box in boxes where name(data, box.lowerBound + 4) == "sgpd" && name(data, box.lowerBound + 12) == "tscl" {
            let at = box.lowerBound
            guard data[at + 8] == 1 else { throw unexpected }
            let size = number(data, at + 16), count = number(data, at + 20), first = at + 24
            guard size > 0, first + size * count <= box.upperBound else { throw unexpected }
            let entries = (0..<count).map { Array(data[first + $0 * size..<first + ($0 + 1) * size]) }
            let sorted = entries.indices.sorted { entries[$0][0] < entries[$1][0] } // first byte: the layer
            for (new, old) in sorted.enumerated() {
                order[old + 1] = new + 1
                data.replaceSubrange(first + new * size..<first + (new + 1) * size, with: entries[old])
            }
        }
        guard !order.isEmpty else { throw unexpected }
        var mapped = false
        for box in boxes {
            let at = box.lowerBound, kind = name(data, at + 4)
            if kind == "sbgp", name(data, at + 12) == "tscl" {
                let entries = at + (data[at + 8] == 1 ? 20 : 16)
                for i in 0..<number(data, entries) {
                    let p = entries + 4 + i * 8 + 4
                    guard p + 4 <= box.upperBound else { throw unexpected }
                    if let new = order[number(data, p)] { data[p + 3] = UInt8(new) }
                }
                mapped = true
            } else if kind == "csgm", name(data, at + 12) == "tscl" {
                try remapCompact(&data, box, order)
                mapped = true
            }
        }
        guard mapped else { throw unexpected }
        try handle.seek(toOffset: start)
        try handle.write(contentsOf: Data(data))
    }

    /// QuickTime's compact form: bits per group number, how many patterns, each pattern's
    /// length and frame count, then the patterns' group numbers packed together.
    private static func remapCompact(_ data: inout [UInt8], _ box: Range<Int>, _ order: [Int: Int]) throws {
        let unexpected = LockScreenVideo.ConvertError.encoder("unexpected movie layout")
        let at = box.lowerBound
        let width = number(data, at + 20), patterns = number(data, at + 24)
        let packed = at + 28 + patterns * 8
        guard width == 4 || width == 8, packed <= box.upperBound else { throw unexpected }
        let total = (0..<patterns).reduce(0) { $0 + number(data, at + 28 + $1 * 8) }
        guard packed * 8 + total * width <= box.upperBound * 8 else { throw unexpected }
        for i in 0..<total {
            let byte = packed + i * width / 8
            let shift = UInt8(width == 4 && i % 2 == 0 ? 4 : 0), mask: UInt8 = width == 4 ? 0xF : 0xFF
            guard let new = order[Int(data[byte] >> shift & mask)] else { throw unexpected }
            data[byte] = data[byte] & ~(mask << shift) | UInt8(new) << shift
        }
    }

    private static func number(_ d: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= d.count else { return 0 }
        return Int(d[at]) << 24 | Int(d[at + 1]) << 16 | Int(d[at + 2]) << 8 | Int(d[at + 3])
    }
    private static func name(_ d: [UInt8], _ at: Int) -> String {
        guard at + 4 <= d.count else { return "" }
        return String(decoding: d[at..<at + 4], as: UTF8.self)
    }
    private static func children(of box: Range<Int>, in d: [UInt8]) -> [Range<Int>] {
        var found: [Range<Int>] = [], at = box.lowerBound + 8
        while at + 8 <= box.upperBound {
            let size = number(d, at)
            guard size >= 8, at + size <= box.upperBound else { break }
            found.append(at..<at + size)
            at += size
        }
        return found
    }
    private static func find(_ path: [String], in d: [UInt8]) -> Range<Int>? {
        var box = 0..<d.count
        for part in path.dropFirst() {
            guard let next = children(of: box, in: d).first(where: { name(d, $0.lowerBound + 4) == part }) else { return nil }
            box = next
        }
        return box
    }
}
