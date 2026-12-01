import AppKit
import ApplicationServices

/// Reads the text selected in whichever app is in front, and where it is on screen.
/// Both routes need the Accessibility permission (System Settings → Privacy & Security).
enum SelectionReader {
    struct Selection {
        let text: String
        /// Selection bounds in AppKit screen coordinates (origin bottom-left), when the app reports them.
        let bounds: CGRect?
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's "allow Accessibility" prompt (once) and opens the right settings pane.
    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Tries the app's accessibility info first (exact text and position); if the app
    /// doesn't expose it (common in browsers and Electron apps), copies the selection
    /// with ⌘C and then puts your clipboard back the way it was.
    static func read() -> Selection? {
        if let viaAX = readViaAccessibility(), !viaAX.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return viaAX
        }
        if let copied = readViaCopy(), !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Selection(text: copied, bounds: nil)
        }
        return nil
    }

    private static func readViaAccessibility() -> Selection? {
        let system = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else { return nil }
        let element = focusedRef as! AXUIElement

        var textRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &textRef) == .success,
              let text = textRef as? String else { return nil }

        var bounds: CGRect?
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef {
            var boundsRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeRef, &boundsRef) == .success,
               let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() {
                var rect = CGRect.zero
                if AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect), rect.width > 0 || rect.height > 0 {
                    bounds = flip(rect)
                }
            }
        }
        return Selection(text: text, bounds: bounds)
    }

    /// Accessibility uses top-left-origin coordinates; AppKit windows use bottom-left.
    private static func flip(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func readViaCopy() -> String? {
        let board = NSPasteboard.general
        // Save everything on the clipboard so it can be restored afterwards.
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        let before = board.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let cKey: CGKeyCode = 8 // "c"
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        // Wait (briefly) for the front app to put the selection on the clipboard.
        let deadline = Date().addingTimeInterval(0.5)
        while board.changeCount == before && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard board.changeCount != before else {
            // A slow app (Electron, remote desktop) may still copy after we gave
            // up; put the user's clipboard back if that happens soon after.
            restoreAfterLateCopy(saved, before: before, until: Date().addingTimeInterval(2))
            return nil
        }
        let text = board.string(forType: .string)
        restore(saved, ifUnchangedSince: board.changeCount)
        return text
    }

    /// Puts the saved clipboard back, unless something else (a clipboard manager,
    /// the user) has written to it since the copy at `count`.
    private static func restore(_ saved: [[(NSPasteboard.PasteboardType, Data)]], ifUnchangedSince count: Int) {
        let board = NSPasteboard.general
        guard board.changeCount == count else { return }
        board.clearContents()
        let items = saved.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { board.writeObjects(items) }
    }

    private static func restoreAfterLateCopy(_ saved: [[(NSPasteboard.PasteboardType, Data)]], before: Int, until: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let board = NSPasteboard.general
            if board.changeCount == before + 1 {
                restore(saved, ifUnchangedSince: board.changeCount)
            } else if board.changeCount == before, Date() < until {
                restoreAfterLateCopy(saved, before: before, until: until)
            }
            // Changed more than once: someone else wrote too; leave it alone.
        }
    }
}
