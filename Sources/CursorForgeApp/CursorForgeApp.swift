import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        let inMenuBar = defaults.object(forKey: Pref.showInMenuBar) as? Bool ?? true
        // A Dock-less app with no menu bar item would be unreachable, so only hide the Dock icon with the menu bar item on.
        if inMenuBar && defaults.bool(forKey: Pref.hideDockIcon) { DockIcon.apply(hidden: true) }
        // Global "ask Claude about the selection" shortcut.
        AskController.shared.configure()
        // Look for new releases on GitHub (at launch, then daily).
        Updater.shared.startAutomaticChecks()
        // Resume live wallpapers that were playing when Duckey last quit.
        WallpaperLibrary.shared.start()
        LockScreen.shared.start()
    }

    /// Clicking the Dock icon (or reopening from Finder) with no window open shows the main window again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }

    /// Right-clicking the Dock icon: turn the custom cursor off in one click.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let model = AppModel.shared
        model.reload()
        let menu = NSMenu()
        if let active = model.activeItem {
            let item = NSMenuItem(title: "Turn Off “\(active.name)”", action: #selector(turnOff), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: "Using macOS Cursors", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        let wallpapers = WallpaperLibrary.shared
        if wallpapers.hasAnythingToPlay {
            menu.addItem(.separator())
            let item = NSMenuItem(title: wallpapers.running ? "Stop All Wallpapers" : "Start Active Wallpaper",
                                  action: #selector(toggleWallpapers), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: wallpapers.running ? "stop.fill" : "play.fill", accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func turnOff() { AppModel.shared.reset() }
    @objc private func toggleWallpapers() { WallpaperLibrary.shared.toggleRunning() }

    /// Keep running in the menu bar after the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct CursorForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @AppStorage(Pref.showInMenuBar) private var showInMenuBar = true

    var body: some Scene {
        // A single-instance Window (not a WindowGroup): "Open" from the menu bar brings the
        // existing window forward, or reopens it if closed, instead of stacking new copies.
        Window("Duckey", id: "main") {
            PaletteScope { mainContent }
                .environmentObject(model)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.reload() // pick up changes made from the command line or the menu bar
                }
                #if DEBUG
                .onAppear { DebugSnapshot.scheduleIfRequested() }
                #endif
        }
        .defaultSize(width: 1000, height: 660)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.shared.check() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Theme…") { model.addTheme() }.keyboardShortcut("o")
                Button("Import Wallpaper…") { WallpaperLibrary.shared.chooseAndImport() }.keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Delete Theme…") { model.pendingDelete = model.selectedItem }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selectedItem == nil)
            }
            CommandGroup(after: .newItem) {
                Button("Home") { NotificationCenter.default.post(name: .duckeyGoHome, object: nil) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Show Themes Folder") { model.revealThemesFolder() }
                Button("Use macOS Cursors") { model.reset() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra(isInserted: $showInMenuBar) {
            PaletteScope { MenuBarPanel(model: model) }
                .environmentObject(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            PaletteScope { SettingsView() }
                .environmentObject(model)
        }
    }

    @ViewBuilder private var mainContent: some View {
        #if DEBUG
        // Debug builds: CURSORFORGE_PREVIEW=menu|settings shows that view in the main
        // window, so it can be captured with CURSORFORGE_SNAPSHOT.
        switch ProcessInfo.processInfo.environment["CURSORFORGE_PREVIEW"] {
        case "menu": MenuBarPanel(model: model).fixedSize()
        case "settings": SettingsView()
        case "ask": AskView(session: AskSession.preview, onClose: {}, onResize: { _ in }).padding(30)
        case "wallpaper":
            let lib = WallpaperLibrary.shared
            WallpaperDetailPane(selection: .constant(lib.wallpapers.first.map { .wallpaper($0.id) } ?? .library))
                .background(GlassBackdrop()).preferredColorScheme(.dark)
        case "lockscreen":
            if let first = WallpaperLibrary.shared.wallpapers.first {
                Panel(padding: 18) { LockScreenRow(wallpaper: first) }.padding(28)
                    .background(GlassBackdrop()).preferredColorScheme(.dark)
            }
        case "playlist":
            let lib = WallpaperLibrary.shared
            WallpaperDetailPane(selection: .constant(lib.playlists.first.map { .playlist($0.id) } ?? .library))
                .background(GlassBackdrop()).preferredColorScheme(.dark)
        case "displays":
            WallpaperDetailPane(selection: .constant(.displays)).background(GlassBackdrop()).preferredColorScheme(.dark)
        default: ContentView()
        }
        #else
        ContentView()
        #endif
    }
}
