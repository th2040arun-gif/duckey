import CursorCore
import SwiftUI

/// What appears in the menu bar itself: an icon, optionally the theme name.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @AppStorage(Pref.menuBarIcon) private var icon = MenuBarIcon.themeArrow.rawValue
    @AppStorage(Pref.showNameInMenuBar) private var showName = false

    var body: some View {
        let style = MenuBarIcon(rawValue: icon) ?? .themeArrow
        let active = model.activeItem
        HStack(spacing: 4) {
            if style == .themeArrow, let image = active?.theme?.menuBarImage() {
                Image(nsImage: image)
            } else {
                Image(systemName: style.symbol)
            }
            if showName {
                Text(active?.name ?? "Off")
            }
        }
    }
}

/// The panel that drops down from the menu bar icon.
struct MenuBarPanel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    /// The drop-down's own window, so Open and Settings can close it.
    @State private var panelWindow: NSWindow?
    @AppStorage(Pref.menuShowsPreview) private var showPreview = true
    @AppStorage(Pref.menuShowsThemes) private var showThemes = true
    @AppStorage(Pref.menuShowsTurnOff) private var showTurnOff = true
    @AppStorage(Pref.menuShowsHelper) private var showHelper = true
    @AppStorage(Pref.menuShowsWallpaper) private var showWallpaper = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            UpdateBanner()
            if showPreview { activeCard }
            if showWallpaper { WallpaperMenuCard() }
            if showThemes { themeList }
            if showHelper { HelperCard() }
            footer
        }
        .padding(16)
        .frame(width: 320)
        .background(WindowReader { panelWindow = $0 })
        .background(GlassBackdrop(tint: 0.45))
        .preferredColorScheme(.dark)
        .onAppear { model.reload() }
    }

    private var header: some View {
        HStack {
            Logo(size: 15)
            Spacer()
            if model.activeURL != nil, showTurnOff {
                Button { model.reset() } label: { Label("Turn Off", systemImage: "power") }
                    .buttonStyle(AppButtonStyle(color: .sand, size: 12))
                    .help("Go back to the standard macOS cursors")
            }
        }
    }

    @ViewBuilder private var activeCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Saku.cream.opacity(0.85))
                Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1.5)
                if let arrow = model.activeItem?.theme.flatMap({ $0.cursors.first { $0.names.contains(KnownCursors.arrow) } ?? $0.cursors.first }) {
                    AnimatedCursor(cursor: arrow, size: 40)
                } else {
                    Image(systemName: "cursorarrow").font(.system(size: 26, weight: .bold)).foregroundStyle(Saku.night)
                }
            }
            .frame(width: 64, height: 64)
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.activeItem == nil ? "NOW USING" : "APPLIED NOW")
                    .font(Saku.body(10, .heavy)).foregroundStyle(Saku.teal)
                Text((model.activeItem?.name ?? "macOS cursors").uppercased())
                    .font(Saku.display(20)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                Text(model.activeItem?.author ?? "The standard system cursors")
                    .font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glass(cornerRadius: 22, shadow: false)
    }

    private var themeList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SWITCH THEME").font(Saku.body(10, .heavy)).foregroundStyle(Saku.muted).padding(.leading, 4)
            if model.themes.isEmpty {
                Text("No themes yet. Open Duckey to add one.")
                    .font(Saku.body(12)).foregroundStyle(Saku.muted).padding(8)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.themes) { item in
                        Button { model.apply(item) } label: {
                            ThemeRow(item: item, active: model.isActive(item), selected: model.isActive(item), compact: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(item.theme == nil)
                    }
                }
            }
            .frame(maxHeight: 220)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { openMain() } label: { Label("Open", systemImage: "macwindow") }
                .buttonStyle(AppButtonStyle(color: .teal, size: 12))
            Button { openSettings() } label: { Label("Settings", systemImage: "slider.horizontal.3") }
                .buttonStyle(AppButtonStyle(color: .sand, size: 12))
            Spacer()
            Button { NSApp.terminate(nil) } label: { Image(systemName: "xmark") }
                .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                .help("Quit Duckey (your theme stays applied while the helper runs)")
        }
    }

    private func openMain() {
        panelWindow?.close()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openSettings() {
        panelWindow?.close()
        NSApp.activate(ignoringOtherApps: true)
        // The standard action behind the app menu's "Settings…" item.
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}

/// Reports the NSWindow a SwiftUI view lives in (once, when it's added to one).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            DispatchQueue.main.async { [onWindow] in onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}
