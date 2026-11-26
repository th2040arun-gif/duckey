import CoreGraphics
import Darwin
import Foundation

/// Thin wrapper around the undocumented WindowServer (CoreGraphics / SkyLight)
/// functions that register system-wide cursor images.
///
/// Apple does not publish these, so every symbol is looked up at runtime with
/// `dlsym`. If a future macOS removes or renames one, the lookup returns nil and
/// we report a clear error instead of crashing at launch.
enum PrivateAPI {
    typealias ConnectionID = Int32

    // MARK: Function signatures

    private typealias MainConnectionFn = @convention(c) () -> ConnectionID

    /// (connection, name, setGlobally, instantly, sizeInPoints, hotspot,
    ///  frameCount, frameDuration, images, outSeed) -> CGError
    private typealias RegisterFn = @convention(c) (
        ConnectionID, UnsafePointer<CChar>, Bool, Bool, CGSize, CGPoint,
        UInt, Double, CFArray, UnsafeMutablePointer<Int32>
    ) -> Int32

    /// (connection, name, outSize, outHotspot, outFrameCount, outFrameDuration, outImages) -> CGError
    private typealias CopyRegisteredFn = @convention(c) (
        ConnectionID, UnsafePointer<CChar>, UnsafeMutablePointer<CGSize>,
        UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<UInt>,
        UnsafeMutablePointer<Double>, UnsafeMutablePointer<Unmanaged<CFArray>?>
    ) -> Int32

    private typealias RemoveRegisteredFn = @convention(c) (ConnectionID, UnsafePointer<CChar>, Bool) -> Int32
    private typealias UnregisterAllFn = @convention(c) (ConnectionID) -> Int32

    // MARK: Symbol lookup

    private static let libraryPaths: [String] = [
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
    ]
    private static let libraries: [UnsafeMutableRawPointer] = libraryPaths.compactMap { dlopen($0, RTLD_LAZY) }

    private static func lookup<T>(_ names: [String], as _: T.Type) -> T? {
        for name in names {
            if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) { // RTLD_DEFAULT
                return unsafeBitCast(p, to: T.self)
            }
            for lib in libraries {
                if let p = dlsym(lib, name) { return unsafeBitCast(p, to: T.self) }
            }
        }
        return nil
    }

    private static let mainConnectionFn = lookup(["CGSMainConnectionID", "SLSMainConnectionID", "_CGSDefaultConnection"], as: MainConnectionFn.self)
    private static let registerFn = lookup(["CGSRegisterCursorWithImages", "SLSRegisterCursorWithImages"], as: RegisterFn.self)
    private static let copyRegisteredFn = lookup(["CGSCopyRegisteredCursorImages", "SLSCopyRegisteredCursorImages"], as: CopyRegisteredFn.self)
    private static let removeRegisteredFn = lookup(["CGSRemoveRegisteredCursor", "SLSRemoveRegisteredCursor"], as: RemoveRegisteredFn.self)
    private static let unregisterAllFn = lookup(["CoreCursorUnregisterAll"], as: UnregisterAllFn.self)

    // MARK: Wrapped calls

    static func availability() -> [(String, Bool)] {
        [
            ("MainConnectionID", mainConnectionFn != nil),
            ("RegisterCursorWithImages", registerFn != nil),
            ("CopyRegisteredCursorImages", copyRegisteredFn != nil),
            ("RemoveRegisteredCursor", removeRegisteredFn != nil),
            ("CoreCursorUnregisterAll", unregisterAllFn != nil),
        ]
    }

    static func connection() throws -> ConnectionID {
        guard let fn = mainConnectionFn else { throw CursorError.missingSystemFunction("MainConnectionID") }
        return fn()
    }

    static func register(name: String, sizeInPoints: CGSize, hotspot: CGPoint,
                         frameCount: Int, frameDuration: Double, images: [CGImage]) throws {
        guard let fn = registerFn else { throw CursorError.missingSystemFunction("RegisterCursorWithImages") }
        let cid = try connection()
        var seed: Int32 = 0
        let err = name.withCString {
            fn(cid, $0, true, true, sizeInPoints, hotspot, UInt(frameCount), frameDuration, images as CFArray, &seed)
        }
        if err != 0 { throw CursorError.systemCallFailed("register \(name)", err) }
    }

    struct Registered {
        let size: CGSize
        let hotspot: CGPoint
        let frameCount: Int
        let frameDuration: Double
        let imageCount: Int
    }

    static func registered(name: String) -> Registered? {
        registeredWithImages(name: name)?.0
    }

    static func registeredWithImages(name: String) -> (Registered, [CGImage])? {
        guard let fn = copyRegisteredFn, let cid = try? connection() else { return nil }
        var size = CGSize.zero, hot = CGPoint.zero
        var frames: UInt = 0, duration = 0.0
        var images: Unmanaged<CFArray>?
        let err = name.withCString { fn(cid, $0, &size, &hot, &frames, &duration, &images) }
        let array = images?.takeRetainedValue()
        guard err == 0, let cgImages = array as? [CGImage], !cgImages.isEmpty else { return nil }
        let info = Registered(size: size, hotspot: hot, frameCount: Int(frames),
                              frameDuration: duration, imageCount: cgImages.count)
        return (info, cgImages)
    }

    static func remove(name: String) {
        guard let fn = removeRegisteredFn, let cid = try? connection() else { return }
        _ = name.withCString { fn(cid, $0, true) } // true = remove globally, not just for this process
    }

    static func unregisterAll() throws {
        guard let fn = unregisterAllFn else { throw CursorError.missingSystemFunction("CoreCursorUnregisterAll") }
        let err = fn(try connection())
        if err != 0 { throw CursorError.systemCallFailed("unregister all", err) }
    }
}
