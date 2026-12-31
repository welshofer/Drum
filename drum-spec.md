# Drum — a modern Cathode

Current product specification, reconciled 2026-10-05, with windows and tabs added on 2026-12-30. Native macOS 26 terminal app: Swift 6 strict concurrency, SwiftUI and Metal, with AppKit where required by the terminal integration. A working shell with the phosphor CRT appearance inspired by Cathode, sized for a 2560×720 panel and usable at ordinary window sizes.

[CLAUDE.md](CLAUDE.md) contains current agent rules; this document contains product requirements and acceptance gates. Dated documents record evidence at their stated date/revision. Later implementation notes supersede older mechanisms, not product requirements. The [original kickoff](docs/history/drum-kickoff-2026-09-10.md) is a historical archive, not an implementation template.

## 1. Scope

**In:**

- A real terminal emulator: PTY running the user's login shell, full VT100/xterm, resize, copy/paste and scrollback, provided by SwiftTerm.
- CRT curvature, sync wobble, bloom, scanlines, aperture grille, vignette and power-on flyback.
- Phosphor presets (amber, green, white and custom colour), optional colour-preserving CRT, live visual controls and bundled bitmap-era fonts.
- Complete factory/user appearance profiles with versioned JSON import/export, plus View-menu font zoom and reset.
- Any number of ordinary resizable windows with a standard title bar and macOS's own tabs, each with a shell of its own; the user can maximise them on the desired display. No display pinning, borderless mode or screen picker.
- Direct native terminal rendering when CRT is disabled.
- Optional boot tone, parsed terminal bell, key clicks, flyback whine and hum, each with volume and finite preview controls. All sounds default off; see [sound behavior and fidelity](docs/sound.md).

**Out (v1):** split panes, bringing windows and tabs back at the next launch, ligatures and GPU-side true persistence. True persistence remains a conditional future phase (§5.1), not a commitment to implement it now.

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
| Long-lived terminal, shell and row flashes | [TerminalSession.swift](Drum/Terminal/TerminalSession.swift) |
| SwiftTerm host, native/CRT mode switching | [TerminalView.swift](Drum/Terminal/TerminalView.swift) |
| Invalidations, input and parsed BEL hooks | [DrumTerminalView.swift](Drum/Terminal/DrumTerminalView.swift) |
| Mirror, display clock and incremental bitmap buffers | [TerminalMirror.swift](Drum/Terminal/TerminalMirror.swift), [TerminalDisplayClock.swift](Drum/Terminal/TerminalDisplayClock.swift), [TerminalBitmapStore.swift](Drum/Terminal/TerminalBitmapStore.swift) |
| Phosphor, font and monochrome ANSI palette | [Phosphor.swift](Drum/CRT/Phosphor.swift), [TerminalTheme.swift](Drum/Terminal/TerminalTheme.swift) |
| CRT parameters, modifier chain and shader functions | [CRTSettings.swift](Drum/CRT/CRTSettings.swift), [CRTEffect.swift](Drum/CRT/CRTEffect.swift), [CRT.metal](Drum/CRT/CRT.metal) |
| Appearance and sound controls | [SettingsView.swift](Drum/Settings/SettingsView.swift), [SoundSettingsView.swift](Drum/Settings/SoundSettingsView.swift) |

**Terminal engine:** SwiftTerm via SPM owns parsing, PTY, input, resize and scrollback. Do not write another VT parser. Keep the same terminal and PTY alive through host rebuilds, power animation and rendering-mode changes. Use the resolved dependency source when choosing extension points; public methods are not necessarily open to override.

When the login shell is not an executable file, Drum names it on screen and starts `/bin/zsh` instead. Programs get the first language in System Settings as `LANG` when the system has a locale for it, else US English. Shell launch failure stays stopped and offers a bounded **Tube → Retry Shell** action. Unexpected exits restart in the folder where the system last saw the shell. Drum looks shortly after output, so this needs no shell integration. A local folder that the shell reports (OSC 7) counts until the next look. If the folder is gone, cannot be entered or does not respond, the shell starts at home. Closing a window or tab and quitting cancel pending restart work before they end a still-owned process.

