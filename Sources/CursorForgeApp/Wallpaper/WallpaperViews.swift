import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// The main window's pages: the home page and its two parts.
enum MainSection: String, CaseIterable, Identifiable {
    case home, cursors, wallpapers
    var id: String { rawValue }

    /// Home, except in debug builds started with CURSORFORGE_SECTION=cursors|wallpapers.
    static var initial: MainSection {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["CURSORFORGE_SECTION"], let section = MainSection(rawValue: s) { return section }
        #endif
        return .home
    }
}

extension Notification.Name {
    /// Sent by the Go → Home menu command.
    static let duckeyGoHome = Notification.Name("duckeyGoHome")
}

/// What the Wallpapers detail pane shows.
enum WallSelection: Hashable {
    case library, displays, wallpaper(UUID), playlist(UUID)
}

// MARK: - Sidebar

struct WallpaperSidebar: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @Binding var selection: WallSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LIVE WALLPAPERS").font(Saku.body(11, .heavy)).foregroundStyle(Saku.muted).padding(.leading, 6)
                .cardEntrance(1, from: .leading, distance: 50)
            row(.library, icon: "photo.stack.fill", title: "Library",
                detail: library.importing > 0 ? "Importing \(library.importing)…" : "\(library.wallpapers.count) videos")
                .cardEntrance(2, from: .leading, distance: 60)
            row(.displays, icon: "display.2", title: "Displays",
                detail: library.state.perDisplay ? "Different on each display" : "Same on every display")
                .cardEntrance(3, from: .leading, distance: 60)

            HStack {
                Text("PLAYLISTS · \(library.playlists.count)").font(Saku.body(11, .heavy)).foregroundStyle(Saku.muted)
                Spacer()
                Button { selection = .playlist(library.createPlaylist()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .help("New Playlist")
            }
            .padding(.horizontal, 6).padding(.top, 10)
            .cardEntrance(4, from: .leading, distance: 50)
            if library.playlists.isEmpty {
                Text("Create ordered playlists for your wallpapers.")
                    .font(Saku.body(11)).foregroundStyle(Saku.muted).padding(.horizontal, 6)
                    .cardEntrance(5, from: .leading, distance: 50)
            }
            ForEach(Array(library.playlists.enumerated()), id: \.element.id) { index, p in
                row(.playlist(p.id), icon: "list.bullet.rectangle.fill", title: p.name,
                    detail: "\(p.items.count) videos · \(advanceTitle(p.advanceSeconds))")
                    .contextMenu {
                        Button("Play on All Displays") { library.show(.playlist(p.id)) }.disabled(p.items.isEmpty)
                        Divider()
                        Button("Delete Playlist", role: .destructive) {
                            if selection == .playlist(p.id) { selection = .library }
                            library.removePlaylist(p.id)
                        }
                    }
                    .cardEntrance(5 + index, from: .leading, distance: 60)
            }
        }
    }

    private func row(_ target: WallSelection, icon: String, title: String, detail: String) -> some View {
        Button { selection = target } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .glassCircle(tint: Saku.teal, shadow: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Saku.body(15, .heavy)).foregroundStyle(.white).lineLimit(1)
                    Text(detail).font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background {
                if selection == target || (target == .library && isWallpaperSelected) {
                    Color.clear.glass(cornerRadius: 20, tint: Saku.teal, shadow: false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var isWallpaperSelected: Bool { if case .wallpaper = selection { true } else { false } }
}

func advanceTitle(_ seconds: Int) -> String {
    switch seconds {
    case 0: "each video once"
    case 60: "every minute"
    case 3600: "every hour"
    default: "every \(seconds / 60) min"
    }
}

/// Sidebar footer card: the master switch for live wallpapers.
struct WallpaperPowerCard: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @ObservedObject var engine = WallpaperEngine.shared

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("LIVE WALLPAPER").font(Saku.body(13, .heavy)).foregroundStyle(.white).lineLimit(1).fixedSize()
                Text(status).font(Saku.body(11, .medium)).foregroundStyle(Saku.muted).lineLimit(2)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { library.running }, set: { library.setRunning($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Saku.teal)
                .disabled(!library.hasAnythingToPlay)
        }
        .padding(12)
        .glass(cornerRadius: 22, shadow: false)
    }

    private var status: String {
        if !library.hasAnythingToPlay { return "Pick a wallpaper to start" }
        if !library.running { return "Stopped" }
        if let reason = engine.pauseReason { return "Paused: \(reason.lowercased())" }
        let names = engine.nowShowing.compactMap { library.wallpaper($0)?.name }
        return names.isEmpty ? "Playing" : "Playing \(names.joined(separator: ", "))"
    }
}

// MARK: - Detail router

struct WallpaperDetailPane: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @Binding var selection: WallSelection

    var body: some View {
        Group {
            switch selection {
            case .library: LibraryView(selection: $selection)
            case .displays: DisplaysView()
            case .wallpaper(let id):
                if let w = library.wallpaper(id) { WallpaperDetail(wallpaper: w, selection: $selection) }
                else { LibraryView(selection: $selection) }
            case .playlist(let id):
                if let p = library.playlist(id) { PlaylistDetail(playlist: p, selection: $selection).id(p.id) }
                else { LibraryView(selection: $selection) }
            }
        }
        .alert(item: $library.alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @ObservedObject var engine = WallpaperEngine.shared
    @Binding var selection: WallSelection
    @State private var dropTargeted = false
    @State private var pendingDelete: Wallpaper?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 16) {
                    SectionTitle(text: "Wallpapers")
                    if library.importing > 0 { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { library.chooseAndImport() } label: { Label("Import", systemImage: "plus") }
                        .buttonStyle(AppButtonStyle(color: .teal, size: 13))
                        .help("Import videos or GIFs")
                }
                .cardEntrance(1)
                if library.wallpapers.isEmpty {
                    emptyState.cardEntrance(2)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 18)], alignment: .leading, spacing: 18) {
                        ForEach(Array(library.wallpapers.enumerated()), id: \.element.id) { index, w in
                            Button { selection = .wallpaper(w.id) } label: {
                                WallpaperCard(wallpaper: w, live: engine.nowShowing.contains(w.id) && library.running)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(for: w) }
                            .cardEntrance(2 + index)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 30).strokeBorder(Saku.teal, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .padding(12).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(providers) { library.importFiles($0) }
            return true
        }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { w in
            Button("Move to Trash", role: .destructive) { library.remove(w.id) }
        } message: { _ in Text("It's also removed from playlists and displays.") }
    }

    private var emptyState: some View {
        Panel(padding: 40) {
            VStack(spacing: 16) {
                Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 44, weight: .bold)).foregroundStyle(.white)
                Text("No wallpaper imported").font(Saku.display(22)).foregroundStyle(.white)
                Text("Drop videos or GIFs here, or import them. They play on your desktop, under your icons.")
                    .font(Saku.body(14)).foregroundStyle(Saku.muted).multilineTextAlignment(.center)
                Button { library.chooseAndImport() } label: { Label("Import Video or GIF", systemImage: "plus") }
                    .buttonStyle(AppButtonStyle(color: .teal, size: 14))
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func menu(for w: Wallpaper) -> some View {
        SetWallpaperMenuItems(source: .wallpaper(w.id))
        if LockScreen.isSupported {
            Button("Use on Lock Screen") { selection = .wallpaper(w.id); LockScreen.shared.use(w) }
        }
        AddToPlaylistMenu(wallpaperID: w.id)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([w.videoURL]) }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = w }
    }
}

