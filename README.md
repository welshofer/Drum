# Drum

<img src="Drum/Resources/Assets.xcassets/AppIcon.appiconset/icon_128.png" width="80" alt="Drum app icon">

A terminal for macOS with a fondness for glowing phosphors, curved glass, and the sound of old hardware.

![Drum running btop with green phosphor CRT effects](docs/images/terminal.png)

Drum pays homage to **Cathode**, the old macOS terminal app from Secret Geometry that is no longer available. Cathode made a terminal feel like a piece of living, slightly temperamental hardware. Drum isn't as cool as Cathode, but it's a start.

Cathode's original description put it beautifully:

> “Bask in the glow of over-bright phosphors that flash on and slowly fade away.”

That feeling is the inspiration. Drum is an independent project with its own SwiftUI and Metal renderer, built around [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## What it does

- Runs your login shell in one ordinary, resizable macOS window, with native full-screen support.
- Adds bloom, scanlines, an aperture grille, curvature, vignette, and subtle sync wobble.
- Offers amber, green, white, and custom phosphors, plus a **Preserve Colours** mode for ANSI and true-colour output.
- Includes Glass TTY VT220, IBM VGA 8×16, and system monospace fonts, with quick font zoom.
- Saves complete appearance profiles and imports/exports them as JSON. Vintage Amber, Green Screen, Cool White, and Daily Driver are included.
- Keeps 500 to 10,000 lines of history. Selected text stays selected while more output arrives, as long as it is in the history.
- Takes dropped files as paths, offers Copy and Paste on right-click, and shows a bell in the Dock while another app is in front.
- Provides optional synthesized boot tones, terminal bells, key clicks, CRT flyback whine, and system hum. Sounds start off and pause when Drum is inactive.
- Lets you turn CRT effects off while keeping the same running shell.
- Shows the shell's current folder in the title bar.
- Asks before closing or quitting while a program runs in the foreground.

Drum is an early project. Cathode's adjustable bit rate, transparency, noise, flicker, and slowly fading phosphor persistence are inspirations for the future; they aren't features of Drum today. Tabs and split panes are also outside the current scope.

## Screenshots

<p>
  <a href="docs/images/appearance.png"><img src="docs/images/appearance.png" width="30%" alt="Appearance settings with green phosphor, bloom, curvature and tube controls"></a>
  <a href="docs/images/profiles.png"><img src="docs/images/profiles.png" width="30%" alt="Profiles settings showing factory selection, save, import and export controls"></a>
  <a href="docs/images/sound.png"><img src="docs/images/sound.png" width="30%" alt="Sound settings with keyboard, power and room tone controls"></a>
</p>

Appearance, profiles, and sound settings. Click an image to see it at full size.

## Build and run

Drum requires **macOS 26 or later**, **Xcode 26 or later** with the macOS 26 SDK (or newer), the **Metal Toolchain**, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The project uses Swift 6 with complete strict concurrency checking. The latest local verification used Xcode 27.0 on Apple silicon.

Install XcodeGen through Homebrew if needed:

```sh
brew install xcodegen
```

Select your installed Xcode under **Xcode → Settings → Locations → Command Line Tools**. Install its Metal Toolchain if needed:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Then clone and generate the project:

```sh
git clone https://github.com/welshofer/Drum.git
cd Drum
xcodegen generate
open Drum.xcodeproj
```

Select the **Drum** scheme, choose **My Mac**, and run. Debug and Release use ad-hoc signing; an Apple Developer membership is not needed for a local build. Swift Package Manager downloads the dependencies on the first build.

SwiftTerm includes a build-information plugin. Review the plugin at the revision in `Package.resolved` before approving Xcode's trust prompt. A command-line build can use `-skipPackagePluginValidation` for that invocation after review; the normal build below retains validation:

```sh
xcodebuild -project Drum.xcodeproj -scheme Drum \
  -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile build
```

`project.yml` is the project source of truth. Regenerate with XcodeGen after changing project configuration; don't hand-edit the generated project.

## Using Drum

Open **Drum → Settings…** (⌘,) to tune the picture, apply/save a profile, or enable sounds. Imported profiles are added to your saved list; choose **Apply Profile** to use one. Profiles contain appearance settings only and keep your shell and sound settings intact.

| Shortcut | Action |
| --- | --- |
| ⌘+ / ⌘− | Increase / decrease font size |
| ⌘0 | Reset the selected font to its recommended size |
| ⌘← / ⌘→ | Go to the start / end of the line you are typing |
| ⌥← / ⌥→ | Go to the previous / next word in the shell |
| ⌘⌫ | Delete the line up to the cursor, or all of it in zsh |
| ⌘K | Clear the history and the screen above the line you are typing |
| ⌘Home / ⌘End | Scroll to the start / end of the history |
| ⌘Page Up / ⌘Page Down | Scroll by a page |
| ⌘F | Find text in the terminal and its scrollback, latest match first |
| ⌘G / ⌘⇧G | Next / previous match |
| ⌘R | Power cycle the picture while the shell keeps running |
| ⌥⌘R | Reset the terminal when a program has left it garbled |
| ⌘⇧R | Retry a failed shell launch, when available |

On a laptop, fn with an arrow key makes Home (←), End (→), Page Up (↑) and Page Down (↓).

Drop files on the terminal to insert their paths, ready to use as arguments.

In a program that uses the mouse, such as tmux or htop, hold Shift to select text with it.

Font size stays within 8–48 pt. Font changes reflow text and clear its selection while preserving the running process and terminal modes. Reduce Motion pauses sync wobble.

If your keyboard layout puts characters such as `[`, `]` or `@` on Option, turn off **Edit → Use Option as Meta Key** (⌥⌘O).

Drum runs real shell commands with your user account's normal permissions. It is not sandboxed. Terminal-origin clipboard access is disabled by default; see the Terminal settings before opting in.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for checks and project conventions. [drum-spec.md](drum-spec.md) describes the current scope and acceptance gates; [CLAUDE.md](CLAUDE.md) records implementation invariants.

The existing AppIntents metadata tooling warning remains unresolved. Regression tests are useful evidence, but physical-display readability, real IME/VoiceOver interaction, and presentation performance still need their specified acceptance checks. Screenshots do not establish those results.

Developer ID signing, notarization, and downloadable-app distribution are documented in [docs/distribution.md](docs/distribution.md). Those are separate from building or sharing the source; no notarized release is claimed here.

## License and credits

Drum's original code and documentation are available under the [MIT License](LICENSE). Third-party components retain their own licenses:

- **SwiftTerm:** MIT, with its complete notice in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Glass TTY VT220:** The Unlicense.
- **IBM VGA 8×16:** CC BY-SA 4.0, redistributed unmodified with attribution.

See [CREDITS.md](CREDITS.md) and the [bundled font licenses](Drum/Resources/Fonts/). Cathode is credited as inspiration; the project does not include Cathode's code or assets.
