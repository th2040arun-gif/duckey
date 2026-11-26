import AppKit
import CursorCore
import SwiftUI

/// Shows a theme's cursor as the real pointer while the mouse is over a view,
/// inside CursorForge's window only. Nothing system-wide changes.
/// Used from the main thread only (SwiftUI hover callbacks and a main-run-loop timer).
final class TryOn {
    static let shared = TryOn()

    private var timer: Timer?
    private var frames: [NSCursor] = []
    private var index = 0
    private var active = false

    func begin(_ cursor: LoadedCursor) {
        end()
        frames = cursor.frameImages.map { image in
            let ns = NSImage(cgImage: image, size: cursor.pointSize)
            return NSCursor(image: ns, hotSpot: NSPoint(x: cursor.hotspot.x, y: cursor.hotspot.y))
        }
        guard let first = frames.first else { return }
        active = true
        index = 0
        first.push()
        if frames.count > 1 {
            timer = Timer.scheduledTimer(withTimeInterval: cursor.frameDuration, repeats: true) { [weak self] _ in
                self?.advance()
            }
        }
    }

    private func advance() {
        guard active, !frames.isEmpty else { return }
        NSCursor.pop()
        index = (index + 1) % frames.count
        frames[index].push()
    }

    func end() {
        timer?.invalidate()
        timer = nil
        if active { NSCursor.pop() }
        active = false
        frames = []
    }
}

extension View {
    /// While hovered, the pointer turns into `cursor`.
    func tryOn(_ cursor: LoadedCursor?) -> some View {
        onHover { inside in
            if inside, let cursor { TryOn.shared.begin(cursor) } else { TryOn.shared.end() }
        }
        .onDisappear { TryOn.shared.end() }
    }
}