/// Reads dropped file URLs.
func loadURLs(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []
    for p in providers where p.canLoadObject(ofClass: URL.self) {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { lock.lock(); urls.append(url); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { MainActor.assumeIsolated { done(urls) } }
}

/// Thumbnail card in the library grid.
struct WallpaperCard: View {
    let wallpaper: Wallpaper
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Thumbnail(wallpaper: wallpaper)
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if live { Chip(systemImage: "bolt.fill", text: "On", color: .pink).padding(8) }
                }
            HStack(spacing: 6) {
                Text(wallpaper.name).font(Saku.body(14, .heavy)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 4)
                Chip(systemImage: wallpaper.fromGIF ? "sparkles" : "clock", text: wallpaper.durationText)
            }
        }
        .padding(10)
        .glass(cornerRadius: 24, shadow: false)
        .contentShape(Rectangle())
    }
}

/// A wallpaper's thumbnail, rotated and fitted like on the desktop.
struct Thumbnail: View {
    let wallpaper: Wallpaper

    var body: some View {
        GeometryReader { geo in
            let turns = wallpaper.quarterTurns % 4
            let size = turns % 2 == 0 ? geo.size : CGSize(width: geo.size.height, height: geo.size.width)
            ZStack {
                Color(nsColor: NSColor(rgb: wallpaper.background))
                if let image = ThumbnailCache.image(for: wallpaper) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: wallpaper.fit == .fill ? .fill : .fit)
                        .frame(width: size.width, height: size.height)
                        .modifier(StretchIf(on: wallpaper.fit == .stretch, size: size))
                        .rotationEffect(.degrees(Double(wallpaper.rotationDegrees)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private struct StretchIf: ViewModifier {
        let on: Bool
        let size: CGSize
        func body(content: Content) -> some View {
            if on { content.aspectRatio(nil, contentMode: .fill).frame(width: size.width, height: size.height) } else { content }
        }
    }
}

@MainActor
enum ThumbnailCache {
    private static var images: [UUID: NSImage] = [:]
    static func image(for w: Wallpaper) -> NSImage? {
        if let image = images[w.id] { return image }
        let image = NSImage(contentsOf: w.thumbnailURL)
        images[w.id] = image
        return image
    }
}

// MARK: - Menus shared by several views

/// "Set as Wallpaper" items: all displays, or one display when several are connected.
struct SetWallpaperMenuItems: View {
    let source: WallpaperSource
    @ObservedObject var library = WallpaperLibrary.shared

    var body: some View {
        let displays = DisplayInfo.current
        Button("Set on All Displays") { library.show(source) }
        if displays.count > 1 {
            ForEach(displays) { d in
                Button("Set on \(d.name)") { library.show(source, on: d.id) }
            }
        }
    }
}

struct AddToPlaylistMenu: View {
    let wallpaperID: UUID
    @ObservedObject var library = WallpaperLibrary.shared

    var body: some View {
        Menu("Add to Playlist") {
            ForEach(library.playlists) { p in
                Button(p.name) {
                    var copy = p
                    copy.items.append(wallpaperID)
                    library.updatePlaylist(copy)
                }
            }
            if !library.playlists.isEmpty { Divider() }
            Button("New Playlist") { library.createPlaylist(items: [wallpaperID]) }
        }
    }
}

/// The "Set as Wallpaper" button: a plain button with one display, a menu with several.
struct SetWallpaperButton: View {
    let source: WallpaperSource
    var title = "Set as Wallpaper"
    var disabled = false
    @ObservedObject var library = WallpaperLibrary.shared

    var body: some View {
        if DisplayInfo.current.count > 1 {
            Menu { SetWallpaperMenuItems(source: source) } label: { Label(title, systemImage: "play.fill") }
                .menuStyle(.borderlessButton).menuIndicator(.visible)
                .fixedSize()
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7).fill(Saku.teal.opacity(0.55)))
                .glass(cornerRadius: 7, shadow: false)
                .disabled(disabled)
        } else {
            Button { library.show(source) } label: { Label(title, systemImage: "play.fill") }
                .buttonStyle(AppButtonStyle(color: .teal, size: 14))
                .disabled(disabled)
        }
    }
}

// MARK: - Wallpaper detail

struct WallpaperDetail: View {
    let wallpaper: Wallpaper
    @Binding var selection: WallSelection
    @ObservedObject var library = WallpaperLibrary.shared
    @ObservedObject var engine = WallpaperEngine.shared
    @State private var name = ""
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button { selection = .library } label: { Label("Library", systemImage: "chevron.left") }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                    .cardEntrance(1, from: .leading, distance: 40)

                Panel(padding: 22) {
                    HStack(alignment: .top, spacing: 24) {
                        LivePreview(wallpaper: wallpaper)
                            .aspectRatio(screenAspect, contentMode: .fit)
                            .frame(maxWidth: 460)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
                            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)

                        VStack(alignment: .leading, spacing: 14) {
                            if engine.nowShowing.contains(wallpaper.id) && library.running {
                                Chip(systemImage: "checkmark.seal.fill", text: "On your desktop", color: .teal)
                            }
                            TextField("Name", text: $name)
                                .textFieldStyle(.plain)
                                .font(Saku.display(28)).foregroundStyle(.white)
                                .onSubmit { library.rename(wallpaper.id, to: name) }
                            HStack(spacing: 8) {
                                Chip(systemImage: "clock", text: wallpaper.durationText)
                                Chip(systemImage: "aspectratio", text: wallpaper.sizeText)
                                if wallpaper.fromGIF { Chip(systemImage: "sparkles", text: "From GIF", color: .pink) }
                            }
                            SetWallpaperButton(source: .wallpaper(wallpaper.id))
                            HStack(spacing: 8) {
                                Menu {
                                    AddToPlaylistMenu(wallpaperID: wallpaper.id)
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([wallpaper.videoURL]) }
                                } label: { Label("More", systemImage: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).fixedSize()
                                Button { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                            }
                        }
                        .frame(minWidth: 220, alignment: .leading)
                    }
                }
                .cardEntrance(2)

                SectionTitle(text: "Playback").cardEntrance(3)
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: wallpaper.fit.symbol, title: "Fit", detail: fitDetail) {
                            Picker("", selection: Binding(get: { wallpaper.fit }, set: { var w = wallpaper; w.fit = $0; library.update(w) })) {
                                ForEach(WallpaperFit.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).frame(width: 300)
                        }
                        SettingRow(icon: "paintpalette.fill", title: "Fit background color",
                                   detail: "Fills the space around the video with “Fit Video”.") {
                            ColorPicker("", selection: Binding(
                                get: { Color(nsColor: NSColor(rgb: wallpaper.background)) },
                                set: { var w = wallpaper; w.background = NSColor($0).rgbValue; library.update(w) }),
                                supportsOpacity: false)
                        }
                        .disabled(wallpaper.fit != .fit)
                        SettingRow(icon: "rotate.right.fill", title: "Rotation", detail: "Turned \(wallpaper.rotationDegrees)° clockwise.") {
                            HStack(spacing: 8) {
                                Button { library.rotate(wallpaper.id, by: -1) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                                Button { library.rotate(wallpaper.id, by: 1) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                            }
                        }
                    }
                }
                .cardEntrance(4)

                if LockScreen.isSupported {
                    SectionTitle(text: "Lock Screen").cardEntrance(5)
                    Panel(padding: 18) { LockScreenRow(wallpaper: wallpaper) }.cardEntrance(6)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { name = wallpaper.name }
        .onChange(of: wallpaper.id) { _ in name = wallpaper.name }
        .onDisappear { if name != wallpaper.name { library.rename(wallpaper.id, to: name) } }
        .confirmationDialog("Delete “\(wallpaper.name)”?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                selection = .library
                library.remove(wallpaper.id)
            }
        } message: { Text("It's also removed from playlists and displays.") }
    }

    private var screenAspect: CGFloat {
        let s = NSScreen.main?.frame.size ?? CGSize(width: 16, height: 10)
        return s.width / max(s.height, 1)
    }

    private var fitDetail: String {
        switch wallpaper.fit {
        case .fill: "Covers the whole display; edges may be cropped."
        case .fit: "Shows the whole video, with a colour around it."
        case .stretch: "Stretches the video to the display's shape."
        }
    }
}

/// Puts the wallpaper on the lock screen, with the one step that's left to System Settings.
struct LockScreenRow: View {
    let wallpaper: Wallpaper
    @ObservedObject var lock = LockScreen.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingRow(icon: "lock.fill", title: title, detail: detail) {
                HStack(spacing: 8) {
                    if lock.converting == wallpaper.id {
                        ProgressView(value: lock.progress).frame(width: 140)
                        Button("Cancel") { lock.cancel() }.buttonStyle(AppButtonStyle(color: .grey, size: 12))
                    } else if lock.current == wallpaper.id {
                        Button("Update") { lock.use(wallpaper) }
                            .buttonStyle(AppButtonStyle(color: .grey, size: 12)).disabled(lock.converting != nil)
                            .help("Convert again after changing the fit or rotation")
                        Button("Turn Off") { lock.turnOff() }.buttonStyle(AppButtonStyle(color: .sand, size: 12))
                    } else {
                        Button("Use on Lock Screen") { lock.use(wallpaper) }
                            .buttonStyle(AppButtonStyle(color: .teal, size: 12)).disabled(lock.converting != nil)
                    }
                }
            }
            if lock.current == wallpaper.id, lock.converting == nil {
                SettingRow(icon: "gearshape.fill", title: "Choose it in System Settings",
                           detail: "Once only: in Wallpaper, scroll to “Duckey” and click your video. Your desktop keeps playing Duckey's wallpaper.") {
                    Button("Open Wallpaper Settings") { LockScreen.openSystemSettings() }
                        .buttonStyle(AppButtonStyle(color: .teal, size: 12))
                }
            }
        }
    }

    private var title: String {
        if lock.converting == wallpaper.id { return "Converting… \(Int(lock.progress * 100))%" }
        return lock.current == wallpaper.id ? "Ready for your lock screen" : "Animated lock screen"
    }

    private var detail: String {
        if lock.converting == wallpaper.id { return "Usually takes a few minutes. You can keep using Duckey." }
        if wallpaper.duration > LockScreenVideo.maxClipSeconds { return "Plays the first minute while your Mac is locked. Uses about 500 MB." }
        return "Plays this video while your Mac is locked. Uses about 500 MB."
    }
}

