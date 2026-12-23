import AVFoundation
import AppKit
import IOKit.ps
import QuartzCore

/// Plays live wallpapers: borderless windows at desktop level (under the desktop
/// icons, ignoring the mouse), showing a looping muted video.
/// Every desktop (Space) of a display has its own window. With one window shared by
/// all of them, macOS slides in a still picture of it when switching desktops, and
/// the video jumps when the slide ends.
/// Displays that show the same source share one player, so they stay in sync
/// and the video is decoded once.
@MainActor
final class WallpaperEngine: ObservableObject {
    static let shared = WallpaperEngine()

    /// Wallpapers on screen now (for "On" badges and the menu bar).
    @Published private(set) var nowShowing: [UUID] = []
    /// Why playback is paused, if it is.
    @Published private(set) var pauseReason: String?

    private struct Place: Hashable {
        let display: String
        /// The desktop, or nil for one window on all of them (if macOS can't place windows).
        let space: DesktopSpaces.ID?
    }
    private var windows: [Place: DesktopWindow] = [:]
    private var spaces: [String: [DesktopSpaces.ID]]?
    private var players: [WallpaperSource: SourcePlayer] = [:]
    private var lastState = WallpaperState()
    private var monitor: Timer?
    /// Displays covered by a window, and since when.
    private var coveredSince: [String: TimeInterval] = [:]
    /// The windows that playback is paused for, watched so it resumes as soon as one moves.
    private var covers: [Cover] = []
    private var coverWatch: Timer?
    /// How long a window must cover a display before its video pauses, so that
    /// passing through a desktop doesn't stop and restart it.
    private static let coverDelay: TimeInterval = 3
    private var observers: [NSObjectProtocol] = []