That works like a terminal that is disconnected: the shell gets SIGHUP, ends its jobs and itself, and macOS ends the program in the foreground. While Drum goes on, a shell that ignores this is killed after three seconds. What `nohup` has started goes on, as in other terminals. No shell inherits the terminals of other windows, or programs there could type into them.

Terminal-output clipboard queries are denied. Output-driven writes require the Terminal settings opt-in and are limited to 64 KiB; ordinary user Copy/Paste remains available. Pasted text loses its control characters, including escape and Ctrl-C but not tab, newline or carriage return, so it cannot carry its own end-of-paste marker; the clipboard itself is unchanged, and a paste without text is still announced to programs that use bracketed paste. Other programs get Return at the end of each line, as if it were typed. Text dropped on the terminal is pasted the same way. Dropped files arrive as paths with backslash escapes, each followed by a space; a drop is refused when a file name holds a control character. Activated HTTP(S) links use the platform opener. Local-file and application links show their destination and require explicit confirmation; unsafe script/data schemes are blocked. Programs can show images from what they print, up to SwiftTerm's size limits, but cannot make Drum open files for that.

The native input view exposes one read-only accessibility text surface in both rendering modes. Automated AX checks cover Unicode text/selection, blank-column caret offsets, scrollback, focus and keyboard input; [spoken VoiceOver acceptance remains open](docs/accessibility-20261005.md).

**Fonts:** Glass TTY VT220 and IBM VGA 8×16 are bundled with their licenses. Preserve [CREDITS.md](CREDITS.md) and the adjacent license files. Register fonts through the bundle; keep a usable monospace fallback. Default font sizes and names live in AppState and TerminalTheme. The VT220 had other characters than Latin-1 in 19 places, such as × and the no-break space; those come from another font. So do most symbols, scaled to the width of a cell.

**Colours:** foreground follows the phosphor; background is black. Monochrome remains the default: ANSI colours map to phosphor brightness steps, and the CRT mask converts arbitrary input colours, including true-colour escapes, into the selected phosphor. Preserve Colours uses SwiftTerm's ANSI hues and retains RGB through bloom and mask. Both modes keep scanlines, grille, vignette, brightness and curvature. Clamp colour components before integer palette conversion. Colour-only changes must preserve selection and terminal state. Programs can change the text and background colours and ask for them back (OSC 10, 11, 110 and 111). The next shell starts with the theme's colours and the title Drum.

**Option key:** Option sends Meta by default. Edit → Use Option as Meta Key (⌥⌘O) or the Terminal settings turn that off, so Option types the keyboard layout's own characters. Keys that type nothing, such as arrows, Delete and Return, act as Meta either way. The choice persists and applies to the running terminal.

**Held keys:** every key repeats while it is held, as terminal programs expect, instead of offering accented letters. A choice made for all apps (`ApplePressAndHoldEnabled` in the global defaults) still applies.

**Focus:** programs that ask for it (mode 1004) hear when the terminal loses the keyboard and gets it back, also when that goes to another window or app. Editors use this to look for changed files.

**Pointer:** typing hides it until it moves, as in other text views on the Mac. Shortcuts with ⌘ do not.

**Control keys:** Control sends the control character that macOS has for a key in the current keyboard layout, so ⌃C also works in Russian or Greek. Where it has none for ⌃- or ⌃/, Drum sends ⌃_, with which Emacs and shells undo. ⌃⌫ sends what Delete sends alone. ⌃⏎ is the Mac's shortcut for the context menu. When Option does not send Meta, Control also reaches the brackets that a layout has on Option, such as ⌃] on a German or Swedish keyboard. Programs that use Kitty's keyboard protocol get the key itself, also ⌃⏎. A shortcut that someone has given to a menu item comes first.

**Line keys:** ⌘← and ⌘→ go to the start and the end of the line being typed. ⌘⌫ deletes what is before the cursor; zsh deletes the whole line. Drum sends ⌃A, ⌃E and ⌃U for them. On the alternate screen, which full-screen programs use, the arrows send Home and End, because ⌃A is often tmux's prefix and counts up in Vim. With Kitty's keyboard protocol, SwiftTerm reports the arrows with ⌘ instead, and nothing for ⌘⌫.