/// A looping, muted preview that uses the same drawing code as the desktop.
struct LivePreview: NSViewRepresentable {
    let wallpaper: Wallpaper

    final class Coordinator {
        @MainActor lazy var player = SourcePlayer(onChange: {})
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WallpaperLayerView {
        let view = WallpaperLayerView(frame: .zero)
        context.coordinator.player.update(items: [wallpaper], advanceSeconds: 0, shuffle: false)
        view.attach(to: context.coordinator.player)
        return view
    }

    func updateNSView(_ view: WallpaperLayerView, context: Context) {
        context.coordinator.player.update(items: [wallpaper], advanceSeconds: 0, shuffle: false)
    }

    static func dismantleNSView(_ view: WallpaperLayerView, coordinator: Coordinator) {
        coordinator.player.stop()
        view.detach()
    }
}

// MARK: - Playlist detail

struct PlaylistDetail: View {
    let playlist: WallpaperPlaylist
    @Binding var selection: WallSelection
    @ObservedObject var library = WallpaperLibrary.shared
    @State private var name = ""
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Panel(padding: 22) {
                    HStack(alignment: .center, spacing: 18) {
                        Image(systemName: "list.bullet.rectangle.fill")
                            .font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 84, height: 84).glassCircle(tint: Saku.teal)
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Playlist name", text: $name)
                                .textFieldStyle(.plain).font(Saku.display(28)).foregroundStyle(.white)
                                .onSubmit(commitName)
                            Text("\(playlist.items.count) videos · \(totalDuration)")
                                .font(Saku.body(13, .semibold)).foregroundStyle(Saku.muted)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 10) {
                            SetWallpaperButton(source: .playlist(playlist.id), title: "Play Playlist", disabled: playlist.items.isEmpty)
                            Button { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                                .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                        }
                    }
                }
                .cardEntrance(1)

