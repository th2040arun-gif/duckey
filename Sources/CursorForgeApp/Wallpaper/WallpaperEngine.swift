import AVFoundation
import AppKit
import IOKit.ps
import QuartzCore

/// Plays live wallpapers: one borderless window per display at desktop level
/// (under the desktop icons, ignoring the mouse), showing a looping muted video.
/// Displays that show the same source share one player, so they stay in sync
/// and the video is decoded once.
@MainActor
final class WallpaperEngine: ObservableObject {
    static let shared = WallpaperEngine()

    /// Wallpapers on screen now (for "On" badges and the menu bar).
    @Published private(set) var nowShowing: [UUID] = []
    /// Why playback is paused, if it is.
    @Published private(set) var pauseReason: String?

    private var windows: [String: DesktopWindow] = [:]
    private var players: [WallpaperSource: SourcePlayer] = [:]
    private var lastState = WallpaperState()
    private var asleep = false
    private var monitor: Timer?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let ws = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        func on(_ c: NotificationCenter, _ name: Notification.Name, _ block: @escaping @MainActor () -> Void) {
            observers.append(c.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { block() } })
        }
        on(center, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.rebuild() }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.asleep = true; self?.updatePlayback() }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.asleep = false; self?.updatePlayback() }
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.asleep = true; self?.updatePlayback() }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in self?.asleep = false; self?.updatePlayback() }
        on(ws, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.updatePlayback() }
        on(center, .NSProcessInfoPowerStateDidChange) { [weak self] in self?.updatePlayback() }
    }

    var isRunning: Bool { !windows.isEmpty }

    // MARK: Applying state

    func apply(_ state: WallpaperState) {
        lastState = state
        rebuild()
    }

    private func rebuild() {
        let state = lastState
        let byID = Dictionary(uniqueKeysWithValues: state.wallpapers.map { ($0.id, $0) })
        var wanted: [String: (NSScreen, WallpaperSource)] = [:]
        if state.running {
            for screen in NSScreen.screens {
                let id = screen.displayUUID
                let source = state.perDisplay ? (state.displays[id] ?? state.allDisplays) : state.allDisplays
                if let source, !Self.items(for: source, in: state, byID: byID).isEmpty { wanted[id] = (screen, source) }
            }
        }

        // Players: keep, update or create one per source in use.
        for (source, player) in players where !wanted.values.contains(where: { $0.1 == source }) {
            player.stop()
            players[source] = nil
        }
        for (_, source) in wanted.values where players[source] == nil {
            players[source] = SourcePlayer(onChange: { [weak self] in self?.currentChanged() })
        }
        for (source, player) in players {
            let playlist: WallpaperPlaylist? = if case .playlist(let id) = source { state.playlists.first { $0.id == id } } else { nil }
            player.update(items: Self.items(for: source, in: state, byID: byID),
                          advanceSeconds: playlist?.advanceSeconds ?? 0, shuffle: playlist?.shuffle ?? false)
        }

        // Windows: one per display that shows something.
        for (id, window) in windows where wanted[id] == nil {
            window.orderOut(nil)
            windows[id] = nil
        }
        for (id, (screen, source)) in wanted {
            let window = windows[id] ?? DesktopWindow(screen: screen)
            windows[id] = window
            window.place(on: screen)
            window.wallpaperView.attach(to: players[source]!)
            window.orderBack(nil)
        }

        if windows.isEmpty { monitor?.invalidate(); monitor = nil }
        else if monitor == nil {
            monitor = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePlayback() }
            }
        }
        currentChanged()
        updatePlayback()
    }

    private static func items(for source: WallpaperSource, in state: WallpaperState, byID: [UUID: Wallpaper]) -> [Wallpaper] {
        switch source {
        case .wallpaper(let id): return byID[id].map { [$0] } ?? []
        case .playlist(let id): return state.playlists.first { $0.id == id }?.items.compactMap { byID[$0] } ?? []
        }
    }

    /// Skips every playlist on screen to its next video.
    func next() { players.values.forEach { $0.next() } }

    var hasPlaylistOnScreen: Bool { players.values.contains { $0.count > 1 } }

    // MARK: Pausing

    /// Pauses players nobody can see (sleep, lock, full-screen apps) or to save battery.
    private func updatePlayback() {
        guard !players.isEmpty else { pauseReason = nil; return }
        let defaults = UserDefaults.standard
        var reason: String?
        if asleep { reason = "Display asleep" }
        else if defaults.bool(forKey: Pref.wallpaperPauseOnBattery) && Self.onBattery { reason = "On battery" }
        else if defaults.bool(forKey: Pref.wallpaperPauseOnBattery) && ProcessInfo.processInfo.isLowPowerModeEnabled { reason = "Low Power Mode" }

        let covered = reason == nil && (defaults.object(forKey: Pref.wallpaperPauseWhenCovered) as? Bool ?? true)
            ? coveredDisplays() : []
        for player in players.values {
            let shownOn = windows.filter { $0.value.wallpaperView.player === player }.map(\.key)
            let hidden = !shownOn.isEmpty && shownOn.allSatisfy { covered.contains($0) }
            player.setPaused(reason != nil || hidden)
        }
        if reason == nil, !players.isEmpty, players.values.allSatisfy(\.isPaused) { reason = "Covered by windows" }
        if pauseReason != reason { pauseReason = reason }
    }

    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == "Battery Power"
    }

    /// Displays whose whole area is covered by one ordinary window (full-screen
    /// or maximized apps). Window bounds need no Screen Recording permission.
    private func coveredDisplays() -> Set<String> {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.maxY else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let rects: [CGRect] = list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.95,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        }
        var covered = Set<String>()
        for screen in NSScreen.screens {
            // NSScreen frames start bottom-left; window bounds start top-left of the main display.
            let f = screen.frame
            let cg = CGRect(x: f.minX, y: mainHeight - f.maxY, width: f.width, height: f.height)
            let visible = screen.visibleFrame // leaves out the menu bar and Dock
            let needed = CGRect(x: visible.minX, y: mainHeight - visible.maxY, width: visible.width, height: visible.height)
            if rects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(needed) && $0.intersects(cg) }) {
                covered.insert(screen.displayUUID)
            }
        }
        return covered
    }

    // MARK: Matching still desktop picture

    private func currentChanged() {
        let showing = players.values.compactMap(\.current?.id)
        if nowShowing != showing { nowShowing = showing }
        updateStills()
    }

    /// With "Match still desktop picture" on, sets each display's ordinary desktop
    /// picture to a frame of its video (seen in Mission Control and after Duckey quits).
    /// The previous pictures are restored when wallpapers stop or the option is turned off.
    func updateStills() {
        let match = UserDefaults.standard.bool(forKey: Pref.wallpaperMatchStill)
        for screen in NSScreen.screens {
            let id = screen.displayUUID
            guard match, let player = windows[id]?.wallpaperView.player, let wallpaper = player.current else {
                StillPictures.restore(screen)
                continue
            }
            Task { @MainActor in
                guard let url = try? await WallpaperImporter.still(of: wallpaper),
                      windows[id]?.wallpaperView.player?.current?.id == wallpaper.id else { return }
                StillPictures.set(url, fit: wallpaper.fit, background: wallpaper.background, on: screen)
            }
        }
    }
}

