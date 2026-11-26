import CursorCore
import Foundation

let usage = """
CursorForge — custom cursor themes for macOS

USAGE
  cursorforge apply <theme-folder>    Apply a theme now and keep it applied
  cursorforge reset                   Go back to the standard macOS cursors
  cursorforge status                  Show the active theme and what macOS has registered
  cursorforge add <folder-or-zip>     Add a theme or Windows cursor pack to the library
  cursorforge list                    List installed themes
  cursorforge validate <theme-folder> Check a theme without applying it
  cursorforge defaults save           Re-save macOS's built-in cursors (do this right after logging in)
  cursorforge helper install          Start the background helper now and at every login
  cursorforge helper uninstall        Stop and remove the background helper
  cursorforge helper status           Show whether the helper is running
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func themeURL(_ arg: String?) -> URL {
    guard let arg else { fail("missing theme folder\n\n\(usage)") }
    return URL(fileURLWithPath: (arg as NSString).expandingTildeInPath).standardizedFileURL
}

/// The helper binary sitting next to this tool (in the build folder or the app bundle).
var bundledHelper: URL {
    URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        .deletingLastPathComponent().appendingPathComponent("cursorforge-helper")
}

let args = Array(CommandLine.arguments.dropFirst())

do {
    switch args.first {
    case "apply":
        let installed = try ThemeLibrary.install(from: themeURL(args.dropFirst().first))
        let theme = try CursorController.activate(installed)
        print("Applied “\(theme.name)” (\(theme.cursors.count) designs covering \(theme.allNames.count) cursor types).")
        if !HelperManager.isRunning {
            print("Tip: run `cursorforge helper install` so the theme survives logouts and macOS resets.")
        }

    case "reset":
        if try CursorController.deactivate() {
            print("Restored the standard macOS cursors.")
        } else {
            print("Removed the theme's cursors. The arrow and text cursor will return to normal at your next login.")
        }

    case "status":
        let active = CursorController.activeThemeURL
        print("Active theme: \(active?.path ?? "none (system cursors)")")
        if let active, let theme = try? LoadedTheme.load(from: active) {
            print("Currently applied: \(CursorEngine.isApplied(theme) ? "yes" : "no — macOS has reset it")")
        }
        print("Helper: \(HelperManager.isRunning ? "running" : "not installed")")
        let regs = CursorEngine.registeredCursors()
        print("\nCustom cursors registered with macOS: \(regs.count)")
        for r in regs {
            let name = r.name.padding(toLength: 34, withPad: " ", startingAt: 0)
            print("  \(name)" + String(format: "%2d frame(s)  %gx%g pt  hotspot (%g, %g)",
                                        r.frames, r.size.width, r.size.height, r.hotspot.x, r.hotspot.y))
        }
        let missing = CursorEngine.systemSupport().filter { !$0.1 }.map(\.0)
        if !missing.isEmpty { print("\nWarning: macOS is missing \(missing.joined(separator: ", "))") }

    case "add":
        let installed = try ThemeLibrary.install(from: themeURL(args.dropFirst().first))
        let theme = try LoadedTheme.load(from: installed)
        print("Added “\(theme.name)” (\(theme.cursors.count) designs covering \(theme.allNames.count) cursor types) to your library.")

    case "list":
        let active = CursorController.activeThemeURL?.standardizedFileURL
        for url in ThemeLibrary.installedURLs() {
            let mark = url.standardizedFileURL == active ? "*" : " "
            let name = (try? LoadedTheme.load(from: url).name) ?? "(invalid)"
            print("\(mark) \(name)  —  \(url.lastPathComponent)")
        }

    case "validate":
        let theme = try LoadedTheme.load(from: themeURL(args.dropFirst().first))
        print("“\(theme.name)” is valid: \(theme.cursors.count) designs, \(theme.allNames.count) cursor types.")
        for c in theme.cursors {
            let sizes = c.images.map { "\($0.width)px" }.joined(separator: ", ")
            print("  \(c.names.count) type(s), \(c.frames) frame(s), images \(sizes) — \(c.names.first!)")
        }

    case "defaults":
        guard args.dropFirst().first == "save" else { fail("expected `defaults save`\n\n\(usage)") }
        guard CursorController.activeThemeURL == nil else {
            fail("a theme is active, so the built-in cursors currently hold its art. Run `cursorforge reset`, log out and back in, then try again.")
        }
        try SystemDefaults.save()
        print("Saved the current built-in cursors to \(SystemDefaults.url.path).")
        print("`cursorforge reset` will restore exactly these.")

    case "helper":
        switch args.dropFirst().first {
        case "install":
            try HelperManager.install(binary: bundledHelper)
            print("Helper installed. It runs now and at every login.")
        case "uninstall":
            try HelperManager.uninstall()
            print("Helper removed.")
        case "status":
            print(HelperManager.isRunning ? "Helper is running." : "Helper is not installed.")
        default:
            fail("expected install, uninstall or status\n\n\(usage)")
        }

    case nil, "-h", "--help", "help":
        print(usage)

    default:
        fail("unknown command “\(args[0])”\n\n\(usage)")
    }
} catch {
    fail("\(error)")
}