                SectionTitle(text: "Playback").cardEntrance(2)
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "forward.end.fill", title: "Next video", detail: "When to move on to the next wallpaper.") {
                            Picker("", selection: binding(\.advanceSeconds)) {
                                ForEach(WallpaperPlaylist.advanceChoices, id: \.seconds) { Text($0.title).tag($0.seconds) }
                            }
                            .frame(width: 200)
                        }
                        SettingRow(icon: "shuffle", title: "Shuffle", detail: "Play in a random order instead of the list order.") {
                            Toggle("", isOn: binding(\.shuffle))
                        }
                    }
                }
                .cardEntrance(3)

                HStack {
                    SectionTitle(text: "Videos")
                    Spacer()
                    Menu {
                        ForEach(library.wallpapers) { w in
                            Button(w.name) { var p = playlist; p.items.append(w.id); library.updatePlaylist(p) }
                        }
                        if !library.wallpapers.isEmpty { Divider() }
                        Button("Import Video or GIF…") { importInto() }
                    } label: { Label("Add Videos", systemImage: "plus") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
                .cardEntrance(4)
                Panel(padding: 14) {
                    if playlist.items.isEmpty {
                        Text("Add videos to this playlist").font(Saku.body(14)).foregroundStyle(Saku.muted)
                            .frame(maxWidth: .infinity).padding(20)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(Array(playlist.items.enumerated()), id: \.offset) { index, id in
                                if let w = library.wallpaper(id) { itemRow(index: index, wallpaper: w) }
                            }
                        }
                    }
                }
                .cardEntrance(5)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(Saku.teal)
        .onAppear { name = playlist.name }
        .onDisappear(perform: commitName)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            loadURLs(providers) { urls in library.importFiles(urls) { added in appendItems(added) } }
            return true
        }
        .confirmationDialog("Delete the playlist “\(playlist.name)”?", isPresented: $confirmDelete) {
            Button("Delete Playlist", role: .destructive) {
                selection = .library
                library.removePlaylist(playlist.id)
            }
        } message: { Text("The videos stay in your library.") }
    }

    private func itemRow(index: Int, wallpaper: Wallpaper) -> some View {
        HStack(spacing: 12) {
            Text("\(index + 1)").font(Saku.body(13, .heavy)).foregroundStyle(Saku.muted).frame(width: 22)
            Thumbnail(wallpaper: wallpaper).frame(width: 80, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(wallpaper.name).font(Saku.body(14, .heavy)).foregroundStyle(.white).lineLimit(1)
            Spacer()
            Chip(systemImage: "clock", text: wallpaper.durationText)
            Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.plain).foregroundStyle(.white).disabled(index == 0).help("Move up")
            Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.plain).foregroundStyle(.white).disabled(index == playlist.items.count - 1).help("Move down")
            Button { var p = playlist; p.items.remove(at: index); library.updatePlaylist(p) } label: { Image(systemName: "minus.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(Saku.muted).help("Remove from playlist")
        }
        .padding(8)
        .glass(cornerRadius: 14, shadow: false)
    }

    private func move(_ index: Int, by delta: Int) {
        var p = playlist
        let to = index + delta
        guard p.items.indices.contains(to) else { return }
        p.items.swapAt(index, to)
        library.updatePlaylist(p)
    }

    private func binding<T>(_ key: WritableKeyPath<WallpaperPlaylist, T>) -> Binding<T> {
        Binding(get: { playlist[keyPath: key] }, set: { var p = playlist; p[keyPath: key] = $0; library.updatePlaylist(p) })
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != playlist.name, var p = library.playlist(playlist.id) else { return }
        p.name = trimmed
        library.updatePlaylist(p)
    }

    private func importInto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = WallpaperImporter.allowedTypes
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        library.importFiles(panel.urls) { appendItems($0) }
    }

    private func appendItems(_ ids: [UUID]) {
        guard !ids.isEmpty, var p = library.playlist(playlist.id) else { return }
        p.items.append(contentsOf: ids)
        library.updatePlaylist(p)
    }

    private var totalDuration: String {
        let total = playlist.items.compactMap { library.wallpaper($0)?.duration }.reduce(0, +)
        let s = Int(total.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Displays

struct DisplaysView: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @State private var displays = DisplayInfo.current

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                SectionTitle(text: "Displays").cardEntrance(1)
                Panel(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SettingRow(icon: "display.2", title: "Independent wallpapers on multiple displays",
                                   detail: displays.count > 1 ? "Give each display its own wallpaper or playlist."
                                                              : "Only one display is connected now.") {
                            Toggle("", isOn: Binding(get: { library.state.perDisplay }, set: { library.setPerDisplay($0) }))
                        }
                        SettingRow(icon: "rectangle.on.rectangle", title: library.state.perDisplay ? "Default" : "All displays",
                                   detail: library.state.perDisplay ? "Used by displays set to “Same as default”." : "What every display shows.") {
                            SourcePicker(selection: Binding(get: { library.state.allDisplays }, set: { library.setAllDisplays($0) }),
                                         noneTitle: "Nothing")
                        }
                    }
                }
                .cardEntrance(2)
                if library.state.perDisplay {
                    ForEach(displays) { d in
                        Panel(padding: 18) {
                            SettingRow(icon: d.isMain ? "display" : "rectangle.connected.to.line.below",
                                       title: d.name, detail: "\(Int(d.size.width))×\(Int(d.size.height)) points\(d.isMain ? " · main display" : "")") {
                                SourcePicker(selection: Binding(get: { library.state.displays[d.id] },
                                                                set: { library.setSource($0, forDisplay: d.id) }),
                                             noneTitle: "Same as default")
                            }
                        }
                    }
                    .cardEntrance(3)
                }
                HStack(spacing: 10) {
                    Button { library.setRunning(true) } label: { Label("Start Active Wallpaper", systemImage: "play.fill") }
                        .buttonStyle(AppButtonStyle(color: .teal, size: 13))
                        .disabled(library.running || !library.hasAnythingToPlay)
                    Button { library.setRunning(false) } label: { Label("Stop All Wallpapers", systemImage: "stop.fill") }
                        .buttonStyle(AppButtonStyle(color: .sand, size: 13))
                        .disabled(!library.running)
                }
                .cardEntrance(4)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(Saku.teal)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = DisplayInfo.current
        }
    }
}

