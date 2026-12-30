# Every feature, and where it went

This is the Swift app's feature list, taken from its source and tests as well as its README, with
each item's place in the Blood version and what checks it. It matches the Swift app at commit
`bb9ed82` (December 29, 2026).

**Checked by** names a test file (`blood test`, which runs on Linux and macOS and starts real
shells) or **Mac**, the checks in `tests/Checks.m` (`blood run -- --test`), which need a real
window, Metal, Core Text and AVFoundation. **By eye** means a person still has to look or listen.

## Terminal

| Feature | Here | Checked by |
| --- | --- | --- |
| Login shell from the password database, `-zsh` and `-l`, inherited environment plus `TERM`, `COLORTERM`, `SHELL`, `TERM_PROGRAM` and its version, and `LANG` from the system's language | `shell`, `app`, `mac/System.m` | shell, app |
| Restart 0.6 s after an exit, with the reason on the tube; stop after five in a minute | `shell`, `app` | shell, app, Mac |
| Failed launch: message, Retry Shell (⌘⇧R), four attempts | `shell`, `form` | shell |
| New shells start where the last one was, asked from the system and OSC 7, if it is still the same folder; else home | `place`, `app`, `mac/System.m` | place, app, Mac |
| The shell's folder in the title bar | `place`, `app` | app, Mac |
| Quitting or closing asks first while a program runs in front; background jobs, tmux and screen don't count | `place`, `app`, `mac/App.m` | place, app, Mac |
| Scrollback of 500, 1,000, 5,000 or 10,000 lines | `history`, `form` | history, form |
| Clear to Start (⌘K), Reset Terminal (⌘⌥R); modes a dead program left on are cleared | `history`, `form` | history, app |
| Nothing the last program printed is lost when it exits | `app` | app |
| Synchronized output shows whole frames | `pane`, `app` | app |
| Programs can set a title aside and bring it back; focus reports | `tap`, `pane` | tap, app |
| One running shell through power cycles, CRT on and off, font and profile changes | `app` | app, Mac |
| Shell ends at quit; a pending restart is cancelled | `app` | app |
| xterm-256color emulation, alternate screen, 256 and 24-bit colour, wide and combined characters | Blood's `vt` | picture, app |
| Kitty graphics, sixel and iTerm2 inline images | `vt`, `images`, `picture` | images, picture |
| Double-width and double-height lines, reverse video, bold, dim, italic, blink, hidden, strike, overline, five underlines | `picture`, `glyphs` | picture |
| Box drawing, blocks, braille and powerline shapes that join | `cell_art`, `glyphs` | glyphs |
| Right-to-left text and joined Arabic | `pane`, `glyphs` | picture, glyphs |
| Progress bar (OSC 9;4) | `pane`, `picture` | picture |
| Block, underline and bar cursors; blinking, unless the system asks for a still one, and solid while typing; hollow without focus; the letter under a block shown in black | `picture` | picture |
| Resize reflows text and tells the shell | `pane`, `app` | app |
| Window title from the shell | `app` | app, Mac |

## Keyboard, mouse and clipboard

| Feature | Here | Checked by |
| --- | --- | --- |
| Control, Option as Meta, function, arrow, page and keypad keys; application modes; kitty keyboard protocol; Control works in any layout; ⌃⏎ opens the menu | `keys`, `vt` | keys |
| ⌘⌥O switches Option between Meta and accents, and the choice is saved | `keys`, `store`, menu | app, form |
| ⌘← and ⌘→ to the ends of the line, ⌘Delete clears it, ⌥← and ⌥→ by word, ⌥⌦ deletes one | `keys` | keys |
| ⌘Home, ⌘End, ⌘Page Up, ⌘Page Down scroll the history | `form`, menu | form, Mac |
| Input methods: composed text drawn in place, committed once, candidate window at the caret | `app`, `mac/TerminalView.m` | keys, picture, Mac; **by eye** with a real Japanese or Chinese keyboard |
| Select by character, word, bracketed expression and line; shift-click; past the edge | `select`, `mouse` | select, mouse |
| A selection stays on its text while output scrolls, and ends when that text changes | `keeper` | keeper |
| Copy, Paste (bracketed, without control characters), Select All, context menu, Services, files dropped on the window | `mac/TerminalView.m`, `vt` | Mac |
| Mouse reporting to programs, Shift to override unless the program asks for it; wheel in full-screen programs | `mouse` | mouse |
| Click to move the cursor at a prompt (OSC 133) | `prompt`, `mouse` | prompt, mouse |
| Pointer lands on the character you see through the curve and wobble | `tube` | tube, against CRT.metal's own arithmetic |
| ⌘-hover shows a link and its real destination, kept true while output changes it and gone when ⌘ is let go anywhere; ⌘-click opens it | `links`, `mouse`, `picture` | links, mouse, picture, app, Mac |
| Web links open; files and other schemes ask with the whole address; script links are refused | `place` | place, app |
| Programs can't read the clipboard; writing is opt-in, bounded and must be text | `place` | place, app |
| Find: next, previous, match case, whole word, regular expression; counts; starts with the selection; moves off the match | `find`, `mac/FindBar.m` | find, app, Mac |
| Scroll bar that fades and drags | `picture` | picture |

