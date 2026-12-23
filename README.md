# Duckey

Custom cursor themes for macOS: apply a theme system-wide, keep it applied, and
reset back to the standard cursors. It also plays **live wallpapers** (videos
and GIFs on your desktop) and has **Ask Claude**: select text in any app, press
⌥ Space, and get an answer with web sources.

Duckey comes as a Mac app (`Duckey.app`) with a command-line tool and a small
background helper inside. (Its internal name is still CursorForge, so you'll see
that in folder and setting names.)

> **Built-in theme:** Duckey comes with its own **Duckey** cursor theme (drawn
> from the app's duck), which is applied on the very first launch. Deleting it
> keeps it deleted. To add more, click **+** (Add Theme) and choose a
> Windows cursor pack (a folder of `.ani` / `.cur` files, or its `.zip`, as
> downloaded from sites like rw-designer.com), which Duckey converts
> automatically, or a Duckey theme folder (see [Theme format](#theme-format)).

## Install

Needs macOS 13 or later. Download `Duckey-<version>.dmg` from the
[Releases](../../releases) page, open it, and drag **Duckey** into **Applications**.

**First launch:** Duckey isn't notarized by Apple yet, so macOS says it can't
verify it's free of malware. To open it anyway:

1. Try to open Duckey once and close the warning.
2. Go to **System Settings → Privacy & Security**, scroll down, click
   **Open Anyway** next to the Duckey message, and confirm.

Alternatively, run `xattr -dr com.apple.quarantine /Applications/Duckey.app`
in Terminal, or build it yourself (below), which shows no warning at all.

**Ask Claude** needs [Claude Code](https://claude.com/claude-code) installed and
signed in (`claude auth login`), plus Accessibility permission for Duckey
(**Duckey → Settings → Ask Claude → Allow…**). It uses your own Claude account.

**Use at your own risk:** Duckey changes cursors through undocumented macOS
functions, so a future macOS update could stop it working. **Use macOS Cursors**
(⌘⇧R) or logging out always restores the standard cursors.

## Build the app

Needs macOS 13 or later and Swift 5.9 or later. Apple's Command Line Tools are
enough; Xcode isn't required.

```bash
Scripts/build-app.sh            # builds build/Duckey.app
Scripts/build-app.sh --install  # ...and installs it (/Applications, or ~/Applications without admin rights)
```

The script compiles the release build, assembles the bundle, generates the
icon (`Tools/make_icon.py`, needs Pillow) and signs it (Developer ID, a local
certificate named "Duckey Local Signing", or ad hoc; see the script).
Inside the bundle:

```
Duckey.app/Contents/
  MacOS/Duckey                  the app
  Helpers/cursorforge           command-line tool
  Helpers/cursorforge-helper    background helper
```

The helpers sit in `Helpers/` instead of `MacOS/` because macOS file names
ignore case, so `cursorforge` would overwrite `CursorForge`.

## The app

- The sidebar lists your themes with animated previews. The applied theme has
  a green check.
- The detail view shows every cursor in the selected theme, animated, with an
  **Apply** button.
- **+** adds a theme: a Duckey theme folder, single `.cur` / `.ani` cursor files
  (like the one-cursor downloads from Sweezy Cursors; choose a "cursor" and its
  "pointer" file together to get the arrow and the link hand in one theme), a Windows cursor pack folder
  (`.ani` / `.cur`, mapped via its `install.inf`, `.crs`, or file names), or a
  `.zip` of either (also **File → Add Theme…**, ⌘O).
- **Delete** (on a theme's page, ⌘⌫, or right-click) moves a theme to the Trash.
- **↺** goes back to the macOS cursors (⌘⇧R).
- **Keep theme applied** turns the background helper on or off. When the app is
  updated, it replaces the helper with its new version on next launch.
- Right-click a theme for **Show in Finder** or **Move to Trash**.

### Live wallpapers

The window opens on a home page with two cards, **Cursors** and **Wallpapers**:
click one to go in, and **‹ Home** (or ⇧⌘H) to come back. In **Wallpapers**,
videos play on your desktop, under your icons, muted.

- **Import** (or ⇧⌘I, or drop files on the window) adds MP4, MOV, M4V or GIF
  files. GIFs are converted to video. Files are copied into
  `~/Library/Application Support/CursorForge/Wallpapers`.
- On a wallpaper's page: **Set as Wallpaper**, **Fit** (Fill Screen, Fit Video
  with a background colour, Stretch), and **Rotate Left / Right**.
- **Playlists** play videos in order (or shuffled), moving on when each video
  ends or every 1–60 minutes. Reorder them with the arrows.
- **Displays** can give each display its own wallpaper or playlist.
- The **Live Wallpaper** switch, the toolbar, the Dock menu and the menu bar card
  start and stop everything; wallpapers resume when Duckey opens (turn on
  **Open at login** in Settings to have them after a restart).
- Settings → Live Wallpapers: pause while a full-screen or maximized app hides
  the desktop (on by default), pause on battery or in Low Power Mode, and
  **Match still desktop picture**, which sets a frame of the video as your normal
  desktop picture (seen in Mission Control) and puts your own back when stopped.
  Playback always pauses while the display sleeps.
- **Lock Screen** (on a wallpaper's page, macOS 27 only) plays the video while
  your Mac is locked. Duckey converts it to the format of Apple's aerials (up to
  the first minute, about 500 MB), then you pick **Duckey** once in System
  Settings → Wallpaper. macOS has no public way to do this, so an update may break
  it: Duckey points macOS at its own copy of the aerial catalog, leaves Apple's
  untouched, and **Turn Off** removes it. While it's on, macOS doesn't fetch new
  aerials, and **Match still desktop picture** is ignored.

Debug builds can save a picture of their own window, with no Screen Recording
permission needed:

```bash
swift build --product CursorForgeApp
open -n --env CURSORFORGE_SNAPSHOT=/tmp/shot.png path/to/Duckey.app   # bundle containing the debug binary
```

`CURSORFORGE_SNAPSHOT_WINDOW=desktop` captures the live wallpaper window instead,
`CURSORFORGE_PREVIEW=wallpaper|playlist|displays|lockscreen` shows those pages, and
`CURSORFORGE_SECTION=cursors|wallpapers` opens past the home page, and
`CURSORFORGE_DEMO=cursors|wallpapers` opens that card after 2 s and goes home 2 s
later, to capture the page animation.

## Command line

The tool is at `/Applications/Duckey.app/Contents/Helpers/cursorforge`
(or `.build/debug/cursorforge` after `swift build`).

```bash
cursorforge add pack.zip                    # add a theme or Windows cursor pack
cursorforge list                            # installed themes
cursorforge apply MyTheme.cursortheme       # apply now
cursorforge helper install                  # keep it applied, start at login
cursorforge status                          # what's active and registered
cursorforge reset                           # back to the standard cursors
cursorforge helper uninstall                # remove the background helper
```

`apply` copies the theme into `~/Library/Application Support/CursorForge/Themes/`
and applies that copy. The helper needs this because it can't read Documents,
Desktop or Downloads without a privacy prompt.

## Theme format

A theme is a folder (by convention `Name.cursortheme`) containing `theme.json`
and PNG files:

```json
{
  "name": "My Theme",
  "author": "Your Name",
  "version": 1,
  "cursors": [
    {
      "names": ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx"],
      "images": ["arrow@1x.png", "arrow@2x.png", "arrow@4x.png"],
      "frames": 13,
      "frameDuration": 0.1,
      "hotspot": [0, 0],
      "pointSize": [32, 32]
    }
  ]
}
```

- **names**: the macOS cursor slots this artwork fills. One design can cover
  several slots.
- **images**: the same artwork at several resolutions, smallest first. Each
  PNG is a vertical strip of the animation frames, with frame 0 on top.
- **frames**: number of animation frames, from 1 to 24 (the macOS limit).
- **frameDuration**: seconds per frame.
- **hotspot**: the click point in points, measured from the top-left corner.
- **pointSize**: the cursor's size in points (default 32×32).

Common slot names:

| Slot | Cursor |
|---|---|
| `com.apple.coregraphics.Arrow` | Normal arrow |
| `com.apple.coregraphics.IBeam` | Text cursor |
| `com.apple.coregraphics.Wait` | Wait |
| `com.apple.cursor.4` | Busy but clickable |
| `com.apple.cursor.13` | Pointing hand (links) |
| `com.apple.cursor.3` | Not allowed |
| `com.apple.cursor.7` | Crosshair |
| `com.apple.cursor.40` | Help |
| `com.apple.cursor.17`–`19`, `27`, `28`, `38` | Resize left/right |
| `com.apple.cursor.21`–`23`, `31`, `32`, `36` | Resize up/down |

## Tools

These are development helpers and need Pillow (`pip install pillow`).

- `Tools/ani2theme.py <pack> <out.cursortheme>` converts a Windows cursor pack
  (`.ani`/`.cur` files plus an `install.inf` or `.crs` file) into a theme.
- `Tools/make_demo_theme.py <out.cursortheme>` makes a big red test arrow that's
  easy to spot on screen.

## How it works

macOS draws cursors in WindowServer. Changing them system-wide relies on
**undocumented** CoreGraphics/SkyLight functions (`CGSRegisterCursorWithImages`
and related). `Sources/CursorCore/PrivateAPI.swift` looks each one up at
runtime, so a missing function shows up as a clear error instead of a crash.

What testing on macOS 27 showed:

- **Arrow and text cursor**: macOS draws these from the `ArrowS` and `IBeamS`
  slots. Registering only `Arrow` gets overwritten, so the engine always fills
  the `S` slot too.
- **Resetting**: the built-in slots (`com.apple.coregraphics.*`) survive
  `CoreCursorUnregisterAll` and only go back to normal at the next login.
  Before CursorForge applies a theme for the first time, it saves those slots
  to `~/Library/Application Support/CursorForge/SystemDefaults.cursortheme`,
  and `reset` restores that copy. Run `cursorforge defaults save` right after a
  fresh login to refresh the copy.
- **The helper**: a LaunchAgent (`local.cursorforge.helper`). It re-applies the
  theme after wake, display changes, Space switches and user switches, and
  checks every 10 seconds for resets that come without a notification. The
  check is a single lookup, so it costs almost nothing.

## Updates

Duckey checks this repository's latest GitHub release at launch and then once a
day (**Settings → Updates**, or **Duckey → Check for Updates…**). When a newer
version exists, a banner offers **Install**, which:

1. downloads the release's `.dmg`,
2. checks its SHA-256 against the published `.sha256` file (or the checksum in
   the release notes),
3. checks that the app inside is validly signed **with the same certificate as
   the running Duckey**, and
4. replaces Duckey in place and relaunches it.

A download that fails any check is refused, so a release uploaded by someone
else, or a tampered file, is never installed. Drafts and pre-releases are ignored.

### Publishing an update

```bash
Scripts/release.sh 1.1 "What's new in this version"
```

The working tree must be clean, and the version must be higher than `VERSION`.
The script writes the new version to `VERSION`, builds and signs the app and
`.dmg` (notarizing too, once that setup is done), commits "Release v1.1", tags
and pushes it, then creates the GitHub release with the `.dmg` and its
`.sha256`. Release from the Mac that holds the signing certificate: installed
copies only accept updates signed with it.

If you switch to a Developer ID certificate later, installed copies signed with
the local certificate can't verify the first Developer ID release. Install that
one update by hand from the release page; later updates install automatically again.

## Sharing Duckey (signing and notarization)

Other Macs only open a downloaded app without a malware warning if it's signed
with an Apple **Developer ID** and **notarized** (scanned) by Apple. Once the
one-time setup below is done, a single command builds a ready-to-share installer:

```bash
Scripts/notarize.sh
```

It signs Duckey with your Developer ID (hardened runtime), sends the app to
Apple's notary service, staples the approval to it, builds, signs and notarizes
the `.dmg`, then checks the result with Gatekeeper (`spctl`). The output is
`build/Duckey-<version>.dmg`.

### One-time setup

1. **Join the Apple Developer Program** at developer.apple.com/programs
   (US$99 a year). Note your **Team ID** (10 characters, shown under
   Membership details).
2. **Create a Developer ID Application certificate:**
   1. Open **Keychain Access → Certificate Assistant → Request a Certificate
      From a Certificate Authority…**, enter your email, choose
      **Saved to disk**, and save the `.certSigningRequest` file.
   2. At developer.apple.com → **Certificates, Identifiers & Profiles →
      Certificates → +**, choose **Developer ID Application**, upload that
      file and download the `.cer`.
   3. Double-click the `.cer` to add it to your login keychain. Check it with
      `security find-identity -v -p codesigning`: it should list
      `"Developer ID Application: Your Name (TEAMID)"`.
3. **Make an app-specific password** at account.apple.com → **Sign-In and
   Security → App-Specific Passwords** (notarytool can't use your normal
   Apple ID password).
4. **Save the notarization login** in your keychain. It asks for the
   app-specific password, which is stored in the keychain, not in this project:

   ```bash
   xcrun notarytool store-credentials duckey-notary --apple-id YOUR_APPLE_ID_EMAIL --team-id YOUR_TEAM_ID
   ```

After that, `Scripts/build-app.sh` signs with the Developer ID automatically
(set `DUCKEY_SIGN=local` to use the private local certificate instead), and
`Scripts/notarize.sh` does the rest.

On a Mac without the setup, `Scripts/notarize.sh` stops and says which step is
missing.

## Limitations

- Because it uses undocumented macOS functions, it can't go on the Mac App
  Store, and a future macOS update could break it. Notarization allows it
  (it scans for malware; it doesn't review API use), so share it from your own
  site or a store like Gumroad.
- Before the setup above, other Macs block the download. To open a copy there
  anyway: try to open it once, then System Settings → Privacy & Security →
  **Open Anyway**.
- Don't run it alongside another cursor app's helper, like Mousecape's. Both
  will keep re-applying their own theme.
