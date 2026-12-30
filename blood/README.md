# Drum, in Blood

The same Drum as the Swift app beside it, written in [Blood](https://github.com/anomalyco/blood)
with a thin Objective-C and Metal host. Same look, settings, shortcuts and fonts. It installs
next to the Swift version and starts from its settings.

![A shell drawn through the CRT shaders in amber](docs/tube.png)

*Drawn by the headless renderer on Linux, from the same library and shaders the Mac app uses.*

## Build and run

You need macOS 26, Xcode 26 or later with the Metal Toolchain
(`xcodebuild -downloadComponent MetalToolchain`), and Blood 0.0.23.

```sh
cd blood
blood pkg fetch   # once, for the packages Blood ships
blood run
open target/Drum.app
```

## Check it

```sh
blood test             # the logic, with real shells; runs on macOS and Linux
blood run -- --test    # real windows, fonts, Metal, input methods and VoiceOver; needs a Mac
```

The second leaves pictures of the tube and every settings tab in `target/checks`.

On Linux, `tests/headless/build.sh` compiles `mac/CRT.metal` as C++ around the real library, so a
live shell can be drawn through the real shaders without a Mac:

```sh
tests/headless/build.sh
target/render out.png 1280 400 2 'ls -la /'
```

## Beside the Swift app

On the same Mac, both built for Apple silicon and keeping 500 lines:

| | Swift | Blood |
| --- | ---: | ---: |
| App on disk | 11.0 MB | 7.4 MB |
| Memory after launch | 50 MB | 31 MB |
| Memory after a flood of output | 57 MB | 33 MB |
| 16 MB of plain output | 0.71 s | 0.44 s |
| 8 MB of coloured output | 1.46 s | 0.32 s |

[All the numbers](../docs/benchmarks/2026-12-29-swift-and-blood/summary.md), where Blood doesn't win, and
what that Mac couldn't show. `tests/compare/compare.sh` measures again.

## How it fits together

Blood decides; the host carries it out. Every decision is testable without a window.

- `app.blood` holds the running program. `abi.blood` is the C boundary the host calls.
- `pane.blood`, `mouse.blood`, `keys.blood`, `select.blood`, `find.blood` and `links.blood` are the terminal
  around Blood's `vt` emulator. `shell.blood` is the shell's life, on Blood's `pty`.
- `picture.blood` turns the screen into rectangles, and `glyphs.blood` keeps the atlas they draw from.
  `tube.blood` has the glass: its bend, its power curve and the numbers the shaders read.
- `appearance.blood`, `profile.blood`, `sound.blood`, `store.blood` and `form.blood` are the settings, down to
  which controls the window shows.
- `mac/` has the window, Metal, Core Text, AVFoundation and accessibility.

[FEATURES.md](FEATURES.md) lists every feature of the Swift app, where it lives here and how it
is checked, and what this version improves.