/// Picks a wallpaper or playlist (or none).
struct SourcePicker: View {
    @Binding var selection: WallpaperSource?
    let noneTitle: String
    @ObservedObject var library = WallpaperLibrary.shared

    var body: some View {
        Picker("", selection: $selection) {
            Text(noneTitle).tag(WallpaperSource?.none)
            if !library.wallpapers.isEmpty {
                Divider()
                ForEach(library.wallpapers) { Text($0.name).tag(WallpaperSource?.some(.wallpaper($0.id))) }
            }
            if !library.playlists.isEmpty {
                Divider()
                ForEach(library.playlists) { Text("▶︎ \($0.name)").tag(WallpaperSource?.some(.playlist($0.id))) }
            }
        }
        .frame(width: 220)
    }
}

// MARK: - Menu bar

/// The menu bar panel's live wallpaper card.
struct WallpaperMenuCard: View {
    @ObservedObject var library = WallpaperLibrary.shared
    @ObservedObject var engine = WallpaperEngine.shared

    var body: some View {
        let current = engine.nowShowing.first.flatMap { library.wallpaper($0) }
        HStack(spacing: 12) {
            Group {
                if let current, library.running { Thumbnail(wallpaper: current) }
                else { Image(systemName: "play.rectangle").font(.system(size: 22, weight: .bold)).foregroundStyle(.white) }
            }
            .frame(width: 64, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text("WALLPAPER").font(Saku.body(10, .heavy)).foregroundStyle(Saku.teal)
                Text(library.running ? (current?.name ?? "Playing") : "Stopped")
                    .font(Saku.body(13, .heavy)).foregroundStyle(.white).lineLimit(1)
                if let reason = engine.pauseReason, library.running {
                    Text("Paused: \(reason.lowercased())").font(Saku.body(10, .medium)).foregroundStyle(Saku.muted)
                }
            }
            Spacer(minLength: 0)
            if library.running && engine.hasPlaylistOnScreen {
                Button { engine.next() } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 11)).help("Next video")
            }
            Button { library.toggleRunning() } label: { Image(systemName: library.running ? "stop.fill" : "play.fill") }
                .buttonStyle(AppButtonStyle(color: library.running ? .sand : .teal, size: 11))
                .help(library.running ? "Stop All Wallpapers" : "Start Active Wallpaper")
                .disabled(!library.hasAnythingToPlay)
        }
        .padding(12)
        .glass(cornerRadius: 22, shadow: false)
    }
}

