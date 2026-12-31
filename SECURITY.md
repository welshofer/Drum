# Security reports

Drum is an early terminal emulator. Security fixes currently target the latest source on the default branch; no older-release support schedule is promised.

Please don't put credentials, private terminal output, or detailed exploit instructions in a public issue. Private vulnerability reporting is enabled: use **Security → Report a vulnerability** on [Drum's security page](https://github.com/welshofer/Drum/security). If that option is unavailable, open an issue requesting a private contact method and include only a brief, non-sensitive description of the affected area.

For a private report, useful details include the affected commit, macOS version, a minimal reproduction, expected behavior, and the observed impact. Use synthetic terminal output and placeholder data.

## Terminal output

**Use Drum only with files, commands and servers you trust.** Drum is intentionally unsandboxed. Your login shell and local programs run with your account's usual access to the Mac. The following rules apply to the terminal interface, not to other ways a local program can access your files or clipboard. They don't make arbitrary terminal output safe.

- **Clipboard:** Drum does not answer clipboard queries from terminal output (OSC 52). Writes are off by default. **Settings → Terminal → Allow programs to write to the clipboard** permits up to 64 KiB of UTF-8 text per write, including from programs over SSH, across all tabs and windows. Leave it off unless needed. It doesn't affect your own Copy and Paste.
- **Paste and drop:** Drum removes control characters other than tabs, newlines and carriage returns from pasted or dropped text. Line breaks can still execute commands when the receiving program hasn't enabled bracketed paste. Check the text first. Dropping files inserts escaped paths; a control character in a file name cancels the drop.
- **Links:** the displayed text may differ from the destination. Hold ⌘ over a link to inspect it before ⌘-clicking. HTTP(S) links with a host open directly. Files and other permitted non-web targets require confirmation. Drum blocks `javascript:`, `data:` and `vbscript:` links.
- **Images:** programs can send image data in their output, subject to SwiftTerm's size limits. The graphics protocol doesn't give them access to local image files.

[Appearance profiles](README.md#appearance-and-profiles) contain settings, not commands. Importing a JSON file adds a profile without applying it. Please report behaviour that bypasses any of these boundaries privately.
