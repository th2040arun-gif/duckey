import AppKit
import CursorCore
import Foundation

/// Background agent started by launchd at login.
///
/// macOS throws away custom cursors at login and occasionally afterwards
/// (waking from sleep, display changes, switching users). This process
/// re-applies the active theme whenever that happens.
final class Helper {
    private var theme: LoadedTheme?
    private var timer: Timer?

    func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        print("[\(stamp)] \(message)")
        fflush(stdout)
    }

    /// Re-reads config.json and applies (or clears) the theme it names.
    func reload() {
        guard let path = Config.load().activeTheme else {
            if theme != nil { log("No active theme; leaving system cursors in place.") }
            theme = nil
            if SystemDefaults.saveIfPristine(activeTheme: nil) { log("Saved a copy of the macOS cursors.") }
            return
        }
        do {
            let loaded = try LoadedTheme.load(from: URL(fileURLWithPath: path))
            // At login macOS has just restored its own cursors: if Duckey has no
            // usable copy of them yet, save one before the theme covers them,
            // so Turn Off works without logging out again.
            if SystemDefaults.saveIfPristine(activeTheme: loaded) { log("Saved a copy of the macOS cursors.") }
            theme = loaded
            try CursorEngine.applySavingDefaults(loaded)
            log("Applied “\(loaded.name)”.")
        } catch {
            theme = nil
            log("Couldn't apply \(path): \(error)")
        }
    }

    /// Re-applies only if macOS has dropped the theme.
    func ensureApplied(reason: String) {
        guard let theme, !CursorEngine.isApplied(theme) else { return }
        do {
            try CursorEngine.apply(theme)
            log("Re-applied “\(theme.name)” after \(reason).")
        } catch {
            log("Re-apply after \(reason) failed: \(error)")
        }
    }

    func start() {
        log("CursorForge helper started (pid \(getpid())).")
        reload()

        DistributedNotificationCenter.default().addObserver(
            forName: AppPaths.reapplyNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reload() }

        let ws = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, String)] = [
            (NSWorkspace.didWakeNotification, "wake"),
            (NSWorkspace.screensDidWakeNotification, "screen wake"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "user switch"),
            (NSWorkspace.activeSpaceDidChangeNotification, "space change"),
        ]
        for (name, reason) in events {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Give WindowServer a moment to finish its own cursor reset first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.ensureApplied(reason: reason) }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.ensureApplied(reason: "display change") }
        }

        // Safety net for resets we don't get a notification for. The check is a
        // single cheap lookup, so every 10 seconds costs effectively nothing.
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.ensureApplied(reason: "periodic check")
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited) // no Dock icon, no menu bar
let helper = Helper()
helper.start()
app.run()