## The tube

| Feature | Here | Checked by |
| --- | --- | --- |
| Bloom, then mask (scanlines, grille, vignette, brightness), then barrel, then bezel, once | `mac/CRT.metal` | Mac and the headless renderer; **by eye** |
| Sync wobble, paused by its switch, Reduce Motion, live resize and a hidden window | `tube`, `app` | appearance, tube, app |
| Lighter bloom during live resize | `tube`, `mac/CRT.metal` | **by eye** |
| New text flashes for 80 ms unless most of the screen changed | `pane` | picture |
| Power on in 700 ms, off in 300, flyback line; plain fades with Reduce Motion | `tube` | tube, Mac |
| Power Cycle ⌘R | `app` | app, Mac |
| ⌘Q lets the tube switch off first; logout and restart don't wait | `app`, `mac/App.m` | app, Mac |
| CRT off draws the same terminal directly | `mac/Renderer.m` | Mac |
| Monochrome phosphor or Preserve Colours | `theme`, `picture` | tube, picture |

## Settings, profiles and sound

| Feature | Here | Checked by |
| --- | --- | --- |
| Appearance, Profiles, Sound and Terminal tabs, every control and explanation, live | `form`, `mac/Form.m` | form, Mac; **by eye** |
| Amber, Green, White and custom phosphors; custom colour keeps its glow; reset keeps colours | `appearance`, `form` | appearance, form |
| Glass TTY, IBM VGA and the system font; ⌘+, ⌘−, ⌘0; 8 to 48 pt | `form`, `mac/Glyphs.m` | form, Mac |
| Saved settings, the two older formats' migration, and repair of damaged ones | `store`, `appearance` | appearance, app |
| Four factory profiles; save, apply, remove, import, export; 64 profiles, 64 KB, strict files | `profile`, `form` | profile, form, Mac |
| Profile files work in both versions | `profile` | profile |
| Boot tone, bell, key click, flyback whine and hum, off at first, each with a volume and preview | `sound`, `mac/Sound.m` | sound, form, Mac; **by ear** |
| Mains and flyback pitch; loops fade; silence when Drum is in the background or off | `sound` | sound |
| Dock badge and bounce for a bell in the background, with a switch | `app`, `mac/App.m` | app, form |
| Bell only for a real BEL; clicks only for typing in the terminal | `app` | app |

## Accessibility and the window

| Feature | Here | Checked by |
| --- | --- | --- |
| VoiceOver reads the session as one read-only text area: lines, selection, visible part, caret, focus | `access`, `mac/TerminalView.m` | app, Mac; **by ear** with VoiceOver |
| One dark, resizable window, 1280 by 400 at first, full screen, quits when closed | `mac/App.m` | Mac |

## What this version improves

- **Search that shows its work.** Every match is lit, the count keeps up with new output, and
  searches cross wrapped lines.
- **Readable colour in monochrome.** Text on a coloured background goes dark when one phosphor would
  hide it, and a program's black background stays black.
- **Less work per frame.** The GPU draws the characters, where the Swift app captures its view as a
  bitmap. When only the glass wobbles, the text and its glow are not redrawn, and an idle
  terminal with wobble off only blinks its cursor.
- **Links that find more.** Paths relative to the shell's directory and paths with spaces are links
  when the file exists.
- **Better selection.** It snaps to the nearest gap between characters, words continue across a wrap,
  and a triple click takes the whole wrapped line.
- **Password prompts are protected.** While a program reads a password, other apps can't read the
  keyboard.
- **Hostile output can't stall it.** Link and search patterns run in bounded time.
- **Testable anywhere.** The rules run on Linux with real shells, and the shaders can be drawn there too.

The first version of this list also had dropped files, ⌘K, ⌘Delete, a longer scrollback and a clean
terminal for each new shell. The Swift app has since gained them too.

## Not carried over

- **Intel Macs.** Blood builds for Apple silicon only.
- **The performance harness.** The benchmark scripts, presentation probe and signposts measure SwiftUI and
  SwiftTerm paths that don't exist here. The spec's performance gates stay open for this version.
- **The notarization script.** `scripts/distribute.sh` drives Xcode. `blood run` signs for this Mac
  only, or with a Developer ID given as `--sign`; submitting to Apple is by hand.

Settings are native AppKit controls instead of SwiftUI's, so that window is close to the Swift app's
but not identical.