**Word keys:** on the normal screen, ⌥← and ⌥→ send ESC b and ESC f, and ⌥⌦ sends ESC d. Shells know these as the previous word, the next word, and deleting one; of `ESC[1;3D` they keep a part as text. Full-screen programs get that, and with Kitty's protocol the keys themselves.

**Selecting during output:** a selection stays on its text while a program keeps printing, and follows it into the scrollback. It ends when its lines are dropped, cleared or pushed down by a scroll region above them, when a program leaves other text in its place, or when the window changes its number of rows or columns. A program that reads the mouse gets it, but dragging with Shift selects text there too, unless the program claims Shift as well (XTSHIFTESCAPE). Copy never takes text that has replaced the selected one.

**Selecting:** a drag selects from where the mouse was pressed. A triple-click takes the whole line as it was printed, also when it wraps over several rows, and dragging on takes whole lines. Copy takes all that is highlighted, including the last column and both halves of a wide character.

**Lines:** Copy, Find and VoiceOver take lines as they show. SwiftTerm marks a row when text runs on into it, but not when a program then writes something else there, so a row belongs to the line above only if that fills its own row. On the alternate screen, what has scrolled away and what a narrower window has cut off is gone.

**Scrollback:** 500 lines by default. The Terminal settings offer up to 10,000; a change persists and applies to the running terminal at once, or as soon as a full-screen program gives the normal screen back. A shorter length drops the oldest lines and ends the selection.

**Scrolling:** View → Scroll to Top and Scroll to Bottom (⌘Home, ⌘End), Page Up and Page Down (⌘Page Up, ⌘Page Down) move through the scrollback, also while a program takes the plain keys. A full-screen program has no scrollback, so there the last two send it its own page keys.

**Smallest window:** 480 × 160 points, 40 columns by 5 rows at the default font size. A narrower window would wrap the history until it no longer fits in the scrollback.

**Bell in the background:** the Dock icon bounces once and keeps a badge until Drum is active again. The Terminal settings can turn this off.

**Clearing:** Edit → Clear to Start (⌘K) drops the scrollback and the screen above the line being typed, and sends nothing to the program. A wrapped line stays whole. It does nothing on the alternate screen, which full-screen programs use.

**Resetting:** Tube → Reset Terminal (⌥⌘R) leaves the alternate screen and ends the modes, colours and title that a program has set, as before each new shell. The screen, the scrollback and the cursor's place stay (after a full-screen program, output goes on below the text), and so does bracketed paste, because a shell would run pasted lines at once without it. The program is not told.

**Right-click menu:** Copy, Paste and Select All, also on a control-click unless the program reads the mouse. SwiftTerm does not pass right clicks on. Copy needs selected text, in this menu and in the Edit menu. The Services of other apps get the selected text, from this menu and the app menu; those that would put text in are not offered.

**Cursor:** programs choose its shape and whether it blinks. The Mac setting Prefer non-blinking cursor keeps the shape and stops the blinking, also when it changes while Drum runs.

**Find:** Edit → Find (⌘F) shows a find bar above the picture in both rendering modes. It searches the screen and the scrollback in any case, joins wrapped lines, and starts with the selected text or the latest match. ⌘G and ⌘⇧G, or Return and Shift-Return in the bar, move through the matches; Escape returns typing to the terminal with the match selected. While the bar is open, the count follows the output, and the bar moves to the bottom when it would cover the match. In a full-screen program it searches that program's screen.

**Closing while a program runs:** Drum asks before it closes a tab or window or quits while a program other than the shell is in the foreground, also when the Mac logs out. It asks once, however many programs would end, also when macOS closes several tabs or windows. Background jobs do not count, nor do tmux and screen, which go on without the terminal. About once a second, Drum looks which process group has the terminal. That needs the shell's job control, which is on unless someone turns it off. While Drum is hidden, it comes back to ask before it quits.

**When a shell ends:** `exit` and ⌃D close its tab or window, whatever the exit status. The last one stays open and gets a new shell, and so does one where nobody has typed anything or where the shell was killed: something went wrong then, and the screen says what.

