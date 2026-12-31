# Developer ID distribution

**Drum is currently distributed as [source](../README.md#build-and-run).** There is no published, notarized app. This is the maintainer procedure for preparing one, not an installation requirement. Xcode's ordinary Archive action uses `Release`, which is ad-hoc signed, not a Developer ID archive.

`Distribution` is a separate release configuration generated from `project.yml`.
It uses Developer ID Application signing, hardened runtime and a secure signing
timestamp. Supply the signing team and installed certificate explicitly. Local
Debug and Release retain their existing ad-hoc signing and runtime settings.

Drum remains [unsandboxed](../SECURITY.md#terminal-output). Its login shell
needs to acquire and configure a controlling terminal on a PTY. The App
Sandbox required for Mac App Store and TestFlight distribution restricts
those operations, breaking interactive editing and full-screen programs.
Developer ID signing with hardened runtime does not require App Sandbox.
No entitlement file or runtime exceptions are supplied; add one only after
demonstrating a concrete failure in the signed product. In particular, no
JIT, unsigned executable memory,
disabled library validation or debugging entitlement is justified by current
implementation. Base entitlement injection is disabled for Distribution.

Apple describes the requirements in [Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime)
and [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Local archive and acceptance

Use `security find-identity -v -p codesigning` to find the SHA-1 of a valid
**Developer ID Application** identity. An Apple Development certificate does
not qualify. From the repository root, run:

```sh
scripts/distribute.sh archive TEAM_ID IDENTITY_SHA1 /absolute/fresh/archive-output
```

The [script](../scripts/distribute.sh) validates the installed identity before
building and requires a fresh output directory. It archives for the generic
macOS destination using the locked package versions, records `archive.log`,
and verifies the signature, signing team, bundle identifier, hardened runtime, timestamp and
absence of entitlements. It never submits automatically. The optional final
`--skip-package-plugin-validation` argument authorizes only that invocation;
first review the [resolved SwiftTerm plugin and generator](../README.md#build-and-run).

Launch `archive-output/Drum.xcarchive/Products/Applications/Drum.app` and record
these checks against the exact archived app before releasing:

- PTY creation and login-shell launch; run a harmless command, resize, select,
  copy/paste and cycle power. Open a tab and a separate window. Check the
  starting folder, independent shells, shared settings, close confirmation
  and shutdown. Perform the [10-minute terminal exercise](../drum-spec.md#8-phases-and-gates).
- Both bundled fonts load and remain legible; switch font and size.
- All five [sounds](sound.md) start disabled. Check each sound and its preview.
  Previews end when leaving Sound settings. Enabled ambient sounds continue
  while another terminal is on, but stop on deactivation or when the last
  terminal powers off.
- CRT shaders, power transitions, direct native mode and return to CRT work.
  Check keyboard/mouse targeting and the separate [2560×720 panel visual](visual-acceptance-20261005.md)
  and [presentation](performance-presentation-20261005.md) gates.

These are signed-product acceptance requirements, not claims established by a
successful archive or by local regression tests.

## Explicit notarization and stapling

Store notarization credentials securely using `xcrun notarytool store-credentials`
as described by Apple's documentation; do not put secrets in repository files
or command arguments to this script. Only when acceptance is complete and an
external submission is intended, run:

```sh
scripts/distribute.sh notarize /absolute/path/Drum.app TEAM_ID KEYCHAIN_PROFILE /absolute/fresh/notary-output
```

This command uploads `submission.zip` to Apple using the stored profile, waits
up to 30 minutes, and requires status `Accepted`. It then staples the ticket
to the supplied app, validates the ticket, repeats signature checks, performs
a Gatekeeper assessment, and packages the stapled product as `Drum.zip`.
Any command failure stops the workflow; failed/rejected/timed-out artifacts
are not release-ready. Keep `notarization.plist` and logs for diagnosis. A
timeout does not cancel Apple's processing; inspect its submission ID with
`notarytool info`/`log` before deciding whether to submit again. The script
does not publish a download or upload anywhere except this explicit Apple
submission.

To repeat local signature verification without submitting:

```sh
scripts/distribute.sh verify /absolute/path/Drum.app TEAM_ID
```

## Current verification limits

The [local Debug and Release builds](../CONTRIBUTING.md#verification) don't
establish Developer ID signing, notarization, stapling or Gatekeeper acceptance.
The following record describes one earlier machine, not the current state of
any maintainer's credentials.

### Local verification record — 2026-10-05

The machine used for this run had an Apple Development identity but no valid
Developer ID Application identity or configured notarization credentials.
The archive preflight rejected that identity before creating output. Missing
arguments produced usage and exit 2. Shell syntax was checked with `bash -n`;
ShellCheck was unavailable on that host.

The local ad-hoc hardened-runtime Distribution build succeeded on arm64 with
`CODE_SIGN_IDENTITY=- OTHER_CODE_SIGN_FLAGS= ONLY_ACTIVE_ARCH=YES`. Codesign
verified the app and reported `flags=0x10002(adhoc,runtime)` with no entitlements.
A direct eight-second launch remained alive and created a child login `zsh`;
the test process was then terminated. This establishes limited local startup
evidence, not a Developer ID acceptance run. The script's verification rejected
this ad-hoc product at the Developer ID certificate requirement.

The build emitted AppIntents metadata and a SwiftTerm resource-bundle build
graph warning; it was not warning-free. Developer ID archive validation, signed-product
PTY/font/audio/shader acceptance, notarization, stapling and Gatekeeper release
acceptance were blocked by the missing identity and credential profile.
The physical panel was unavailable; the specification's visual/performance
gates remained open. No external submission was performed.

Debug and Release regression runs each passed 56 tests in nine suites using
`ONLY_ACTIVE_ARCH=YES` (Release also uses `ENABLE_TESTABILITY=YES`). The existing
opt-in performance test stayed skipped. AppIntents metadata warnings remained.
The first Debug attempt overlapped the hardened build and failed on Xcode's
build-database lock; the sequential rerun passed. No source workaround or
warning suppression was applied.
