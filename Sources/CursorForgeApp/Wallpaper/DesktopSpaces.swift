import AppKit

/// Which desktops (Spaces) each display has, and putting a window on one of them.
///
/// Apple doesn't publish these functions, so they're looked up when the app runs. If
/// macOS ever drops one, `all` returns nil and wallpapers use one shared window.
@MainActor
enum DesktopSpaces {
    typealias ID = UInt64

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias MoveWindows = @convention(c) (Int32, CFArray, UInt64) -> Void

    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func lookup<T>(_ name: String, _: T.Type) -> T? {
        library.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: T.self) }
    }
    private static let connection = lookup("SLSMainConnectionID", MainConnection.self)?()
    private static let copySpaces = lookup("SLSCopyManagedDisplaySpaces", CopySpaces.self)
    private static let spacesForWindows = lookup("SLSCopySpacesForWindows", SpacesForWindows.self)
    private static let moveWindows = lookup("SLSMoveWindowsToManagedSpace", MoveWindows.self)

    /// The ordinary desktops (not full-screen apps) of every display, by display UUID.
    /// Nil if macOS can't tell.
    static func all() -> [String: [ID]]? {
        guard let connection, let copySpaces, spacesForWindows != nil, moveWindows != nil,
              let displays = copySpaces(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        var found: [String: [ID]] = [:]
        for display in displays {
            guard let name = display["Display Identifier"] as? String, let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            let desktops = spaces.filter { $0["type"] as? Int == 0 }.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
            // "Main" stands for all displays when "Displays have separate Spaces" is off.
            for id in name == "Main" ? NSScreen.screens.map(\.displayUUID) : [name] { found[id] = desktops }
        }
        return found
    }

    /// Puts a window on one desktop only. Returns whether it's there.
    static func put(_ window: NSWindow, on space: ID) -> Bool {
        guard let connection, let spacesForWindows, let moveWindows else { return false }
        let list = [NSNumber(value: window.windowNumber)] as CFArray
        func isThere() -> Bool {
            (spacesForWindows(connection, 7, list)?.takeRetainedValue() as? [NSNumber])?.map(\.uint64Value) == [space]
        }
        if isThere() { return true }
        moveWindows(connection, list, space)
        return isThere()
    }
}