**Font zoom:** View → Increase/Decrease/Reset Font Size uses ⌘+/⌘−/⌘0, also accepts ⌘= for ⌘+, stays within 8–48 pt, and persists the current size. Reset uses the selected face's recommended size. Font changes resize the existing terminal and PTY without DECSTR; geometry changes may reflow text and clear selection. The pinned SwiftTerm adapter is documented in `TerminalView+Appearance.swift` and covered by live-process/mode tests.

## 3. Window

Use ordinary AppKit windows with a standard dark title bar, normal resizing, zoom, native full-screen behavior and native tabs, and SwiftUI for what is in them. SwiftUI's own windows cannot open a tab, and ask one by one before the app quits. No screen-pinning state or `ScreenPinning.swift` is required.

The first window opens where the last one was. Others open a little beside the one in front, tabs to the right of it, and both with the shell in its folder. Settings and the font size are the same everywhere. Menu items are for the terminal in front, or the last one that was; only Close Window is always for the window with the keyboard, which can be the settings. The red button closes the window with all its tabs, ⌘W only the tab in front. Drum quits with its last window.

The title is the one that a program sets, or Drum. The shell's current folder follows it, with a tilde for the home folder; of a long path only the end is shown. A tab shows the title that a program sets, else the program in the foreground, else the last part of the folder. Drum looks for the folder after output and when another program comes to the front. It shows no folder icon there, because macOS would read the folder for it, and a network volume may not answer.

Help → Drum Help (⌘?) opens the README's section on using Drum in the browser.

Read `@Environment(\.displayScale)` at render time and pass the current scale into rendering settings; persisted scale is not authoritative. Capture uses the window's backing scale. Keep picture and input geometry aligned with shared bezel insets. Draw the image in the overlay of a flexible black stage so its captured size does not expand the window on each update.

## 4. The CRT shaders

[CRT.metal](Drum/CRT/CRT.metal) is the maintained shader source; use it instead of the archived starter code. The corresponding Swift arguments live in [CRTEffect.swift](Drum/CRT/CRTEffect.swift) and [PowerOnTransition.swift](Drum/CRT/PowerOnTransition.swift).

- Barrel maps output position to source position. It curves axes separately so a wide tube can look more cylindrical; keep curvature small enough for useful input targeting.
- Bloom samples two rings and adds glow to the text. Monochrome tints the sampled luminance; Preserve Colours adds sampled RGB. Normal bloom uses 33 samples including the base; live resize temporarily uses 17. A zero-strength bloom bypasses its effect. Keep `maxSampleOffset` at least the sampling radius.
- Mask applies scanlines at a two-device-pixel period, aperture grille, vignette and brightness. Current scanlines use device-row sampling; the archived cosine example produced incorrect pixel-centred samples. The default mask produces monochrome phosphor output; Preserve Colours retains the input RGB.
- Flyback produces the line/dot and fade used by power transitions.
- Barrel, mask and flyback accept `.boundingRect` as `float4 bounds`, with `bounds.zw` providing size. Bloom receives radius, strength, tint and colour mode, without bounds; mask also receives colour mode after its phosphor argument. Match argument types and order at both sides of each SwiftUI call.

Keep current defaults in CRTSettings and Phosphor. The original tuning ranges and formulas are preserved in the historical archive, but they are not instructions to reset existing settings. Wide-panel tuning uses less horizontal curvature; verify readability at the real size rather than copying old constants. Wrap time before narrowing to Float so the wobble retains sub-frame precision.

## 5. The modifier chain

Order remains **Bloom → Mask → Barrel → Bezel**. Bloom precedes barrel so the glow curves with the glass. Apply the chain once to the picture container, not the window or AppKit terminal.

The [Phase 1 experiment](docs/phase-1-findings.md) established that putting the AppKit representable under SwiftUI shader modifiers removed it from the window. Keep InputStage outside that chain. With CRT enabled, the terminal host is transparent and PictureStage renders its mirror, caret and row glow. With CRT disabled, the same terminal host draws directly; mirror captures, mirrored cursor animation and row-flash work stop. Preserve terminal identity, PTY, focus and selection across mode changes.