    private init() {
        let ws = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        func on(_ c: NotificationCenter, _ name: Notification.Name, _ block: @escaping @MainActor () -> Void) {
            observers.append(c.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { block() } })
        }
        on(center, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.rebuild() }
        // Video surfaces can be lost while the display is off, so start fresh ones on wake.
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in
            self?.players.values.forEach { $0.reload() }
            self?.updatePlayback()
        }
        // The other events that can hide or uncover the desktop; the monitor timer catches the rest.
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            on(ws, name) { [weak self] in self?.updatePlayback() }
        }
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
        spaces = DesktopSpaces.all()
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

        // Windows: one per desktop of each display that shows something.
        var places: [Place: (NSScreen, WallpaperSource)] = [:]
        for (id, target) in wanted {
            let desktops = spaces?[id] ?? []
            if desktops.isEmpty { places[Place(display: id, space: nil)] = target }
            for space in desktops { places[Place(display: id, space: space)] = target }
        }
        for (place, window) in windows where places[place] == nil {
            window.orderOut(nil)
            window.wallpaperView.detach()
            windows[place] = nil
        }
        for (place, (screen, source)) in places {
            let window = windows[place] ?? DesktopWindow(screen: screen, onAllDesktops: place.space == nil)
            windows[place] = window
            window.place(on: screen)
            window.wallpaperView.attach(to: players[source]!)
            // Ordering a window can bring it to the current desktop, so only once and before moving it.
            if !window.isVisible { window.orderBack(nil) }
            if let space = place.space, !DesktopSpaces.put(window, on: space) { window.showOnAllDesktops() }
        }

        if windows.isEmpty { monitor?.invalidate(); monitor = nil }
        else if monitor == nil {
            monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Desktops can be added and removed without any notification.
                    if DesktopSpaces.all() != self.spaces { self.rebuild() } else { self.updatePlayback() }
                }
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
        guard !players.isEmpty else { pauseReason = nil; coveredSince = [:]; watchCovers([]); return }
        let defaults = UserDefaults.standard
        var reason: String?
        if Self.nobodyWatching { reason = "Display asleep" }
        else if defaults.bool(forKey: Pref.wallpaperPauseOnBattery) && Self.onBattery { reason = "On battery" }
        else if defaults.bool(forKey: Pref.wallpaperPauseOnBattery) && ProcessInfo.processInfo.isLowPowerModeEnabled { reason = "Low Power Mode" }

        let covered = reason == nil && (defaults.object(forKey: Pref.wallpaperPauseWhenCovered) as? Bool ?? true)
            ? coveredDisplays() : [:]
        let now = ProcessInfo.processInfo.systemUptime
        coveredSince = covered.mapValues { _ in now }.merging(coveredSince.filter { covered[$0.key] != nil }) { $1 }
        let settled = covered.filter { now - (coveredSince[$0.key] ?? now) >= Self.coverDelay }
        var pausedFor: [Cover] = []
        for player in players.values {
            let shownOn = Set(windows.filter { $0.value.wallpaperView.player === player }.map(\.key.display))
            let hidden = !shownOn.isEmpty && shownOn.allSatisfy { settled[$0] != nil }
            if hidden { pausedFor += shownOn.compactMap { settled[$0] } }
            player.setPaused(reason != nil || hidden)
        }
        watchCovers(pausedFor)
        if reason == nil, !players.isEmpty, players.values.allSatisfy(\.isPaused) { reason = "Covered by windows" }
        if pauseReason != reason { pauseReason = reason }
    }

    /// macOS announces a desktop switch only once its slide has finished, about a second
    /// late, so the video would slide in frozen. The covering window moves from the first
    /// frame though, and looking up a single window is cheap enough to do often.
    private func watchCovers(_ new: [Cover]) {
        covers = new
        if new.isEmpty {
            coverWatch?.invalidate()
            coverWatch = nil
        } else if coverWatch == nil {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.covers.allSatisfy(\.isInPlace) else { return }
                    self.updatePlayback()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            coverWatch = timer
        }
    }

    /// A window that hides a display's desktop.
    private struct Cover {
        let window: CGWindowID
        /// The part of the display it has to cover, in window coordinates.
        let area: CGRect

        static func rect(_ info: [String: Any]) -> CGRect? {
            (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        }

        static func covers(_ rect: CGRect, _ area: CGRect) -> Bool { rect.insetBy(dx: -2, dy: -2).contains(area) }

        var isInPlace: Bool {
            var id = UnsafeRawPointer(bitPattern: UInt(window))
            guard let ids = CFArrayCreate(nil, &id, 1, nil),
                  let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]])?.first,
                  info[kCGWindowIsOnscreen as String] as? Bool == true, let rect = Self.rect(info) else { return false }
            return Self.covers(rect, area)
        }
    }

    /// All displays asleep, or another user's session in front. Asked fresh each time:
    /// remembering sleep/wake notifications left wallpapers paused when one was missed.
    private static var nobodyWatching: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?[kCGSessionOnConsoleKey as String] as? Bool == false { return true }
        let screens = NSScreen.screens
        return !screens.isEmpty && screens.allSatisfy { CGDisplayIsAsleep($0.displayID) != 0 }
    }

    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == "Battery Power"
    }

    /// Displays whose whole area is covered by one ordinary window (full-screen
    /// or maximized apps). Window bounds need no Screen Recording permission.
    private func coveredDisplays() -> [String: Cover] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.maxY else { return [:] }
        let me = ProcessInfo.processInfo.processIdentifier
        let windows: [(id: CGWindowID, rect: CGRect)] = list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.95,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, let rect = Cover.rect(info) else { return nil }
            return (id, rect)
        }
        var covered: [String: Cover] = [:]
        for screen in NSScreen.screens {
            // NSScreen frames start bottom-left; window bounds start top-left of the main display.
            let visible = screen.visibleFrame // leaves out the menu bar and Dock
            let area = CGRect(x: visible.minX, y: mainHeight - visible.maxY, width: visible.width, height: visible.height)
            if let window = windows.first(where: { Cover.covers($0.rect, area) }) {
                covered[screen.displayUUID] = Cover(window: window.id, area: area)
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

    private func playerShown(on display: String) -> SourcePlayer? {
        windows.first { $0.key.display == display }?.value.wallpaperView.player
    }

    /// With "Match still desktop picture" on, sets each display's ordinary desktop
    /// picture to a frame of its video (seen in Mission Control and after Duckey quits).
    /// The previous pictures are restored when wallpapers stop or the option is turned off.
    func updateStills() {
        // Setting a desktop picture would also replace the lock screen video chosen in System Settings.
        let match = UserDefaults.standard.bool(forKey: Pref.wallpaperMatchStill) && LockScreen.shared.current == nil
        for screen in NSScreen.screens {
            let id = screen.displayUUID
            guard match, let player = playerShown(on: id), let wallpaper = player.current else {
                StillPictures.restore(screen)
                continue
            }
            Task { @MainActor in
                guard let url = try? await WallpaperImporter.still(of: wallpaper),
                      playerShown(on: id)?.current?.id == wallpaper.id else { return }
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
/// `checkHealth` runs every second and restarts playback that failed or got stuck.
@MainActor
final class SourcePlayer {
    private(set) var player = AVQueuePlayer()
    private var items: [Wallpaper] = []
    private var order: [Int] = []
    private var position = 0
    private var advanceSeconds = 0
    private var shuffle = false
    /// Set by the "every N minutes" timer: move on at the end of the current loop.
    private var advanceDue = false
    private var advanceTimer: Timer?
    private var endObserver: NSObjectProtocol?
    private var healthTimer: Timer?
    /// Videos that failed to play; playlists skip them.
    private var broken: Set<UUID> = []
    private var lastTime = CMTime.invalid
    /// Health checks in a row without the video moving.
    private var stuckChecks = 0
    /// Restarts in a row that didn't get the video moving; spaces out further tries.
    private var failedRestarts = 0
    private var checksUntilRetry = 0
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
        configurePlayer()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
    }

    private func configurePlayer() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .advance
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
        broken = []
        failedRestarts = 0
        checksUntilRetry = 0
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
        position = followingPlayable(position)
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
        healthTimer?.invalidate()
        healthTimer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.pause()
        player.removeAllItems()
        queuedNext = nil
        playingItem = nil
        currentIndex = nil
    }

    // MARK: Recovery

    /// Replaces the player and its video surface, continuing from the same moment.
    func reload() {
        guard current != nil else { return }
        let time = player.currentItem === playingItem ? player.currentTime() : .zero
        player.pause()
        player.removeAllItems()
        player = AVQueuePlayer()
        configurePlayer()
        assets = [:]
        for view in views.allObjects where view.player === self { view.playerChanged() }
        start()
        if time.isNumeric, time > .zero {
            player.seek(to: time, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
        }
    }

    /// Playback can end up failed, interrupted or with an empty queue without any
    /// notification. Called regularly to notice that and get the video moving again.
    func checkHealth() {
        guard let current else { return }
        if checksUntilRetry > 0 { checksUntilRetry -= 1; return }

        if player.status == .failed { restart { self.reload() }; return }
        if let next = queuedNext, next.item.status == .failed, items.count > 1 {
            // Drop an unplayable video before its turn comes.
            broken.insert(items[next.index].id)
            player.remove(next.item)
            queuedNext = nil
            queueFollowing()
        }
        if playingItem?.status == .failed {
            broken.insert(current.id)
            restart {
                self.assets[current.id] = nil
                if self.items.count > 1 { self.position = self.followingPlayable(self.position) }
                self.start()
            }
            return
        }
        if player.currentItem !== playingItem {
            // Moved on without telling us, or ran out of videos.
            if let next = queuedNext, player.currentItem === next.item { moveOn() } else { restart { self.start() } }
            return
        }
        guard !isPaused else { lastTime = .invalid; stuckChecks = 0; return }
        if player.rate == 0 { player.play() }
        let time = player.currentTime()
        if time != lastTime {
            if lastTime.isValid { failedRestarts = 0 }
            lastTime = time
            stuckChecks = 0
        } else {
            stuckChecks += 1
            if stuckChecks >= 4 { restart { self.reload() } }
        }
    }

    /// Restarts now; if restarts keep failing, waits longer between them (up to 30 s).
    private func restart(_ action: () -> Void) {
        failedRestarts += 1
        checksUntilRetry = failedRestarts > 3 ? min(30, failedRestarts * 2) : 0
        action()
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

    /// Like `following`, passing over videos that failed to play (unless they all did).
    private func followingPlayable(_ p: Int) -> Int {
        var next = following(p)
        for _ in items.indices where broken.contains(items[order[next]].id) { next = following(next) }
        return next
    }

    /// Which position plays after the current one.
    private func nextPosition() -> Int {
        guard items.count > 1 else { return position }
        if advanceSeconds == 0 || advanceDue { return followingPlayable(position) }
        return position // keep looping this video
    }

    private func start() {
        player.removeAllItems()
        queuedNext = nil
        advanceDue = false
        lastTime = .invalid
        stuckChecks = 0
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
        guard let item, item === playingItem else { return }
        moveOn()
    }

    /// Catches up with the player, which is now playing `queuedNext`.
    private func moveOn() {
        guard let upcoming = queuedNext else { return }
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
    /// A still frame behind the video, seen instead of black while a video loads or restarts.
    private let posterLayer = CALayer()
    private var posterFor: UUID?
    /// Shared by the windows of all desktops.
    private static let posters: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 3
        return cache
    }()
    private(set) weak var player: SourcePlayer?
    private var turns = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        posterLayer.masksToBounds = true
        layer?.addSublayer(posterLayer)
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @MainActor func attach(to player: SourcePlayer) {
        guard self.player !== player else { return }
        self.player = player
        playerLayer.player = player.player
        player.attach(self)
    }

    /// The source now plays through a new AVPlayer.
    @MainActor func playerChanged() { playerLayer.player = player?.player }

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
        posterLayer.contentsGravity = switch wallpaper?.fit ?? .fill {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
        turns = ((wallpaper?.quarterTurns ?? 0) % 4 + 4) % 4
        CATransaction.commit()
        needsLayout = true
        loadPoster(for: wallpaper)
    }

    private func loadPoster(for wallpaper: Wallpaper?) {
        guard posterFor != wallpaper?.id else { return }
        posterFor = wallpaper?.id
        posterLayer.contents = nil
        guard var upright = wallpaper else { return }
        upright.quarterTurns = 0 // the layer is rotated, like the video
        Task { @MainActor [weak self] in
            guard let url = try? await WallpaperImporter.still(of: upright), let self, self.posterFor == upright.id,
                  let image = Self.posters.object(forKey: upright.id as NSUUID) ?? NSImage(contentsOf: url) else { return }
            Self.posters.setObject(image, forKey: upright.id as NSUUID)
            self.posterLayer.contents = image
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        for sub in [posterLayer, playerLayer] {
            sub.setAffineTransform(.identity)
            sub.bounds = turns % 2 == 0 ? CGRect(origin: .zero, size: b.size) : CGRect(x: 0, y: 0, width: b.height, height: b.width)
            sub.position = CGPoint(x: b.midX, y: b.midY)
            sub.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2)) // clockwise
        }
        CATransaction.commit()
    }
}

/// A borderless, click-through window just above the desktop picture and below the icons.
final class DesktopWindow: NSWindow {
    let wallpaperView = WallpaperLayerView(frame: .zero)

    init(screen: NSScreen, onAllDesktops: Bool) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenNone]
        if onAllDesktops { showOnAllDesktops() }
        ignoresMouseEvents = true
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        contentView = wallpaperView
    }

    func showOnAllDesktops() { collectionBehavior.insert(.canJoinAllSpaces) }

    func place(on screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: true) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
