# The Swift app and the Blood app, side by side

Both built for Apple silicon with the settings they ship with, measured on the same Mac in turns, on
December 29, 2026. The Swift app is `main` at `64a0536`. [Every sample](samples.json) and the
[manifest](manifest.json) are here. Run it again with `tests/compare/compare.sh` from `blood/`.

| Size | Swift | Blood |
| --- | ---: | ---: |
| Whole app | 11.0 MB | 7.4 MB |
| Program | 4.5 MB | 2.5 MB |
| Program without local symbols | 2.6 MB | 2.5 MB |

| Median of 5 (lowest to highest) | Swift | Blood |
| --- | ---: | ---: |
| Launch: window on screen, s | 0.54 (0.40 to 0.81) | 0.42 (0.31 to 0.60) |
| Launch: terminal answering, s | 0.59 (0.42 to 1.01) | 0.43 (0.27 to 0.75) |
| Memory after launch, MB | 50.0 (45.2 to 52.0) | 30.9 (30.4 to 31.2) |
| CPU, at a prompt with wobble, app and window server, % | 39.3 (26.9 to 42.4) | 24.2 (19.2 to 29.9) |
| CPU, at a prompt with wobble, app alone, % | 20.5 (13.9 to 21.7) | 7.56 (6.69 to 9.39) |
| CPU, 30 full screens a second with wobble, app and window server, % | 53.4 (40.4 to 54.7) | 31.6 (19.8 to 35.0) |
| CPU, 30 full screens a second with wobble, app alone, % | 39.1 (29.5 to 39.9) | 11.9 (8.36 to 13.1) |
| Plain output, 16 MB, s | 0.71 (0.61 to 1.36) | 0.44 (0.35 to 0.57) |
| Processor time for that, s | 1.17 (1.07 to 1.99) | 0.31 (0.24 to 0.42) |
| Columns | 95.0 (95.0 to 95.0) | 96.0 (96.0 to 96.0) |
| Rows | 15.0 (15.0 to 15.0) | 15.0 (15.0 to 15.0) |
| Coloured output, 8 MB, s | 1.46 (1.30 to 2.91) | 0.32 (0.24 to 0.41) |
| Memory after output, 500 lines kept, MB | 57.4 (55.5 to 59.3) | 32.7 (32.3 to 33.0) |
| Most memory used, 500 lines kept, MB | 62.9 (61.4 to 64.7) | 33.0 (32.3 to 33.2) |
| CPU, at a prompt without wobble, app and window server, % | 9.65 (8.08 to 10.5) | 2.23 (1.22 to 2.40) |
| CPU, at a prompt without wobble, app alone, % | 1.89 (1.35 to 2.19) | 0.93 (0.58 to 0.99) |
| Plain output, 16 MB, 10,000 lines kept, s | 0.69 (0.61 to 0.91) | 0.46 (0.36 to 0.54) |
| Memory after output, 10,000 lines kept, MB | 81.2 (80.1 to 84.3) | 40.0 (40.0 to 40.2) |
| Most memory used, 10,000 lines kept, MB | 89.5 (88.6 to 91.2) | 40.0 (40.0 to 40.2) |
| Memory after launch, CRT off, MB | 30.9 (30.1 to 31.1) | 27.4 (27.3 to 27.7) |
| CPU, at a prompt with CRT off, app and window server, % | 13.3 (9.90 to 15.1) | 2.42 (1.92 to 2.61) |
| CPU, at a prompt with CRT off, app alone, % | 0.08 (0.05 to 0.12) | 0.88 (0.69 to 0.99) |
| Plain output, 16 MB, CRT off, s | 0.46 (0.43 to 0.52) | 0.49 (0.32 to 0.55) |

The first launch after a build, before macOS had anything cached, took 2.45 s for Swift and 0.82 s
for Blood. That is one sample each.

## Reading it

- **Memory** is the physical footprint, what Activity Monitor shows. Output is 16 MB of plain and 8 MB
  of coloured text.
- **CPU** is a share of one core. The window server draws part of each app for it, and more for one than
  for the other, so both are added up. Its own background work is in there for both.
- **Output** ends when the terminal answers a question asked after the last byte, so all of it has been
  handled. It hasn't all been shown: neither app draws every line of a flood.
- **Launch** is 20 launches each, with macOS's caches warm. The ranges overlap.

## Where Blood doesn't win

- **At a prompt with the CRT off**, its own process uses about 0.9% of a core and Swift's 0.1%. Both blink
  the cursor; Blood draws each blink itself, and SwiftTerm leaves it to the window server, which then
  uses more than Blood saves it. Added up, Blood uses less.
- **Plain output with the CRT off** is a tie.
- **Program size** is nearly the same once Swift's local symbols are taken out, as Blood's are. Most of
  either app is its icon.

## What isn't alike

- Blood fits one column more in the same window: 96 against 95.
- The Swift app comes in part from frameworks that are in macOS already. They count for neither.
- Blood sets its text with the GPU. Memory that a virtual GPU keeps outside the process isn't counted.

## What this Mac can't show

It is a virtual machine with a virtual GPU and a display at 1x. On a Retina display both apps need more
memory for pictures. Nothing here says how smooth either looks, how soon a key shows, or what either
does to a battery. The gates in the spec's §8 stay open.

## A bug it found

In an earlier run, long coloured output in the Blood app sometimes stood still, for up to a minute. After a
hiccup every frame waited for the display, and the main thread had no time left to read the shell. It
now leaves a frame out when that happens. In 300 floods after that the longest took 1.7 s, once, and in
the 60 of this run 0.8 s. `blood run -- --test` checks for it.
