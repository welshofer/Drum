# Contributing to Drum

Bug reports, small focused improvements, and experiments are welcome. For a substantial new feature, open an issue first so the proposed behavior can be discussed against the [current scope](drum-spec.md).

## Getting started

Follow the [README build instructions](README.md#build-and-run). Work from the committed [Package.resolved](Drum.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) versions. Edit [project.yml](project.yml), not the generated project. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) with `brew install xcodegen`. Run `xcodegen generate` when you change configuration, add files or remove files.

Read [CLAUDE.md](CLAUDE.md) before changing code. The main conventions are:

- macOS 26, Swift 6, complete strict concurrency; `@Observable` and SwiftUI environment injection.
- `TerminalWindows` manages native windows and tabs. Each `Tube` owns a terminal and power state; `AppState` holds shared preferences and audio. SwiftTerm owns parsing and the PTY. Preserve the running terminal when changing appearance.
- Keep the input view outside the CRT effects. Apply Bloom → Mask → Barrel → Bezel once to the picture container.
- Keep views under 200 lines. Use Swift or shell for tooling.
- Retain third-party attribution and licenses. New fonts need licensing information in `CREDITS.md` before inclusion.

## Verification

Run the Debug and Release regressions from the repository root for executable changes. The destination below selects your host architecture. Hosted tests require a logged-in graphical macOS session; don't run other Drum UI checks at the same time.

```sh
xcodegen generate
xcodebuild -project Drum.xcodeproj -scheme Drum \
  -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile test
xcodebuild -project Drum.xcodeproj -scheme Drum \
  -configuration Release -destination "platform=macOS,arch=$(uname -m)" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  ENABLE_TESTABILITY=YES test
git diff --check
```

For an unattended CLI check, add `-skipPackagePluginValidation` only after reviewing the pinned SwiftTerm build plugin and its generator. The FlowDeck override does not apply to direct `xcodebuild` invocations. Do not change global trust settings to get a green build.

Add tests for meaningful behavior changes, including failure paths. Keep test windows fully transparent and leave the user's keyboard and mouse alone. Use [TestWindow and temporaryDomain](DrumTests/TestWindow.swift) for window fixtures and temporary preferences. When exercising real windows or tabs, use `stayUnseenInTests()` and inject a harmless program through `AppState.makeTerminal`. Never type into the test host's login shell. See the [window tests](DrumTests/TerminalWindowTests.swift).

Don't weaken tests or add skips to hide a regression. The cadence and performance workloads are opt-in and separate from ordinary regressions. Follow [the benchmark workflow](docs/performance-benchmark.md) when making performance claims.

There is no lint or CI workflow checked into the default branch. Compiler warnings are treated as errors. Report the [known AppIntents metadata warning](docs/build-warning-followup-20261005.md) rather than suppressing it.

On 2026-12-30, the checked-in project at [8b3872a](https://github.com/welshofer/Drum/commit/8b3872ab6562e57860d02ec868696f7077a1268e) built in Debug and Release on Apple silicon with Xcode 27.3 and macOS 27.3.1. Both builds used the reviewed per-invocation plugin flag and emitted `Metadata extraction skipped, no AppIntents.framework dependency found`. These were build checks, not regression runs or zero-warning results.

## Documentation

For documentation-only edits, check the rendered links, heading anchors, commands and assets. **Help → Drum Help** in [DrumCommands.swift](Drum/App/DrumCommands.swift) opens [Using Drum](README.md#using-drum) on GitHub. Keep that anchor working. Update the [specification](drum-spec.md) when behavior changes. Keep [dated evidence](docs/README.md) tied to its original revision, not presented as a current test result.

## Reports and pull requests

For a bug, include macOS/Xcode versions, reproduction steps, expected/actual behavior, and relevant appearance/font settings. Use a minimal harmless terminal command when possible. Remove credentials, local paths, account details, and unrelated terminal history from screenshots and logs.

Describe the concrete problem, the resulting behavior, and the checks you actually ran. Keep source fixes, generated project changes, and documentation consistent. Manual presentation, physical-panel, IME, and VoiceOver acceptance should be reported separately from automated test results.

For security concerns, follow [SECURITY.md](SECURITY.md).

By contributing original code or documentation, you agree to make that contribution available under the project's [MIT License](LICENSE). Keep any third-party material under its own stated terms and identify it clearly.
