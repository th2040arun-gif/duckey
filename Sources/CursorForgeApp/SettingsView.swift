import CursorCore
import SwiftUI

/// CursorForge → Settings… (⌘,): how the menu bar item looks and what its panel shows.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    @AppStorage(Pref.showInMenuBar) private var showInMenuBar = true
    @AppStorage(Pref.menuBarIcon) private var icon = MenuBarIcon.themeArrow.rawValue
    @AppStorage(Pref.showNameInMenuBar) private var showName = false
    @AppStorage(Pref.hideDockIcon) private var hideDock = false
    @AppStorage(Pref.menuShowsPreview) private var showPreview = true
    @AppStorage(Pref.menuShowsThemes) private var showThemes = true
    @AppStorage(Pref.menuShowsTurnOff) private var showTurnOff = true
    @AppStorage(Pref.menuShowsHelper) private var showHelper = true
    @AppStorage(Pref.palette) private var palette = Palette.system.rawValue
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @AppStorage(Pref.askEnabled) private var askEnabled = true
    @AppStorage(Pref.askShortcut) private var askShortcut = AskShortcut.optionSpace.rawValue
    @AppStorage(Pref.askModel) private var askModel = AskModel.sonnet.rawValue
    @State private var shortcutError: String?
    @State private var accessibilityOK = SelectionReader.isTrusted
    @State private var claudeSignedIn: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SectionTitle(text: "Ask Claude")
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "sparkle.magnifyingglass", title: "Ask about selected text",
                                   detail: "Select text in any app and press the shortcut.") {
                            Toggle("", isOn: $askEnabled)
                        }
                        SettingRow(icon: "keyboard", title: "Shortcut",
                                   detail: shortcutError ?? "Opens the ask bar under your selection.") {
                            Picker("", selection: $askShortcut) {
                                ForEach(AskShortcut.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            .frame(width: 130)
                        }
                        .disabled(!askEnabled)
                        SettingRow(icon: "cpu", title: "Model",
                                   detail: (AskModel(rawValue: askModel) ?? .sonnet).detail + ". Also changeable in the ask bar.") {
                            Picker("", selection: $askModel) {
                                ForEach(AskModel.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            .frame(width: 190)
                        }
                        .disabled(!askEnabled)
                        SettingRow(icon: accessibilityOK ? "checkmark.shield.fill" : "hand.raised.fill",
                                   title: "Accessibility",
                                   detail: accessibilityOK ? "Allowed: Duckey can read your selection."
                                                           : "Needed to read the text you select.") {
                            if !accessibilityOK {
                                Button("Allow…") { SelectionReader.requestPermission() }
                                    .buttonStyle(AppButtonStyle(color: .teal, size: 12))
                            }
                        }
                        SettingRow(icon: "person.crop.circle", title: "Claude sign-in",
                                   detail: claudeSignInText) {
                            Button("Check") { refreshClaudeStatus() }
                                .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                        }
                    }
                }

                SectionTitle(text: "Live Wallpapers")
                Panel(padding: 18) { WallpaperSettings() }

                SectionTitle(text: "Updates")
                Panel(padding: 18) { UpdateSettings() }

                SectionTitle(text: "Menu Bar")
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "menubar.rectangle", title: "Show in menu bar",
                                   detail: "Quick access at the top of the screen.") {
                            Toggle("", isOn: $showInMenuBar)
                        }
                        Group {
                            SettingRow(icon: "cursorarrow", title: "Icon", detail: "What appears in the menu bar.") {
                                Picker("", selection: $icon) {
                                    ForEach(MenuBarIcon.allCases) { option in
                                        Label(option.title, systemImage: option.symbol).tag(option.rawValue)
                                    }
                                }
                                .frame(width: 210)
                            }
                            SettingRow(icon: "textformat", title: "Show theme name",
                                       detail: "Write the active theme's name next to the icon.") {
                                Toggle("", isOn: $showName)
                            }
                            iconPreview
                        }
                        .disabled(!showInMenuBar)
                        .opacity(showInMenuBar ? 1 : 0.45)
                    }
                }

                SectionTitle(text: "Panel")
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "circle.circle", title: "Active theme preview", detail: "Animated bubble at the top.") {
                            Toggle("", isOn: $showPreview)
                        }
                        SettingRow(icon: "square.stack.fill", title: "Theme switcher", detail: "Apply any theme with one click.") {
                            Toggle("", isOn: $showThemes)
                        }
                        SettingRow(icon: "power", title: "Off button", detail: "Back to the macOS cursors.") {
                            Toggle("", isOn: $showTurnOff)
                        }
                        SettingRow(icon: "bolt.shield.fill", title: "Keep-applied switch", detail: "Control the background helper.") {
                            Toggle("", isOn: $showHelper)
                        }
                    }
                    .disabled(!showInMenuBar)
                    .opacity(showInMenuBar ? 1 : 0.45)
                }

                SectionTitle(text: "App")
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "paintpalette.fill", title: "Colour scheme", detail: palette == Palette.system.rawValue ? "Follows your macOS accent colour." : "The look of Duckey's windows.") {
                            HStack(spacing: 8) {
                                ForEach(Palette.allCases) { option in
                                    PaletteSwatch(palette: option, selected: palette == option.rawValue) {
                                        palette = option.rawValue
                                    }
                                }
                            }
                        }
                        SettingRow(icon: "dock.rectangle", title: "Hide Dock icon",
                                   detail: showInMenuBar ? "Run from the menu bar only." : "Turn on “Show in menu bar” first.") {
                            Toggle("", isOn: $hideDock)
                                .disabled(!showInMenuBar)
                        }
                        SettingRow(icon: "power.circle.fill", title: "Open at login",
                                   detail: loginError ?? "Start Duckey, and its menu bar icon, when you log in.") {
                            Toggle("", isOn: Binding(get: { openAtLogin }, set: setLogin))
                        }
                    }
                }
            }
            .padding(26)
        }
        .frame(width: 520, height: 640)
        .background(GlassBackdrop())
        .preferredColorScheme(.dark)
        .tint(Saku.teal)
        .toggleStyle(.switch)
        .onChange(of: hideDock) { DockIcon.apply(hidden: $0) }
        .onChange(of: showInMenuBar) { if !$0 && hideDock { hideDock = false } }
        .onChange(of: askEnabled) { _ in shortcutError = AskController.shared.configure() }
        .onChange(of: askShortcut) { _ in shortcutError = AskController.shared.configure() }
        .onAppear {
            accessibilityOK = SelectionReader.isTrusted
            shortcutError = AskController.shared.configure()
            refreshClaudeStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityOK = SelectionReader.isTrusted
        }
    }

    private var iconPreview: some View {
        HStack(spacing: 10) {
            Text("PREVIEW").font(Saku.body(10, .heavy)).foregroundStyle(Saku.muted)
            MenuBarLabel(model: model)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.55)))
        }
        .padding(.leading, 46)
    }

    private var claudeSignInText: String {
        switch claudeSignedIn {
        case true?: "Signed in: answers use your Claude account."
        case false?: "Not signed in. In Terminal, run: claude auth login"
        case nil: ClaudeRunner.executable == nil ? "Claude Code isn't installed." : "Checking…"
        }
    }

    private func refreshClaudeStatus() {
        claudeSignedIn = nil
        ClaudeRunner.checkSignedIn { claudeSignedIn = $0 }
    }

    private func setLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = nil
        } catch {
            loginError = "macOS refused: \(error.localizedDescription)"
        }
        openAtLogin = LoginItem.isEnabled
    }
}

/// A round colour chip for picking a palette.
struct PaletteSwatch: View {
    let palette: Palette
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let c = palette.colors
        Button(action: action) {
            ZStack {
                Circle().fill(LinearGradient(colors: [c.primary, c.panel], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().strokeBorder(.white, lineWidth: selected ? 4 : 2)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .black)).foregroundStyle(.white)
                } else if palette == .system {
                    // Marks the "follow macOS" swatch.
                    Image(systemName: "desktopcomputer").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: 34, height: 34)
            .background(Circle().fill(.black.opacity(0.3)).offset(y: 3))
        }
        .buttonStyle(.plain)
        .help(palette.title)
    }
}

/// Icon bubble + title/detail on the left, a control on the right.
struct SettingRow<Control: View>: View {
    let icon: String
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .glassCircle(tint: Saku.teal, shadow: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Saku.body(14, .heavy)).foregroundStyle(.white)
                Text(detail).font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(2)
            }
            Spacer(minLength: 8)
            control.labelsHidden()
        }
    }
}