// MARK: - Settings

struct WallpaperSettings: View {
    @AppStorage(Pref.wallpaperPauseOnBattery) private var pauseOnBattery = false
    @AppStorage(Pref.wallpaperPauseWhenCovered) private var pauseWhenCovered = true
    @AppStorage(Pref.wallpaperMatchStill) private var matchStill = false
    @AppStorage(Pref.menuShowsWallpaper) private var inMenu = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingRow(icon: "eye.slash.fill", title: "Pause when hidden",
                       detail: "Pauses while a full-screen or maximized app covers the desktop.") {
                Toggle("", isOn: $pauseWhenCovered)
            }
            SettingRow(icon: "battery.25", title: "Pause on battery",
                       detail: "Also pauses in Low Power Mode, to save energy.") {
                Toggle("", isOn: $pauseOnBattery)
            }
            SettingRow(icon: "photo.fill", title: "Match still desktop picture",
                       detail: "Sets a frame as your normal wallpaper, for Mission Control. Restored when stopped.") {
                Toggle("", isOn: $matchStill)
            }
            SettingRow(icon: "menubar.rectangle", title: "Wallpaper card in menu",
                       detail: "Start, stop and skip from the menu bar.") {
                Toggle("", isOn: $inMenu)
            }
            HStack {
                Spacer()
                Button("Show Wallpapers Folder") { WallpaperLibrary.shared.revealFolder() }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
            }
        }
        .onChange(of: pauseOnBattery) { _ in WallpaperLibrary.shared.optionsChanged() }
        .onChange(of: pauseWhenCovered) { _ in WallpaperLibrary.shared.optionsChanged() }
        .onChange(of: matchStill) { _ in WallpaperEngine.shared.updateStills() }
    }
}