/// Saves and restores the user's own desktop pictures around "Match still desktop picture".
enum StillPictures {
    private static let key = "wallpaperSavedDesktopPictures"

    private static var saved: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    @MainActor static func set(_ url: URL, fit: WallpaperFit, background: UInt32, on screen: NSScreen) {
        let ws = NSWorkspace.shared
        let id = screen.displayUUID
        if saved[id] == nil, let current = ws.desktopImageURL(for: screen), !current.path.hasPrefix(WallpaperPaths.dir.path) {
            saved[id] = current.path
        }
        guard ws.desktopImageURL(for: screen) != url else { return }
        var options: [NSWorkspace.DesktopImageOptionKey: Any] = [.fillColor: NSColor(rgb: background)]
        switch fit {
        case .fill: options[.imageScaling] = NSImageScaling.scaleProportionallyUpOrDown.rawValue; options[.allowClipping] = true
        case .fit: options[.imageScaling] = NSImageScaling.scaleProportionallyUpOrDown.rawValue; options[.allowClipping] = false
        case .stretch: options[.imageScaling] = NSImageScaling.scaleAxesIndependently.rawValue; options[.allowClipping] = true
        }
        try? ws.setDesktopImageURL(url, for: screen, options: options)
    }

    @MainActor static func restore(_ screen: NSScreen) {
        let id = screen.displayUUID
        guard let path = saved[id] else { return }
        try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen,
                                                   options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
        saved[id] = nil
    }
}

// MARK: - Player