The mirror follows AppKit invalidations through a window-bound display link. Each reusable backing buffer retains its own dirty regions; clean or hidden terminals pause capture, and those in background tabs keep only their last picture. The buffers are ones that the graphics chip reads directly, because SwiftUI converts any other image for each frame. A buffer is drawn into again only when nobody has its image any more. Scrollbar refresh is bounded after scroll activity; a program that draws in one go (mode 2026) is not such activity. The thin line for a program's progress (OSC 9;4) is drawn over the mirror's picture, like the cursor, so that a moving bar needs no captures. The label that shows where a link leads is redrawn whenever its text changes, and goes when Command is no longer held, wherever it was released. Live resize reuses bitmap capacity and temporarily reduces effect work without changing saved settings. See the [performance implementation notes](docs/performance.md) and [rendering regression tests](DrumTests/TerminalRenderingTests.swift).

Window-point hit-testing now maps through the same barrel/wobble source-coordinate function and stage insets as the picture, using shared frame time. Selection, drag, links and mouse reports have native-event and actual-Metal computation coverage at ordinary and ribbon backing sizes; [physical-panel and actual-present-frame alignment remain unverified](docs/pointer-mapping-20261005.md). Input-method changes explicitly invalidate an idle mirror after SwiftTerm updates or removes composition. Candidate screen geometry is tested; real candidate-popup acceptance remains open. Bitmap-capture timing does not measure user-visible input latency.

### 5.1 Persistence

Shipping persistence is cursor and new-text glow: changed rows receive an 80 ms glyph-masked flash, and the blinking block cursor has a 2 Hz cycle. Glow and wobble share a timeline; cursor blinking does not require a terminal bitmap redraw.

True persistence remains optional only if the existing effect looks flat on the real panel. The original concept blends current and previous frames (`current + 0.86 × previous`) in a Metal path. It would require a separately verified rendering design; adding an `MTKView` under the current SwiftUI shader chain is not a validated implementation. Do not introduce a continuous render loop without that need and evidence.

## 6. Power-on

In each new window and tab and on ⌘R, play the 700 ms flyback/reveal; on ordinary quit, play the 300 ms reverse transition everywhere. [PowerOnTransition.swift](Drum/CRT/PowerOnTransition.swift) supplies the transition. Power cycling is for the terminal in front and preserves its session. The boot tone sounds at launch and on ⌘R, but not for further windows and tabs; hum and flyback whine go on until the last one is off.

With system Reduce Motion requested, pause continuous wobble and use a restrained 150 ms power fade without flyback or vertical scaling. This rendering policy is transient and preserves saved artistic settings; necessary terminal updates continue. [Hosted RootView checks](docs/reduced-motion-followup-20261005.md) verify live injected policy changes and the current uninjected OS value while preserving the PTY, selection and saved settings. A recorded actual system-preference change and visual transition exercise remains open.

Ordinary quit uses cancel → power-off → terminate again because `.terminateLater` stalled the main-actor task in the tested configuration. System logout/restart/shutdown is answered immediately so the animation does not cancel the system operation.

## 7. Settings

The Settings window opens 748 points high, or as high as its display allows. Its height can be changed, and every tab scrolls. Appearance settings are live. Appearance contains colour mode, phosphor preset/custom colour, bloom, brightness, curvature, wobble, scanline, grille, vignette and bezel controls, plus CRT/animation toggles and font/size. Disabling animation stops continuous wobble; necessary input-driven drawing still occurs. Backing scale and transient resize quality come from runtime state, not a user slider.

Profiles provides Vintage Amber, Green Screen, Cool White and Daily Driver factory appearances, plus named user profiles. Apply Profile explicitly replaces appearance settings and keeps the current shell and sound settings. Restore Unsaved Look brings back the last look that a profile or a tube reset replaced and that no profile holds, until Drum quits. A new or imported profile whose name is taken gets a number after it. Save Current Appearance creates a separate user profile, and Update Selected Profile, after asking, puts the current look into the selected one; factory profiles cannot be removed. JSON interchange uses `drum.appearance` version 1, excludes runtime scale, sound and shell settings, rejects invalid tuning/names/unsupported versions, and falls back to system monospace for unknown font IDs. Files are limited to 64 KB and storage to 64 user profiles. Import adds a profile without applying it or overwriting existing records. The OS file exporter handles destination/overwrite selection.

