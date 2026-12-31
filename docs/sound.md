# Optional terminal sounds

**Drum → Settings… → Sound** provides five independent switches, volume sliders and previews. All sounds start off. Windows and tabs share one set of sounds. Turning off the CRT picture or applying an [appearance profile](../README.md#appearance-and-profiles) doesn't mute or change them.

| Sound | Synthesis | Trigger |
| --- | --- | --- |
| Boot tone | Rounded 785 Hz pulse, 125 ms | First power-on and Tube → Power Cycle (⌘R), not each new tab or window |
| Terminal bell | Same 785 Hz pulse, 250 ms | SwiftTerm's parsed BEL event |
| Key clicks | Damped bipolar impulse, 3 ms | A key-down while the terminal has focus |
| CRT flyback whine | Quiet sine at 15,734 Hz (default) or 15,625 Hz | Continuous while enabled and active |
| System hum | 60 Hz (default) or 50 Hz, plus second and third harmonics | Continuous while enabled and active |

**Ambient sounds** use short fades. Cycling power in one terminal leaves the hum and whine running if another terminal is on. Playback stops when Drum becomes inactive or the last terminal powers off. Returning to the app resumes enabled ambient sounds without replaying the boot tone.

**Preview** plays once without changing the switch. Ambient previews last one second. Choose **Stop**, start another preview, change a sound setting or leave the Sound tab to end a preview early. Volume zero mutes the sound and disables its preview.

**Show bells in the Dock** is in **Settings → Terminal**, not Sound. It's on by default even with the audible bell off. While another app is active, the first bell from any terminal makes Drum's Dock icon bounce once. A badge stays until you return. Further bells don't queue more bounces.

To test the audible bell, enable **Terminal bell (BEL)** at nonzero volume and run `printf '\a'` in the shell. Ctrl-G sends input to the running application; that application decides whether to emit BEL. An OSC sequence terminated by BEL does not ring.

## Fidelity

These are VT100-inspired synthesized effects, not recordings or a circuit simulation. The [VT100 Technical Manual, chapter 4](https://vt100.net/docs/vt100-tm/chapter4.html) describes a shared speaker circuit for clicks and a roughly 800 Hz, quarter-second bell. The [simulator author's analysis](https://github.com/larsbrinkhoff/terminal-simulator/issues/15#issuecomment-850822953) derives 785 Hz from keyboard transfer timing. Drum uses 785 Hz for both tones and deliberately chooses a shorter, 125 ms startup burst; that startup duration has not been verified as a hardware specification.

The manual specifies 15.734 kHz horizontal scanning for the VT100, independently of column mode. The 15.625 kHz selection is a broader CRT variation, not a claim about a PAL VT100. The low hum is an optional atmospheric approximation.

## Implementation and verification

AVFoundation plays reusable, in-memory PCM. No per-sample synthesis or file access occurs on the key-input or redraw paths. With every sound disabled, no players are prepared for ordinary terminal events. Bell playback uses one voice, so a flood of BELs cannot queue minutes of audio. Key clicks use at most four prepared voices. Command shortcuts, modifier-only keys, paste content, terminal responses and incoming text do not generate clicks.

The [audio tests](../DrumTests/TerminalAudioTests.swift) cover PCM decoding, duration, frequency, amplitude, settings persistence, silent defaults, shared power and activity, Dock notifications, finite previews, errors, parsed BEL and key clicks. The [September 2026 checks](https://github.com/welshofer/Drum/blob/fcfe548936c3576e22ec97061a0be710e7e744cb/docs/sound.md#implementation-and-verification) included the Sound tab, previews, toggle restoration and shell BEL command. Subjective fidelity and physical key-to-audio latency have not been measured.