/// Plays one wallpaper on a loop, or a playlist in order.
///
/// The queue always holds the playing video plus the one after it (the same
/// video again, when looping), so AVQueuePlayer moves on without a black gap.
@MainActor
final class SourcePlayer {
    let player = AVQueuePlayer()
    private var items: [Wallpaper] = []
    private var order: [Int] = []
    private var position = 0
    private var advanceSeconds = 0
    private var shuffle = false
    /// Set by the "every N minutes" timer: move on at the end of the current loop.
    private var advanceDue = false
    private var advanceTimer: Timer?
    private var endObserver: NSObjectProtocol?
    /// The queued item after the current one: its position in `order` and its index in `items`.
    /// The item index is kept because reshuffling `order` for the next round must not
    /// change which video counts as playing now.
    private var queuedNext: (item: AVPlayerItem, position: Int, index: Int)?
    /// Index in `items` of the video playing now.
    private var currentIndex: Int?
    private var playingItem: AVPlayerItem?
    /// Assets are reused for every loop of the same video.
    private var assets: [UUID: AVURLAsset] = [:]
    private let views = NSHashTable<WallpaperLayerView>.weakObjects()
    private let onChange: () -> Void
    private(set) var isPaused = false

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .advance
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
    }

    var count: Int { items.count }
    var current: Wallpaper? { currentIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } }

    func update(items new: [Wallpaper], advanceSeconds: Int, shuffle: Bool) {
        let sameList = new.map(\.id) == items.map(\.id) && shuffle == self.shuffle
        let sameFiles = sameList && zip(new, items).allSatisfy { $0.file == $1.file }
        items = new
        let ids = Set(new.map(\.id))
        assets = assets.filter { ids.contains($0.key) }
        if advanceSeconds != self.advanceSeconds {
            self.advanceSeconds = advanceSeconds
            restartTimer()
        }
        if sameFiles {
            refreshViews() // only fit / colour / rotation changed
            return
        }
        self.shuffle = shuffle
        let keep = current?.id
        order = Array(items.indices)
        if shuffle { order.shuffle() }
        position = keep.flatMap { id in order.firstIndex { items[$0].id == id } } ?? 0
        start()
    }

    func attach(_ view: WallpaperLayerView) {
        views.add(view)
        view.show(current)
    }

    /// Skips to the next video now.
    func next() {
        guard items.count > 1 else { return }
        position = following(position)
        start()
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused { player.pause() } else { player.play() }
    }

    func stop() {
        advanceTimer?.invalidate()
        advanceTimer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.pause()
        player.removeAllItems()
        queuedNext = nil
        playingItem = nil
        currentIndex = nil
    }

    // MARK: Queue

    private func makeItem(_ position: Int) -> AVPlayerItem {
        let w = items[order[position]]
        let asset = assets[w.id] ?? AVURLAsset(url: w.videoURL)
        assets[w.id] = asset
        return AVPlayerItem(asset: asset)
    }

    private func following(_ p: Int) -> Int {
        let n = p + 1
        if n < order.count { return n }
        if shuffle && order.count > 2 {
            // Reshuffle for the next round, without repeating the video that just played.
            let last = order[p]
            repeat { order.shuffle() } while order.first == last
        }
        return 0
    }

    /// Which position plays after the current one.
    private func nextPosition() -> Int {
        guard items.count > 1 else { return position }
        if advanceSeconds == 0 || advanceDue { return following(position) }
        return position // keep looping this video
    }

    private func start() {
        player.removeAllItems()
        queuedNext = nil
        advanceDue = false
        currentIndex = order.indices.contains(position) ? order[position] : nil
        guard current != nil else { refreshViews(); onChange(); return }
        let first = makeItem(position)
        player.insert(first, after: nil)
        playingItem = first
        queueFollowing()
        restartTimer()
        if !isPaused { player.play() }
        refreshViews()
        onChange()
    }

    private func queueFollowing() {
        let p = nextPosition()
        let item = makeItem(p)
        player.insert(item, after: player.items().last)
        queuedNext = (item, p, order[p])
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        // Only this player's playing item; the player has moved on to `queuedNext` by itself.
        guard let item, item === playingItem, let upcoming = queuedNext else { return }
        let changed = upcoming.index != currentIndex
        position = upcoming.position
        currentIndex = upcoming.index
        playingItem = upcoming.item
        queuedNext = nil
        if changed { advanceDue = false }
        queueFollowing()
        if changed {
            refreshViews()
            onChange()
        }
    }

    private func restartTimer() {
        advanceTimer?.invalidate()
        advanceTimer = nil
        guard items.count > 1, advanceSeconds > 0 else { return }
        advanceTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(advanceSeconds), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPaused else { return }
                self.advanceDue = true
                // Re-queue so the switch happens at the end of the current loop.
                if let queued = self.queuedNext, queued.index == self.currentIndex {
                    self.player.remove(queued.item)
                    self.queuedNext = nil
                    self.queueFollowing()
                }
            }
        }
    }

    private func refreshViews() {
        for view in views.allObjects where view.player === self { view.show(current) }
    }
}

// MARK: - Views and windows

/// Shows a `SourcePlayer`'s video with a wallpaper's fit, background colour and rotation.
/// Used on the desktop and for previews in the app.
final class WallpaperLayerView: NSView {
    private let playerLayer = AVPlayerLayer()
    private(set) weak var player: SourcePlayer?
    private var turns = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @MainActor func attach(to player: SourcePlayer) {
        guard self.player !== player else { return }
        self.player = player
        playerLayer.player = player.player
        player.attach(self)
    }

    @MainActor func detach() {
        player = nil
        playerLayer.player = nil
    }

    func show(_ wallpaper: Wallpaper?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = NSColor(rgb: wallpaper?.background ?? 0).cgColor
        playerLayer.videoGravity = switch wallpaper?.fit ?? .fill {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
        turns = ((wallpaper?.quarterTurns ?? 0) % 4 + 4) % 4
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        playerLayer.setAffineTransform(.identity)
        playerLayer.bounds = turns % 2 == 0 ? CGRect(origin: .zero, size: b.size) : CGRect(x: 0, y: 0, width: b.height, height: b.width)
        playerLayer.position = CGPoint(x: b.midX, y: b.midY)
        playerLayer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2)) // clockwise
        CATransaction.commit()
    }
}

/// A borderless, click-through window just above the desktop picture and below the icons.
final class DesktopWindow: NSWindow {
    let wallpaperView = WallpaperLayerView(frame: .zero)

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        contentView = wallpaperView
    }

    func place(on screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: true) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
