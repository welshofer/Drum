# Drum

<img src="Drum/Resources/Assets.xcassets/AppIcon.appiconset/icon_128.png" width="80" alt="Drum app icon">

A terminal for macOS with a fondness for glowing phosphors, curved glass, and the sound of old hardware.

**macOS 26 or later** · [Build from source](#build-and-run) · [Using Drum](#using-drum) · [Current limits](#current-limits)

![Drum running btop with green phosphor CRT effects](docs/images/terminal.png)

Drum pays homage to **Cathode**, the old macOS terminal app from Secret Geometry that is no longer available. Cathode made a terminal feel like a piece of living, slightly temperamental hardware. Drum isn't as cool as Cathode, but it's a start.

Cathode's original description put it beautifully:

> “Bask in the glow of over-bright phosphors that flash on and slowly fade away.”

That feeling is the inspiration. Drum is an independent project with its own SwiftUI and Metal renderer, built around [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## What it does

- Runs your login shell in ordinary, resizable Mac windows with native tabs and full-screen support. Each terminal has its own shell, selection, search and scrollback.
- Starts with amber phosphor and Glass TTY VT220 at 20 pt. Tune the bloom, scanlines, aperture grille, curvature, vignette and sync wobble, or turn the CRT off without interrupting your work.
- Offers **Preserve colours** for ANSI and true-colour output, handy for diffs and syntax highlighting. Save a look as a profile and share it as JSON.
- Finds text across wrapped lines, keeps selections with scrolling output, takes dropped files as paths and shows progress when a program reports it.
- Synthesizes a boot tone, terminal bell, key clicks, flyback whine and system hum. All five start off.

## Current limits

- **Sessions:** Drum remembers window placement and settings, not open tabs, shells or scrollback after you quit. There are no split panes or per-tab settings. Background tabs stop drawing but still run their programs and use memory.
- **Untrusted output:** use Drum only with files and servers you trust. It runs unsandboxed with your account's permissions. The [clipboard, paste and link safeguards](SECURITY.md#terminal-output) don't make hostile output safe.
- **Typography:** the two retro fonts have no bold or italic faces. Drum doesn't offer programming ligatures.
- **The tube:** new text glows briefly, but the picture doesn't retain trails from previous frames. There's no adjustable bit rate, window transparency, noise or flicker control.

## Screenshots

<p>
  <a href="docs/images/appearance.png"><img src="docs/images/appearance.png" width="30%" alt="Appearance settings with green phosphor, bloom, curvature and tube controls"></a>
  <a href="docs/images/profiles.png"><img src="docs/images/profiles.png" width="30%" alt="Profiles settings showing factory selection, save, import and export controls"></a>
  <a href="docs/images/sound.png"><img src="docs/images/sound.png" width="30%" alt="Sound settings with keyboard, power and room tone controls"></a>
</p>

The `btop` picture above and these Appearance, Profiles and Sound screenshots are from October 2026. Some controls have changed since, and Settings now has a fourth tab, **Terminal**. Click an image to see it at full size.

## Build and run

**Drum is available as source, not a prebuilt app.** There's no GitHub release yet. The App Sandbox required for the Mac App Store and TestFlight prevents the shell from taking control of the terminal, breaking Tab, arrow keys and programs such as Vim. [Developer ID distribution](docs/distribution.md) is a separate process for maintainers.

Use **Xcode 26 or later** with the macOS 26 SDK or newer and its **Metal Toolchain**. Debug and Release builds use ad-hoc signing. You don't need an Apple Developer membership.

Select Xcode under **Xcode → Settings → Locations → Command Line Tools**. If the Metal Toolchain is missing, install it:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Clone the repository and open the included project:

```sh
git clone https://github.com/welshofer/Drum.git
cd Drum
open Drum.xcodeproj
```

Select the **Drum** scheme and **My Mac**, then press ⌘R in Xcode. Swift Package Manager downloads the dependencies on the first build.

**If Xcode says `SwiftTermBuildInfoPlugin` must be enabled**, review the [plugin](https://github.com/migueldeicaza/SwiftTerm/blob/222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5/Plugins/SwiftTermBuildInfoPlugin/plugin.swift) and [generator](https://github.com/migueldeicaza/SwiftTerm/blob/222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5/Sources/SwiftTermBuildInfoGenerator/BuildInfoGenerator.swift) at the revision in [Package.resolved](Drum.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) before approving. Command-line builds can stop here too. After review, you can instead add `-skipPackagePluginValidation` to a single `xcodebuild` invocation.

[XcodeGen](https://github.com/yonaskolb/XcodeGen) generates `Drum.xcodeproj` from [project.yml](project.yml). If you change the project configuration, edit the YAML and run `xcodegen generate` (install with `brew install xcodegen`), rather than editing the generated project.

### Building from Terminal

From the repository root, build Debug with the locked package versions:

```sh
xcodebuild -project Drum.xcodeproj -scheme Drum \
  -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile build
```

For everyday use, build Release and reveal the app in Finder:

```sh
xcodebuild -project Drum.xcodeproj -scheme Drum \
  -configuration Release -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile build
open -R build/Build/Products/Release/Drum.app
```

Drag `Drum.app` to Applications. Drum doesn't update itself. To update, quit Drum, pull the latest source, rebuild and replace the old copy.

## Using Drum

Drum opens your login shell in your home folder. **Drum → Settings…** (⌘,) changes settings for **all** windows and tabs. **Help → Drum Help** (⌘?) opens this section.

[Windows and tabs](#windows-and-tabs) · [Keyboard](#keyboard) · [Scrollback and Find](#scrollback-and-find) · [Copy, paste and links](#copy-paste-and-links) · [Appearance and profiles](#appearance-and-profiles) · [Sound and bells](#sound-and-bells) · [Shell recovery](#shell-recovery)

### Windows and tabs

New terminals start in the front terminal's last known local folder, or at home if it's unavailable. The title bar shows the shell's folder. A tab shows a title set by a program, otherwise the foreground program or folder name.

| Shortcut | Action |
| --- | --- |
| ⌘N / ⌘T | Open a window / a tab to the right of the current tab |
| ⌃⇥ / ⌃⇧⇥ | Next / previous tab. With only one tab, the program gets the keys. |
| ⌘1 to ⌘8 / ⌘9 | Select a numbered tab / the last tab |
| ⌘W | Close the current tab, or its window if it's the only tab |
| ⌘⇧W or the red close button | Close the window **and all its tabs** |
| ⌘Q | Quit Drum |

Drag a tab out or choose **Window → Move Tab to New Window**. **Window → Merge All Windows** brings them back together. You can also open a new window from Drum's Dock menu.

Closing a terminal hangs up its shell. Drum asks once if it detects foreground programs that would end, even when closing several tabs. It doesn't count background jobs, `tmux` or `screen`. Detection relies on shell job control and isn't instantaneous. Save your work first.

If `exit` or ⌃D ends the shell, that tab or window closes. **The last terminal stays open** and starts a fresh shell. To quit instead, close the last window or use ⌘Q.

### Keyboard

| Shortcut | At a shell prompt |
| --- | --- |
| ⌘← / ⌘→ | Go to the start / end of the line |
| ⌥← / ⌥→ | Go back / forward a word |
| ⌥⌦ (Option–Forward Delete) | Delete the next word |
| ⌘⌫ | Delete up to the cursor, or the whole line in zsh |

Option sends Meta by default. If your layout puts `[`, `]` or `@` on Option, turn off **Edit → Use Option as Meta Key** (⌥⌘O) or change it in **Settings → Terminal**. Option with arrows or Delete still works. On the alternate screen used by programs such as Vim, ⌘← and ⌘→ normally send Home and End instead. Programs using the Kitty keyboard protocol can handle these keys differently.

### Scrollback and Find

**Settings → Terminal → Scrollback** keeps 500 lines above the screen by default. You can choose 1,000, 5,000 or 10,000 instead. Reducing the limit discards the oldest lines and clears the selection.

| Shortcut | Action |
| --- | --- |
| ⌘Home / ⌘End | Scroll to the top / bottom |
| ⌘Page Up / ⌘Page Down | Scroll by a page |
| ⌘K | Clear scrollback and everything above the current line, keeping the whole line even if it wraps |
| ⌘F | Find text on screen and in scrollback, ignoring case |
| ⌘⇧G or Return in Find | Older match |
| ⌘G or Shift-Return in Find | Newer match |
| Escape | Close Find and leave the match selected for copying |

Select a word before opening Find to search for it. With no selection, the latest match comes first. Find wraps around and updates the count as output arrives. On the alternate screen, Find searches just that screen, ⌘K does nothing and the page keys go to the program.

On a laptop, fn with an arrow key makes Home (←), End (→), Page Up (↑) or Page Down (↓).

### Copy, paste and links

Drag to select, double-click a word or triple-click a whole wrapped line. Hold Shift while dragging in a program that uses the mouse, unless it also captures Shift. A selection follows its text into scrollback until the text is replaced, discarded or reflowed.

Right-click for **Copy** (⌘C), **Paste** (⌘V), **Select All** (⌘A) and applicable macOS Services. Drop files to insert their paths, escaped for use as shell arguments. Dropping text works like pasting it.

**Read multiline text before pasting.** Drum strips control characters except tabs and line breaks. If the program hasn't enabled bracketed paste, each line break acts like Return and can run a command immediately.

Hold ⌘ over a link to see its destination, then ⌘-click to open it. Web links open directly. Drum asks before opening a file or launching another app through a non-web link.

Terminal output can't query the clipboard. **Settings → Terminal → Allow programs to write to the clipboard** is off by default. Turning it on also allows writes from remote programs over SSH. You don't need it for ordinary Copy and Paste.

### Appearance and profiles

In **Settings → Appearance**, choose Amber (P3), Green (P1), White (P4) or a custom colour. **Monochrome phosphor** tints the whole CRT picture. Choose **Preserve colours** to see a program's colours through the curved glass.

Turn **CRT effect** off for a flat, native terminal without losing the shell, focus, selection or saved tuning. The font, phosphor and 16-colour palette still apply, but explicit RGB colours no longer pass through the monochrome filter.

Use ⌘+ (or ⌘=) and ⌘− to zoom between 8 and 48 pt. ⌘0 resets the face to its recommended size. Changing the font or size can reflow text and clear the selection in every terminal.

In **Settings → Profiles**, select a look and choose **Apply Profile**:

| Factory profile | Font | Picture |
| --- | --- | --- |
| Vintage Amber | Glass TTY VT220, 20 pt | Amber phosphor, the initial look |
| Green Screen | IBM VGA 8×16, 16 pt | Green phosphor |
| Cool White | System monospace, 14 pt | White phosphor |
| Daily Driver | System monospace, 14 pt | Preserved colours, gentler effects, no wobble |

**Save Current Appearance** adds a profile. **Update Selected Profile…** and **Remove…** ask before changing or deleting a saved look. The four factory profiles are read-only. You can save up to 64 profiles of your own.

**Export Selected…** writes the selected profile, not unsaved changes. **Import JSON…** adds a copy without applying it; duplicate names get a number. Profiles don't change terminal or sound settings.

**Reset tube to defaults** keeps the font, colour mode, phosphor and bloom. **Restore Unsaved Look** brings back the last unsaved appearance displaced by a profile or a tube reset, until Drum quits.

For less motion or lower idle power use, turn off **Sync wobble**. The Mac's **Reduce Motion** setting also pauses wobble and replaces the power animation with a short fade. **Prefer non-blinking cursor** stops cursor blinking independently.

### Sound and bells

In **Settings → Sound**, preview a sound without enabling it, or switch it on and set its volume. [Sounds](docs/sound.md) pause when another app is active. Turning off CRT visuals doesn't mute them.

**Settings → Terminal → Show bells in the Dock** is on by default, even with sound off. If a program rings the bell while Drum is in the background, the Dock icon bounces once and keeps a badge until you return.

### Shell recovery

| Tube menu | When to use it |
| --- | --- |
| **Power Cycle** (⌘R) | Replay the power animation in this terminal without interrupting a running shell. |
| **Reset Terminal** (⌥⌘R) | Recover from a program that left the terminal garbled. Resets modes, colours and title without restarting the program or clearing normal scrollback. |
| **Retry Shell** (⌘⇧R) | Try again after a shell failed to launch. Available for up to three retries. |

If the login shell is missing or can't run, Drum tells you and uses `/bin/zsh`. If a shell is killed or exits before any input, Drum shows the status and tries to restart it in the last known folder. After five restarts in a minute it stops; use ⌘R to try again.

## Development

Drum uses Swift 6 with complete strict concurrency checking, SwiftUI, AppKit, SwiftTerm and Metal. See [Contributing](CONTRIBUTING.md) for local checks, the [product specification](drum-spec.md) for current behaviour, and the [documentation index](docs/README.md) for implementation notes and dated evidence.

The [latest CPU and memory measurements](docs/performance.md#fourth-pass--programs-such-as-btop-2026-12-30) don't measure screen presentation. Sustained 60 fps with wobble on the physical 2560×720 panel, legibility and input on that display, and the complete 10-minute terminal exercise remain [open acceptance checks](drum-spec.md#8-phases-and-gates). The AppIntents tooling warning and live input-method and VoiceOver checks are also unresolved.

## License and credits

Drum's original code and documentation are available under the [MIT License](LICENSE). Third-party components retain their own licenses:

- **SwiftTerm:** MIT, with its complete notice in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Glass TTY VT220:** The Unlicense.
- **IBM VGA 8×16:** CC BY-SA 4.0, redistributed unmodified with attribution.

See [CREDITS.md](CREDITS.md) and the [bundled font licenses](Drum/Resources/Fonts/). Cathode is credited as inspiration; the project does not include Cathode's code or assets.
