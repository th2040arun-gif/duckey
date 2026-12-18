import CursorCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    /// The window always opens on the home page.
    @State private var section = MainSection.initial
    @State private var wallSelection = WallSelection.library
    /// Off while one page's cards leave and before the next page's cards arrive.
    @State private var cardsVisible = false
    /// True while a page change is running, so extra clicks don't overlap it.
    @State private var switching = false

    private var showsWallpapers: Bool { section == .wallpapers }

    var body: some View {
        ZStack {
            if section == .home {
                HomeView { go(to: $0) }
                    .transition(.opacity)
            } else {
                splitView
                    .transition(.opacity)
            }
        }
        .environment(\.cardsVisible, cardsVisible)
        .background(GlassBackdrop())
        .onAppear {
            // The first page's cards arrive too.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { cardsVisible = true }
            #if DEBUG
            debugDemo()
            #endif
        }
        .tint(Saku.teal)
        .preferredColorScheme(.dark)
        .alert(item: $model.alert) { a in
            Alert(title: Text(a.title), message: Text(a.message))
        }
        .confirmationDialog(
            "Delete “\(model.pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }),
            presenting: model.pendingDelete
        ) { item in
            Button("Move to Trash", role: .destructive) { model.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(model.isActive(item)
                 ? "This theme is applied now, so your cursor will go back to the standard macOS cursors. You can restore the theme from the Trash."
                 : "The theme moves to the Trash, so you can restore it from there.")
        }
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: .duckeyGoHome)) { _ in go(to: .home) }
    }

    /// Changes page in two steps: the current cards slide away and fade, then the
    /// page swaps and its cards slide in, bounce into place and fade in.
    /// Going back home is the same thing in reverse.
    private func go(to target: MainSection) {
        guard target != section, !switching else { return }
        switching = true
        cardsVisible = false
        DispatchQueue.main.asyncAfter(deadline: .now() + CardMotion.leaveDuration) {
            withAnimation(.easeInOut(duration: 0.15)) { section = target }
            // Let the new page appear (with its cards hidden) before they come in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                cardsVisible = true
                switching = false
            }
        }
    }

    #if DEBUG
    /// CURSORFORGE_DEMO=cursors|wallpapers opens that card 2 s after launch and goes
    /// home 2 s later, so the animation can be captured with CURSORFORGE_SNAPSHOT.
    private func debugDemo() {
        guard let name = ProcessInfo.processInfo.environment["CURSORFORGE_DEMO"], let target = MainSection(rawValue: name) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { go(to: target) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { go(to: .home) }
    }
    #endif

    private var splitView: some View {
        NavigationSplitView {
            Sidebar(section: section, wallSelection: $wallSelection) { go(to: .home) }
                .navigationSplitViewColumnWidth(min: 250, ideal: 280)
        } detail: {
            ZStack {
                if showsWallpapers {
                    WallpaperDetailPane(selection: $wallSelection)
                } else if let item = model.selectedItem {
                    ThemeDetail(item: item)
                } else {
                    EmptyLibrary()
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if showsWallpapers {
                    Button { WallpaperLibrary.shared.chooseAndImport() } label: { Label("Import Wallpaper", systemImage: "plus") }
                        .help("Import videos or GIFs")
                    WallpaperToolbarToggle()
                } else {
                    Button { model.addTheme() } label: { Label("Add Theme", systemImage: "plus") }
                        .help("Add a theme folder to your library")
                    Button { model.reset() } label: { Label("Use macOS Cursors", systemImage: "arrow.uturn.backward") }
                        .help("Go back to the standard macOS cursors")
                        .disabled(model.activeURL == nil)
                }
            }
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    let section: MainSection
    @Binding var wallSelection: WallSelection
    let goHome: () -> Void

    var body: some View {
        // A custom list (not `List`) so the system selection highlight doesn't
        // fight the outlined "slot" selection style.
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Logo()
                    Spacer()
                    HomeButton(action: goHome)
                }
                .padding(.leading, 6).padding(.top, 4).padding(.bottom, 16)
                .cardEntrance(0, from: .leading, distance: 40)
                if section == .wallpapers {
                    WallpaperSidebar(selection: $wallSelection)
                } else {
                    themeList
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                UpdateBanner()
                if section == .wallpapers { WallpaperPowerCard() } else { HelperCard() }
            }
            .padding(12)
            .cardEntrance(3, from: .bottom, distance: 50)
        }
    }

    @ViewBuilder private var themeList: some View {
                Text("MY THEMES · \(model.themes.count)")
                    .font(Saku.body(11, .heavy))
                    .foregroundStyle(Saku.muted)
                    .padding(.leading, 6)
                    .cardEntrance(1, from: .leading, distance: 50)
                ForEach(Array(model.themes.enumerated()), id: \.element.id) { index, item in
                    Button { model.selection = item.id } label: {
                        ThemeRow(item: item, active: model.isActive(item), selected: model.selection == item.id)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Apply") { model.apply(item) }.disabled(item.theme == nil)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                        Divider()
                        Button("Delete Theme…", role: .destructive) { model.pendingDelete = item }
                    }
                    .cardEntrance(2 + index, from: .leading, distance: 60)
                }
    }
}

/// Toolbar start/stop for live wallpapers.
struct WallpaperToolbarToggle: View {
    @ObservedObject var library = WallpaperLibrary.shared

    var body: some View {
        Button { library.toggleRunning() } label: {
            Label(library.running ? "Stop All Wallpapers" : "Start Active Wallpaper",
                  systemImage: library.running ? "stop.fill" : "play.fill")
        }
        .help(library.running ? "Stop All Wallpapers" : "Start Active Wallpaper")
        .disabled(!library.hasAnythingToPlay)
    }
}

/// "CURSOR / FORGE" stacked sticker logo.
/// Classic wordmark: just the app name in the system font.
struct Logo: View {
    var size: CGFloat = 20

    var body: some View {
        Text("Duckey")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white)
    }
}