The motion toggle is labelled **Sync wobble** and makes no presentation-FPS promise. CRT-off disables effect-only bloom/tube controls with an explanation; font and phosphor colour remain usable and stored tuning survives the mode switch.

AppState persists through a typed JSON `SettingsStore` over UserDefaults, not `@AppStorage` on AppState. CRT decoding tolerates missing keys; preserve saved choices when adding fields. Sound preferences are independent of appearance.

Sound provides five independent opt-in effects, volume and finite previews, plus mains/flyback frequency choices. Parsed incoming BEL rings the bell; Ctrl-G is input to the running program, which decides whether to emit BEL. Key clicks exclude command shortcuts, paste, responses and unfocused events. Stop audio while inactive or powered off, bound simultaneous voices, and keep synthesis/file work off input and redraw paths. Fidelity limits and the deliberate 125 ms boot approximation are documented in [sound.md](docs/sound.md).

The currently previewed sound shows Playing/Stop state with accessible feedback. A sound at volume zero has no preview. Completion follows actual playback state with a finite watchdog; replacement, failure, leaving Settings, deactivation and power-off clear it.

## 8. Phases and gates

The original acceptance criteria remain. Implementation completion and a passing test suite do not alone close these gates.

| Phase | Deliverable | Gate | Evidence/status as of 2026-10-05 |
| --- | --- | --- | --- |
| **1** | Xcode project, SwiftTerm running a shell in a black window, bundled bitmap font, phosphor colour theme. | Can run `claude` in it and work normally for 10 min. Resize, copy, paste all correct. | Implemented; historical visual checks and current rendering tests supply partial evidence. A recorded complete 10-minute acceptance exercise is not present. |
| **2** | `CRT.metal` + `CRTEffect` on the terminal; Settings with live sliders; power-on. | 60 fps with wobble on (Instruments) at 2560×720; text legible; keyboard and mouse still correct under curvature; screenshot in `docs/`. | Implemented with partial visual/test evidence. Sustained 60 fps and input-to-presentation timing remain unverified. No acceptance screenshot is currently stored in `docs/`. |
| **3** *(optional)* | True persistence via `MTKView`. | Only if Phase 2 looks flat on the real panel. | Deferred; no evidence requires this optional phase. Its rendering integration needs separate verification (§5.1). |

Phase 2 is the intended shipping experience for the panel. [Performance results](docs/performance-benchmark.md) measure CPU/preparation/scheduling, not presentation. [Sound verification](docs/sound.md) records its own fidelity limits.

## 9. Agent workflow

Follow [CLAUDE.md](CLAUDE.md) and its [build instructions](CLAUDE.md#build). Implement the requested scoped change, consult the relevant maintained source and tests above, and report evidence against affected §8 gates. Verify APIs against the selected SDK/dependency source. Build and test results must distinguish source failures, tooling warnings and checks not performed; keep the zero-warning requirement intact.

Rendering changes should preserve [pixel-reference and retained-image tests](DrumTests/TerminalBitmapStoreTests.swift), [mode/selection/resize checks](DrumTests/TerminalRenderingTests.swift) and comparison in a common colour space. Preserve payload-free signposts and keep raw Instruments traces and process environments local. Use the existing [benchmark/profiling procedure](docs/performance-benchmark.md) for repeatable measurements. Do not repeat the completed Phase 1 hosting experiment unless a specific new change requires it.

## 10. Decision history

The [archived kickoff](docs/history/drum-kickoff-2026-09-10.md) preserves the original formulas, templates and amendments. The [Phase 1 findings](docs/phase-1-findings.md) preserve the reasons for the mirror, flexible stage, bounds contract and quit sequence. The [performance notes](docs/performance.md) document later capture/scheduling/native-mode/sRGB changes, and [sound notes](docs/sound.md) document audio decisions. Consult these for rationale; use the current instructions and source for implementation.
