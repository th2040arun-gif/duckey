#if DEBUG
import AppKit

/// Debug builds only: `CURSORFORGE_SNAPSHOT=/path/out.png` makes the app save a
/// picture of its own window after launch. Handy for checking the layout
/// without granting Screen Recording permission.
enum DebugSnapshot {
    static func scheduleIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["CURSORFORGE_SNAPSHOT"] else { return }
        let delay = Double(ProcessInfo.processInfo.environment["CURSORFORGE_SNAPSHOT_DELAY"] ?? "") ?? 2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            print("snapshot: windows=\(NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) \($0.frame)" })")
            fflush(stdout)
            // CURSORFORGE_SNAPSHOT_WINDOW=desktop captures the live wallpaper window instead.
            let wantDesktop = ProcessInfo.processInfo.environment["CURSORFORGE_SNAPSHOT_WINDOW"] == "desktop"
            guard let window = NSApp.windows.first(where: {
                $0.isVisible && $0.frame.width > 300 && ($0 is DesktopWindow) == wantDesktop
            }) else { return }
            if ProcessInfo.processInfo.environment["CURSORFORGE_DUMP"] != nil, let root = window.contentView {
                func walk(_ v: NSView, _ depth: Int) {
                    if let s = v as? NSScrollView {
                        print("\(String(repeating: " ", count: depth))\(type(of: s)) frame=\(s.frame) docH=\(s.documentView?.frame.height ?? -1) origin=\(s.contentView.bounds.origin) insets=\(s.contentInsets)")
                    }
                    v.subviews.forEach { walk($0, depth + 1) }
                }
                print("window frame \(window.frame) content \(root.frame)")
                walk(root, 0)
                fflush(stdout)
            }
            // A process may capture its own windows without Screen Recording
            // permission. The function is deprecated in the SDK, so look it up.
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
               let image = unsafeBitCast(sym, to: Capture.self)(.null, 1 << 3 /* including window */,
                                                                UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                return
            }
            guard let view = window.contentView?.superview,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
#endif
