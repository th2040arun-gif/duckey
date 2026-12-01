import AppKit
import CryptoKit
import Foundation

/// Checks GitHub for a newer Duckey release and installs it.
///
/// Safety checks before anything is replaced:
///  1. the .dmg's SHA-256 must match the checksum published with the release,
///  2. the app inside must pass `codesign --verify --strict`, and
///  3. it must be signed with the same certificate as the running Duckey
///     (its designated requirement), so a release uploaded by anyone else, or a
///     tampered download, is refused.
final class Updater: ObservableObject, @unchecked Sendable { // state is only changed on the main thread
    static let shared = Updater()

    struct Release: Equatable {
        let version: String
        let tag: String
        let notes: String
        let pageURL: URL
        let dmgURL: URL
        let dmgName: String
        let checksumURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Double)       // 0...1
        case verifying
        case installing
        case failed(String)            // checking failed
        case installFailed(String)     // downloading, verifying or installing failed
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: Pref.lastUpdateCheck) as? Date

    private var timer: Timer?
    private var downloadObservation: NSKeyValueObservation?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var repo: String {
        Bundle.main.object(forInfoDictionaryKey: "DuckeyUpdateRepo") as? String ?? "th2040arun-gif/duckey"
    }

    var availableRelease: Release? {
        if case .available(let r) = state { return r }
        return nil
    }

    // MARK: Checking

    /// Checks at launch and then every 24 hours, if automatic checks are on.
    func startAutomaticChecks() {
        timer?.invalidate()
        reportFailedInstall()
        guard UserDefaults.standard.object(forKey: Pref.autoUpdateCheck) as? Bool ?? true else { return }
        var due = lastChecked.map { Date().timeIntervalSince($0) > 6 * 3600 } ?? true
        #if DEBUG
        if ProcessInfo.processInfo.environment["CURSORFORGE_UPDATE_TEST"] != nil { due = true }
        #endif
        if due { check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
    }

    func stopAutomaticChecks() {
        timer?.invalidate()
        timer = nil
    }

    func check(userInitiated: Bool = true) {
        switch state {
        case .checking, .downloading, .verifying, .installing: return
        default: break
        }
        state = .checking
        Task {
            do {
                let release = try await fetchLatest()
                await MainActor.run {
                    self.markChecked()
                    if let release, Self.isNewer(release.version, than: Self.currentVersion) {
                        self.state = .available(release)
                        print("update: available \(release.version)"); fflush(stdout)
                        #if DEBUG
                        if ProcessInfo.processInfo.environment["CURSORFORGE_UPDATE_TEST"] == "install" {
                            self.install(release)
                        }
                        #endif
                    } else {
                        self.state = userInitiated ? .upToDate : .idle
                    }
                }
            } catch {
                await MainActor.run {
                    self.markChecked()
                    // Quiet for background checks (e.g. offline); visible when the user asked.
                    self.state = userInitiated ? .failed("Couldn't check for updates: \(error.localizedDescription)") : .idle
                }
            }
        }
    }

    private func markChecked() {
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: Pref.lastUpdateCheck)
    }

    private var latestReleaseURL: URL {
        #if DEBUG
        // Testing only: point at a local stand-in for GitHub's API.
        if let override = ProcessInfo.processInfo.environment["CURSORFORGE_UPDATE_API"], let url = URL(string: override) {
            return url
        }
        #endif
        return URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
    }

    private func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Duckey/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil } // no releases yet
        guard status == 200 else { throw UpdateError.message("GitHub answered with status \(status).") }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]] else {
            throw UpdateError.message("The release information from GitHub wasn't readable.")
        }
        if json["draft"] as? Bool == true || json["prerelease"] as? Bool == true { return nil }
        func asset(_ match: (String) -> Bool) -> (String, URL)? {
            for a in assets {
                if let name = a["name"] as? String, match(name),
                   let url = (a["browser_download_url"] as? String).flatMap(URL.init(string:)) {
                    return (name, url)
                }
            }
            return nil
        }
        guard let dmg = asset({ $0.hasSuffix(".dmg") }) else {
            throw UpdateError.message("The latest release has no .dmg to download.")
        }
        let checksum = asset({ $0 == dmg.0 + ".sha256" })
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return Release(version: version, tag: tag, notes: json["body"] as? String ?? "",
                       pageURL: page, dmgURL: dmg.1, dmgName: dmg.0, checksumURL: checksum?.1)
    }

    /// Compares dotted versions numerically: 1.10 > 1.9, 1.1 == 1.1.0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Installing

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { m } else { nil } }
    }

    func install(_ release: Release) {
        state = .downloading(0)
        Task {
            do {
                let staged = try await download(release)
                try await MainActor.run { try self.replaceAndRelaunch(with: staged) }
            } catch {
                await MainActor.run {
                    self.state = .installFailed(error.localizedDescription)
                    print("update: install failed: \(error.localizedDescription)"); fflush(stdout)
                }
            }
        }
    }

    /// Downloads and verifies the update, returning a verified copy of the new Duckey.app.
    private func download(_ release: Release) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("duckey-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let dmg = work.appendingPathComponent(release.dmgName)

        // 1. Download with progress.
        let tempFile: URL = try await withCheckedThrowingContinuation { cont in
            let task = URLSession.shared.downloadTask(with: release.dmgURL) { url, response, error in
                if let error { cont.resume(throwing: error); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let url else {
                    cont.resume(throwing: UpdateError.message("Download failed (status \(status))."))
                    return
                }
                do {
                    try FileManager.default.moveItem(at: url, to: dmg)
                    cont.resume(returning: dmg)
                } catch { cont.resume(throwing: error) }
            }
            downloadObservation = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
                DispatchQueue.main.async { self?.state = .downloading(p.fractionCompleted) }
            }
            task.resume()
        }
        downloadObservation = nil
        await MainActor.run { self.state = .verifying }

        // 2. Checksum.
        let expected = try await expectedChecksum(release)
        let actual = SHA256.hash(data: try Data(contentsOf: tempFile)).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else {
            throw UpdateError.message("The download's checksum doesn't match the release, so it wasn't installed.")
        }

        // 3. Mount, copy the app out, unmount.
        let mount = work.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, tempFile.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let source = mount.appendingPathComponent("Duckey.app")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw UpdateError.message("The update doesn't contain Duckey.app.")
        }
        let staged = work.appendingPathComponent("Duckey.app")
        try run("/usr/bin/ditto", [source.path, staged.path])

        // 4. Signature: valid, and made with the same certificate as this Duckey.
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path])
        let requirement = try designatedRequirement(of: Bundle.main.bundleURL)
        guard !requirement.contains("cdhash") else {
            throw UpdateError.message("This copy of Duckey is signed ad hoc, so updates can't be verified. Install the new version from GitHub by hand.")
        }
        do {
            try run("/usr/bin/codesign", ["--verify", "-R=\(requirement)", staged.path])
        } catch {
            throw UpdateError.message("The update isn't signed by the same developer as this Duckey, so it wasn't installed.")
        }
        // Updates arrive through this app, not a browser, so remove any quarantine flag.
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
        return staged
    }

    private func expectedChecksum(_ release: Release) async throws -> String {
        if let url = release.checksumURL {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let text = String(data: data, encoding: .utf8),
               let hash = text.split(whereSeparator: \.isWhitespace).first, hash.count == 64 {
                return String(hash)
            }
        }
        // Fallback: "SHA-256 … `<hash>`" in the release notes.
        if let regex = try? NSRegularExpression(pattern: "\\b[0-9a-fA-F]{64}\\b"),
           let match = regex.firstMatch(in: release.notes, range: NSRange(release.notes.startIndex..., in: release.notes)),
           let range = Range(match.range, in: release.notes) {
            return String(release.notes[range])
        }
        throw UpdateError.message("The release has no published checksum, so it can't be verified.")
    }

    private func designatedRequirement(of app: URL) throws -> String {
        let out = try run("/usr/bin/codesign", ["-d", "-r-", app.path], mergeStderr: true)
        guard let line = out.split(separator: "\n").first(where: { $0.contains("designated =>") }) else {
            throw UpdateError.message("Couldn't read this Duckey's signature.")
        }
        return line.components(separatedBy: "designated =>").last!.trimmingCharacters(in: .whitespaces)
    }

    /// Hands over to a tiny script that waits for Duckey to quit, swaps the app
    /// in place and opens the new version. The old app is backed up first; if the
    /// copy or the new app's signature check fails, the backup is put back and the
    /// old version reopens, and the failure is shown at that next launch.
    private func replaceAndRelaunch(with staged: URL) throws {
        let target = Bundle.main.bundleURL
        // Check before quitting that this copy can be replaced at all (read-only
        // volume, translocated, or blocked by macOS's App Management protection).
        let probe = target.appendingPathComponent("Contents/.duckey-update-probe")
        do {
            try Data().write(to: probe)
            try FileManager.default.removeItem(at: probe)
        } catch {
            throw UpdateError.message("Duckey can't replace itself where it is (\(target.deletingLastPathComponent().path)). Install the new version from GitHub by hand.")
        }
        state = .installing
        let work = staged.deletingLastPathComponent()
        // Paths are passed as arguments ($1...), never pasted into the script.
        let script = """
        pid="$1"; staged="$2"; target="$3"; work="$4"; domain="$5"; key="$6"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        backup="$work/Duckey-previous.app"
        if ! /usr/bin/ditto "$target" "$backup"; then
            /usr/bin/defaults write "$domain" "$key" -string "Couldn't back up the current Duckey, so the update wasn't installed."
            /usr/bin/open "$target"; exit 1
        fi
        if /usr/bin/rsync -a --checksum --delete "$staged/" "$target/" && /usr/bin/codesign --verify --deep --strict "$target"; then
            /usr/bin/open "$target"
            rm -rf "$work"
        else
            /usr/bin/rsync -a --checksum --delete "$backup/" "$target/"
            /usr/bin/defaults write "$domain" "$key" -string "The update couldn't be copied into place, so the previous version was restored."
            /usr/bin/open "$target"
        fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script, "duckey-update", String(getpid()), staged.path, target.path, work.path,
                       Bundle.main.bundleIdentifier ?? "local.cursorforge.app", Pref.updateInstallError]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        // Give the script a moment to start, then quit so it can replace us.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }

    /// Shows a failure the swap script recorded while Duckey was closed.
    func reportFailedInstall() {
        let defaults = UserDefaults.standard
        guard let message = defaults.string(forKey: Pref.updateInstallError) else { return }
        defaults.removeObject(forKey: Pref.updateInstallError)
        state = .installFailed(message)
    }

    @discardableResult
    private func run(_ path: String, _ args: [String], mergeStderr: Bool = false) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = mergeStderr ? out : Pipe()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError.message("\(URL(fileURLWithPath: path).lastPathComponent) failed (exit \(p.terminationStatus)).")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