struct ThemeRow: View {
    let item: ThemeItem
    let active: Bool
    let selected: Bool
    var compact = false

    var body: some View {
        let slot: CGFloat = compact ? 38 : 48
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Saku.cream.opacity(0.85))
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1.5)
                if let arrow = item.theme?.cursors.first(where: { $0.names.contains(KnownCursors.arrow) }) ?? item.theme?.cursors.first {
                    AnimatedCursor(cursor: arrow, size: slot * 0.66)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .frame(width: slot, height: slot)
            .shadow(color: .black.opacity(0.25), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Saku.body(15, .heavy)).foregroundStyle(.white).lineLimit(1)
                Text(item.error == nil ? (item.author ?? "Unknown author") : "Can't be loaded")
                    .font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if active { Chip(systemImage: "bolt.fill", text: "On", color: .pink) }
        }
        .padding(compact ? 7 : 10)
        .background {
            if selected { Color.clear.glass(cornerRadius: 20, tint: Saku.teal, shadow: false) }
        }
        .contentShape(Rectangle())
    }
}

struct HelperCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("KEEP APPLIED").font(Saku.body(13, .heavy)).foregroundStyle(.white)
                    .lineLimit(1).fixedSize()
                Text(model.helperRunning ? "Fixes resets, runs at login" : "Off: may revert after sleep")
                    .font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(2)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { model.helperRunning }, set: { model.setHelper($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Saku.teal)
        }
        .padding(12)
        .glass(cornerRadius: 22, shadow: false)
    }
}

// MARK: - Detail

struct ThemeDetail: View {
    @EnvironmentObject var model: AppModel
    let item: ThemeItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Hero(item: item)
                    .cardEntrance(1)
                if let theme = item.theme {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        SectionTitle(text: "Cursors")
                        Text("Hover a card to try it on")
                            .font(Saku.body(14, .semibold)).foregroundStyle(Saku.muted)
                    }
                    .cardEntrance(2)
                    Panel(padding: 22) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 16)], alignment: .leading, spacing: 20) {
                            ForEach(Array(theme.displayCursors.enumerated()), id: \.offset) { _, cursor in
                                CursorTile(cursor: cursor, tint: theme.tint)
                            }
                        }
                    }
                    .cardEntrance(3)
                } else if let error = item.error {
                    Panel { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Saku.sand) }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(item.name)
    }
}

struct Hero: View {
    @EnvironmentObject var model: AppModel
    let item: ThemeItem

    var body: some View {
        let active = model.isActive(item)
        let arrow = item.theme?.cursors.first(where: { $0.names.contains(KnownCursors.arrow) }) ?? item.theme?.cursors.first

        Panel(padding: 26) {
            HStack(alignment: .center, spacing: 26) {
                // Sticker-style preview bubble.
                ZStack {
                    Circle().fill(Saku.cream.opacity(0.85))
                    Circle().strokeBorder(.white.opacity(0.75), lineWidth: 2)
                    if let arrow { AnimatedCursor(cursor: arrow, size: 92) }
                }
                .frame(width: 140, height: 140)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                .tryOn(arrow)
                .help("Hover to try it on")

                VStack(alignment: .leading, spacing: 12) {
                    if active {
                        Chip(systemImage: "checkmark.seal.fill", text: "Applied now", color: .teal)
                    }
                    Text(item.name.uppercased())
                        .font(Saku.display(40))
                        .foregroundStyle(.white)
                        .shadow(color: .white.opacity(0.35), radius: 6)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(item.author ?? "Unknown author")
                        .font(Saku.body(15, .semibold))
                        .foregroundStyle(Saku.muted)
                    if let theme = item.theme {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { chips(theme) }
                            VStack(alignment: .leading, spacing: 8) { chips(theme) }
                        }
                    }
                }

                Spacer(minLength: 10)

                VStack(spacing: 14) {
                    Button { model.apply(item) } label: {
                        Label(active ? "Reapply" : "Apply Theme", systemImage: active ? "arrow.clockwise" : "wand.and.stars")
                    }
                    .buttonStyle(AppButtonStyle(color: .teal, size: 14))
                    .keyboardShortcut(.defaultAction)
                    .disabled(item.theme == nil || model.busy)

                    if active {
                        Button { model.reset() } label: { Label("Turn Off", systemImage: "power") }
                            .buttonStyle(AppButtonStyle(color: .sand, size: 13))
                    }
                    Button { model.pendingDelete = item } label: { Label("Delete", systemImage: "trash") }
                        .buttonStyle(AppButtonStyle(color: .grey, size: 13))
                        .help("Move this theme to the Trash")
                        .disabled(model.busy)
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder private func chips(_ theme: LoadedTheme) -> some View {
        Chip(systemImage: "square.grid.2x2.fill", text: "\(theme.cursors.count) designs")
        Chip(systemImage: "cursorarrow.rays", text: "\(theme.allNames.count) types")
        if let longest = theme.cursors.map(\.frames).max(), longest > 1 {
            Chip(systemImage: "sparkles", text: "Animated", color: .pink)
        }
    }
}

// MARK: - Empty state

struct EmptyLibrary: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 22) {
            Logo(size: 28)
            Text("Make your cursor cute.").font(Saku.display(24)).foregroundStyle(.white)
            Text("Add a theme folder to start your collection.").font(Saku.body(15)).foregroundStyle(Saku.muted)
            Button { model.addTheme() } label: { Label("Add Theme", systemImage: "plus") }
                .buttonStyle(AppButtonStyle(color: .teal, size: 14))
        }
        .cardEntrance(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
