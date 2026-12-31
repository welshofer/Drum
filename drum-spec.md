# Drum — a modern Cathode

Current product specification, reconciled with the source on 2026-12-30. Drum is a native Mac terminal with an optional phosphor CRT picture inspired by Cathode. It uses Swift 6 with complete strict concurrency, SwiftUI and Metal, with AppKit for the terminal, windows and tabs. The minimum system is macOS 26. The 2560×720 panel is a design and acceptance target, not a requirement for using Drum.

[Using Drum](README.md#using-drum) is the in-app Help destination. This document defines current behaviour and [acceptance gates](#8-phases-and-gates); [CLAUDE.md](CLAUDE.md) contains implementation rules. [Dated records](docs/README.md) describe their own revisions. Later implementation notes supersede older mechanisms, not product requirements. The [original kickoff](docs/history/drum-kickoff-2026-09-10.md) is a historical archive, not an implementation template.

## 1. Scope

**In:**

- A login shell on a pseudoterminal (PTY) in each tab or window. SwiftTerm provides VT100/xterm emulation, input, resizing and scrollback.
- Per-terminal selection and Find, copy/paste, file and text drops, links, progress, accessibility text and foreground-program tracking.
- CRT curvature, sync wobble, bloom, scanlines, aperture grille, vignette and power-on flyback.
- Phosphor presets (amber, green, white and custom colour), optional colour-preserving CRT, live visual controls and bundled bitmap-era fonts.
- Complete factory/user appearance profiles with versioned JSON import/export, plus View-menu font zoom and reset.
- Any number of ordinary resizable windows with a standard title bar and macOS's own tabs, each with a shell of its own; the user can maximise them on the desired display. No display pinning, borderless mode or screen picker.
- Direct native terminal rendering when CRT is disabled.
- Optional boot tone, parsed terminal bell, key clicks, flyback whine and hum, each with volume and finite preview controls. All sounds default off; see [sound behavior and fidelity](docs/sound.md).

**Out (v1):** split panes, session restoration, per-terminal settings, ligatures and GPU-side true persistence. True persistence remains a conditional future phase (§5.1), not a commitment to implement it now.

**Availability:** the [project](project.yml) identifies the app as `com.welshofer.Drum`, version `0.1.0` (build `1`). These are bundle values, not a published release. [Local builds](README.md#build-and-run) use ad-hoc signing. The [Developer ID workflow](docs/distribution.md) is separate; there is no notarized download or automatic updater.

## 2. Architecture

Use `@Observable` state injected with `@Environment`; no MVVM, `ObservableObject` or `@StateObject`. UI state is main-actor isolated. Preserve the concurrency and callback boundaries in [CLAUDE.md](CLAUDE.md).

| Responsibility | Maintained implementation |
| --- | --- |
| Settings scene and menus | [DrumApp.swift](Drum/App/DrumApp.swift), [DrumCommands.swift](Drum/App/DrumCommands.swift) |
| Launch and quit lifecycle | [AppDelegate.swift](Drum/App/AppDelegate.swift) |
| Windows and tabs | [TerminalWindows.swift](Drum/App/TerminalWindows.swift), [TerminalWindow.swift](Drum/App/TerminalWindow.swift) |
| App state and settings persistence, for all windows | [AppState.swift](Drum/App/AppState.swift) |
| One terminal with its power switch, for each window and tab | [Tube.swift](Drum/App/Tube.swift) |
| Picture/input stage composition and shared insets | [RootView.swift](Drum/App/RootView.swift) |
| Shell lifetime, folder and foreground job | [TerminalSession.swift](Drum/Terminal/TerminalSession.swift), [TerminalWorkingDirectory.swift](Drum/Terminal/TerminalWorkingDirectory.swift), [TerminalForeground.swift](Drum/Terminal/TerminalForeground.swift) |
| SwiftTerm host, native/CRT mode switching | [TerminalView.swift](Drum/Terminal/TerminalView.swift) |
| Invalidations, input, pointer mapping and parsed BEL hooks | [DrumTerminalView.swift](Drum/Terminal/DrumTerminalView.swift), [DrumTerminalView+Keys.swift](Drum/Terminal/DrumTerminalView+Keys.swift), [TerminalPointerMap.swift](Drum/Terminal/TerminalPointerMap.swift) |
| Selection, accessibility and Find | [SelectionKeeper.swift](Drum/Terminal/SelectionKeeper.swift), [AccessibleTerminalView.swift](Drum/Terminal/AccessibleTerminalView.swift), [TerminalSearch.swift](Drum/Terminal/TerminalSearch.swift), [FindBar.swift](Drum/App/FindBar.swift) |
| Mirror, display clock and incremental bitmap buffers | [TerminalMirror.swift](Drum/Terminal/TerminalMirror.swift), [TerminalDisplayClock.swift](Drum/Terminal/TerminalDisplayClock.swift), [TerminalBitmapStore.swift](Drum/Terminal/TerminalBitmapStore.swift) |
| Phosphor, font and ANSI palettes | [Phosphor.swift](Drum/CRT/Phosphor.swift), [TerminalTheme.swift](Drum/Terminal/TerminalTheme.swift) |
| CRT parameters, modifier chain and shader functions | [CRTSettings.swift](Drum/CRT/CRTSettings.swift), [CRTEffect.swift](Drum/CRT/CRTEffect.swift), [CRT.metal](Drum/CRT/CRT.metal) |
| Appearance, profiles and terminal preferences | [SettingsView.swift](Drum/Settings/SettingsView.swift), [AppearanceProfilesView.swift](Drum/Settings/AppearanceProfilesView.swift), [TerminalSettingsView.swift](Drum/Settings/TerminalSettingsView.swift) |
| Sound and Dock notifications | [SoundSettingsView.swift](Drum/Settings/SoundSettingsView.swift), [TerminalAudio.swift](Drum/Audio/TerminalAudio.swift), [DockBell.swift](Drum/App/DockBell.swift) |

### Shell and working directory

**Terminal engine:** [Package.resolved](Drum.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) pins SwiftTerm 1.21.0. Do not write another VT parser. Keep the same terminal and PTY alive through host rebuilds, power animation and rendering-mode changes. Use the resolved dependency source when choosing extension points; public methods are not necessarily open to override.

**Launch:** Drum uses the account's login shell, falling back to `$SHELL` and then `/bin/zsh`. If the selected path isn't an executable file, Drum names it on screen and uses `/bin/zsh`. It starts a login shell (`-l`) with the inherited environment, setting `SHELL`, `TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=Drum` and `TERM_PROGRAM_VERSION` from the app's short version. Only if `LANG` is absent does Drum choose a UTF-8 locale from the Mac's preferred language and region, falling back to `en_US.UTF-8`.

**Folder:** the first shell starts at home. A new terminal takes the front terminal's last known folder; a restarted shell uses its own. Drum asks macOS where the local shell is shortly after output and when the foreground program changes. A local `file:` report (OSC 7) counts until the next lookup. Remote hosts don't select a local directory. If the folder has disappeared, can't be entered or doesn't respond in time, Drum uses home.

**Launch failure** leaves the terminal stopped. **Tube → Retry Shell** (⌘⇧R) allows three more attempts after the first failure. A successful launch resets that counter.

**Shell exit** is different. A normal exit after input (including `exit` or ⌃D) closes the tab or window if another terminal remains, regardless of exit code. The last terminal stays open, as does one whose shell was killed or exited before input. Drum reports the status, resets program modes and starts a fresh shell there. It allows five automatic restarts in a rolling minute, then stops and offers ⌘R. Power cycling never replaces a running shell.

**Closing while a program runs:** Drum asks once per close or quit operation if it detects foreground programs other than the shell, including when closing several tabs or logging out. A hidden Drum comes back to ask. Background jobs, `tmux` and `screen` don't count. Detection samples the foreground process group about once a second and relies on shell job control.

**Shutdown:** closing a terminal or quitting cancels pending restarts. Drum sends SIGHUP to a still-owned shell, disconnects the terminal and, while Drum remains running, kills a shell that hasn't exited after about three seconds. Jobs that survive a hangup can continue. New shells don't inherit the PTYs of other windows. See [session](DrumTests/TerminalSessionTests.swift) and [window tests](DrumTests/TerminalWindowTests.swift).

### Terminal output and the Mac

Drum is **not sandboxed**. The following policies govern data crossing the terminal interface, not what a program running as the user can do on the Mac. See [Security](SECURITY.md).

- [Clipboard](Drum/Terminal/TerminalClipboardPolicy.swift): OSC 52 queries get no response. Writes require the Terminal settings opt-in, including for SSH, and are limited to 64 KiB of decoded UTF-8 per write. Ordinary Copy and Paste remain available.
- [Paste and drop](Drum/Terminal/TerminalPastePolicy.swift): remove C0, DEL and C1 controls except tab, newline and carriage return without changing the clipboard. A program using bracketed paste gets one delimited paste, even for a clipboard without text. Otherwise line breaks act as Return. Dropped files become backslash-escaped paths, each followed by a space. Reject a drop containing an invalid path or a control character in a file name.
- [Links](Drum/Terminal/TerminalLinkPolicy.swift): holding ⌘ over a link shows its target. ⌘-click opens HTTP(S) links with a host directly. Other allowed destinations, including files and application links, require explicit confirmation. Block `javascript:`, `data:` and `vbscript:`. Targets over 4,096 UTF-8 bytes are refused.
- [Inline images](DrumTests/HostileOutputTests.swift): SwiftTerm can display image data in output, subject to size limits. The graphics protocol cannot ask Drum to load a local file as the image.

### Keyboard and focus

**Option key:** Option sends Meta by default. Edit → Use Option as Meta Key (⌥⌘O) or the Terminal settings turn that off, so Option types the keyboard layout's own characters. Keys that type nothing, such as arrows, Delete and Return, act as Meta either way. The choice persists and applies to all running terminals.

**Held keys:** every key repeats while it is held, as terminal programs expect, instead of offering accented letters. A choice made for all apps (`ApplePressAndHoldEnabled` in the global defaults) still applies.

**Focus:** programs that ask for it (mode 1004) hear when the terminal loses the keyboard and gets it back, also when that goes to another window or app. Editors use this to look for changed files.

**Pointer:** typing hides it until it moves, as in other text views on the Mac. Shortcuts with ⌘ do not.

**Control keys:** Control sends the control character that macOS has for a key in the current keyboard layout, so ⌃C also works in Russian or Greek. Where it has none for ⌃- or ⌃/, Drum sends ⌃_, with which Emacs and shells undo. ⌃⌫ sends what Delete sends alone. ⌃⏎ is the Mac's shortcut for the context menu. When Option does not send Meta, Control also reaches the brackets that a layout has on Option, such as ⌃] on a German or Swedish keyboard. Programs that use Kitty's keyboard protocol get the key itself, also ⌃⏎. A shortcut that someone has given to a menu item comes first.

**Line keys:** ⌘← and ⌘→ go to the start and the end of the line being typed. ⌘⌫ deletes what is before the cursor; zsh deletes the whole line. Drum sends ⌃A, ⌃E and ⌃U for them. On the alternate screen, which full-screen programs use, the arrows send Home and End, because ⌃A is often tmux's prefix and counts up in Vim. With Kitty's keyboard protocol, SwiftTerm reports the arrows with ⌘ instead, and nothing for ⌘⌫.

**Word keys:** on the normal screen, ⌥← and ⌥→ send ESC b and ESC f, and ⌥⌦ sends ESC d. Shells know these as the previous word, the next word, and deleting one; of `ESC[1;3D` they keep a part as text. Full-screen programs get that, and with Kitty's protocol the keys themselves.

### Selection, accessibility and history

The native input view exposes one read-only accessibility text surface in both rendering modes. Automated [accessibility checks](DrumTests/TerminalAccessibilityTests.swift) cover Unicode text/selection, blank-column caret offsets, scrollback, focus and keyboard input; [spoken VoiceOver acceptance remains open](docs/accessibility-20261005.md).

**Selecting during output:** a selection stays on its text while a program keeps printing, and follows it into the scrollback. It ends when its lines are dropped, cleared or pushed down by a scroll region above them, when a program leaves other text in its place, or when the window changes its number of rows or columns. A program that reads the mouse gets it, but dragging with Shift selects text there too, unless the program claims Shift as well (XTSHIFTESCAPE). Copy never takes text that has replaced the selected one.

**Selecting:** a drag selects from where the mouse was pressed. A triple-click takes the whole line as it was printed, also when it wraps over several rows, and dragging on takes whole lines. Copy takes all that is highlighted, including the last column and both halves of a wide character.

**Lines:** Copy, Find and VoiceOver take lines as they show. SwiftTerm marks a row when text runs on into it, but not when a program then writes something else there, so a row belongs to the line above only if that fills its own row. On the alternate screen, what has scrolled away and what a narrower window has cut off is gone.

**Scrollback:** 500 lines by default, with choices of 1,000, 5,000 and 10,000. The limit persists and applies to each terminal at once, or as soon as a program returns from the alternate screen. A shorter length drops the oldest lines and ends the selection.

**Scrolling:** View → Scroll to Top and Scroll to Bottom (⌘Home, ⌘End), Page Up and Page Down (⌘Page Up, ⌘Page Down) move through the scrollback, even while a program takes the plain keys. The alternate screen has no scrollback, so there the last two send the program its own page keys.

**Clearing:** Edit → Clear to Start (⌘K) drops the scrollback and the screen above the line being typed, and sends nothing to the program. A wrapped line stays whole. It does nothing on the alternate screen, which full-screen programs use.

**Resetting:** Tube → Reset Terminal (⌥⌘R) leaves the alternate screen and ends the modes, colours and title that a program has set, as before each new shell. The screen, the scrollback and the cursor's place stay (after a full-screen program, output goes on below the text), and so does bracketed paste, because a shell would run pasted lines at once without it. The program is not told.

**Right-click menu:** Copy, Paste and Select All, also on a control-click unless the program reads the mouse. SwiftTerm does not pass right clicks on. Copy needs selected text, in this menu and in the Edit menu. The Services of other apps get the selected text, from this menu and the app menu; those that would put text in are not offered.

**Cursor:** programs choose its shape and whether it blinks. The Mac setting Prefer non-blinking cursor keeps the shape and stops the blinking, also when it changes while Drum runs.

**Find:** Edit → Find (⌘F) shows a find bar in both rendering modes. It searches the current screen and scrollback, ignoring case and joining wrapped lines. A single-line selection supplies the query; with no selection the latest match comes first. ⌘⇧G or Return in the bar goes to an older match; ⌘G or Shift-Return goes to a newer one. Both wrap. Escape returns typing to the terminal with the match selected. The count follows the output, and the bar moves to the bottom when it would cover the match. On the alternate screen it searches only that screen.

### Fonts and colour

**Fonts:** the default is Glass TTY VT220 at 20 pt. IBM VGA 8×16 starts at 16 pt and system monospace at 14 pt. Register the two bundled fonts through the bundle and preserve [CREDITS.md](CREDITS.md) and the adjacent licenses. Neither retro font supplies bold or italic faces. Use a monospace fallback for unavailable fonts, the 19 Latin-1 positions where the VT220 differs (including × and no-break space), and missing symbols scaled to the cell width.

**Font zoom:** View → Increase/Decrease/Reset Font Size uses ⌘+/⌘−/⌘0, also accepts ⌘= for ⌘+, stays within 8–48 pt, and persists the current size. Reset uses the selected face's recommended size. Font changes resize the existing terminals and PTYs without DECSTR; geometry changes may reflow text and clear selection. See the [SwiftTerm adapter](Drum/Terminal/TerminalView+Appearance.swift) and [live-process and mode tests](DrumTests/TerminalZoomTests.swift).

**Colours:** foreground follows the phosphor; background is black. **Monochrome phosphor** (default) maps the 16 ANSI slots to phosphor brightness steps. With CRT on, the mask also converts arbitrary input, including true colour, to the selected phosphor. With CRT off, there's no mask to tint explicit RGB colours. **Preserve colours** uses SwiftTerm's ANSI hues and retains RGB through bloom and mask. Clamp colour components before integer palette conversion. Colour-only changes must preserve selection and terminal state. Programs can change and reset the foreground and background (OSC 10, 11, 110 and 111). The next shell starts with the theme's colours and the title Drum.

## 3. Window

Use ordinary AppKit windows with a standard dark title bar, normal resizing, zoom, native full-screen behaviour and native tabs. SwiftUI supplies their content; Settings is the only SwiftUI scene. Each `TerminalWindow` (including each tab) owns a `Tube`. The minimum content size is 480 × 160 points, around 40 columns by 5 rows at the default font size. A narrower window could wrap the history until it no longer fits in scrollback.

The first window uses the last saved non-full-screen frame, or opens centred at 1280 × 400 points. ⌘N and the Dock's **New Window** open another window. ⌘T and the tab bar's + open a tab to the right. ⌃⇥ and ⌃⇧⇥ cycle within the window; a single terminal passes them to the program. ⌘1 through ⌘8 select tabs by position, ⌘9 the last tab. **Move Tab to New Window** and **Merge All Windows** move the existing sessions.

Settings, including font size, are shared. Terminal commands target the front terminal, or the last one that was in front. **Close Window** (⌘⇧W) targets the key window, which may be Settings. In a terminal, the red button and ⌘⇧W close the window with all its tabs; ⌘W closes only the current tab. Drum quits when its last window closes. If only Settings remains, reopening Drum from the Dock opens a terminal.

The title is the one that a program sets, or Drum. The shell's current folder follows it, with a tilde for the home folder; of a long path only the end is shown. A tab shows the title that a program sets, else the program in the foreground, else the last part of the folder. Drum looks for the folder after output and when another program comes to the front. It shows no folder icon there, because macOS would read the folder for it, and a network volume may not answer.

Help → Drum Help (⌘?) opens the GitHub README at `#using-drum`. Keep that heading stable.

Read `@Environment(\.displayScale)` at render time and pass the current scale into rendering settings; persisted scale is not authoritative. Capture uses the window's backing scale. Keep picture and input geometry aligned with shared bezel insets. Draw the image in the overlay of a flexible black stage so its captured size does not expand the window on each update.

## 4. The CRT shaders

[CRT.metal](Drum/CRT/CRT.metal) is the maintained shader source; use it instead of the archived starter code. The corresponding Swift arguments live in [CRTEffect.swift](Drum/CRT/CRTEffect.swift) and [PowerOnTransition.swift](Drum/CRT/PowerOnTransition.swift).

- Barrel maps output position to source position. It curves axes separately so a wide tube can look more cylindrical; keep curvature small enough for useful input targeting.
- Bloom samples two rings and adds glow to the text. Monochrome tints the sampled luminance; Preserve Colours adds sampled RGB. Normal bloom uses 33 samples including the base; live resize temporarily uses 17. A zero-strength bloom bypasses its effect. Keep `maxSampleOffset` at least the sampling radius.
- Mask applies scanlines at a two-device-pixel period, aperture grille, vignette and brightness. Current scanlines use device-row sampling; the archived cosine example produced incorrect pixel-centred samples. The default mask produces monochrome phosphor output; Preserve Colours retains the input RGB.
- Flyback produces the line/dot and fade used by power transitions.
- Barrel, mask and flyback accept `.boundingRect` as `float4 bounds`, with `bounds.zw` providing size. Bloom receives radius, strength, tint and colour mode, without bounds; mask also receives colour mode after its phosphor argument. Match argument types and order at both sides of each SwiftUI call.

Keep current defaults in CRTSettings and Phosphor. The original tuning ranges and formulas are preserved in the historical archive, but they are not instructions to reset existing settings. `CRTSettings.ribbon` uses less horizontal curvature for comparison on the wide panel. It isn't a factory profile or applied automatically by screen size. Wrap time before narrowing to Float so the wobble retains sub-frame precision.

## 5. The modifier chain

Order remains **Bloom → Mask → Barrel → Bezel**. Bloom precedes barrel so the glow curves with the glass. Apply the chain once to the picture container, not the window or AppKit terminal.

The [Phase 1 experiment](docs/phase-1-findings.md) established that putting the AppKit representable under SwiftUI shader modifiers removed it from the window. Keep `InputStage` outside that chain. With CRT enabled, the terminal host is transparent and `PictureStage` renders its mirror, caret, progress and row glow. With CRT disabled, the same terminal host draws directly; mirror captures, mirrored cursor animation and row-flash work stop. Preserve terminal identity, PTY, focus and selection across mode changes.

The mirror follows AppKit invalidations through a window-bound display link requesting 60 Hz. This is a scheduling preference, not a measured frame rate. When a program sends synchronized updates (mode 2026) back to back, the mirror can also capture at a completed update boundary if the previous update has waited more than 35 ms. An unchanged scrollbar after an update doesn't trigger extra captures.

Each IOSurface-backed `CVPixelBuffer` tracks its own dirty regions. Its published image still reads the underlying buffer: **never draw into a buffer whose image is still in use**. The store caches up to four slots, usually two. Hidden windows and background tabs pause capture and release the store's slots while retaining the last published picture. This does not suspend the shell or free all tab memory. Live resize reuses spare capacity, pauses wobble and row flashes, and reduces bloom work without changing saved settings.

The cursor and the thin progress line (OSC 9;4) are overlays, so a blink or a moving bar doesn't require a new terminal bitmap. The mirror redraws the link label when its text changes and removes it when Command is released, even in another app. See the [current capture notes and CPU measurements](docs/performance.md#fourth-pass--programs-such-as-btop-2026-12-30), [buffer tests](DrumTests/TerminalBitmapStoreTests.swift) and [rendering tests](DrumTests/TerminalRenderingTests.swift).

Window-point hit-testing now maps through the same barrel/wobble source-coordinate function and stage insets as the picture, using shared frame time. Selection, drag, links and mouse reports have native-event and actual-Metal computation coverage at ordinary and ribbon backing sizes; [physical-panel and actual-present-frame alignment remain unverified](docs/pointer-mapping-20261005.md). Input-method changes explicitly invalidate an idle mirror after SwiftTerm updates or removes composition. Candidate screen geometry is tested; real candidate-popup acceptance remains open. Bitmap-capture timing does not measure user-visible input latency.

### 5.1 Persistence

Drum uses a brief glow, not previous-frame persistence. When following live output, changes covering less than 60% of the rows get an 80 ms glyph-masked flash. Glow and wobble share a timeline. A blinking, focused CRT cursor has a 2 Hz cycle.

True persistence remains optional only if the existing effect looks flat on the real panel. The original concept blends current and previous frames (`current + 0.86 × previous`) in a Metal path. It would require a separately verified rendering design; adding an `MTKView` under the current SwiftUI shader chain is not a validated implementation. Do not introduce a continuous render loop without that need and evidence.

## 6. Power-on

In each new window and tab and on ⌘R, play the 700 ms flyback/reveal; on ordinary quit, play the 300 ms reverse transition everywhere. [PowerOnTransition.swift](Drum/CRT/PowerOnTransition.swift) is separate from the CRT effect switch. Power cycling is for the terminal in front and preserves its running session. If enabled, the boot tone sounds at first power-on and on ⌘R, not for additional windows and tabs. Hum and flyback whine are shared until the last terminal powers off or Drum becomes inactive.

With system Reduce Motion requested, pause continuous wobble and use a restrained 150 ms power fade without flyback or vertical scaling. This rendering policy is transient and preserves saved artistic settings; necessary terminal updates continue. [Hosted RootView checks](docs/reduced-motion-followup-20261005.md) verify live injected policy changes and the current uninjected OS value while preserving the PTY, selection and saved settings. A recorded actual system-preference change and visual transition exercise remains open.

Ordinary quit uses cancel → power-off → terminate again because `.terminateLater` stalled the main-actor task in the tested configuration. System logout/restart/shutdown is answered immediately so the animation does not cancel the system operation.

## 7. Settings

Settings (⌘,) opens at 500 × 748 points or as high as the display allows. Its height can be changed, and all four tabs scroll. `AppState` persists shared preferences as JSON through `SettingsStore` over UserDefaults. The Dock-bell and clipboard switches use `@AppStorage` directly in `TerminalSettingsView`.

### Appearance

Live controls cover colour mode, phosphor preset/custom colour, bloom, brightness, curvature on each axis, wobble, scanlines, grille, vignette, bezel radius, font and size. The initial look is Vintage Amber with CRT and **Sync wobble** on. Disabling wobble stops continuous motion, not cursor blinking, power transitions or necessary updates. Backing scale and transient resize quality come from runtime state, not a user slider.

Turning **CRT effect** off disables bloom and tube controls with an explanation. Font, phosphor colour and colour mode remain usable, and stored tuning survives the switch. **Reset tube to defaults** keeps the phosphor (including its bloom settings), colour mode, face and size. Persisted CRT settings tolerate missing keys; preserve saved choices when adding fields.

### Profiles

The four [factory appearances](README.md#appearance-and-profiles) are read-only. **Apply Profile** replaces appearance across all terminals without changing the shells, terminal preferences or sound. If no profile holds the look replaced by a profile or a tube reset, **Restore Unsaved Look** can bring it back. Drum keeps only the last such look, until quit.

**Save Current Appearance** adds a user profile. **Update Selected Profile…** and **Remove…** require confirmation. Saving or importing an existing name adds a numeric suffix. **Export Selected…** exports the selected profile, not the current sliders. **Import JSON…** adds a new profile without applying it or overwriting another.

The [JSON format](Drum/Settings/AppearanceProfile.swift) is `drum.appearance` version 1 with `name` and `appearance` (CRT, preset, font and size). It excludes local IDs, runtime display scale, sound, terminal settings and launch commands. [Validation](Drum/Settings/ProfileValidation.swift) rejects invalid tuning, unsupported versions and names outside 1–64 characters or containing controls. An unknown font ID falls back to system monospace. Imports are limited to 64 KiB and storage to 64 user profiles. If a stored record is unreadable, Drum loads the valid ones and keeps the original data for recovery.

### Sound

Five independent opt-in effects have volume and finite previews, plus mains/flyback frequency choices. Parsed incoming BEL rings the bell; Ctrl-G is input to the running program, which decides whether to emit BEL. Key clicks exclude command shortcuts, paste, responses and unfocused events. Stop audio while inactive or powered off, bound simultaneous voices, and keep synthesis/file work off input and redraw paths. Fidelity limits and the deliberate 125 ms boot approximation are documented in [sound.md](docs/sound.md).

The currently previewed sound shows Playing/Stop state with accessible feedback. A sound at volume zero has no preview. Completion follows actual playback state with a finite watchdog; replacement, failure, leaving Settings, deactivation and power-off clear it.

### Terminal

**Use Option as Meta key** starts on and **Scrollback** starts at 500 lines. **Show bells in the Dock** starts on independently of audible BEL: the first bell while Drum is inactive bounces the Dock icon once and leaves a badge until Drum is active again. **Allow programs to write to the clipboard** starts off. See [terminal output policies](#terminal-output-and-the-mac).

## 8. Phases and gates

The original acceptance criteria remain. Implementation, regression coverage and illustrative screenshots do not alone close these gates.

| Phase | Deliverable | Gate | Evidence/status as of 2026-12-30 |
| --- | --- | --- | --- |
| **1** | Xcode project, SwiftTerm running a shell in a black window, bundled bitmap font, phosphor colour theme. | Can run `claude` in it and work normally for 10 min. Resize, copy, paste all correct. | Implemented; **open**. [Window](DrumTests/MainWindowTests.swift), [rendering](DrumTests/TerminalRenderingTests.swift) and [paste](DrumTests/TerminalPasteTests.swift) checks cover parts of the exercise. No complete 10-minute run is recorded. |
| **2** | `CRT.metal` + `CRTEffect` on the terminal; Settings with live sliders; power-on. | 60 fps with wobble on (Instruments) at 2560×720; text legible; keyboard and mouse still correct under curvature; screenshot in `docs/`. | Implemented; **open**. [Screenshots](README.md#screenshots) and [pointer checks](docs/pointer-mapping-20261005.md) aren't [physical-panel acceptance](docs/visual-acceptance-20261005.md). The [retained run](docs/benchmarks/2026-10-05-presentation-workflow/presentation/validation.json) lacks the target panel and a validated presentation track. |
| **3** *(optional)* | True persistence via `MTKView`. | Only if Phase 2 looks flat on the real panel. | Deferred; no evidence requires this optional phase. Its rendering integration needs separate verification (§5.1). |

Phase 2 is the intended experience for the panel. Neither the [CPU measurements](docs/performance.md#fourth-pass--programs-such-as-btop-2026-12-30) nor the [capture and scheduling benchmark](docs/performance-benchmark.md) measures [presentation](docs/performance-presentation-20261005.md). Sustained 60 fps and input-to-screen latency remain unverified.

Separate checks remain open for live [input-method candidates](docs/input-method-20261005.md), [spoken VoiceOver](docs/accessibility-20261005.md), [system Reduce Motion changes](docs/reduced-motion-followup-20261005.md) and [signed distribution](docs/distribution.md). The [AppIntents metadata warning](docs/build-warning-followup-20261005.md) also appeared in the [December builds](CONTRIBUTING.md#verification); those builds do not meet the zero-warning requirement.

## 9. Agent workflow

Follow [CLAUDE.md](CLAUDE.md) and its [build instructions](CLAUDE.md#build). Implement the requested scoped change, consult the relevant maintained source and tests above, and report evidence against affected §8 gates. Verify APIs against the selected SDK/dependency source. Build and test results must distinguish source failures, tooling warnings and checks not performed; keep the zero-warning requirement intact.

Rendering changes should preserve [pixel-reference and retained-image tests](DrumTests/TerminalBitmapStoreTests.swift), [mode/selection/resize checks](DrumTests/TerminalRenderingTests.swift) and comparison in a common colour space. Preserve payload-free signposts and keep raw Instruments traces and process environments local. Use the existing [benchmark/profiling procedure](docs/performance-benchmark.md) for repeatable measurements. Do not repeat the completed Phase 1 hosting experiment unless a specific new change requires it.

## 10. Decision history

The [archived kickoff](docs/history/drum-kickoff-2026-09-10.md) preserves the original formulas, templates and amendments. The [Phase 1 findings](docs/phase-1-findings.md) preserve the reasons for the mirror, flexible stage, bounds contract and quit sequence. The [performance notes](docs/performance.md) document later capture/scheduling/native-mode/sRGB changes, and [sound notes](docs/sound.md) document audio decisions. Consult these for rationale; use the current instructions and source for implementation.
